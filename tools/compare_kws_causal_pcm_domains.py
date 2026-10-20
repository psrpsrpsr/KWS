#!/usr/bin/env python3
"""Bounded v1 PCM A/B experiment; never calibrates or updates model/FE assets."""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys

import numpy as np
import soundfile as sf
import torch
import torchaudio

ROOT = Path(__file__).resolve().parents[1]
for path in (ROOT, ROOT / "kws-stream-eval-20261013/src"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))
from kwsnpu import frontend as fixed_fe
from tools.kws_causal_graph_reference import CausalGraphReference
from tools.kws_fe_contract import load_tables, canonical_program
from tools.kws_fe_executor import FrontendExecutor
from tools.w8a8_bundle_reader import load_bundle

INDEX = ROOT / "algorithm/causal_review_1019/runtime/data/indexes_v2_seed0/train.json"
FE = ROOT / "kws-stream-eval-20261013/bundle/frontend_alternate/frontend"
KEYWORDS = ("down", "go", "left", "no", "off", "on", "right", "stop", "up", "yes")
SOURCE_FILES = (
    "tools/compare_kws_causal_pcm_domains.py", "tools/kws_causal_graph_reference.py",
    "tools/w8a8_bundle_reader.py", "tools/kws_fe_executor.py", "tools/kws_fe_contract.py",
    "kws-stream-eval-20261013/src/kwsnpu/frontend.py",
    "kws-stream-eval-20261013/src/kwsnpu/bcresnet.py",
)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def snapshot():
    return {p: sha(ROOT / p) for p in SOURCE_FILES}


def selection(data, per_class, labels):
    """Fixed lexical policy; exact one-second PCM16 avoids padding ambiguity."""
    rows = []
    for keyword in KEYWORDS:
        candidates = []
        for path in sorted((data / keyword).glob("*.wav"), key=lambda p: p.name):
            info = sf.info(path)
            if (info.samplerate, info.channels, info.frames, info.subtype) == (
                    16000, 1, 16000, "PCM_16"):
                candidates.append(path)
            if len(candidates) == per_class:
                break
        if len(candidates) != per_class:
            raise ValueError(f"insufficient qualifying files for {keyword}")
        rows.extend({"relative_path": p.relative_to(data).as_posix(),
                     "sha256": sha(p), "keyword": keyword, "label": labels.index(keyword)}
                    for p in candidates)
    return rows


