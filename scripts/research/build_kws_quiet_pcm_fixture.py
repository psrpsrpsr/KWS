"""Build a real-PCM VQ01 wake test with exact FE and sparse ABI2 logits."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.build_kws_quiet_h51_rtl_fixture import hex_mem
from scripts.research.kws_silence_fe import extract
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_silence_fair import gate_mask

RATE = 16000
HOP = 160
ON_SUM = -4776
OFF_SUM = -4816
WARM = 217
TAIL = 50


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def speech_excerpt(pcm, case, label, length):
    start = round(case[f"{label}_start_seconds"] * RATE)
    end = round(case[f"{label}_end_seconds"] * RATE)
    word = pcm[start:end]
    energy = np.mean(word.astype(np.float64).reshape(-1, HOP) ** 2, axis=1)
    onset = int(np.flatnonzero(energy >= energy.max() / 25)[0])
    first = min(max(onset - 3, 0) * HOP, len(word) - length)
    return word[first:first + length], start + first


def reassemble_pcm(source, case):
    """Keep 50-hop and 60-hop speech excerpts with leading recorded background."""
    a, a_offset = speech_excerpt(source, case, "a", 50 * HOP)
    b, b_offset = speech_excerpt(source, case, "b", 60 * HOP)
    prelude = round(case["a_start_seconds"] * RATE)
    pcm = np.resize(source[:prelude], 346 * HOP)
    pcm[145 * HOP:195 * HOP] = a
    pcm[276 * HOP:336 * HOP] = b
    return pcm, (a_offset, len(a)), (b_offset, len(b))


def build(candidate, dev, output, *, case_index=0, on_sum=ON_SUM, off_sum=OFF_SUM):
    if not -5120 <= off_sum <= on_sum <= 5080:
        raise ValueError("Quiet thresholds must fit the sum of forty INT8 FE bins")
    dev_manifest = dev.with_name("dev_manifest.json")
    case = json.loads(dev_manifest.read_text(encoding="utf-8"))["cases"][case_index]
    if case["split"] != "dev" or case["kind"] != "keywords":
        raise ValueError("Fixture expects a development keyword pair")
    with np.load(dev, allow_pickle=False) as saved:
        source = saved["pcm"][case_index, :int(saved["pcm_lengths"][case_index])]
    if hashlib.sha256(source.astype("<i2", copy=False).tobytes()).hexdigest() != case["pcm_sha256"]:
        raise ValueError("Development PCM differs from its manifest")
    pcm, (a_offset, a_samples), (b_offset, b_samples) = reassemble_pcm(source, case)
    fe = extract(pcm)
    features = fe["features"]
    scores = features.sum(axis=0, dtype=np.int32)
    active = gate_mask(scores, hold=TAIL+1, warm=WARM, on=on_sum, off=off_sum)
    candidate_eval = CandidateSilenceEvaluator(candidate)
    zero = np.asarray(candidate_eval.template["fe_quiet_feature"], dtype=np.int8)
    result = candidate_eval.evaluate(features, active, strategy="template", template_feature=zero)
    windows = np.flatnonzero(result["valid"])
    skips = np.flatnonzero(~active)
    wake_frames = np.flatnonzero(active[1:] & ~active[:-1]) + 1
    if not len(skips) or skips[0] != WARM + TAIL or len(wake_frames) != 1 or not active[-1]:
        raise ValueError(f"Expected exact 50-frame tail then one wake; skips={skips}, wakes={wake_frames}")
    first_skip = int(skips[0])
    wake = int(wake_frames[0])
    frozen = candidate_eval.evaluate(features, active, strategy="freeze")
    changed = np.flatnonzero(np.any(frozen["logits"] != result["logits"], axis=0))
    if wake not in windows or scores[wake] < on_sum or result["startup"][wake] or not len(changed):
        raise ValueError("Stimulus must distinguish restoration and keep the first awake result")
    output.mkdir(parents=True, exist_ok=False)
    shutil.copy2(candidate / "stream/stream_schedule.json", output)
    shutil.copytree(candidate / "stream/model", output / "model")
    hex_mem(output / "quiet_pcm_samples.mem", pcm, 16)
    hex_mem(output / "quiet_pcm_features.mem", features.T.flat, 8)
    hex_mem(output / "quiet_pcm_windows.mem", windows, 32)
    hex_mem(output / "quiet_pcm_startup.mem", result["startup"][windows], 8)
    hex_mem(output / "quiet_pcm_logits.mem", result["logits"][:, windows].T.flat, 8)
    hex_mem(output / "quiet_pcm_counts.mem",
            [len(pcm), len(active), int(active.sum()), len(windows), int((~active).sum()),
             result["template_restores"], first_skip, wake], 32)
    hex_mem(output / "quiet_pcm_thresholds.mem", [on_sum, off_sum], 16)
    receipt = {
        "status": "PASS",
        "binding": candidate_eval.binding,
        "fe_manifest_sha256": fe["fe_manifest_sha256"],
        "input_pcm_sha256": fe["input_pcm_sha256"],
        "development_case": case["id"],
        "development_case_index": case_index,
        "development_archive_sha256": sha(dev),
        "development_manifest_sha256": sha(dev_manifest),
        "background_source": case["background_source"],
        "background_source_sha256": case["background_source_sha256"],
        "source_target_snr_db": case["target_snr_db"],
        "speech_excerpts": {
            "a": {"wav": case["a_source"], "offset_in_dev_pcm": a_offset, "samples": a_samples},
            "b": {"wav": case["b_source"], "offset_in_dev_pcm": b_offset, "samples": b_samples},
        },
        "on_sum": on_sum,
        "off_sum": off_sum,
        "warm_frames": WARM,
        "tail_low_frames": TAIL,
        "samples": len(pcm),
        "input_frames": len(active),
        "committed_frames": int(active.sum()),
        "results": len(windows),
        "skipped_frames": int((~active).sum()),
        "template_restores": result["template_restores"],
        "first_skip_frame": first_skip,
        "first_wake_frame": wake,
        "first_wake_score": int(scores[wake]),
        "frames_distinguishing_restore_from_freeze": changed.tolist(),
        "file_sha256": {path.name: sha(path) for path in sorted(output.glob("quiet_pcm_*.mem"))},
    }
    (output / "quiet_pcm_manifest.json").write_text(json.dumps(receipt, indent=2) + "\n",
                                                    encoding="utf-8")
    print(json.dumps(receipt, indent=2), flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("candidate", "dev", "output"):
        p.add_argument("--" + name, type=Path, required=True)
    p.add_argument("--case-index", type=int, default=0)
    p.add_argument("--on-sum", type=int, default=ON_SUM)
    p.add_argument("--off-sum", type=int, default=OFF_SUM)
    args = p.parse_args()
    torch.set_num_threads(2)
    build(args.candidate, args.dev, args.output,
          case_index=args.case_index, on_sum=args.on_sum, off_sum=args.off_sum)
