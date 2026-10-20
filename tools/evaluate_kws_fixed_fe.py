#!/usr/bin/env python3
"""Compare frozen causal models on a fixed FE validation/test cache, without fitting."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.calibrate_kws_fixed_fe import CHECKPOINT, load_float_model, read_index
from tools.kws_causal_fast_reference import FastCausalReference
from tools.kws_causal_graph_reference import CausalGraphReference


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def save(path, value):
    Path(path).write_text(json.dumps(value, indent=2, ensure_ascii=False)+"\n", encoding="utf-8")


def metrics(labels, predictions):
    confusion = np.zeros((12, 12), np.int64)
    np.add.at(confusion, (labels, predictions), 1)
    return dict(correct=int(np.count_nonzero(labels == predictions)), count=len(labels),
                accuracy=float(np.mean(labels == predictions)), confusion=confusion.tolist(),
                per_class=[dict(label=i, correct=int(confusion[i, i]),
                                count=int(confusion[i].sum())) for i in range(12)])


def evaluate(args):
    if args.out_dir.exists():
        raise FileExistsError("Use a new evaluation directory")
    args.out_dir.mkdir(parents=True)
    report = dict(format="kws_fixed_FE_causal_accuracy_v1", status="running",
                  started_utc=datetime.now(timezone.utc).isoformat(),
                  command=sys.argv, fitting_performed=False,
                  source_sha256={p:sha(ROOT/p) for p in (
                      "tools/evaluate_kws_fixed_fe.py", "tools/kws_causal_fast_reference.py",
                      "tools/kws_causal_graph_reference.py", "tools/calibrate_kws_fixed_fe.py")},
                  checkpoint_sha256=sha(CHECKPOINT))
    started = time.monotonic()
    try:
        index = read_index(args.index)
        if index["split"] not in ("validation", "official_test"):
            raise ValueError("Evaluation requires a validation or official_test index")
        meta = json.loads(args.cache.with_suffix(".json").read_text(encoding="utf-8"))
        if meta["index_sha256"] != sha(args.index) or meta["cache_sha256"] != sha(args.cache):
            raise ValueError("Input cache is not bound to this index")
        arrays = np.load(args.cache, allow_pickle=False)
        x, labels = arrays["input_int8"], arrays["labels"]
        if x.shape != (len(index["samples"]), 1, 40, 101) or x.dtype != np.int8:
            raise ValueError("Unexpected cached input geometry or dtype")
        expected_labels = np.array([s["label_index"] for s in index["samples"]], np.int64)
        np.testing.assert_array_equal(labels, expected_labels)
        if len(meta["samples"]) != len(x):
            raise ValueError("Cache sample inventory length mismatch")
        for i, row in enumerate(meta["samples"]):
            if row["index"] != i or hashlib.sha256(x[i].tobytes()).hexdigest() != row["input_A8_sha256"]:
                raise ValueError("Cache per-sample bytes mismatch")
        report.update(split=index["split"], sample_count=len(x),
                      index_sha256=sha(args.index), cache_sha256=sha(args.cache),
                      cache_meta_sha256=sha(args.cache.with_suffix(".json")),
                      input_scale=meta["input_scale"], labels12=index["labels12"])
        models = {name:FastCausalReference(path) for name, path in
                  (("characterization", args.baseline_bundle), ("calibrated", args.candidate_bundle))}
        if models["calibrated"].bundle.manifest["metadata"]["model"]["input"]["scale"] != meta["input_scale"]:
            raise ValueError("Candidate does not match fixed FE exact input scale")
        report["models"] = {name:dict(manifest_sha256=sha(Path(model.bundle.root)/"manifest.json"))
                            for name, model in models.items()}
        # One sample per class, chosen before observing outputs. All 81 nodes must
        # agree with the independent, arbitrary-precision post-op oracle.
        chosen = [int(np.flatnonzero(labels == i)[0]) for i in range(12)]
        proof = {}
        for name, fast in models.items():
            reference = CausalGraphReference(fast.bundle)
            expected, columns = reference.run(x[chosen])
            actual, accelerated, _ = fast.run(x[chosen], capture=True)
            np.testing.assert_array_equal(actual, expected)
            if len(columns) != 81:
                raise ValueError("Incomplete oracle captures")
            for key in columns:
                np.testing.assert_array_equal(accelerated[key], columns[key], err_msg=name+"/"+key)
            proof[name] = dict(sample_indices=chosen, nodes=81,
                               compared_values=sum(v.size for v in columns.values()), differences=0)
        report["accelerator_crosscheck"] = proof
        logits = {name:[] for name in models}
        logits["source_float"] = []
        clipping = {name:{} for name in models}
        float_model = load_float_model()
        with torch.inference_mode():
            for start in range(0, len(x), args.batch_size):
                batch = x[start:start+args.batch_size]
                for name, model in models.items():
                    values, _, stats = model.run(batch)
                    logits[name].append(values)
                    for layer, counts in stats.items():
                        target = clipping[name].setdefault(layer, dict(values=0, clipped=0, rails=0))
                        for k, v in counts.items():
                            target[k] += v
                y = float_model(torch.from_numpy(batch.astype(np.float32))*meta["input_scale"])
                logits["source_float"].append(y.cpu().numpy().reshape(len(batch), 12))
                report["evaluated"] = min(start+args.batch_size, len(x))
                if start % (args.batch_size*8) == 0:
                    save(args.out_dir/"report.json", report)
                    print(f"EVALUATE {report['evaluated']}/{len(x)}", flush=True)
        outputs = {name:np.concatenate(values) for name, values in logits.items()}
        predictions = {name:values.argmax(1).astype(np.int64) for name, values in outputs.items()}
        report["results"] = {name:metrics(labels, values) for name, values in predictions.items()}
        report["disagreement_count"] = {
            name:int(np.count_nonzero(values != predictions["source_float"]))
            for name, values in predictions.items() if name != "source_float"}
        report["integer_clipping_by_layer"] = clipping
        report["limitations"] = [
            "Local GSC v1 protocol; not the original GSC v2 benchmark.",
            "Primary silence samples are repeated all-zero PCM, not independent utterances.",
            "Historical source-checkpoint split overlap is recorded in data_index/historical_overlap.json.",
            "Validation is a diagnostic comparison, not a user-approved accuracy-loss threshold.",
            "Finite 101-frame classification; no continuous trigger FAR/FRR claim.",
            "Fast executor is checked against the independent integer oracle; this is not RTL evidence.",
        ]
        np.savez(args.out_dir/"outputs.npz", labels=labels, **outputs,
                 **{name+"_predictions":v for name, v in predictions.items()})
        report["outputs_sha256"] = sha(args.out_dir/"outputs.npz")
        report["status"] = "PASS"
        report["sources_unchanged"] = all(sha(ROOT/p) == digest for p, digest in report["source_sha256"].items())
        if not report["sources_unchanged"]:
            raise ValueError("Evaluation source changed during execution")
        report["elapsed_seconds"] = time.monotonic()-started
    except Exception as error:
        report.update(status="FAIL", error=repr(error), elapsed_seconds=time.monotonic()-started)
        raise
    finally:
        save(args.out_dir/"report.json", report)
    print(json.dumps(report["results"], indent=2), flush=True)
    return report


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("index", "cache", "baseline-bundle", "candidate-bundle", "out-dir"):
        p.add_argument("--"+name, type=Path, required=True)
    p.add_argument("--batch-size", type=int, default=16)
    p.add_argument("--threads", type=int, default=1)
    args = p.parse_args()
    if args.batch_size <= 0 or args.threads <= 0:
        p.error("Batch size and threads must be positive")
    torch.set_num_threads(args.threads)
    evaluate(args)


if __name__ == "__main__":
    main()
