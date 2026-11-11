"""Fixed-policy background negative study; software only, no threshold tuning."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_experiment import DATA, RATE, dump, events, gate, pcm, sha
from scripts.research.kws_silence_fe import extract
from tools.kws_silence_stream import SilenceStreamEvaluator


def aggregate(rows):
    result = {}
    for split in ("all", "valid", "test", "boundary"):
        selected = [r for r in rows if split == "all" or r["split"] == split]
        if not selected:
            continue
        exposure = sum(r["seconds"] for r in selected)
        result[split] = {}
        for strategy in ("baseline", "freeze", "reset", "template"):
            count = sum(r["strategies"][strategy]["events"] for r in selected)
            total = sum(r["frames"] for r in selected)
            updates = sum(r["strategies"][strategy]["processed_frames"] for r in selected)
            restores = sum(r["strategies"][strategy]["template_restores"] for r in selected)
            result[split][strategy] = dict(
                tracks=len(selected), observed_seconds=exposure, events=count,
                research_events_per_hour=count * 3600 / exposure,
                zero_event_poisson95_upper_per_hour=(2.995732273553991 * 3600 / exposure if count == 0 else None),
                total_frames=total, processed_frames=updates,
                real_nn_update_reduction_percent=100 * (1 - updates / total),
                template_restores=restores,
                naive_template_prefill_frames=217 * restores,
                naive_prefill_inclusive_reduction_percent=100 * (1 - (updates + 217 * restores) / total),
            )
    return result


def run(args):
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    (out / "traces").mkdir()
    config = json.loads(args.config.read_text(encoding="utf-8"))
    data = json.loads(DATA.read_text(encoding="utf-8"))
    torch.set_num_threads(2)
    engine = SilenceStreamEvaluator()
    template = extract(np.zeros(1600, np.int16))["features"][:, 0]
    scripts = [Path(__file__), ROOT / "scripts/research/kws_silence_experiment.py",
               ROOT / "scripts/research/kws_silence_fe.py", ROOT / "tools/kws_silence_stream.py"]
    hashes = {p.relative_to(ROOT).as_posix(): sha(p) for p in scripts}
    freeze = dict(
        format="kws_background_fixed_policy_freeze_v1", config=config,
        config_sha256=sha(args.config), data_manifest_sha256=sha(DATA),
        source_sha256=hashes, binding=engine.binding,
        track_protocol="first real 30 s/source, scaled to RMS counts 8/32/128; one additional 30 s zero PCM boundary",
        gate_protocol="same causal gate; initial 217 frames always active and included in counts",
        event_protocol=dict(margin=4, stable_frames=3, per_label_refractory_seconds=.5),
        no_threshold_tuning=True, software_only=True,
    )
    if config.get("margin", 4) != 4:
        raise ValueError("This frozen negative study requires the prescribed margin 4")
    dump(out / "freeze.json", freeze)
    tracks = []
    for row in data["noise"]:
        if sha(ROOT / row["local_path"]) != row["sha256"]:
            raise ValueError("Copied noise source SHA mismatch")
        original = pcm(row)
        if len(original) < 30 * RATE:
            raise ValueError("Insufficient source duration")
        original = original[:30 * RATE]
        source_rms = float(np.sqrt(np.mean(original.astype(np.float64) ** 2)))
        for target in (8, 32, 128):
            wave = np.clip(np.rint(original.astype(np.float64) * target / max(source_rms, 1)), -32768, 32767).astype(np.int16)
            cid = f'{row["split"]}_{Path(row["local_path"]).stem}_rms{target}'
            meta = dict(id=cid, split=row["split"], source=row["local_path"],
                        source_sha256=row["sha256"], source_offset_samples=0,
                        original_rms_counts=source_rms, target_rms_counts=target,
                        actual_rms_counts=float(np.sqrt(np.mean(wave.astype(np.float64) ** 2))))
            tracks.append((wave, meta))
    tracks.append((np.zeros(30 * RATE, np.int16), dict(id="zero_pcm", split="boundary", source=None,
                                                       source_sha256=None, target_rms_counts=0,
                                                       actual_rms_counts=0.0)))
    rows = []
    started = time.monotonic()
    for wave, meta in tracks:
        fe = extract(wave)
        times = fe["available_sample"] / RATE
        active = gate(fe["scores"][config["score"]], config["threshold"], config["off_delta"], config["hold_frames"])
        results = {"baseline": engine.evaluate(fe["features"])}
        for strategy in ("freeze", "reset", "template"):
            results[strategy] = engine.evaluate(fe["features"], active, strategy=strategy, template_feature=template)
        stats = {}
        arrays = dict(pcm=wave, features=fe["features"], times=times, active=active)
        for key, value in fe["scores"].items():
            arrays["score_" + key] = value
        for strategy, result in results.items():
            emitted = events(result, times, margin=4, stable=3, refractory=.5)
            stats[strategy] = dict(events=len(emitted), event_list=emitted,
                                   processed_frames=result["processed_frames"],
                                   valid_outputs=int(result["valid"].sum()),
                                   template_restores=result["template_restores"])
            arrays[strategy + "_logits"] = result["logits"]
            arrays[strategy + "_valid"] = result["valid"]
            arrays[strategy + "_startup"] = result["startup"]
        trace = out / "traces" / (meta["id"] + ".npz")
        np.savez_compressed(trace, **arrays)
        row = {**meta, "seconds": len(wave) / RATE, "frames": len(times),
               "pcm_sha256": fe["input_pcm_sha256"], "fe_manifest_sha256": fe["fe_manifest_sha256"],
               "active_fraction": float(active.mean()), "strategies": stats,
               "trace": trace.relative_to(ROOT).as_posix(), "trace_sha256": sha(trace)}
        dump(trace.with_suffix(".json"), row)
        rows.append(row)
        with (out / "tracks.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
        print(meta["id"], "active", round(float(active.mean()), 4),
              "events", {k: v["events"] for k, v in stats.items()}, flush=True)
    if any(sha(ROOT / p) != h for p, h in hashes.items()):
        raise ValueError("Evaluation source changed while running; results need rerun")
    report = dict(
        format="kws_background_fixed_policy_v1", status="PASS", freeze=freeze,
        tracks=len(rows), elapsed_seconds=time.monotonic() - started,
        summary=aggregate(rows),
        unique_recorded_background_seconds=120,
        scaled_background_seconds=360, zero_pcm_boundary_seconds=30,
        limitations=[
            "Research events, including repeated stationary predictions, are not a deployed product wake policy.",
            "Background recordings have no new phonetic annotation; assumed non-keyword negatives.",
            "Only four source recordings, first 30 s each; RMS variants share identical source content and are correlated.",
            "Exposure is synthetic processed track time, not independent natural monitoring hours.",
            "Zero-event Poisson upper bounds are descriptive exposure references, not FAR signoff or independence claims.",
            "Cold-start 217 active frames included. No training, hardware modification, SRAM energy or physical power measurement.",
        ],
    )
    dump(out / "report.json", report)
    print(json.dumps(report["summary"], indent=2), flush=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--config", type=Path, default=ROOT / "build/silence_gate_r1_20261111/gate_config_r1.json")
    ap.add_argument("--output", type=Path, default=ROOT / "build/silence_gate_r1_20261111/background_r1")
    run(ap.parse_args())
