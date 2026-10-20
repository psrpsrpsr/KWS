#!/usr/bin/env python3
"""Compare every finite causal graph boundary against the packed ABI program.

This is numerical characterization, not a recognition-accuracy measurement.
The graph oracle reads canonical tensors; the packed executor reads only image
sections. A byte-flip probe must fail the same comparison used for real outputs.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools.kws_causal_graph_reference import CausalGraphReference
from tools.kws_abi2_reference import PackedProgram
from tools.w8a8_bundle_reader import load_bundle

SOURCE_FILES = (
    "tools/validate_kws_causal_finite.py",
    "tools/kws_causal_graph_reference.py",
    "tools/kws_abi2_reference.py",
    "tools/gen_npu_image_v2.py",
    "tools/w8a8_bundle_reader.py",
    "generated/abi2/kws_npu_abi2.py",
    "spec/abi2/kws_npu_abi2.json",
)


class ComparisonError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ComparisonError(message)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def source_snapshot():
    return {name: digest(ROOT / name) for name in SOURCE_FILES}


def compare_capture(actual, expected, label):
    """Exact A8 boundary comparison; shape/dtype/empty cannot silently pass."""
    actual, expected = np.asarray(actual), np.asarray(expected)
    require(actual.dtype == np.int8 and expected.dtype == np.int8,
            f"{label}: expected signed INT8 arrays")
    require(actual.shape == expected.shape,
            f"{label}: shape {actual.shape} != {expected.shape}")
    require(actual.size > 0, f"{label}: empty comparison")
    different = np.argwhere(actual != expected)
    if len(different):
        at = tuple(int(v) for v in different[0])
        raise ComparisonError(
            f"{label}: mismatch at {at}: {int(actual[at])} != {int(expected[at])}")
    return int(actual.size)


def array(bundle, name):
    record = bundle.record(name)
    return np.frombuffer(bundle.read_bytes(name), dtype=record.dtype).reshape(record.shape)


def validate(bundle_dir, image_path, manifest_path):
    sources_before = source_snapshot()
    canonical = load_bundle(bundle_dir)
    golden = load_bundle(Path(bundle_dir) / "golden")
    program = PackedProgram.from_files(image_path, manifest_path)
    require(canonical.manifest["metadata"].get("temporal_profile") == "full_causal_v1",
            "canonical bundle is not full causal")
    require(program.model_metadata is not None, "program source metadata missing")
    source = program.model_metadata["source"]
    for field, expected in (
        ("canonical_bundle_sha256", canonical.manifest["bundle_sha256"]),
        ("canonical_manifest_sha256", digest(Path(bundle_dir) / "manifest.json")),
        ("golden_bundle_sha256", golden.manifest["bundle_sha256"]),
        ("golden_manifest_sha256", digest(Path(bundle_dir) / "golden/manifest.json")),
    ):
        require(source.get(field) == expected, f"program source mismatch: {field}")
    require(len(program.descriptors) == 69, "expected 69 packed descriptors")
    require(sum(bool(d.get("causal_w")) for d in program.descriptors) == 14,
            "expected 14 causal descriptors")
    meta = golden.manifest["metadata"]
    nodes = canonical.manifest["graph"]["nodes"]
    captures = meta["node_captures"]
    require(len(nodes) == len(captures) == 81, "expected 81 graph captures")
    inputs = array(golden, meta["input_tensor"])
    sample_count = meta["num_samples"]
    require(inputs.shape == (sample_count, 1, 40, 101) and sample_count > 0,
            "finite input count/shape mismatch")

    graph_logits, graph = CausalGraphReference(canonical).run(inputs)
    graph_values = 0
    expected_by_node = {}
    for index, (node, capture) in enumerate(zip(nodes, captures)):
        require(capture["index"] == index, "golden node ordering mismatch")
        expected = array(golden, capture["tensor"])
        graph_values += compare_capture(graph[node["name"]], expected,
                                        f"GRAPH_GOLDEN node={index} {node['name']}")
        expected_by_node[index] = expected

    allocation = program.model_metadata["allocation"]["descriptors"]
    require(len(allocation) == 69, "descriptor graph-node mapping missing")
    flattened = [n for item in allocation for n in item["graph_node_indices"]]
    require(flattened == list(range(81)), "graph-node mapping must cover 0..80 once")
    for index, (item, desc) in enumerate(zip(allocation, program.descriptors)):
        require(item["descriptor_index"] == index, "descriptor metadata ordering")
        require(len(item["graph_node_indices"]) == (2 if desc["fuse_silu"] else 1),
                f"descriptor={index}: fused node map mismatch")

    descriptor_values = pre_lut_values = logits_values = 0
    samples = []
    negative_probe = None
    for sample in range(sample_count):
        result = program.run(inputs[sample:sample + 1], capture_tensors=True)
        require(result.descriptor_outputs is not None and len(result.descriptor_outputs) == 69,
                "packed executor omitted descriptor captures")
        pre_lut = dict(result.pre_lut_tensors or ())
        require(len(pre_lut) == len(result.pre_lut_tensors or ()) == 12,
                "packed executor omitted/duplicated pre-LUT captures")
        sample_descriptor_values = sample_pre_values = 0
        for index, (item, actual) in enumerate(zip(allocation, result.descriptor_outputs)):
            graph_indices = item["graph_node_indices"]
            expected = expected_by_node[graph_indices[-1]][sample:sample + 1]
            sample_descriptor_values += compare_capture(
                actual, expected, f"PACKED_DESCRIPTOR sample={sample} descriptor={index}")
            if len(graph_indices) == 2:
                sample_pre_values += compare_capture(
                    pre_lut[index], expected_by_node[graph_indices[0]][sample:sample + 1],
                    f"PACKED_PRE_LUT sample={sample} descriptor={index}")
            if sample == 0 and index == 0:
                wrong = expected.copy()
                wrong.flat[0] = np.array([int(wrong.flat[0]) & 255 ^ 1],
                                         dtype=np.uint8).view(np.int8)[0]
                try:
                    compare_capture(actual, wrong, "NEGATIVE_BYTE_FLIP")
                except ComparisonError as exc:
                    require("NEGATIVE_BYTE_FLIP: mismatch at" in str(exc),
                            "negative probe failed for an unrelated reason")
                    negative_probe = {"status": "EXPECTED_FAILURE", "diagnostic": str(exc)}
                else:
                    raise ComparisonError("byte-flip probe incorrectly passed")
        logits_values += compare_capture(result.output_nchw.reshape(1, 12),
                                         graph_logits[sample:sample + 1],
                                         f"PACKED_LOGITS sample={sample}")
        descriptor_values += sample_descriptor_values
        pre_lut_values += sample_pre_values
        samples.append({
            "sample": sample, "descriptor_boundaries": 69, "pre_lut_boundaries": 12,
            "descriptor_A8_values": sample_descriptor_values,
            "pre_lut_A8_values": sample_pre_values,
            "logits_sha256": hashlib.sha256(result.output_nchw.tobytes()).hexdigest(),
        })
    require(negative_probe is not None, "negative comparison not exercised")
    require(source_snapshot() == sources_before, "source changed during validation")
    return {
        "format": "kws_causal_finite_comparison", "version": 1, "status": "PASS",
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "sample_count": sample_count, "graph_node_boundaries": sample_count * 81,
        "packed_descriptor_boundaries": sample_count * 69,
        "packed_pre_lut_boundaries": sample_count * 12,
        "graph_golden_A8_values": graph_values,
        "packed_descriptor_A8_values": descriptor_values,
        "packed_pre_lut_A8_values": pre_lut_values, "packed_logits_A8_values": logits_values,
        "differences": 0, "samples": samples, "negative_probe": negative_probe,
        "source_hashes": sources_before,
        "assets": {
            "canonical_manifest_sha256": digest(Path(bundle_dir) / "manifest.json"),
            "golden_manifest_sha256": digest(Path(bundle_dir) / "golden/manifest.json"),
            "image_sha256": digest(image_path), "image_manifest_sha256": digest(manifest_path),
        },
        "environment": {"python": sys.version, "numpy": np.__version__},
        "limitations": [
            f"{sample_count} finite functional samples; not a statistical recognition-accuracy measurement.",
            "Scale qualification is recorded by canonical metadata; this numerical comparison does not qualify accuracy.",
            "Finite 101-frame reset semantics; not continuous sliding-window or RTL evidence.",
        ],
    }


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bundle", type=Path, required=True)
    p.add_argument("--image", type=Path, required=True)
    p.add_argument("--manifest", type=Path, required=True)
    p.add_argument("--report", type=Path, required=True)
    args = p.parse_args(argv)
    require(not args.report.exists(), "report exists; select a fresh output path")
    report = validate(args.bundle, args.image, args.manifest)
    report["argv"] = sys.argv
    args.report.parent.mkdir(parents=True, exist_ok=True)
    with args.report.open("x", encoding="utf-8", newline="\n") as f:
        json.dump(report, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"PASS samples={report['sample_count']} "
          f"descriptor_values={report['packed_descriptor_A8_values']} "
          f"pre_lut_values={report['packed_pre_lut_A8_values']} "
          f"negative=EXPECTED_FAILURE report={args.report}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
