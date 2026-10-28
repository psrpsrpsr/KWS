#!/usr/bin/env python3
"""Freeze first full-length validation keyword PCM and export a continuous fixture."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import time
import wave

ROOT = Path(__file__).resolve().parents[1]


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def write_json(path, value):
    with path.open("x", encoding="utf-8", newline="\n") as f:
        json.dump(value, f, indent=2, ensure_ascii=False)
        f.write("\n")


def read_wave(path, frames):
    raw = path.read_bytes()
    with wave.open(io.BytesIO(raw), "rb") as reader:
        if (reader.getnchannels(), reader.getsampwidth(), reader.getframerate(),
                reader.getcomptype(), reader.getnframes()) != (1, 2, 16000, "NONE", frames):
            raise ValueError("Expected exact uncompressed mono PCM16/16k WAV: " + str(path))
        pcm = reader.readframes(frames)
    if len(pcm) != 2 * frames:
        raise ValueError("Truncated PCM payload")
    return raw, pcm


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--index", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--fixture-out-dir", type=Path, required=True)
    p.add_argument("--bundle", type=Path, required=True)
    p.add_argument("--image", type=Path, required=True)
    p.add_argument("--manifest", type=Path, required=True)
    p.add_argument("--schedule", type=Path, required=True)
    p.add_argument("--tables", type=Path, default=ROOT / "kws-stream-eval-20261013/bundle/frontend_alternate/frontend")
    p.add_argument("--keywords", nargs="+", default=["down", "go"],
                   choices=["down", "go", "left", "no", "off", "on", "right", "stop", "up", "yes"])
    args = p.parse_args(argv)
    if args.out_dir.exists() or args.fixture_out_dir.exists():
        raise FileExistsError("Use new source and fixture directories; never overwrite prior evidence")
    index_raw = args.index.read_bytes()
    index = json.loads(index_raw)
    if index["split"] != "validation" or index["dataset"] != "GSC v1":
        raise ValueError("Expected frozen GSC v1 validation index")
    root = Path(index["data_root"]).resolve()
    payloads, selected = [], []
    for keyword in args.keywords:
        position, row = next((i, r) for i, r in enumerate(index["samples"])
                             if r["kind"] == "speech" and r["label"] == keyword and r["num_samples"] == 16000)
        path = (root / row["relative_path"]).resolve()
        if not path.is_relative_to(root):
            raise ValueError("Source path escapes dataset root")
        raw, pcm = read_wave(path, 16000)
        if sha(raw) != row["sha256"]:
            raise ValueError("Source WAV differs from frozen validation index")
        selected.append(dict(order=len(selected), index_position=position, keyword=keyword,
                             relative_path=row["relative_path"], path=str(path), samples=16000,
                             wav_sha256=sha(raw), pcm16_sha256=sha(pcm)))
        payloads.append(pcm)
    args.out_dir.mkdir(parents=True, exist_ok=False)
    joined = b"".join(payloads)
    wav_path = args.out_dir / "source.wav"
    with wave.open(str(wav_path), "wb") as writer:
        writer.setnchannels(1)
        writer.setsampwidth(2)
        writer.setframerate(16000)
        writer.writeframes(joined)
    samples = 16000 * len(args.keywords)
    wav_bytes, check = read_wave(wav_path, samples)
    if check != joined:
        raise ValueError("Concatenation changed PCM values")
    write_json(args.out_dir / "source.json", dict(
        format="kws_real_continuous_pcm_source_v1", dataset="GSC v1",
        split="validation", index_path=str(args.index.resolve()), index_sha256=sha(index_raw),
        selection="First index-order exact 16000-sample WAV for each requested keyword; no predictions consulted",
        source_files=selected, sample_rate=16000, channels=1, sample_width_bits=16,
        samples=samples, concatenation_order=args.keywords,
        boundary_sample_index=16000 if len(args.keywords) > 1 else None,
        boundary_sample_indices=[16000*i for i in range(1, len(args.keywords))],
        source_wav_sha256=sha(wav_bytes), source_pcm16_sha256=sha(joined),
        transformation="PCM payload concatenation only; no normalization, resampling, padding or crossfade",
        purpose="Continuous functional fixture, not recognition accuracy evidence"))
    source_names = (
        "tools/prepare_kws_real_pcm_fixture.py", "tools/kws_stream_assets.py",
        "tools/kws_continuous_fe_reference.py", "tools/kws_fe_contract.py", "tools/kws_fe_executor.py",
        "tools/kws_stream_fixture.py", "tools/kws_stream_reference.py", "tools/kws_stream_common.py",
        "tools/kws_causal_graph_reference.py", "tools/kws_abi2_reference.py",
        "tools/w8a8_bundle_reader.py", "tools/gen_npu_image_v2.py", "generated/abi2/kws_npu_abi2.py",
        "tb/v1/stream/kws_pcm_stream_tb.sv", "rtl/kws/stream/kws_stream_profile.svh",
    )
    sources = {name: sha((ROOT / name).read_bytes()) for name in source_names}
    command = [sys.executable, str(ROOT / "tools/kws_stream_assets.py"), "pcm", "--samples", str(samples),
               "--pcm-wav", str(wav_path.resolve()), "--tables", str(args.tables.resolve()),
               "--out-dir", str(args.fixture_out_dir.resolve()), "--bundle", str(args.bundle.resolve()),
               "--image", str(args.image.resolve()), "--manifest", str(args.manifest.resolve()),
               "--schedule", str(args.schedule.resolve())]
    write_json(args.out_dir / "command.json", dict(cwd=str(ROOT), argv=command, source_sha256=sources))
    started = time.monotonic()
    with (args.out_dir / "export.log").open("x", encoding="utf-8", newline="\n") as log:
        result = subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=False)
    report = dict(status="PASS" if result.returncode == 0 else "FAIL", exit_code=result.returncode,
                  elapsed_seconds=time.monotonic()-started, timestamp_utc=datetime.now(timezone.utc).isoformat(),
                  command=command, source_sha256=sources, source_json_sha256=sha((args.out_dir/"source.json").read_bytes()),
                  export_log_sha256=sha((args.out_dir/"export.log").read_bytes()),
                  sources_unchanged=sources == {n:sha((ROOT/n).read_bytes()) for n in source_names},
                  fixture_files={str(f.relative_to(args.fixture_out_dir)):dict(bytes=f.stat().st_size, sha256=sha(f.read_bytes()))
                                 for f in args.fixture_out_dir.rglob("*") if f.is_file()},
                  limitations=["Software continuous PCM-to-logits fixture; no RTL execution or latency measurement."])
    if not report["sources_unchanged"]:
        report["status"] = "FAIL_SOURCE_CHANGED"
    write_json(args.out_dir / "report.json", report)
    print(json.dumps({k:report[k] for k in ("status", "exit_code", "elapsed_seconds", "sources_unchanged")}))
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
