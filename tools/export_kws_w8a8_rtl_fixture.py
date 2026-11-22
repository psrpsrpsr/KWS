#!/usr/bin/env python3
"""Export one validated ABI-2/W8A8 program sample as RTL ``$readmemh`` data.

The exporter deliberately accepts only the final ``model_image.bin`` plus its
hash-bound sidecar and a strict integer-golden bundle.  It does not import the
model compiler or its lowering objects.  Image structure is checked by the
generic ABI-2 image validator and every golden payload is checked by the common
bundle reader before any output is constructed.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence
import uuid


ROOT = Path(__file__).resolve().parents[1]
GENERATED_ABI2 = ROOT / "generated" / "abi2"
for _path in (ROOT / "tools", GENERATED_ABI2):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

try:
    import gen_npu_image_v2 as image_packer
    import kws_npu_abi2 as abi
    import w8a8_bundle_reader as bundle_reader
    from kws_stream_common import V3_RTL_IMAGE_IDS
except ModuleNotFoundError as exc:  # pragma: no cover - installation failure
    raise RuntimeError(
        "W8A8 fixture exporter dependencies are missing; generate ABI-2 bindings first"
    ) from exc


FIXTURE_FORMAT = "kws_npu_w8a8_rtl_fixture"
FIXTURE_VERSION = 1
INDEX_FORMAT = "kws_npu_w8a8_rtl_tensor_index"
INDEX_VERSION = 1
DESCRIPTOR_COUNT = 69
GRAPH_NODE_COUNT = 81
PRE_LUT_COUNT = GRAPH_NODE_COUNT - DESCRIPTOR_COUNT
WEIGHT_BANK_COUNT = 4
PARAMETER_BANK_COUNT = 4

DESCRIPTOR_MEM = "descriptors.mem"
WEIGHT_MEMS = tuple(f"weight_bank{bank}.mem" for bank in range(WEIGHT_BANK_COUNT))
PARAMETER_MEMS = tuple(f"param_bank{bank}.mem" for bank in range(PARAMETER_BANK_COUNT))
LUT_MEM = "lut.mem"
INPUT_MEM = "input_whc.mem"
POST_MEM = "golden_post_descriptor_whc.mem"
POST_INDEX = "post_descriptor_index.json"
PRE_LUT_MEM = "golden_pre_lut_whc.mem"
PRE_LUT_INDEX = "pre_lut_index.json"
FIXTURE_MANIFEST = "fixture_manifest.json"
FIXTURE_MANIFEST_SHA256 = "fixture_manifest.sha256"


class FixtureExportError(ValueError):
    """The authenticated inputs cannot form the requested RTL fixture."""


@dataclass(frozen=True)
class Fixture:
    """Complete deterministic output set, held in memory before publication."""

    files: Mapping[str, bytes]
    manifest: Mapping[str, Any]
    manifest_sha256: str


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise FixtureExportError(message)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _canonical_json_bytes(value: Mapping[str, Any]) -> bytes:
    try:
        return abi.canonical_json_bytes(dict(value))
    except (TypeError, ValueError, abi.AbiError) as exc:
        raise FixtureExportError(f"fixture metadata is not canonical-JSON encodable: {exc}") from exc


def _mem_bytes(payload: bytes, word_bytes: int) -> bytes:
    """Encode little-endian physical words as fixed-width readmemh lines."""

    _require(type(word_bytes) is int and word_bytes > 0, "word_bytes must be positive")
    _require(len(payload) % word_bytes == 0, "payload is not an integral number of memory words")
    width = word_bytes * 2
    lines = [
        f"{int.from_bytes(payload[offset:offset + word_bytes], 'little'):0{width}x}"
        for offset in range(0, len(payload), word_bytes)
    ]
    return (("\n".join(lines) + "\n") if lines else "").encode("ascii")


def _nchw_sample_to_whc(
    payload: bytes, shape: Sequence[int], sample_index: int
) -> tuple[bytes, tuple[int, int, int, int], tuple[int, int, int]]:
    """Select one NCHW sample and return W-major/H-major/C-minor bytes."""

    dims = tuple(shape)
    _require(
        len(dims) == 4 and all(type(item) is int and item > 0 for item in dims),
        "tensor must have a positive [N,C,H,W] shape",
    )
    samples, channels, height, width = dims
    _require(type(sample_index) is int and 0 <= sample_index < samples, "sample index is out of range")
    sample_elements = channels * height * width
    _require(len(payload) == samples * sample_elements, "int8 tensor byte length differs from shape")
    start = sample_index * sample_elements
    source = payload[start:start + sample_elements]
    result = bytearray(sample_elements)
    destination = 0
    # Source is contiguous C/H/W.  RTL/SPAD order is W/H/C, with C changing
    # fastest inside each spatial position.
    for w_index in range(width):
        for h_index in range(height):
            for channel in range(channels):
                source_index = (channel * height + h_index) * width + w_index
                result[destination] = source[source_index]
                destination += 1
    return bytes(result), (1, channels, height, width), (width, height, channels)


def _artifact_record(
    *,
    filename: str,
    file_bytes: bytes,
    kind: str,
    payload: bytes | None = None,
    word_bits: int | None = None,
) -> dict[str, Any]:
    record: dict[str, Any] = {
        "bytes": len(file_bytes),
        "file": filename,
        "kind": kind,
        "sha256": _sha256(file_bytes),
    }
    if payload is not None:
        record.update(
            {
                "element_count": len(payload) if word_bits == 8 else len(payload) * 8 // int(word_bits),
                "payload_bytes": len(payload),
                "payload_sha256": _sha256(payload),
                "word_bits": word_bits,
            }
        )
    return record


def _section_payloads(image: bytes, validated: Mapping[str, Any]) -> dict[str, bytes]:
    reverse = {code: name for name, code in abi.SECTION_TYPES.items()}
    result: dict[str, bytes] = {}
    for entry in validated["sections"]:
        name = reverse[entry["section_type"]]
        start = entry["offset"]
        result[name] = image[start:start + entry["length"]]
    return result


def _golden_metadata(golden: bundle_reader.LoadedBundle) -> Mapping[str, Any]:
    metadata = golden.manifest.get("metadata")
    _require(
        isinstance(metadata, Mapping)
        and metadata.get("format") == "bcresnet_integer_golden_v1",
        "golden metadata format is not bcresnet_integer_golden_v1",
    )
    captures = metadata.get("node_captures")
    profile = metadata.get('deployment_profile')
    _require(profile in (None, 'causal_bn_relu_881616_v1'), 'Unknown deployment profile')
    node_count = 69 if profile else GRAPH_NODE_COUNT
    _require(
        metadata.get("node_capture_count") == node_count
        and isinstance(captures, list)
        and len(captures) == node_count,
        "golden node count differs from deployment profile",
    )
    _require(
        type(metadata.get("num_samples")) is int and metadata["num_samples"] > 0,
        "golden metadata has an invalid sample count",
    )
    return metadata


def _tensor_sample(
    golden: bundle_reader.LoadedBundle,
    tensor_name: str,
    sample_index: int,
    *,
    expected_shape: Sequence[int] | None = None,
) -> tuple[bytes, bytes, tuple[int, int, int, int], tuple[int, int, int]]:
    record = golden.record(tensor_name)
    _require(record.dtype in ("|i1", "<i1"), f"{tensor_name}: expected signed int8 tensor")
    if expected_shape is not None:
        _require(tuple(expected_shape) == record.shape, f"{tensor_name}: metadata/record shape mismatch")
    payload = golden.read_bytes(tensor_name)
    whc, shape_nchw, shape_whc = _nchw_sample_to_whc(payload, record.shape, sample_index)
    sample_elements = shape_nchw[1] * shape_nchw[2] * shape_nchw[3]
    source_start = sample_index * sample_elements
    return payload[source_start:source_start + sample_elements], whc, shape_nchw, shape_whc


def _tensor_entry(
    *,
    descriptor_index: int,
    graph_node_index: int,
    tensor_name: str,
    offset: int,
    source_nchw: bytes,
    exported_whc: bytes,
    shape_nchw: Sequence[int],
    shape_whc: Sequence[int],
) -> dict[str, Any]:
    return {
        "descriptor_index": descriptor_index,
        "elements": len(exported_whc),
        "export_shape_whc": list(shape_whc),
        "graph_node_index": graph_node_index,
        "offset_bytes": offset,
        "offset_elements": offset,
        "sha256": _sha256(exported_whc),
        "source_sample_nchw_sha256": _sha256(source_nchw),
        "source_shape_nchw": list(shape_nchw),
        "source_tensor": tensor_name,
    }


def build_fixture(
    image_path: str | Path,
    manifest_path: str | Path,
    golden_bundle: str | Path,
    sample_index: int,
) -> Fixture:
    """Validate all inputs and build every fixture output without writing files."""

    image_file = Path(image_path).expanduser().resolve()
    manifest_file = Path(manifest_path).expanduser().resolve()
    try:
        image = image_file.read_bytes()
        image_manifest = manifest_file.read_bytes()
    except OSError as exc:
        raise FixtureExportError(f"cannot read packed program input: {exc}") from exc
    try:
        validated = image_packer.validate_image(image, manifest_bytes=image_manifest)
    except (image_packer.ImagePackerError, abi.AbiError) as exc:
        raise FixtureExportError(f"packed image validation failed: {exc}") from exc

    golden = bundle_reader.load_bundle(golden_bundle)
    golden_meta = _golden_metadata(golden)
    v3 = golden_meta.get('deployment_profile') == 'causal_bn_relu_881616_v1'
    node_count = 69 if v3 else GRAPH_NODE_COUNT
    pre_lut_count = 0 if v3 else PRE_LUT_COUNT
    _require(not v3 or (validated['header']['model_id'], validated['header']['program_id'])
             in V3_RTL_IMAGE_IDS, 'V3 fixture image identity mismatch')
    _require(
        type(sample_index) is int and 0 <= sample_index < golden_meta["num_samples"],
        "sample index is outside the golden bundle",
    )
    sections = _section_payloads(image, validated)
    try:
        model_metadata = abi.validate_manifest_bytes(sections["MODEL_METADATA"])
    except (KeyError, abi.AbiError) as exc:
        raise FixtureExportError(f"packed program metadata is unavailable: {exc}") from exc

    source = model_metadata.get("source")
    _require(isinstance(source, Mapping), "packed program source provenance is missing")
    golden_manifest_file = golden.root / bundle_reader.MANIFEST_FILENAME
    try:
        golden_manifest_bytes = golden_manifest_file.read_bytes()
    except OSError as exc:
        raise FixtureExportError(f"cannot read exact golden manifest: {exc}") from exc
    _require(
        source.get("golden_bundle_sha256") == golden.manifest["bundle_sha256"],
        "packed program and golden bundle hashes disagree",
    )
    _require(
        source.get("golden_manifest_sha256") == _sha256(golden_manifest_bytes),
        "packed program and exact golden manifest hashes disagree",
    )

    descriptor_payload = sections["DESCRIPTOR"]
    _require(
        len(validated["descriptors"]) == DESCRIPTOR_COUNT
        and len(descriptor_payload) == DESCRIPTOR_COUNT * abi.DESCRIPTOR_BYTES,
        "packed program must contain exactly 69 descriptors",
    )
    allocation = model_metadata.get("allocation")
    _require(isinstance(allocation, Mapping), "packed program allocation metadata is missing")
    descriptor_metadata = allocation.get("descriptors")
    _require(
        isinstance(descriptor_metadata, list) and len(descriptor_metadata) == DESCRIPTOR_COUNT,
        "packed program metadata must describe exactly 69 descriptors",
    )

    node_map: list[tuple[int, ...]] = []
    flattened_nodes: list[int] = []
    for index, (item, descriptor) in enumerate(
        zip(descriptor_metadata, validated["descriptors"])
    ):
        _require(isinstance(item, Mapping), f"descriptor metadata[{index}] is not an object")
        _require(item.get("descriptor_index") == index, f"descriptor metadata[{index}] index mismatch")
        raw = descriptor_payload[index * abi.DESCRIPTOR_BYTES:(index + 1) * abi.DESCRIPTOR_BYTES]
        _require(
            item.get("descriptor_hex") == abi.descriptor_text_hex(raw),
            f"descriptor metadata[{index}] hex differs from DESCRIPTOR section",
        )
        nodes = item.get("graph_node_indices")
        _require(
            isinstance(nodes, list)
            and len(nodes) in (1, 2)
            and all(type(node) is int for node in nodes),
            f"descriptor metadata[{index}] has an invalid graph-node map",
        )
        fused = bool(descriptor["fuse_silu"])
        _require((len(nodes) == 2) == fused, f"descriptor[{index}] SiLU/node map disagreement")
        node_tuple = tuple(nodes)
        node_map.append(node_tuple)
        flattened_nodes.extend(node_tuple)
    _require(
        flattened_nodes == list(range(node_count)),
        "descriptor graph-node map must cover ordered profile nodes exactly once",
    )
    _require(
        sum(len(nodes) == 2 for nodes in node_map) == pre_lut_count,
        "packed program pre-LUT count differs from deployment profile",
    )

    captures = golden_meta["node_captures"]
    capture_map: dict[int, tuple[str, tuple[int, ...]]] = {}
    for position, capture in enumerate(captures):
        _require(isinstance(capture, Mapping), f"golden capture[{position}] is not an object")
        node_index = capture.get("index")
        tensor_name = capture.get("tensor")
        shape = capture.get("shape")
        _require(node_index == position, f"golden capture[{position}] index mismatch")
        _require(isinstance(tensor_name, str), f"golden capture[{position}] tensor name is missing")
        _require(isinstance(shape, list), f"golden capture[{position}] shape is missing")
        capture_map[position] = (tensor_name, tuple(shape))

    files: dict[str, bytes] = {}
    artifacts: list[dict[str, Any]] = []

    def add_mem(filename: str, payload: bytes, word_bytes: int, kind: str) -> bytes:
        file_bytes = _mem_bytes(payload, word_bytes)
        files[filename] = file_bytes
        artifacts.append(
            _artifact_record(
                filename=filename,
                file_bytes=file_bytes,
                kind=kind,
                payload=payload,
                word_bits=word_bytes * 8,
            )
        )
        return file_bytes

    add_mem(DESCRIPTOR_MEM, descriptor_payload, abi.DESCRIPTOR_BYTES, "descriptor_bank_128b")
    for bank, filename in enumerate(WEIGHT_MEMS):
        add_mem(filename, sections[f"WEIGHT_BANK{bank}"], 4, "weight_bank_32b")
    for bank, filename in enumerate(PARAMETER_MEMS):
        add_mem(
            filename,
            sections[f"PARAMETER_BANK{bank}"],
            abi.PARAMETER_RECORD_BYTES,
            "parameter_bank_128b",
        )
    add_mem(LUT_MEM, sections["LUT_BACKING"], 1, "lut_backing_8b")

    input_name = golden_meta.get("input_tensor")
    _require(isinstance(input_name, str), "golden input tensor name is missing")
    source_input, input_whc, input_shape_nchw, input_shape_whc = _tensor_sample(
        golden, input_name, sample_index
    )
    add_mem(INPUT_MEM, input_whc, 1, "sample_input_whc_signed_8b")

    post_stream = bytearray()
    post_entries: list[dict[str, Any]] = []
    pre_lut_stream = bytearray()
    pre_lut_entries: list[dict[str, Any]] = []
    for descriptor_index, nodes in enumerate(node_map):
        post_node = nodes[-1]
        post_name, post_shape = capture_map[post_node]
        source_nchw, exported_whc, shape_nchw, shape_whc = _tensor_sample(
            golden, post_name, sample_index, expected_shape=post_shape
        )
        post_entries.append(
            _tensor_entry(
                descriptor_index=descriptor_index,
                graph_node_index=post_node,
                tensor_name=post_name,
                offset=len(post_stream),
                source_nchw=source_nchw,
                exported_whc=exported_whc,
                shape_nchw=shape_nchw,
                shape_whc=shape_whc,
            )
        )
        post_stream.extend(exported_whc)
        if len(nodes) == 2:
            pre_node = nodes[0]
            pre_name, pre_shape = capture_map[pre_node]
            source_nchw, exported_whc, shape_nchw, shape_whc = _tensor_sample(
                golden, pre_name, sample_index, expected_shape=pre_shape
            )
            pre_lut_entries.append(
                _tensor_entry(
                    descriptor_index=descriptor_index,
                    graph_node_index=pre_node,
                    tensor_name=pre_name,
                    offset=len(pre_lut_stream),
                    source_nchw=source_nchw,
                    exported_whc=exported_whc,
                    shape_nchw=shape_nchw,
                    shape_whc=shape_whc,
                )
            )
            pre_lut_stream.extend(exported_whc)

    post_file = add_mem(POST_MEM, bytes(post_stream), 1, "golden_post_descriptor_whc_signed_8b")
    pre_lut_file = add_mem(PRE_LUT_MEM, bytes(pre_lut_stream), 1, "golden_pre_lut_whc_signed_8b")

    common_index = {
        "flattening": {
            "destination_layout": "WHC",
            "element_encoding": "signed_int8_two_complement_hex",
            "fastest_to_slowest": ["C", "H", "W"],
            "source_layout": "NCHW",
            "transformation": "sample[N,C,H,W] -> tensor[W,H,C] -> C-order byte stream",
        },
        "format": INDEX_FORMAT,
        "sample_index": sample_index,
        "version": INDEX_VERSION,
    }
    post_index = {
        **common_index,
        "count": len(post_entries),
        "data_file": POST_MEM,
        "data_file_sha256": _sha256(post_file),
        "data_payload_sha256": _sha256(bytes(post_stream)),
        "entries": post_entries,
        "kind": "POST_DESCRIPTOR",
        "total_elements": len(post_stream),
    }
    pre_lut_index = {
        **common_index,
        "count": len(pre_lut_entries),
        "data_file": PRE_LUT_MEM,
        "data_file_sha256": _sha256(pre_lut_file),
        "data_payload_sha256": _sha256(bytes(pre_lut_stream)),
        "entries": pre_lut_entries,
        "kind": "PRE_LUT_INT8",
        "total_elements": len(pre_lut_stream),
    }
    for filename, value, kind in (
        (POST_INDEX, post_index, "post_descriptor_index"),
        (PRE_LUT_INDEX, pre_lut_index, "pre_lut_index"),
    ):
        payload = _canonical_json_bytes(value)
        files[filename] = payload
        artifacts.append(
            _artifact_record(filename=filename, file_bytes=payload, kind=kind)
        )

    image_manifest_object = validated["manifest"]
    fixture_manifest: dict[str, Any] = {
        "artifacts": sorted(artifacts, key=lambda item: item["file"]),
        "counts": {
            "descriptor": len(validated["descriptors"]),
            "golden_graph_node": len(flattened_nodes),
            "parameter_bank": PARAMETER_BANK_COUNT,
            "post_descriptor": len(post_entries),
            "pre_lut": len(pre_lut_entries),
            "weight_bank": WEIGHT_BANK_COUNT,
        },
        "format": FIXTURE_FORMAT,
        "input": {
            "elements": len(input_whc),
            "export_shape_whc": list(input_shape_whc),
            "file": INPUT_MEM,
            "sha256": _sha256(input_whc),
            "source_sample_nchw_sha256": _sha256(source_input),
            "source_shape_nchw": list(input_shape_nchw),
            "source_tensor": input_name,
        },
        "layout_contract": common_index["flattening"],
        "program": {
            "descriptor_count": validated["header"]["descriptor_count"],
            "image_abi_major": validated["header"]["image_abi_major"],
            "image_abi_minor": validated["header"]["image_abi_minor"],
            "model_id": validated["header"]["model_id"],
            "program_id": validated["header"]["program_id"],
        },
        "sample_index": sample_index,
        "sources": {
            "golden_bundle": {
                "bundle_sha256": golden.manifest["bundle_sha256"],
                "manifest_bytes": len(golden_manifest_bytes),
                "manifest_sha256": _sha256(golden_manifest_bytes),
            },
            "image_manifest": {
                "bytes": len(image_manifest),
                "sha256": _sha256(image_manifest),
            },
            "model_image": {
                "bytes": len(image),
                "sha256": _sha256(image),
            },
            "section_payload_sha256": {
                name: _sha256(payload) for name, payload in sorted(sections.items())
            },
            "sidecar_format": image_manifest_object.get("format"),
        },
        "streams": {
            "post_descriptor": {
                "data_file": POST_MEM,
                "index_file": POST_INDEX,
                "payload_sha256": _sha256(bytes(post_stream)),
                "total_elements": len(post_stream),
            },
            "pre_lut": {
                "data_file": PRE_LUT_MEM,
                "index_file": PRE_LUT_INDEX,
                "payload_sha256": _sha256(bytes(pre_lut_stream)),
                "total_elements": len(pre_lut_stream),
            },
        },
        "version": FIXTURE_VERSION,
    }
    fixture_manifest_bytes = _canonical_json_bytes(fixture_manifest)
    fixture_manifest_sha = _sha256(fixture_manifest_bytes)
    files[FIXTURE_MANIFEST] = fixture_manifest_bytes
    files[FIXTURE_MANIFEST_SHA256] = (
        f"{fixture_manifest_sha}  {FIXTURE_MANIFEST}\n".encode("ascii")
    )
    return Fixture(
        files=dict(sorted(files.items())),
        manifest=fixture_manifest,
        manifest_sha256=fixture_manifest_sha,
    )


def _write_atomic(destination: Path, payload: bytes) -> None:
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
            if descriptor is not None:  # pragma: no cover - defensive close
                os.close(descriptor)
                descriptor = None
        os.replace(temporary, destination)
        temporary = None
    finally:
        if descriptor is not None:  # pragma: no cover - defensive close
            os.close(descriptor)
        if temporary is not None:
            try:
                temporary.unlink()
            except FileNotFoundError:
                pass


def publish_fixture(
    fixture: Fixture,
    output_dir: str | Path,
    *,
    force: bool = False,
    check: bool = False,
) -> Path:
    """Atomically publish or byte-compare a complete fixture output set."""

    _require(not (force and check), "--force and --check are mutually exclusive")
    destination = Path(output_dir).expanduser().resolve()
    if check:
        _require(destination.is_dir(), f"fixture output directory does not exist: {destination}")
        mismatches: list[str] = []
        for filename, expected in fixture.files.items():
            path = destination / filename
            try:
                actual = path.read_bytes()
            except OSError:
                mismatches.append(f"{filename}: missing or unreadable")
                continue
            if actual != expected:
                mismatches.append(f"{filename}: byte mismatch")
        _require(not mismatches, "fixture check failed: " + "; ".join(mismatches))
        return destination

    destination.mkdir(parents=True, exist_ok=True)
    existing = [destination / name for name in fixture.files if (destination / name).exists()]
    _require(
        force or not existing,
        "refusing to overwrite existing fixture files: "
        + ", ".join(path.name for path in existing),
    )
    for filename, payload in fixture.files.items():
        _write_atomic(destination / filename, payload)
    return destination


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Export one authenticated ABI2/W8A8 sample as deterministic RTL memory files."
    )
    parser.add_argument("--image", type=Path, required=True, help="validated model_image.bin")
    parser.add_argument("--manifest", type=Path, required=True, help="hash-bound image manifest.json")
    parser.add_argument("--golden-bundle", type=Path, required=True, help="strict integer golden bundle")
    parser.add_argument("--sample-index", type=int, required=True, help="zero-based golden sample index")
    parser.add_argument("--out-dir", type=Path, required=True, help="dedicated fixture output directory")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--force", action="store_true", help="atomically replace existing named files")
    mode.add_argument("--check", action="store_true", help="compare existing output byte-for-byte without writing")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        fixture = build_fixture(
            args.image, args.manifest, args.golden_bundle, args.sample_index
        )
        output = publish_fixture(
            fixture, args.out_dir, force=args.force, check=args.check
        )
    except (
        FixtureExportError,
        bundle_reader.BundleError,
        image_packer.ImagePackerError,
        abi.AbiError,
        OSError,
    ) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    action = "checked" if args.check else "exported"
    print(
        f"PASS: {action} sample={args.sample_index} descriptors={DESCRIPTOR_COUNT} "
        f"post={DESCRIPTOR_COUNT} "
        f"fixture_sha256={fixture.manifest_sha256} output={output}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
