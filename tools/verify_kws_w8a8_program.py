#!/usr/bin/env python3
"""Sign off a packed KWS W8A8 ABI-2 image against the 8-sample golden bundle.

The model-under-test has exactly two inputs: ``model_image.bin`` and its
hash-bound ``manifest.json``.  The golden bundle supplies only input vectors
and expected tensors; no canonical model, lowering IR, baseline schedule, or
compiler object is accepted by this tool.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence
import uuid

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

try:
    from tools import kws_abi2_reference as reference
    from tools import w8a8_bundle_reader as bundle_reader
except ModuleNotFoundError:  # pragma: no cover - direct execution from tools/
    import kws_abi2_reference as reference
    import w8a8_bundle_reader as bundle_reader


REPORT_FORMAT = "kws_w8a8_packed_image_signoff"
REPORT_VERSION = 1
REQUIRED_SAMPLES = 8
POST_CHECKS_PER_SAMPLE = 69
PRE_LUT_CHECKS_PER_SAMPLE = 12
CHECKS_PER_SAMPLE = POST_CHECKS_PER_SAMPLE + PRE_LUT_CHECKS_PER_SAMPLE
EXPECTED_COMPARISONS = REQUIRED_SAMPLES * CHECKS_PER_SAMPLE


class VerificationError(ValueError):
    """The packed program/golden pair cannot be signed off."""


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise VerificationError(message)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _tensor_sha256(value: np.ndarray) -> str:
    return _sha256(np.ascontiguousarray(value).tobytes(order="C"))


def canonical_report_bytes(report: Mapping[str, Any]) -> bytes:
    """Return sorted, compact, UTF-8 JSON with exactly one trailing LF."""

    try:
        return reference.abi.canonical_json_bytes(dict(report))
    except (TypeError, ValueError, reference.abi.AbiError) as exc:
        raise VerificationError(f"report is not canonical-JSON encodable: {exc}") from exc


def write_report_atomic(report: Mapping[str, Any], report_path: str | Path) -> Path:
    """Fsync a temporary report, then atomically replace the requested name."""

    destination = Path(report_path).expanduser().resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)
    payload = canonical_report_bytes(report)
    temporary: Path | None = None
    descriptor: int | None = None
    try:
        while True:
            temporary = destination.parent / f".{destination.name}.{uuid.uuid4().hex}.tmp"
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
            try:
                descriptor = os.open(temporary, flags, 0o600)
                break
            except FileExistsError:
                continue
        try:
            with os.fdopen(descriptor, "wb") as stream:
                descriptor = None
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
        finally:
            if descriptor is not None:  # pragma: no cover - os.fdopen failed
                os.close(descriptor)
        os.replace(temporary, destination)
        temporary = None
    finally:
        if descriptor is not None:  # pragma: no cover - defensive close
            os.close(descriptor)
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return destination


def _artifact_record(path: Path) -> dict[str, Any]:
    raw = path.read_bytes()
    return {"bytes": len(raw), "sha256": _sha256(raw)}


def _program_node_map(program: reference.PackedProgram) -> tuple[tuple[int, ...], ...]:
    metadata = program.model_metadata
    _require(isinstance(metadata, Mapping), "packed image has no canonical model metadata")
    _require(
        metadata.get("format") == "kws_npu_w8a8_abi2_program"
        and metadata.get("version") == 1
        and metadata.get("status") == "PASS",
        "packed image metadata is not a signed KWS W8A8 ABI-2 program",
    )
    allocation = metadata.get("allocation")
    _require(isinstance(allocation, Mapping), "model metadata allocation is missing")
    allocations = allocation.get("descriptors")
    _require(
        isinstance(allocations, list) and len(allocations) == POST_CHECKS_PER_SAMPLE,
        "model metadata must describe exactly 69 descriptor allocations",
    )
    _require(
        len(program.descriptors) == POST_CHECKS_PER_SAMPLE,
        "packed program must contain exactly 69 descriptors",
    )

    node_map: list[tuple[int, ...]] = []
    flattened: list[int] = []
    fused_count = 0
    for descriptor_index, allocation_item in enumerate(allocations):
        _require(
            isinstance(allocation_item, Mapping)
            and allocation_item.get("descriptor_index") == descriptor_index,
            f"allocation.descriptors[{descriptor_index}] index mismatch",
        )
        raw_nodes = allocation_item.get("graph_node_indices")
        _require(
            isinstance(raw_nodes, list)
            and len(raw_nodes) in (1, 2)
            and all(type(node) is int and node >= 0 for node in raw_nodes),
            f"allocation.descriptors[{descriptor_index}].graph_node_indices is invalid",
        )
        nodes = tuple(raw_nodes)
        fused = bool(program.descriptors[descriptor_index].get("fuse_silu"))
        _require(
            (len(nodes) == 2) == fused,
            f"descriptor[{descriptor_index}] fused-SiLU/node mapping disagreement",
        )
        if fused:
            fused_count += 1
        node_map.append(nodes)
        flattened.extend(nodes)

    _require(fused_count == PRE_LUT_CHECKS_PER_SAMPLE, "packed program must contain 12 pre-LUT checkpoints")
    _require(
        flattened == list(range(CHECKS_PER_SAMPLE)),
        "packed image graph-node mapping must cover ordered nodes 0..80 exactly once",
    )
    return tuple(node_map)


def _golden_oracle(
    golden: bundle_reader.LoadedBundle,
) -> tuple[np.ndarray, dict[int, tuple[str, np.ndarray]]]:
    metadata = golden.manifest.get("metadata")
    _require(
        isinstance(metadata, Mapping)
        and metadata.get("format") == "bcresnet_integer_golden_v1",
        "golden metadata format is not bcresnet_integer_golden_v1",
    )
    _require(metadata.get("num_samples") == REQUIRED_SAMPLES, "golden bundle must contain exactly 8 samples")
    _require(metadata.get("node_capture_count") == CHECKS_PER_SAMPLE, "golden bundle must contain 81 node captures")

    input_name = metadata.get("input_tensor")
    _require(isinstance(input_name, str), "golden input_tensor is missing")
    input_record = golden.record(input_name)
    _require(input_record.dtype in ("|i1", "<i1"), "golden input tensor must be int8")
    _require(
        len(input_record.shape) == 4 and input_record.shape[0] == REQUIRED_SAMPLES,
        "golden input tensor must have NCHW shape with batch 8",
    )
    inputs = np.frombuffer(golden.read_bytes(input_name), dtype=np.int8).reshape(input_record.shape)

    captures = metadata.get("node_captures")
    _require(isinstance(captures, list) and len(captures) == CHECKS_PER_SAMPLE, "golden node_captures must have 81 entries")
    oracle: dict[int, tuple[str, np.ndarray]] = {}
    for position, item in enumerate(captures):
        _require(isinstance(item, Mapping), f"golden node_captures[{position}] must be an object")
        node_index = item.get("index")
        tensor_name = item.get("tensor")
        _require(type(node_index) is int and node_index == position, f"golden node_captures[{position}] index mismatch")
        _require(isinstance(tensor_name, str), f"golden node_captures[{position}].tensor is missing")
        record = golden.record(tensor_name)
        _require(record.dtype in ("|i1", "<i1"), f"golden capture node {node_index} must be int8")
        _require(
            len(record.shape) >= 1 and record.shape[0] == REQUIRED_SAMPLES,
            f"golden capture node {node_index} must have batch 8",
        )
        _require(
            list(record.shape) == item.get("shape"),
            f"golden capture node {node_index} record/metadata shape mismatch",
        )
        oracle[node_index] = (
            tensor_name,
            np.frombuffer(golden.read_bytes(tensor_name), dtype=np.int8).reshape(record.shape),
        )

    _require(sorted(oracle) == list(range(CHECKS_PER_SAMPLE)), "golden captures do not cover nodes 0..80")
    logits_name = metadata.get("logits_tensor")
    _require(isinstance(logits_name, str), "golden logits_tensor is missing")
    logits_record = golden.record(logits_name)
    _require(logits_record.dtype in ("|i1", "<i1"), "golden logits tensor must be int8")
    _require(
        golden.read_bytes(logits_name) == golden.read_bytes(oracle[CHECKS_PER_SAMPLE - 1][0]),
        "golden logits tensor differs from node 80 capture",
    )
    return inputs, oracle


def _mismatch_record(
    *,
    sample_index: int,
    descriptor_index: int,
    checkpoint: str,
    node_index: int,
    oracle_tensor: str,
    detail: Mapping[str, Any],
) -> dict[str, Any]:
    return {
        "checkpoint": checkpoint,
        "descriptor_index": descriptor_index,
        "detail": dict(detail),
        "graph_node_index": node_index,
        "oracle_tensor": oracle_tensor,
        "sample_index": sample_index,
    }


def verify_program(
    image_path: str | Path,
    manifest_path: str | Path,
    golden_bundle: str | Path,
) -> dict[str, Any]:
    """Run the full 8 x (69 post + 12 pre-LUT) packed-image signoff."""

    image = Path(image_path).expanduser().resolve()
    manifest = Path(manifest_path).expanduser().resolve()
    image_artifact = _artifact_record(image)
    manifest_artifact = _artifact_record(manifest)

    # This call is intentional: the executor must reconstruct the model from
    # the two final files, rather than receiving any compiler-side structure.
    program = reference.PackedProgram.from_files(image, manifest)
    golden = bundle_reader.load_bundle(golden_bundle)
    golden_manifest_path = golden.root / bundle_reader.MANIFEST_FILENAME
    golden_manifest_artifact = _artifact_record(golden_manifest_path)
    node_map = _program_node_map(program)
    inputs, oracle = _golden_oracle(golden)

    first_mismatch: dict[str, Any] | None = None
    comparison_count = 0
    post_comparisons = 0
    pre_lut_comparisons = 0
    final_logits_hashes: list[dict[str, Any]] = []

    for sample_index in range(REQUIRED_SAMPLES):
        result = program.run(inputs[sample_index : sample_index + 1], capture_tensors=True)
        outputs = result.descriptor_outputs
        pre_lut_items = result.pre_lut_tensors
        _require(outputs is not None and len(outputs) == POST_CHECKS_PER_SAMPLE, f"sample {sample_index}: reference did not capture 69 descriptor outputs")
        _require(pre_lut_items is not None, f"sample {sample_index}: reference did not capture pre-LUT tensors")
        pre_lut = dict(pre_lut_items)
        _require(len(pre_lut) == PRE_LUT_CHECKS_PER_SAMPLE, f"sample {sample_index}: reference did not capture 12 pre-LUT tensors")

        for descriptor_index, graph_nodes in enumerate(node_map):
            post_node = graph_nodes[-1]
            post_name, post_oracle = oracle[post_node]
            expected_post = post_oracle[sample_index : sample_index + 1]
            detail = reference.first_tensor_mismatch(outputs[descriptor_index], expected_post)
            comparison_count += 1
            post_comparisons += 1
            if detail is not None and first_mismatch is None:
                first_mismatch = _mismatch_record(
                    sample_index=sample_index,
                    descriptor_index=descriptor_index,
                    checkpoint="POST_DESCRIPTOR",
                    node_index=post_node,
                    oracle_tensor=post_name,
                    detail=detail,
                )

            if len(graph_nodes) == 2:
                _require(descriptor_index in pre_lut, f"sample {sample_index}: descriptor {descriptor_index} pre-LUT tensor is missing")
                pre_node = graph_nodes[0]
                pre_name, pre_oracle = oracle[pre_node]
                expected_pre = pre_oracle[sample_index : sample_index + 1]
                detail = reference.first_tensor_mismatch(pre_lut[descriptor_index], expected_pre)
                comparison_count += 1
                pre_lut_comparisons += 1
                if detail is not None and first_mismatch is None:
                    first_mismatch = _mismatch_record(
                        sample_index=sample_index,
                        descriptor_index=descriptor_index,
                        checkpoint="PRE_LUT_INT8",
                        node_index=pre_node,
                        oracle_tensor=pre_name,
                        detail=detail,
                    )

        final_name, final_oracle = oracle[CHECKS_PER_SAMPLE - 1]
        expected_logits = final_oracle[sample_index : sample_index + 1]
        final_logits_hashes.append(
            {
                "actual_sha256": _tensor_sha256(result.output_nchw),
                "golden_sha256": _tensor_sha256(expected_logits),
                "sample_index": sample_index,
            }
        )

    _require(comparison_count == EXPECTED_COMPARISONS, "internal comparison count is not 648")
    _require(post_comparisons == REQUIRED_SAMPLES * POST_CHECKS_PER_SAMPLE, "internal post comparison count is not 552")
    _require(pre_lut_comparisons == REQUIRED_SAMPLES * PRE_LUT_CHECKS_PER_SAMPLE, "internal pre-LUT comparison count is not 96")
    _require(len(final_logits_hashes) == REQUIRED_SAMPLES, "internal final-logits hash count is not 8")

    return {
        "artifacts": {
            "golden_bundle": {
                "bundle_sha256": golden.manifest["bundle_sha256"],
                "manifest_bytes": golden_manifest_artifact["bytes"],
                "manifest_sha256": golden_manifest_artifact["sha256"],
            },
            "manifest": manifest_artifact,
            "model_image": image_artifact,
        },
        "checks": {
            "expected_comparison_count": EXPECTED_COMPARISONS,
            "post_descriptor_per_sample": POST_CHECKS_PER_SAMPLE,
            "pre_lut_per_sample": PRE_LUT_CHECKS_PER_SAMPLE,
            "total_per_sample": CHECKS_PER_SAMPLE,
        },
        "comparison_count": comparison_count,
        "comparisons_by_kind": {
            "post_descriptor": post_comparisons,
            "pre_lut": pre_lut_comparisons,
        },
        "final_logits_hashes": final_logits_hashes,
        "first_mismatch": first_mismatch,
        "format": REPORT_FORMAT,
        "program": {
            "descriptor_count": len(program.descriptors),
            "model_id": program.model_id,
            "program_id": program.program_id,
        },
        "sample_count": REQUIRED_SAMPLES,
        "status": "PASS" if first_mismatch is None else "FAIL",
        "version": REPORT_VERSION,
    }


def _safe_artifact(path: Path) -> dict[str, Any]:
    try:
        return _artifact_record(path)
    except OSError:
        return {"bytes": None, "sha256": None}


def _error_report(
    image_path: Path,
    manifest_path: Path,
    golden_bundle: Path,
    exc: BaseException,
) -> dict[str, Any]:
    golden_manifest = golden_bundle / bundle_reader.MANIFEST_FILENAME
    return {
        "artifacts": {
            "golden_bundle": {
                "bundle_sha256": None,
                "manifest_bytes": _safe_artifact(golden_manifest)["bytes"],
                "manifest_sha256": _safe_artifact(golden_manifest)["sha256"],
            },
            "manifest": _safe_artifact(manifest_path),
            "model_image": _safe_artifact(image_path),
        },
        "checks": {
            "expected_comparison_count": EXPECTED_COMPARISONS,
            "post_descriptor_per_sample": POST_CHECKS_PER_SAMPLE,
            "pre_lut_per_sample": PRE_LUT_CHECKS_PER_SAMPLE,
            "total_per_sample": CHECKS_PER_SAMPLE,
        },
        "comparison_count": 0,
        "comparisons_by_kind": {"post_descriptor": 0, "pre_lut": 0},
        "final_logits_hashes": [],
        "first_mismatch": {
            "checkpoint": "SETUP_OR_EXECUTION",
            "detail": {"kind": type(exc).__name__, "message": str(exc)},
        },
        "format": REPORT_FORMAT,
        "program": {"descriptor_count": None, "model_id": None, "program_id": None},
        "sample_count": 0,
        "status": "ERROR",
        "version": REPORT_VERSION,
    }


def _guard_report_destination(
    report_path: Path, image_path: Path, manifest_path: Path, golden_bundle: Path
) -> None:
    destination = report_path.expanduser().resolve()
    inputs = {image_path.expanduser().resolve(), manifest_path.expanduser().resolve()}
    _require(destination not in inputs, "report path must not alias model_image.bin or manifest.json")
    golden_root = golden_bundle.expanduser().resolve()
    try:
        destination.relative_to(golden_root)
    except ValueError:
        return
    raise VerificationError("report path must be outside the read-only golden bundle")


def _parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True, help="existing model_image.bin")
    parser.add_argument("--manifest", type=Path, required=True, help="existing hash-bound manifest.json")
    parser.add_argument("--golden-bundle", type=Path, required=True, help="strict 8-sample/81-capture golden directory")
    parser.add_argument("--report", type=Path, required=True, help="canonical JSON signoff report")
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parse_args(argv)
    image = args.image.expanduser().resolve()
    manifest = args.manifest.expanduser().resolve()
    golden = args.golden_bundle.expanduser().resolve()
    report_path = args.report.expanduser().resolve()
    try:
        _guard_report_destination(report_path, image, manifest, golden)
    except VerificationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    try:
        report = verify_program(image, manifest, golden)
        return_code = 0 if report["status"] == "PASS" else 1
    except (OSError, ValueError, reference.ReferenceModelError, bundle_reader.BundleError) as exc:
        report = _error_report(image, manifest, golden, exc)
        return_code = 2

    try:
        destination = write_report_atomic(report, report_path)
    except (OSError, ValueError) as exc:
        print(f"error: cannot atomically write report: {exc}", file=sys.stderr)
        return 3

    print(
        json.dumps(
            {
                "comparison_count": report["comparison_count"],
                "first_mismatch": report["first_mismatch"],
                "report": str(destination),
                "sample_count": report["sample_count"],
                "status": report["status"],
            },
            sort_keys=True,
        )
    )
    return return_code


if __name__ == "__main__":
    raise SystemExit(main())
