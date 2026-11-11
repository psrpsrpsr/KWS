"""Copy a deterministic, source-verified subset for software silence-gate research.

Read-only against the original corpus. Validation and test remain source/speaker
disjoint for this experiment; this does not establish independence from the
historical checkpoint's training corpus.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil

import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parents[2]
SEED = "kws-silence-gate-r1-20261111"


def sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def path_from_manifest(value: str) -> Path:
    return Path(value.replace("\\", "/"))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-manifest", type=Path,
                        default=ROOT / "build/kws-clean-data-20260924-173015/manifest.json")
    parser.add_argument("--output", type=Path,
                        default=ROOT / "build/silence_gate_r1_20261111/data/selection_r1")
    args = parser.parse_args()
    source_raw = args.source_manifest.read_bytes()
    source = json.loads(source_raw)
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    selected = []
    for split, keyword_count, unknown_count in (("valid", 6, 10), ("test", 20, 30)):
        for label in range(1, 12):
            candidates = [r for r in source["samples"]
                          if r["kind"] == "speech" and r["split"] == split and r["label"] == label]
            candidates.sort(key=lambda r: sha((SEED + ":" + r["relative_path"]).encode()))
            count = unknown_count if label == 1 else keyword_count
            chosen, speakers, contents = [], set(), set()
            for fresh_speaker in (True, False):
                for row in candidates:
                    if len(chosen) == count:
                        break
                    if row["pcm_sha256"] in contents:
                        continue
                    if fresh_speaker and row["speaker"] in speakers:
                        continue
                    chosen.append(row)
                    speakers.add(row["speaker"])
                    contents.add(row["pcm_sha256"])
            if len(chosen) != count:
                raise ValueError(f"insufficient candidates: {split}/{label}")
            selected.extend(chosen)
    valid = [r for r in selected if r["split"] == "valid"]
    test = [r for r in selected if r["split"] == "test"]
    assert not ({r["speaker"] for r in valid} & {r["speaker"] for r in test})
    assert not ({r["pcm_sha256"] for r in valid} & {r["pcm_sha256"] for r in test})
    records = []
    for row in selected:
        path = path_from_manifest(row["path"])
        raw = path.read_bytes()
        if sha(raw) != row["source_sha256"]:
            raise ValueError("source SHA mismatch: " + str(path))
        pcm, rate = sf.read(path, dtype="int16")
        if rate != 16000 or pcm.ndim != 1:
            raise ValueError("unexpected audio geometry: " + str(path))
        canonical = np.zeros(16000, dtype="<i2")
        canonical[:min(16000, len(pcm))] = pcm[:16000]
        if sha(canonical.tobytes()) != row["pcm_sha256"]:
            raise ValueError("PCM SHA mismatch: " + str(path))
        rel = Path("speech") / row["split"] / row["relative_path"]
        target = out / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)
        records.append({**row, "local_path": target.relative_to(ROOT).as_posix(),
                        "data_relative_path": rel.as_posix(), "samples": len(pcm),
                        "rate": rate, "copied_sha256": sha(raw),
                        "raw_pcm_sha256": sha(pcm.astype("<i2").tobytes()),
                        "manifest_pcm_hash_geometry": "one second padded/truncated to 16000 samples"})
    noises = []
    for row in source["noise_sources"]:
        if row["split"] not in ("valid", "test"):
            continue
        path = path_from_manifest(row["path"])
        raw = path.read_bytes()
        if sha(raw) != row["sha256"]:
            raise ValueError("noise source SHA mismatch: " + str(path))
        pcm, rate = sf.read(path, dtype="int16")
        if rate != 16000 or pcm.ndim != 1:
            raise ValueError("unexpected noise geometry")
        rel = Path("noise") / row["split"] / path.name
        target = out / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)
        noises.append({**row, "local_path": target.relative_to(ROOT).as_posix(),
                       "data_relative_path": rel.as_posix(), "samples": len(pcm),
                       "rate": rate, "pcm_sha256": sha(pcm.astype("<i2").tobytes())})
    assert not ({r["sha256"] for r in noises if r["split"] == "valid"}
                & {r["sha256"] for r in noises if r["split"] == "test"})
    result = {
        "format": "kws_silence_research_subset_v1", "status": "PASS", "seed": SEED,
        "source_manifest": args.source_manifest.relative_to(ROOT).as_posix(),
        "source_manifest_sha256": sha(source_raw),
        "script_sha256": sha(Path(__file__).read_bytes()), "labels": source["labels"],
        "speech": records, "noise": noises,
        "counts": {s: {str(k): sum(r["split"] == s and r["label"] == k for r in records)
                       for k in range(1, 12)} for s in ("valid", "test")},
        "cross_split_speaker_overlap": 0, "cross_split_pcm_overlap": 0,
        "noise_source_file_disjoint": True,
        "limitations": [
            "No model training in this data preparation.",
            "Selection is disjoint between this experiment's valid/test, not proven independent of historical checkpoint training.",
            "Official background recordings are not newly recorded quiet-room or far-field microphone data.",
        ],
    }
    (out / "manifest.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps({"output": str(out), "speech": len(records), "noise": len(noises),
                      "counts": result["counts"], "manifest_sha256": sha((out / "manifest.json").read_bytes())}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
