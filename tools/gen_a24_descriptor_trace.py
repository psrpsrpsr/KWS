#!/usr/bin/env python3
"""Build simulation-only per-descriptor A24 trace artifacts.

The ABI-v1.2 full-network manifest keeps every descriptor output as a named
WHC tensor.  RTL must not parse JSON, so this helper flattens those tensors
into simple readmemh files staged beside the model image by the DV runner.
The helper deliberately accepts only the legacy A24/profile-1 model: it is a
migration guard and must never be used as an A8 golden reference.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys


FNV64_OFFSET_BASIS = 0xCBF29CE484222325
FNV64_PRIME = 0x00000100000001B3
FNV64_MASK = (1 << 64) - 1
A24_MIN = -(1 << 23)
A24_MAX = (1 << 23) - 1

TRACE_FILE = "a24_desc_trace.mem"
COUNT_FILE = "a24_desc_trace_count.mem"
OFFSET_FILE = "a24_desc_trace_offset.mem"
HASH_FILE = "a24_desc_trace_fnv64.mem"
NAMES_FILE = "a24_desc_trace_names.txt"


class TraceError(ValueError):
    """The manifest cannot define a trustworthy legacy-A24 trace."""


def fnv1a_a24(values: list[int]) -> int:
    """Hash canonical little-endian two's-complement A24 bytes."""

    result = FNV64_OFFSET_BASIS
    for value in values:
        encoded = value & 0xFFFFFF
        for shift in (0, 8, 16):
            result ^= (encoded >> shift) & 0xFF
            result = (result * FNV64_PRIME) & FNV64_MASK
    return result


def require_int(value: object, context: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TraceError(f"{context} must be an integer")
    return value


def build_trace(manifest: dict[str, object]) -> dict[str, str]:
    model = manifest.get("model")
    golden = manifest.get("golden")
    if not isinstance(model, dict) or not isinstance(golden, dict):
        raise TraceError("manifest must contain model and golden objects")

    profile = require_int(model.get("profile"), "model.profile")
    generator = manifest.get("generator")
    source_quantization = None
    if isinstance(generator, dict):
        source_quantization = generator.get("source_quantization")
    if source_quantization is None:
        # Frozen QAT-derived manifests carry the original quantization lock in
        # generator.spec.source_lock.quantization.
        spec = generator.get("spec") if isinstance(generator, dict) else None
        source_lock = spec.get("source_lock") if isinstance(spec, dict) else None
        source_quantization = (
            source_lock.get("quantization")
            if isinstance(source_lock, dict)
            else None
        )
    if source_quantization is None:
        # Current v1.2 manifests also preserve it at generator.quantization.
        source_quantization = (
            generator.get("quantization") if isinstance(generator, dict) else None
        )
    activation_bits = None
    if isinstance(source_quantization, dict):
        activation_bits = source_quantization.get("activation_bits")
    if activation_bits is None:
        # This is the canonical location in the current generated manifest.
        source_lock = manifest.get("source_lock")
        quantization = (
            source_lock.get("quantization")
            if isinstance(source_lock, dict)
            else None
        )
        if isinstance(quantization, dict):
            activation_bits = quantization.get("activation_bits")

    # Older generated manifests do not duplicate source_lock at the top level;
    # profile 1 plus ABI 1.2 and A24-valued golden is their explicit contract.
    abi_version = manifest.get("npu_abi_version")
    if profile != 1 or abi_version != "1.2":
        raise TraceError(
            "descriptor trace is restricted to legacy profile 1 / ABI 1.2; "
            f"got profile={profile}, ABI={abi_version!r}"
        )
    if activation_bits is not None and activation_bits != 24:
        raise TraceError(
            "refusing to use a non-A24 manifest as the legacy trace: "
            f"activation_bits={activation_bits!r}"
        )

    descriptors = manifest.get("descriptors")
    intermediates = golden.get("intermediates")
    if not isinstance(descriptors, list) or not isinstance(intermediates, dict):
        raise TraceError(
            "manifest must contain descriptors[] and golden.intermediates{}"
        )
    declared_count = require_int(
        model.get("descriptor_count"), "model.descriptor_count"
    )
    if len(descriptors) != declared_count:
        raise TraceError(
            f"descriptor count {len(descriptors)} != declared {declared_count}"
        )

    trace_lines: list[str] = []
    count_lines: list[str] = []
    offset_lines: list[str] = []
    hash_lines: list[str] = []
    name_lines: list[str] = []
    offset = 0

    for expected_index, descriptor in enumerate(descriptors):
        if not isinstance(descriptor, dict):
            raise TraceError(f"descriptors[{expected_index}] must be an object")
        index = require_int(descriptor.get("index"), f"descriptors[{expected_index}].index")
        name = descriptor.get("name")
        count = require_int(
            descriptor.get("expected_output_count"),
            f"descriptors[{expected_index}].expected_output_count",
        )
        if index != expected_index:
            raise TraceError(
                f"descriptor index {index} is not sequential at {expected_index}"
            )
        if not isinstance(name, str) or not name:
            raise TraceError(f"descriptors[{expected_index}].name must be non-empty")
        values = intermediates.get(name)
        if not isinstance(values, list):
            raise TraceError(f"missing golden.intermediates[{name!r}]")
        if len(values) != count:
            raise TraceError(
                f"{name}: tensor length {len(values)} != expected count {count}"
            )

        checked_values: list[int] = []
        for element_index, raw_value in enumerate(values):
            value = require_int(raw_value, f"{name}[{element_index}]")
            if value < A24_MIN or value > A24_MAX:
                raise TraceError(
                    f"{name}[{element_index}]={value} is outside signed A24"
                )
            checked_values.append(value)
            trace_lines.append(f"{value & 0xFFFFFF:06x}")

        count_lines.append(f"{count:08x}")
        offset_lines.append(f"{offset:08x}")
        hash_lines.append(f"{fnv1a_a24(checked_values):016x}")
        name_lines.append(f"{index:02d} {name}\n")
        offset += count

    return {
        TRACE_FILE: "\n".join(trace_lines) + "\n",
        COUNT_FILE: "\n".join(count_lines) + "\n",
        OFFSET_FILE: "\n".join(offset_lines) + "\n",
        HASH_FILE: "\n".join(hash_lines) + "\n",
        NAMES_FILE: "".join(name_lines),
    }


def write_trace(manifest_path: Path, output_dir: Path) -> None:
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise TraceError(f"unable to read {manifest_path}: {exc}") from exc
    if not isinstance(manifest, dict):
        raise TraceError("manifest root must be an object")

    artifacts = build_trace(manifest)
    output_dir.mkdir(parents=True, exist_ok=True)
    for filename, contents in artifacts.items():
        (output_dir / filename).write_text(contents, encoding="ascii", newline="\n")

    descriptor_count = len(artifacts[COUNT_FILE].splitlines())
    element_count = len(artifacts[TRACE_FILE].splitlines())
    print(
        f"staged legacy-A24 descriptor trace: {descriptor_count} descriptors, "
        f"{element_count} elements"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    try:
        write_trace(args.manifest, args.out)
    except TraceError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
