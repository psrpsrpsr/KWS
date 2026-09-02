#!/usr/bin/env python3
"""Strict reader and auditor for BC-ResNet W8A8 tensor bundles.

The bundle format is produced by ``hw_qat.export_hw``.  This module deliberately
has no NumPy dependency: payloads are returned either as immutable raw bytes or
as tuples decoded with the manifest's explicitly little-endian dtype.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass, field
import hashlib
import json
from pathlib import Path, PurePosixPath, PureWindowsPath
import struct
import sys
from types import MappingProxyType
from typing import Any, Mapping, Sequence


FORMAT_NAME = "hw_qat_integer_bundle"
FORMAT_VERSION = 1
MANIFEST_FILENAME = "manifest.json"
MANIFEST_HASH_FILENAME = "manifest.sha256"

_DTYPE_INFO: Mapping[str, tuple[int, str]] = MappingProxyType(
    {
        "|i1": (1, "<b"),
        # i1 has no byte-order distinction.  Accept <i1 as an explicit alias,
        # while retaining the spelling recorded in the manifest.
        "<i1": (1, "<b"),
        "<i4": (4, "<i"),
        "<i8": (8, "<q"),
        "<f8": (8, "<d"),
    }
)


class BundleError(ValueError):
    """The bundle is malformed or violates the supported format contract."""


class BundleIntegrityError(BundleError):
    """A file size or cryptographic digest does not match the manifest."""


def _strict_json_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise BundleError(f"manifest contains duplicate JSON key {key!r}")
        result[key] = value
    return result


def _reject_json_constant(value: str) -> None:
    raise BundleError(f"manifest contains non-finite JSON constant {value}")


@dataclass(frozen=True)
class TensorRecord:
    """Validated metadata for one tensor payload."""

    name: str
    file: str
    dtype: str
    shape: tuple[int, ...]
    nbytes: int
    sha256: str
    path: Path = field(repr=False)


@dataclass(frozen=True)
class LoadedBundle:
    """A fully validated bundle with immutable in-memory payloads."""

    root: Path
    manifest: Mapping[str, Any]
    records: tuple[TensorRecord, ...]
    _payloads: Mapping[str, bytes] = field(repr=False)
    _records_by_name: Mapping[str, TensorRecord] = field(repr=False)

    @property
    def names(self) -> tuple[str, ...]:
        return tuple(record.name for record in self.records)

    def record(self, name: str) -> TensorRecord:
        try:
            return self._records_by_name[name]
        except KeyError as exc:
            raise KeyError(f"tensor not found: {name!r}") from exc

    def read_bytes(self, name: str) -> bytes:
        """Return the exact validated payload bytes for ``name``."""

        self.record(name)
        return self._payloads[name]

    def read_values(self, name: str) -> tuple[int | float, ...]:
        """Decode ``name`` as a flat tuple using its manifest dtype.

        Shape information remains available through :meth:`record`; this method
        intentionally does not invent a nested container convention.
        """

        record = self.record(name)
        _, unpack_format = _DTYPE_INFO[record.dtype]
        return tuple(item[0] for item in struct.iter_unpack(unpack_format, self._payloads[name]))


def _require_plain_int(value: Any, where: str, *, minimum: int = 0) -> int:
    if type(value) is not int or value < minimum:
        raise BundleError(f"{where} must be an integer >= {minimum}, got {value!r}")
    return value


def _parse_sha256(value: Any, where: str) -> str:
    if not isinstance(value, str) or len(value) != 64:
        raise BundleError(f"{where} must be a 64-digit SHA256 hex string")
    try:
        int(value, 16)
    except ValueError as exc:
        raise BundleError(f"{where} must be a 64-digit SHA256 hex string") from exc
    return value.lower()


def _safe_payload_path(root: Path, filename: Any, where: str) -> tuple[str, Path]:
    if not isinstance(filename, str) or not filename:
        raise BundleError(f"{where} must be a non-empty relative path")
    if "\x00" in filename:
        raise BundleError(f"{where} contains a NUL byte")

    win_path = PureWindowsPath(filename)
    posix_path = PurePosixPath(filename.replace("\\", "/"))
    if win_path.drive or win_path.root or posix_path.is_absolute():
        raise BundleError(f"{where} must be relative, got {filename!r}")
    if any(part in ("", ".", "..") for part in posix_path.parts):
        raise BundleError(f"{where} contains a forbidden path component: {filename!r}")

    candidate = root.joinpath(*posix_path.parts).resolve()
    try:
        candidate.relative_to(root)
    except ValueError as exc:
        raise BundleError(f"{where} escapes the bundle directory: {filename!r}") from exc
    if not candidate.is_file():
        raise BundleError(f"{where} does not name a regular file: {filename!r}")
    return filename, candidate


def _read_manifest_digest(root: Path, manifest_bytes: bytes) -> None:
    digest_path = root / MANIFEST_HASH_FILENAME
    if not digest_path.is_file():
        raise BundleIntegrityError(f"missing {MANIFEST_HASH_FILENAME}")
    try:
        fields = digest_path.read_text(encoding="ascii").strip().split()
    except (OSError, UnicodeDecodeError) as exc:
        raise BundleIntegrityError(f"cannot read {MANIFEST_HASH_FILENAME}: {exc}") from exc
    if len(fields) not in (1, 2):
        raise BundleIntegrityError(f"invalid {MANIFEST_HASH_FILENAME} syntax")
    expected = _parse_sha256(fields[0], f"{MANIFEST_HASH_FILENAME} digest")
    if len(fields) == 2 and fields[1].lstrip("*") != MANIFEST_FILENAME:
        raise BundleIntegrityError(
            f"{MANIFEST_HASH_FILENAME} names {fields[1]!r}, expected {MANIFEST_FILENAME!r}"
        )
    actual = hashlib.sha256(manifest_bytes).hexdigest()
    if actual != expected:
        raise BundleIntegrityError(
            f"manifest SHA256 mismatch: expected {expected}, got {actual}"
        )


def _tensor_element_count(shape: Sequence[int]) -> int:
    count = 1
    for dimension in shape:
        count *= dimension
    return count


def load_bundle(bundle_dir: str | Path) -> LoadedBundle:
    """Load and fully validate one canonical or golden W8A8 bundle.

    Validation covers the manifest's own digest, format/version/endianness,
    canonical tensor ordering, paths, dtype/shape/size, every payload digest,
    and the exporter-compatible aggregate bundle digest.
    """

    root = Path(bundle_dir).expanduser().resolve()
    if not root.is_dir():
        raise BundleError(f"bundle directory does not exist: {root}")

    manifest_path = root / MANIFEST_FILENAME
    if not manifest_path.is_file():
        raise BundleError(f"missing {MANIFEST_FILENAME}: {manifest_path}")
    try:
        manifest_bytes = manifest_path.read_bytes()
    except OSError as exc:
        raise BundleError(f"cannot read {manifest_path}: {exc}") from exc
    _read_manifest_digest(root, manifest_bytes)

    try:
        manifest = json.loads(
            manifest_bytes.decode("utf-8"),
            object_pairs_hook=_strict_json_object,
            parse_constant=_reject_json_constant,
        )
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise BundleError(f"invalid UTF-8 JSON manifest: {exc}") from exc
    if not isinstance(manifest, dict):
        raise BundleError("manifest root must be a JSON object")
    if manifest.get("format") != FORMAT_NAME:
        raise BundleError(
            f"unsupported manifest format {manifest.get('format')!r}; expected {FORMAT_NAME!r}"
        )
    version = _require_plain_int(manifest.get("version"), "manifest.version")
    if version != FORMAT_VERSION:
        raise BundleError(f"unsupported manifest.version {version}; expected {FORMAT_VERSION}")
    if manifest.get("endianness") != "little":
        raise BundleError("manifest.endianness must be 'little'")

    tensor_items = manifest.get("tensors")
    if not isinstance(tensor_items, list) or not tensor_items:
        raise BundleError("manifest.tensors must be a non-empty JSON array")

    records: list[TensorRecord] = []
    payloads: dict[str, bytes] = {}
    used_files: set[str] = set()
    bundle_digest = hashlib.sha256()

    for index, item in enumerate(tensor_items):
        where = f"manifest.tensors[{index}]"
        if not isinstance(item, dict):
            raise BundleError(f"{where} must be a JSON object")

        name = item.get("name")
        if not isinstance(name, str) or not name:
            raise BundleError(f"{where}.name must be a non-empty string")
        try:
            encoded_name = name.encode("utf-8")
        except UnicodeEncodeError as exc:
            raise BundleError(
                f"{where}.name is not valid Unicode for UTF-8 encoding"
            ) from exc
        if name in payloads:
            raise BundleError(f"duplicate tensor name: {name!r}")
        filename, payload_path = _safe_payload_path(root, item.get("file"), f"{where}.file")
        canonical_file_key = str(payload_path).casefold()
        if canonical_file_key in used_files:
            raise BundleError(f"multiple tensors reference the same payload file: {filename!r}")
        used_files.add(canonical_file_key)

        dtype = item.get("dtype")
        if dtype not in _DTYPE_INFO:
            supported = ", ".join(sorted(_DTYPE_INFO))
            raise BundleError(f"{where}.dtype {dtype!r} is unsupported; expected one of {supported}")
        itemsize, _ = _DTYPE_INFO[dtype]

        shape_item = item.get("shape")
        if not isinstance(shape_item, list):
            raise BundleError(f"{where}.shape must be a JSON array")
        shape = tuple(
            _require_plain_int(dimension, f"{where}.shape[{dimension_index}]")
            for dimension_index, dimension in enumerate(shape_item)
        )
        expected_nbytes = _tensor_element_count(shape) * itemsize
        nbytes = _require_plain_int(item.get("nbytes"), f"{where}.nbytes")
        if nbytes != expected_nbytes:
            raise BundleError(
                f"{where} dtype/shape requires {expected_nbytes} bytes, manifest records {nbytes}"
            )
        expected_sha256 = _parse_sha256(item.get("sha256"), f"{where}.sha256")

        try:
            data = payload_path.read_bytes()
        except OSError as exc:
            raise BundleError(f"cannot read tensor {name!r}: {exc}") from exc
        if len(data) != nbytes:
            raise BundleIntegrityError(
                f"tensor {name!r} size mismatch: expected {nbytes}, got {len(data)}"
            )
        actual_sha256 = hashlib.sha256(data).hexdigest()
        if actual_sha256 != expected_sha256:
            raise BundleIntegrityError(
                f"tensor {name!r} SHA256 mismatch: expected {expected_sha256}, got {actual_sha256}"
            )

        bundle_digest.update(struct.pack("<I", len(encoded_name)))
        bundle_digest.update(encoded_name)
        bundle_digest.update(struct.pack("<Q", len(data)))
        bundle_digest.update(data)

        records.append(
            TensorRecord(
                name=name,
                file=filename,
                dtype=dtype,
                shape=shape,
                nbytes=nbytes,
                sha256=expected_sha256,
                path=payload_path,
            )
        )
        payloads[name] = data

    names = [record.name for record in records]
    if names != sorted(names):
        raise BundleError("manifest.tensors must be sorted lexicographically by name")

    expected_bundle_sha256 = _parse_sha256(
        manifest.get("bundle_sha256"), "manifest.bundle_sha256"
    )
    actual_bundle_sha256 = bundle_digest.hexdigest()
    if actual_bundle_sha256 != expected_bundle_sha256:
        raise BundleIntegrityError(
            "bundle SHA256 mismatch: "
            f"expected {expected_bundle_sha256}, got {actual_bundle_sha256}"
        )

    records_tuple = tuple(records)
    return LoadedBundle(
        root=root,
        manifest=MappingProxyType(manifest),
        records=records_tuple,
        _payloads=MappingProxyType(payloads),
        _records_by_name=MappingProxyType({record.name: record for record in records_tuple}),
    )


def audit_summary(bundle: LoadedBundle) -> dict[str, Any]:
    """Return a stable, JSON-serializable audit summary."""

    metadata = bundle.manifest.get("metadata")
    graph = bundle.manifest.get("graph")
    if isinstance(graph, dict) and isinstance(graph.get("nodes"), list):
        kind = "canonical"
    elif isinstance(metadata, dict) and metadata.get("format") == "bcresnet_integer_golden_v1":
        kind = "golden"
    else:
        kind = "generic"

    result: dict[str, Any] = {
        "status": "PASS",
        "kind": kind,
        "root": str(bundle.root),
        "format": bundle.manifest["format"],
        "version": bundle.manifest["version"],
        "endianness": bundle.manifest["endianness"],
        "bundle_sha256": bundle.manifest["bundle_sha256"],
        "tensor_count": len(bundle.records),
        "payload_bytes": sum(record.nbytes for record in bundle.records),
        "dtype_counts": dict(sorted(Counter(record.dtype for record in bundle.records).items())),
    }
    if isinstance(graph, dict) and isinstance(graph.get("nodes"), list):
        result["graph_node_count"] = len(graph["nodes"])
    if isinstance(metadata, dict):
        sample_count = metadata.get("num_samples", metadata.get("sample_count"))
        if type(sample_count) is int:
            result["sample_count"] = sample_count
        capture_count = metadata.get("node_capture_count")
        if type(capture_count) is int:
            result["capture_count"] = capture_count
        else:
            captures = metadata.get("node_captures", metadata.get("capture_ids"))
            if isinstance(captures, list):
                result["capture_count"] = len(captures)
    return result


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate and summarize a canonical/golden W8A8 tensor bundle."
    )
    parser.add_argument("bundle", type=Path, help="directory containing manifest.json")
    parser.add_argument("--json", action="store_true", help="emit the summary as JSON")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _build_arg_parser().parse_args(argv)
    try:
        summary = audit_summary(load_bundle(args.bundle))
    except (BundleError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(summary, indent=2, sort_keys=True, ensure_ascii=False))
    else:
        print(
            "PASS: "
            f"kind={summary['kind']} tensors={summary['tensor_count']} "
            f"bytes={summary['payload_bytes']} bundle_sha256={summary['bundle_sha256']}"
        )
        dtype_text = " ".join(
            f"{dtype}={count}" for dtype, count in summary["dtype_counts"].items()
        )
        print(f"dtypes: {dtype_text or '(none)'}")
        if "graph_node_count" in summary:
            print(f"graph_nodes: {summary['graph_node_count']}")
        if "sample_count" in summary or "capture_count" in summary:
            print(
                "golden: "
                f"samples={summary.get('sample_count', 'unknown')} "
                f"captures={summary.get('capture_count', 'unknown')}"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