def stats(a, b):
    delta = a.astype(np.float64) - b.astype(np.float64)
    return {"values": int(delta.size), "mean_absolute_error": float(np.abs(delta).mean()),
            "max_absolute_error": float(np.abs(delta).max()),
            "root_mean_square_error": float(np.sqrt(np.mean(delta * delta))),
            "different_values": int(np.count_nonzero(delta)),
            "different_fraction": float(np.count_nonzero(delta) / delta.size)}


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--data-root", type=Path, required=True)
    p.add_argument("--bundle", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--per-class", type=int, default=2)
    args = p.parse_args(argv)
    if not 1 <= args.per_class <= 2:
        raise ValueError("This bounded experiment supports one or two WAVs per keyword")
    if args.out_dir.exists():
        raise FileExistsError("Select a fresh output directory; prior evidence is immutable")
    sources = snapshot()
    canonical = load_bundle(args.bundle)
    labels = json.loads(INDEX.read_text(encoding="utf-8"))["labels"]
    if canonical.manifest["metadata"]["source_data_index_sha256"]["train"] != sha(INDEX):
        raise ValueError("model source class/index identity mismatch")
    scale = canonical.manifest["metadata"]["model"]["input"]["scale"]
    rows = selection(args.data_root, args.per_class, labels)
    pcm = []
    for row in rows:
        x, sr = sf.read(args.data_root / row["relative_path"], dtype="int16")
        if sr != 16000 or x.shape != (16000,):
            raise ValueError("WAV changed after selection")
        pcm.append(x)
    pcm = np.stack(pcm)
    torch.set_num_threads(1)
    torch.use_deterministic_algorithms(True)
    transform = torchaudio.transforms.MelSpectrogram(
        sample_rate=16000, n_fft=512, win_length=480, hop_length=160,
        f_min=0.0, f_max=8000.0, pad=0, n_mels=40,
        window_fn=torch.hann_window, power=2.0, normalized=False,
        wkwargs={"periodic": True}, center=True, pad_mode="reflect",
        onesided=True, norm=None, mel_scale="htk")
    with torch.no_grad():
        logs_a = (transform(torch.from_numpy(pcm.astype(np.float32) / 32768)[:, None])
                  + 1e-6).log().numpy()
    raw_a = np.rint(logs_a.astype(np.float64) / scale)
    features_a = np.clip(raw_a, -128, 127).astype(np.int8)
    fe = fixed_fe.load_frontend(FE)
    captures = {}
    features_b = fixed_fe.logmel(pcm, fe, captures)
    logq = captures["frontend.07.log_mel_q20_int64"]
    logs_b = logq.transpose(0, 2, 1)[:, None].astype(np.float64) / (1 << 20)
    raw_b = fixed_fe.rne(logq * np.int64(fe.scalar("requant.output_multiplier")),
                         fe.scalar("requant.output_shift")).transpose(0, 2, 1)[:, None]
    if features_a.shape != features_b.shape or features_b.shape != (len(rows), 1, 40, 101):
        raise ValueError("Frontend finite geometry mismatch")

    # Check the vectorized FE used for the batch against the scalar RTL-oriented
    # micro-operation oracle on the first real WAV, without changing either.
    tables, table_hashes = load_tables(FE)
    scalar = FrontendExecutor(tables).run(
        b"".join(d.encode() for d in canonical_program()), pcm[0],
        multiplier=fe.scalar("requant.output_multiplier"),
        shift=fe.scalar("requant.output_shift"))
    if not np.array_equal(scalar["capture"]["network_input_int8"], features_b[0]):
        raise ValueError("fixed FE vector/scalar disagreement")

    oracle = CausalGraphReference(canonical)
    logits_a, logits_b = [], []
    for index, row in enumerate(rows):
        a, _ = oracle.run(features_a[index:index + 1])
        b, _ = oracle.run(features_b[index:index + 1])
        logits_a.append(a[0]); logits_b.append(b[0])
        row.update(
            input_A8_error=stats(features_a[index], features_b[index]),
            logmel_error=stats(logs_a[index], logs_b[index]),
            hann_prediction=labels[int(np.argmax(a))],
            fixed_prediction=labels[int(np.argmax(b))],
            hann_logits=a[0].tolist(), fixed_logits=b[0].tolist(),
            pcm_min=int(pcm[index].min()), pcm_max=int(pcm[index].max()),
        )
        print(f"PCM_DOMAIN {index + 1}/{len(rows)} {row['relative_path']} "
              f"Hann={row['hann_prediction']} fixed={row['fixed_prediction']}", flush=True)
    logits_a, logits_b = np.stack(logits_a), np.stack(logits_b)
    predicted_a, predicted_b = logits_a.argmax(1), logits_b.argmax(1)
    targets = np.array([r["label"] for r in rows])
    if sources != snapshot():
        raise RuntimeError("source changed during experiment")
    for row in rows:
        if sha(args.data_root / row["relative_path"]) != row["sha256"]:
            raise RuntimeError("WAV changed during experiment")
    report = {
        "format": "kws_causal_pcm_domain_characterization", "version": 1,
        "status": "EXPERIMENT_COMPLETE_NOT_ACCURACY_ACCEPTANCE",
        "timestamp_utc": datetime.now(timezone.utc).isoformat(), "argv": sys.argv,
        "sample_count": len(rows), "per_keyword": args.per_class, "class_order": labels,
        "selection": "First lexical full-length PCM16 WAVs per keyword; no score-based selection",
        "dataset": "User-provided Speech Commands v0.01; not source GSC v2 evaluation",
        "data_root": str(args.data_root.resolve()), "samples": rows,
        "source_hashes": sources, "model_manifest_sha256": sha(args.bundle / "manifest.json"),
        "frontend_manifest_sha256": sha(FE / "manifest.json"), "frontend_table_sha256": table_hashes,
        "training_index_sha256_for_class_mapping": sha(INDEX),
        "environment": {"python": sys.version, "numpy": np.__version__,
                        "torch": torch.__version__, "torchaudio": torchaudio.__version__,
                        "soundfile": sf.__version__},
        "network_input_scale": scale,
        "fixed_fe_network_input_scale": float(fe.c("metadata.network_input_scale").reshape(-1)[0]),
        "input_A8_error": stats(features_a, features_b),
        "logmel_error": stats(logs_a, logs_b), "logits_A8_error": stats(logits_a, logits_b),
        "prediction_disagreement_count": int(np.count_nonzero(predicted_a != predicted_b)),
        "hann_sample_correct_count": int(np.count_nonzero(predicted_a == targets)),
        "fixed_sample_correct_count": int(np.count_nonzero(predicted_b == targets)),
        "hann_A8_clipped_values": int(np.count_nonzero((raw_a < -128) | (raw_a > 127))),
        "fixed_A8_clipped_values": int(np.count_nonzero((raw_b < -128) | (raw_b > 127))),
        "hann_A8_rail_values": int(np.count_nonzero((features_a == -128) | (features_a == 127))),
        "fixed_A8_rail_values": int(np.count_nonzero((features_b == -128) | (features_b == 127))),
        "scalar_fixed_fe_check": {"samples": 1, "A8_values": 4040, "differences": 0,
                                  "micro_ops": scalar["micro_ops"],
                                  "multiply_requests": scalar["multiplies"]},
        "frontend_A": "Explicit periodic Hann, centered512,480window,torch2.10,float32,HTK,normNone,ln+1e-6; ABI A8 quantization",
        "frontend_B": "Existing fixed integer FE tables, symmetricHamming,480+32right,finite reflection; unchanged A8 output",
        "limitations": [
            "No calibration or training; all model and FE parameters unchanged.",
            "Not original torch/torchaudio2.7.1 environment.",
            "Finite101 frames with clip-end reflection; not continuous PCM RTL or latency evidence.",
            "One or two lexical examples per keyword exclude unknown/silence and do not estimate class accuracy.",
            "Source v2 and v1 can overlap speakers/files; samples are not claimed held-out from training.",
            "Characterization model's ABI boundary scales remain not accuracy-qualified.",
        ],
    }
    args.out_dir.mkdir(parents=True, exist_ok=False)
    np.savez(args.out_dir / "comparison_arrays.npz", pcm=pcm,
             hann_A8=features_a, fixed_A8=features_b, hann_logmel=logs_a,
             fixed_logmel=logs_b, hann_logits=logits_a, fixed_logits=logits_b)
    report["comparison_arrays_sha256"] = sha(args.out_dir / "comparison_arrays.npz")
    (args.out_dir / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False)
                                             + "\n", encoding="utf-8")
    print(json.dumps({k: report[k] for k in ("status", "sample_count",
          "input_A8_error", "prediction_disagreement_count", "hann_sample_correct_count",
          "fixed_sample_correct_count")}), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
