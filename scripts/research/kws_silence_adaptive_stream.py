"""Exploratory fixed adaptive gate replay on already studied software streams.

The first 2.4 seconds are known speech-free in these constructed streams. This
calibration prior and repeated test use prevent interpreting this as a blind,
general-purpose VAD evaluation. No model fitting or hardware changes occur.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_experiment import case_metrics, dump, gate, sha, summarize
from scripts.research.kws_silence_fe import extract
from tools.kws_silence_stream import SilenceStreamEvaluator

BASE = ROOT / "build/silence_gate_r1_20261111"


def run(args):
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    config_path = BASE / "fe_adaptive_r1/freeze.json"
    config = json.loads(config_path.read_text(encoding="utf-8"))
    static_path = BASE / "gate_config_r1.json"
    static_config = json.loads(static_path.read_text(encoding="utf-8"))
    if config["fit_split"] != "valid" or config["selected_delta"] != 0:
        raise ValueError("Unexpected preselected adaptive rule")
    sources = [Path(__file__), ROOT / "scripts/research/kws_silence_experiment.py",
               ROOT / "scripts/research/kws_silence_fe.py", ROOT / "tools/kws_silence_stream.py"]
    hashes = {p.relative_to(ROOT).as_posix(): sha(p) for p in sources}
    freeze = dict(
        format="kws_adaptive_stream_freeze_v2", selection=config,
        adaptive_config_sha256=sha(config_path), source_sha256=hashes,
        static_config_sha256=sha(static_path), static_on_floor=static_config["threshold"],
        threshold_rule="on=max(mean(A8) initial217frames q0.99 + frozen delta0, existing static on=-119.4); off=on-1; hold20; warm217",
        r2_reason="Clamp to pre-existing static on floor handles constant-zero lower-bound equality; r1 preregistration and partial validation abandoned and preserved before any r1 test read",
        event_rule=dict(margin=4, stable_frames=3, refractory_seconds=.5),
        prior="Constructed streams start with 2.4 s speech-free calibration",
        exploration="Original r1 test has already been examined; repeated test is exploratory, not a blind holdout",
        no_training=True, no_hardware_changes=True,
    )
    dump(out / "freeze.json", freeze)  # Written before any test trace is opened.
    # Deterministic gate-only boundary checks, not acoustic accuracy evidence.
    zero_score = float(extract(np.zeros(1600, np.int16))["features"][:, 0].mean())
    scores = np.full(400, zero_score)
    on = max(float(np.quantile(scores[:217], .99)), static_config["threshold"])
    boundary = gate(scores, on, 1, 20, 217)
    if not boundary[:217].all() or boundary[250:].any():
        raise AssertionError("Zero-only warmup/sleep boundary failed")
    scores[300:] = on + 1
    awakened = gate(scores, on, 1, 20, 217)
    if not awakened[300] or awakened[299]:
        raise AssertionError("Same-frame activity wake failed")
    dump(out / "boundary_check.json", dict(status="PASS", zero_a8_mean=zero_score,
         on=on, off=on-1, zero_sleep_after_frame=int(np.flatnonzero(~boundary)[0]),
         injected_wake_frame=300, same_frame_wake=True))
    torch.set_num_threads(2)
    engine = SilenceStreamEvaluator()
    template = extract(np.zeros(1600, np.int16))["features"][:, 0]
    started = time.monotonic()
    reports = {}
    for split in ("valid", "test"):
        src = BASE / ("streams_" + split + "_r1")
        waited = 0
        while not (src / "report.json").is_file():
            if waited % 30 == 0:
                print("Waiting for complete original", split, "report", flush=True)
            time.sleep(2)
            waited += 2
            if waited > 1800:
                raise TimeoutError("Original stream run not completed")
        original_report = json.loads((src / "report.json").read_text(encoding="utf-8"))
        original_rows = [json.loads(line) for line in (src / "cases.jsonl").read_text(encoding="utf-8").splitlines()]
        if len(original_rows) != original_report["cases"]:
            raise ValueError("Original case count mismatch")
        split_out = out / split
        split_out.mkdir()
        (split_out / "traces").mkdir()
        rows = []
        for index, row in enumerate(original_rows):
            cid = row["id"]
            original_trace = src / "traces" / (cid + ".npz")
            with np.load(original_trace, allow_pickle=False) as trace:
                features = trace["features"].copy()
                times = trace["times"].copy()
                baseline = dict(logits=trace["baseline_logits"].copy(), valid=trace["baseline_valid"].copy(),
                                active=np.ones(len(times), bool), processed_frames=len(times),
                                total_frames=len(times), template_restores=0)
            # Baseline is reused byte-for-byte; check metric replay before adding
            # a new policy so that aligned-time reporting remains comparable.
            replay = case_metrics(baseline, baseline, times, baseline["active"],
                                  row["condition"]["start_b"], row["b_label"], 4)
            if replay != row["metrics"]["baseline"]:
                raise ValueError("Baseline metric replay mismatch: " + cid)
            scores = features.astype(np.float64).mean(axis=0)
            on = max(float(np.quantile(scores[:config["calibration_frames"]], config["floor_quantile"])) + config["selected_delta"], static_config["threshold"])
            active = gate(scores, on, config["off_below_on"], config["low_frames_to_sleep"], config["calibration_frames"])
            results = {"baseline": baseline}
            for strategy in ("freeze", "reset", "template"):
                results["adaptive_" + strategy] = engine.evaluate(features, active, strategy=strategy, template_feature=template)
            metrics = {name: case_metrics(result, baseline, times, result["active"],
                                          row["condition"]["start_b"], row["b_label"], 4)
                       for name, result in results.items()}
            arrays = dict(features=features, times=times, a8_mean=scores, active=active)
            arrays.update({name + "_logits": result["logits"] for name, result in results.items()})
            arrays.update({name + "_valid": result["valid"] for name, result in results.items()})
            target = split_out / "traces" / (cid + ".npz")
            np.savez_compressed(target, **arrays)
            record = {**{k: v for k, v in row.items() if k != "metrics"},
                      "metrics": metrics, "adaptive_on": on, "adaptive_off": on - config["off_below_on"],
                      "original_trace_sha256": sha(original_trace), "trace_sha256": sha(target),
                      "baseline_metrics_replay_exact": True}
            rows.append(record)
            with (split_out / "cases.jsonl").open("a", encoding="utf-8") as f:
                f.write(json.dumps(record, ensure_ascii=False) + "\n")
            if (index + 1) % 50 == 0 or index == 0:
                print(split, "cases", index + 1, "/", len(original_rows),
                      "elapsed", round(time.monotonic() - started, 1), flush=True)
        report = dict(format="kws_adaptive_stream_split_v2", split=split, cases=len(rows),
                      summary=summarize(rows), baseline_metrics_replay_exact=True,
                      original_report_sha256=sha(src / "report.json"),
                      original_cases_sha256=sha(src / "cases.jsonl"), binding=engine.binding)
        dump(split_out / "report.json", report)
        reports[split] = report
        print(split, "core summary", json.dumps(report["summary"].get("core"), ensure_ascii=False), flush=True)
    if any(sha(ROOT / name) != digest for name, digest in hashes.items()):
        raise ValueError("Adaptive evaluator source changed during execution")
    report = dict(format="kws_adaptive_stream_research_v2", status="PASS", freeze=freeze,
                  elapsed_seconds=time.monotonic() - started, splits=reports,
                  limitations=[
                      "Exploratory repeated test analysis, not a new blind holdout.",
                      "Known initial speech-free 2.4 s is an extra constructed-stream calibration prior.",
                      "R2 clamps to pre-existing static on floor; original FE adaptive r1 metrics used the unclamped rule and are distinct.",
                      "Template assumes zero-PCM steady state and has unmeasured storage/write cost.",
                      "NN updates are software work proxies, not SRAM energy or hardware power.",
                  ])
    dump(out / "report.json", report)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=BASE / "adaptive_stream_r2")
    run(parser.parse_args())
