#!/usr/bin/env python3
"""Build a deterministic ABI-2 full-capacity banked NPU model image.

This module is intentionally a physical-image packer, not a network lowerer.
Descriptors and parameter records must already be ABI encoded.  No 81-to-69
mapping or operator-specific parameter synthesis is performed here.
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
ABI2_BINDINGS = ROOT / "generated" / "abi2"
if str(ABI2_BINDINGS) not in sys.path:
    sys.path.insert(0, str(ABI2_BINDINGS))

try:
    import kws_npu_abi2 as abi
except ModuleNotFoundError as exc:  # pragma: no cover - installation failure path
    raise RuntimeError(
        "generated ABI-2 helper is missing; run tools/abi2/gen_abi2.py first"
    ) from exc


_REQUIRED_ABI_API = (
    "SCHEMA_SHA256",
    "SCHEMA_REVISION",
    "IMAGE_ABI_MAJOR",
    "IMAGE_ABI_MINOR",
    "IMAGE_HEADER_BYTES",
    "SECTION_ENTRY_BYTES",
    "DESCRIPTOR_BYTES",
    "DESC_COUNT_MAX",
    "PARAMETER_RECORD_BYTES",
    "PARAMETER_RECORD_COUNT",
    "SPAD_WORD_BYTES",
    "WEIGHT_BYTES",
    "WEIGHT_USED_ALIGNMENT",
    "PARAMETER_USED_ALIGNMENT",
    "LUT_USED_ALIGNMENT",
    "SECTION_TYPES",
    "SECTION_EXACT_BYTES",
    "canonical_json_bytes",
    "manifest_hash128",
    "pack_image_header",
    "pack_section_entry",
    "sha256_prefix128",
    "unpack_descriptor",
    "validate_parameter_program",
    "weight_physical_location",
    "parameter_physical_location",
    "validate_image",
)
_missing_api = [name for name in _REQUIRED_ABI_API if not hasattr(abi, name)]
if _missing_api:  # pragma: no cover - generated binding drift is reported directly
    raise RuntimeError(
        "generated ABI-2 helper lacks required API: " + ", ".join(_missing_api)
    )


MANIFEST_FORMAT = "kws_npu_abi2_banked_image"
MANIFEST_VERSION = 1
# Exact immutable legacy schema identity; never accept arbitrary old revisions.
LEGACY_SCHEMA_IDENTITY = (
    7, "a64e464e8a0a72b4a89eba0b7e6974821ebcdf8c9d297d6efaefbfa8cd582075"
)
IMAGE_FILENAME = "model_image.bin"
MANIFEST_FILENAME = "manifest.json"


class ImagePackerError(ValueError):
    """Inputs cannot form a valid ABI-2 banked image."""


@dataclass(frozen=True)
class BankedPayload:
    payloads: tuple[bytes, ...]
    used_bytes: tuple[int, ...]


@dataclass(frozen=True)
class SectionImage:
    name: str
    section_type: int
    offset: int
    length: int
    alignment: int
    used_bytes: int
    sha256: str
    payload: bytes


@dataclass(frozen=True)
class PackedImage:
    image_bytes: bytes
    manifest_bytes: bytes
    manifest: Mapping[str, Any]
    sections: tuple[SectionImage, ...]


def _as_bytes(value: Any, name: str) -> bytes:
    if not isinstance(value, (bytes, bytearray, memoryview)):
        raise ImagePackerError(f"{name} must be bytes-like")
    return bytes(value)


def _plain_int(value: Any, name: str) -> int:
    if type(value) is not int:
        raise ImagePackerError(f"{name} must be an integer")
    return value


def _section_names(prefix: str) -> tuple[str, ...]:
    names = [name for name in abi.SECTION_TYPES if name.startswith(prefix)]
    return tuple(sorted(names, key=lambda name: abi.SECTION_TYPES[name]))


def _weight_section_names() -> tuple[str, ...]:
    return _section_names("WEIGHT_BANK")


def _parameter_section_names() -> tuple[str, ...]:
    return _section_names("PARAMETER_BANK")


def _section_capacity(name: str) -> int:
    return abi.SECTION_EXACT_BYTES[abi.SECTION_TYPES[name]]


def _align_up(value: int, alignment: int) -> int:
    if type(alignment) is not int or alignment <= 0 or alignment & (alignment - 1):
        raise ImagePackerError("section_alignment must be a positive power of two")
    return (value + alignment - 1) & ~(alignment - 1)


def pack_weight_banks(logical_weight_bytes: bytes | bytearray | memoryview) -> BankedPayload:
    """Map a logical dense W8 byte prefix into full-capacity physical banks."""

    logical = _as_bytes(logical_weight_bytes, "logical_weight_bytes")
    if len(logical) > abi.WEIGHT_BYTES:
        raise ImagePackerError(
            f"logical weights use {len(logical)} bytes, capacity is {abi.WEIGHT_BYTES}"
        )
    if 0x80 in logical:
        raise ImagePackerError("logical weights contain forbidden signed W8 value -128")

    names = _weight_section_names()
    banks = [bytearray(_section_capacity(name)) for name in names]
    used = [0] * len(names)
    for address, value in enumerate(logical):
        row, bank, byte_select = abi.weight_physical_location(address)
        if bank >= len(banks):
            raise ImagePackerError("ABI weight mapping references a missing bank section")
        destination = row * abi.SPAD_WORD_BYTES + byte_select
        if destination >= len(banks[bank]):
            raise ImagePackerError("ABI weight mapping exceeds its bank section")
        banks[bank][destination] = value
        used[bank] = max(used[bank], destination + 1)
    aligned_used = tuple(_align_up(count, abi.WEIGHT_USED_ALIGNMENT) for count in used)
    return BankedPayload(tuple(bytes(bank) for bank in banks), aligned_used)


def pack_parameter_banks(
    global_parameter_record_bytes: bytes | bytearray | memoryview,
) -> BankedPayload:
    """Interleave global 128-bit records by bank=index%4,row=index//4."""

    logical = _as_bytes(global_parameter_record_bytes, "global_parameter_record_bytes")
    if len(logical) % abi.PARAMETER_RECORD_BYTES:
        raise ImagePackerError(
            "global_parameter_record_bytes length must be a whole number of records"
        )
    record_count = len(logical) // abi.PARAMETER_RECORD_BYTES
    if record_count > abi.PARAMETER_RECORD_COUNT:
        raise ImagePackerError(
            f"parameter image has {record_count} records, capacity is "
            f"{abi.PARAMETER_RECORD_COUNT}"
        )

    names = _parameter_section_names()
    banks = [bytearray(_section_capacity(name)) for name in names]
    used = [0] * len(names)
    for index in range(record_count):
        bank, row = abi.parameter_physical_location(index)
        if bank >= len(banks):
            raise ImagePackerError("ABI parameter mapping references a missing bank section")
        source = index * abi.PARAMETER_RECORD_BYTES
        destination = row * abi.PARAMETER_RECORD_BYTES
        end = destination + abi.PARAMETER_RECORD_BYTES
        if end > len(banks[bank]):
            raise ImagePackerError("ABI parameter mapping exceeds its bank section")
        banks[bank][destination:end] = logical[source:source + abi.PARAMETER_RECORD_BYTES]
        used[bank] = end
    return BankedPayload(tuple(bytes(bank) for bank in banks), tuple(used))


def pack_lut_backing(lut_used_prefix: bytes | bytearray | memoryview) -> tuple[bytes, int]:
    """Zero-pad an already encoded LUT prefix to the ABI backing capacity."""

    used_prefix = _as_bytes(lut_used_prefix, "lut_used_prefix")
    capacity = _section_capacity("LUT_BACKING")
    if len(used_prefix) > capacity:
        raise ImagePackerError(
            f"LUT prefix uses {len(used_prefix)} bytes, capacity is {capacity}"
        )
    if len(used_prefix) % abi.LUT_USED_ALIGNMENT:
        raise ImagePackerError(
            f"LUT prefix length must be a multiple of {abi.LUT_USED_ALIGNMENT} bytes"
        )
    return used_prefix + bytes(capacity - len(used_prefix)), len(used_prefix)


def encode_model_metadata(metadata: bytes | bytearray | memoryview | Mapping[str, Any]) -> tuple[bytes, str]:
    """Return opaque raw metadata or helper-canonicalized JSON object bytes."""

    if isinstance(metadata, Mapping):
        payload = abi.canonical_json_bytes(dict(metadata))
        encoding = "canonical-json"
    else:
        payload = _as_bytes(metadata, "model_metadata")
        encoding = "raw"
    if not payload:
        raise ImagePackerError("MODEL_METADATA payload must be nonempty")
    return payload, encoding


def _decode_descriptors(raw: bytes) -> tuple[tuple[bytes, ...], tuple[dict[str, Any], ...]]:
    if not raw or len(raw) % abi.DESCRIPTOR_BYTES:
        raise ImagePackerError(
            "descriptor_bytes must contain one or more whole ABI descriptors"
        )
    count = len(raw) // abi.DESCRIPTOR_BYTES
    if count > abi.DESC_COUNT_MAX:
        raise ImagePackerError(
            f"descriptor image has {count} entries, maximum is {abi.DESC_COUNT_MAX}"
        )
    encoded = tuple(
        raw[offset:offset + abi.DESCRIPTOR_BYTES]
        for offset in range(0, len(raw), abi.DESCRIPTOR_BYTES)
    )
    decoded = tuple(abi.unpack_descriptor(item) for item in encoded)
    return encoded, decoded


def _decode_parameter_records(raw: bytes) -> tuple[bytes, ...]:
    return tuple(
        raw[offset:offset + abi.PARAMETER_RECORD_BYTES]
        for offset in range(0, len(raw), abi.PARAMETER_RECORD_BYTES)
    )


def _validate_parameter_programs(
    descriptors: Sequence[bytes], parameter_records: Sequence[bytes]
) -> None:
    for index, descriptor in enumerate(descriptors):
        try:
            abi.validate_parameter_program(descriptor, parameter_records)
        except abi.AbiError as exc:
            raise ImagePackerError(f"descriptor[{index}] parameter program: {exc}") from exc


def _payload_plan(
    descriptors: bytes,
    weight_banks: BankedPayload,
    parameter_banks: BankedPayload,
    lut_payload: bytes,
    lut_used: int,
    metadata_payload: bytes,
) -> tuple[tuple[str, bytes, int], ...]:
    items: list[tuple[str, bytes, int]] = [("DESCRIPTOR", descriptors, len(descriptors))]
    items.extend(
        (name, payload, used)
        for name, payload, used in zip(
            _weight_section_names(), weight_banks.payloads, weight_banks.used_bytes
        )
    )
    items.extend(
        (name, payload, used)
        for name, payload, used in zip(
            _parameter_section_names(), parameter_banks.payloads, parameter_banks.used_bytes
        )
    )
    items.append(("LUT_BACKING", lut_payload, lut_used))
    items.append(("MODEL_METADATA", metadata_payload, len(metadata_payload)))
    return tuple(items)


def _layout_sections(
    plan: Sequence[tuple[str, bytes, int]], section_alignment: int
) -> tuple[tuple[SectionImage, ...], int]:
    cursor = abi.IMAGE_HEADER_BYTES + len(plan) * abi.SECTION_ENTRY_BYTES
    sections: list[SectionImage] = []
    for name, payload, used_bytes in plan:
        cursor = _align_up(cursor, section_alignment)
        if not 0 <= used_bytes <= len(payload):
            raise ImagePackerError(f"{name} used byte count exceeds its payload")
        digest = hashlib.sha256(payload).hexdigest()
        sections.append(
            SectionImage(
                name=name,
                section_type=abi.SECTION_TYPES[name],
                offset=cursor,
                length=len(payload),
                alignment=section_alignment,
                used_bytes=used_bytes,
                sha256=digest,
                payload=payload,
            )
        )
        cursor += len(payload)
    return tuple(sections), cursor


def _build_manifest(
    *,
    model_id: int,
    program_id: int,
    flags: int,
    image_abi_minor: int,
    descriptor_count: int,
    section_alignment: int,
    metadata_encoding: str,
    logical_weight_bytes: int,
    global_parameter_bytes: int,
    lut_used_bytes: int,
    metadata_used_bytes: int,
    total_bytes: int,
    sections: Sequence[SectionImage],
) -> dict[str, Any]:
    return {
        "format": MANIFEST_FORMAT,
        "version": MANIFEST_VERSION,
        "abi_schema_revision": abi.SCHEMA_REVISION,
        "abi_schema_sha256": abi.SCHEMA_SHA256,
        "image_abi_major": abi.IMAGE_ABI_MAJOR,
        "image_abi_minor": image_abi_minor,
        "model_id": model_id,
        "program_id": program_id,
        "flags": flags,
        "descriptor_count": descriptor_count,
        "total_bytes": total_bytes,
        "section_alignment": section_alignment,
        "model_metadata_encoding": metadata_encoding,
        "logical_used_bytes": {
            "descriptors": descriptor_count * abi.DESCRIPTOR_BYTES,
            "weights": logical_weight_bytes,
            "parameters": global_parameter_bytes,
            "lut": lut_used_bytes,
            "model_metadata": metadata_used_bytes,
        },
        "section_used_bytes": {
            section.name: section.used_bytes for section in sections
        },
        "sections": [
            {
                "name": section.name,
                "type": section.section_type,
                "offset": section.offset,
                "length": section.length,
                "alignment": section.alignment,
                "used_bytes": section.used_bytes,
                "sha256": section.sha256,
            }
            for section in sections
        ],
    }


def build_image(
    *,
    descriptor_bytes: bytes | bytearray | memoryview,
    logical_weight_bytes: bytes | bytearray | memoryview,
    global_parameter_record_bytes: bytes | bytearray | memoryview,
    lut_used_prefix: bytes | bytearray | memoryview,
    model_metadata: bytes | bytearray | memoryview | Mapping[str, Any],
    model_id: int,
    program_id: int,
    flags: int = 0,
    section_alignment: int | None = None,
) -> PackedImage:
    """Build and self-validate one complete ABI-2 model image."""

    descriptor_raw = _as_bytes(descriptor_bytes, "descriptor_bytes")
    weight_raw = _as_bytes(logical_weight_bytes, "logical_weight_bytes")
    parameter_raw = _as_bytes(
        global_parameter_record_bytes, "global_parameter_record_bytes"
    )
    lut_raw = _as_bytes(lut_used_prefix, "lut_used_prefix")
    model_id = _plain_int(model_id, "model_id")
    program_id = _plain_int(program_id, "program_id")
    flags = _plain_int(flags, "flags")
    if section_alignment is None:
        section_alignment = abi.IMAGE_HEADER_BYTES
    _align_up(0, section_alignment)

    descriptors, decoded_descriptors = _decode_descriptors(descriptor_raw)
    causal_required = any(item.get("causal_w", False) for item in decoded_descriptors)
    image_abi_minor = 1 if causal_required else 0
    if causal_required:
        flags |= abi.IMAGE_FLAG_CAUSAL_W_REQUIRED
    # Mapping validates capacity and byte-level numeric restrictions.
    weight_banks = pack_weight_banks(weight_raw)
    parameter_banks = pack_parameter_banks(parameter_raw)
    lut_payload, lut_used = pack_lut_backing(lut_raw)
    metadata_payload, metadata_encoding = encode_model_metadata(model_metadata)

    parameter_records = _decode_parameter_records(parameter_raw)
    _validate_parameter_programs(descriptors, parameter_records)

    plan = _payload_plan(
        descriptor_raw,
        weight_banks,
        parameter_banks,
        lut_payload,
        lut_used,
        metadata_payload,
    )
    sections, total_bytes = _layout_sections(plan, section_alignment)
    manifest = _build_manifest(
        model_id=model_id,
        program_id=program_id,
        flags=flags,
        image_abi_minor=image_abi_minor,
        descriptor_count=len(descriptors),
        section_alignment=section_alignment,
        metadata_encoding=metadata_encoding,
        logical_weight_bytes=len(weight_raw),
        global_parameter_bytes=len(parameter_raw),
        lut_used_bytes=len(lut_raw),
        metadata_used_bytes=len(metadata_payload),
        total_bytes=total_bytes,
        sections=sections,
    )
    manifest_bytes = abi.canonical_json_bytes(manifest)

    image = bytearray(total_bytes)
    image[:abi.IMAGE_HEADER_BYTES] = abi.pack_image_header(
        model_id=model_id,
        program_id=program_id,
        descriptor_count=len(descriptors),
        section_count=len(sections),
        total_bytes=total_bytes,
        manifest_hash128=abi.manifest_hash128(manifest_bytes),
        flags=flags,
        image_abi_minor=image_abi_minor,
    )
    for table_index, section in enumerate(sections):
        table_offset = abi.IMAGE_HEADER_BYTES + table_index * abi.SECTION_ENTRY_BYTES
        image[table_offset:table_offset + abi.SECTION_ENTRY_BYTES] = abi.pack_section_entry(
            section_type=section.section_type,
            offset=section.offset,
            length=section.length,
            alignment=section.alignment,
            sha256_prefix128=abi.sha256_prefix128(section.payload),
        )
        image[section.offset:section.offset + section.length] = section.payload

    result = PackedImage(
        image_bytes=bytes(image),
        manifest_bytes=manifest_bytes,
        manifest=manifest,
        sections=sections,
    )
    validate_image(result.image_bytes, manifest_bytes=result.manifest_bytes)
    return result


def _expected_weight_bank_used(logical_length: int) -> tuple[int, ...]:
    names = _weight_section_names()
    used = [0] * len(names)
    for address in range(logical_length):
        row, bank, byte_select = abi.weight_physical_location(address)
        destination = row * abi.SPAD_WORD_BYTES + byte_select
        used[bank] = max(used[bank], destination + 1)
    return tuple(_align_up(count, abi.WEIGHT_USED_ALIGNMENT) for count in used)


def _expected_parameter_bank_used(logical_length: int) -> tuple[int, ...]:
    if logical_length % abi.PARAMETER_RECORD_BYTES:
        raise ImagePackerError("manifest parameter used length is not record-aligned")
    used = [0] * len(_parameter_section_names())
    for index in range(logical_length // abi.PARAMETER_RECORD_BYTES):
        bank, row = abi.parameter_physical_location(index)
        used[bank] = (row + 1) * abi.PARAMETER_RECORD_BYTES
    return tuple(used)


def validate_image(
    image_bytes: bytes | bytearray | memoryview,
    *,
    manifest_bytes: bytes | bytearray | memoryview,
) -> dict[str, Any]:
    """Validate the ABI image, sidecar contract, mapping, and parameter programs."""

    image = _as_bytes(image_bytes, "image_bytes")
    manifest_raw = _as_bytes(manifest_bytes, "manifest_bytes")
    validated = abi.validate_image(image, manifest_bytes=manifest_raw)
    manifest = validated["manifest"]
    header = validated["header"]
    if manifest.get("format") != MANIFEST_FORMAT or manifest.get("version") != MANIFEST_VERSION:
        raise ImagePackerError("unsupported banked-image sidecar format/version")
    identity = (manifest.get("abi_schema_revision"), manifest.get("abi_schema_sha256"))
    current_identity = (abi.SCHEMA_REVISION, abi.SCHEMA_SHA256)
    legacy_allowed = identity == LEGACY_SCHEMA_IDENTITY and header["image_abi_minor"] == 0
    if identity != current_identity and not legacy_allowed:
        raise ImagePackerError("sidecar ABI schema revision/SHA256 is unsupported")
    if manifest.get("image_abi_major") != abi.IMAGE_ABI_MAJOR:
        raise ImagePackerError("sidecar image_abi_major differs from generated helper")
    if manifest.get("image_abi_minor") != header["image_abi_minor"]:
        raise ImagePackerError("sidecar image_abi_minor differs from image header")
    for field in ("model_id", "program_id", "flags", "descriptor_count", "total_bytes"):
        if manifest.get(field) != header[field]:
            raise ImagePackerError(f"sidecar {field} differs from image header")
    section_alignment = manifest.get("section_alignment")
    if (
        type(section_alignment) is not int
        or section_alignment <= 0
        or section_alignment & (section_alignment - 1)
    ):
        raise ImagePackerError("sidecar section_alignment must be a positive power of two")
    metadata_encoding = manifest.get("model_metadata_encoding")
    if metadata_encoding not in ("raw", "canonical-json"):
        raise ImagePackerError("sidecar model_metadata_encoding is unsupported")

    reverse = {code: name for name, code in abi.SECTION_TYPES.items()}
    sections_by_name: dict[str, tuple[dict[str, Any], bytes]] = {}
    actual_sections = validated["sections"]
    manifest_sections = manifest.get("sections")
    if not isinstance(manifest_sections, list) or len(manifest_sections) != len(actual_sections):
        raise ImagePackerError("sidecar sections do not match image section count")
    used_map = manifest.get("section_used_bytes")
    if not isinstance(used_map, dict):
        raise ImagePackerError("sidecar section_used_bytes must be an object")

    previous_end = abi.IMAGE_HEADER_BYTES + len(actual_sections) * abi.SECTION_ENTRY_BYTES
    actual_names: set[str] = set()
    for index, (entry, sidecar) in enumerate(zip(actual_sections, manifest_sections)):
        if not isinstance(sidecar, dict):
            raise ImagePackerError(f"sidecar sections[{index}] must be an object")
        name = reverse[entry["section_type"]]
        start, end = entry["offset"], entry["offset"] + entry["length"]
        payload = image[start:end]
        expected = {
            "name": name,
            "type": entry["section_type"],
            "offset": entry["offset"],
            "length": entry["length"],
            "alignment": entry["alignment"],
            "used_bytes": used_map.get(name),
            "sha256": hashlib.sha256(payload).hexdigest(),
        }
        if sidecar != expected:
            raise ImagePackerError(f"sidecar section metadata differs for {name}")
        used = expected["used_bytes"]
        if type(used) is not int or not 0 <= used <= len(payload):
            raise ImagePackerError(f"invalid used length for {name}")
        if entry["alignment"] != section_alignment:
            raise ImagePackerError(f"{name} alignment differs from sidecar section_alignment")
        if entry["section_type"] not in abi.SECTION_EXACT_BYTES and used != len(payload):
            raise ImagePackerError(
                f"non-full-capacity {name} used length must equal its payload length"
            )
        if any(image[previous_end:start]):
            raise ImagePackerError(f"nonzero alignment padding before {name}")
        previous_end = end
        sections_by_name[name] = (entry, payload)
        actual_names.add(name)
    if previous_end != len(image):
        raise ImagePackerError("image has trailing bytes outside its final section")
    if set(used_map) != actual_names:
        raise ImagePackerError("sidecar section_used_bytes keys differ from image sections")

    logical = manifest.get("logical_used_bytes")
    if not isinstance(logical, dict):
        raise ImagePackerError("sidecar logical_used_bytes must be an object")
    logical_names = {"descriptors", "weights", "parameters", "lut", "model_metadata"}
    if set(logical) != logical_names:
        raise ImagePackerError("sidecar logical_used_bytes has an incompatible key set")
    for name in logical_names:
        if type(logical.get(name)) is not int or logical[name] < 0:
            raise ImagePackerError(f"invalid logical used length for {name}")

    descriptor_payload = sections_by_name["DESCRIPTOR"][1]
    if logical["descriptors"] != len(descriptor_payload):
        raise ImagePackerError("logical descriptor used length mismatch")
    if logical["lut"] != used_map["LUT_BACKING"]:
        raise ImagePackerError("logical LUT used length mismatch")
    if logical["model_metadata"] != len(sections_by_name["MODEL_METADATA"][1]):
        raise ImagePackerError("logical MODEL_METADATA used length mismatch")
    metadata_payload = sections_by_name["MODEL_METADATA"][1]
    if metadata_encoding == "canonical-json":
        try:
            abi.validate_manifest_bytes(metadata_payload)
        except abi.AbiError as exc:
            raise ImagePackerError(
                f"canonical-json MODEL_METADATA is not canonical: {exc}"
            ) from exc

    weight_names = _weight_section_names()
    if tuple(used_map[name] for name in weight_names) != _expected_weight_bank_used(
        logical["weights"]
    ):
        raise ImagePackerError("weight bank used lengths do not match logical mapping")
    occupied_weight_offsets: list[set[int]] = [set() for _ in weight_names]
    for address in range(logical["weights"]):
        row, bank, byte_select = abi.weight_physical_location(address)
        occupied_weight_offsets[bank].add(row * abi.SPAD_WORD_BYTES + byte_select)
    for bank, name in enumerate(weight_names):
        payload = sections_by_name[name][1]
        for offset in range(used_map[name]):
            if offset not in occupied_weight_offsets[bank] and payload[offset] != 0:
                raise ImagePackerError(
                    f"{name} has nonzero padding inside its aligned logical used-prefix"
                )
    parameter_names = _parameter_section_names()
    if tuple(used_map[name] for name in parameter_names) != _expected_parameter_bank_used(
        logical["parameters"]
    ):
        raise ImagePackerError("parameter bank used lengths do not match logical interleave")

    parameter_records: list[bytes] = []
    record_count = logical["parameters"] // abi.PARAMETER_RECORD_BYTES
    for index in range(record_count):
        bank, row = abi.parameter_physical_location(index)
        payload = sections_by_name[parameter_names[bank]][1]
        start = row * abi.PARAMETER_RECORD_BYTES
        parameter_records.append(payload[start:start + abi.PARAMETER_RECORD_BYTES])
    descriptors, _ = _decode_descriptors(descriptor_payload)
    _validate_parameter_programs(descriptors, parameter_records)
    return validated


def write_outputs(result: PackedImage, output_dir: str | Path, *, force: bool = False) -> tuple[Path, Path]:
    """Write ``model_image.bin`` and canonical ``manifest.json``."""

    directory = Path(output_dir)
    directory.mkdir(parents=True, exist_ok=True)
    image_path = directory / IMAGE_FILENAME
    manifest_path = directory / MANIFEST_FILENAME
    existing = [path for path in (image_path, manifest_path) if path.exists()]
    if existing and not force:
        raise ImagePackerError(
            "refusing to overwrite existing output: " + ", ".join(str(path) for path in existing)
        )

    temporary_paths: list[Path] = []

    def write_temporary(destination: Path, data: bytes) -> Path:
        while True:
            temporary = directory / f".{destination.name}.{uuid.uuid4().hex}.tmp"
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
            try:
                descriptor = os.open(temporary, flags, 0o600)
                break
            except FileExistsError:
                continue
        temporary_paths.append(temporary)
        try:
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
        return temporary

    try:
        temporary_image = write_temporary(image_path, result.image_bytes)
        temporary_manifest = write_temporary(manifest_path, result.manifest_bytes)
        os.replace(temporary_image, image_path)
        os.replace(temporary_manifest, manifest_path)
    finally:
        for temporary in temporary_paths:
            temporary.unlink(missing_ok=True)
    return image_path, manifest_path


def _auto_int(text: str) -> int:
    try:
        return int(text, 0)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"invalid integer: {text!r}") from exc


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Pack pre-encoded ABI-2 descriptors/parameters into a banked model image."
    )
    parser.add_argument("--descriptors", type=Path, required=True, help="encoded descriptor bytes")
    parser.add_argument("--weights", type=Path, required=True, help="logical dense W8 bytes")
    parser.add_argument(
        "--parameters", type=Path, required=True,
        help="global-index-order 16-byte parameter records",
    )
    parser.add_argument("--lut", type=Path, required=True, help="LUT used-prefix bytes")
    metadata = parser.add_mutually_exclusive_group(required=True)
    metadata.add_argument("--metadata-raw", type=Path, help="opaque MODEL_METADATA bytes")
    metadata.add_argument("--metadata-json", type=Path, help="JSON object to canonicalize")
    parser.add_argument("--model-id", type=_auto_int, required=True)
    parser.add_argument("--program-id", type=_auto_int, required=True)
    parser.add_argument("--flags", type=_auto_int, default=0)
    parser.add_argument(
        "--alignment", type=_auto_int, default=abi.IMAGE_HEADER_BYTES,
        help="power-of-two section alignment",
    )
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--force", action="store_true", help="replace existing named outputs")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _build_arg_parser().parse_args(argv)
    try:
        if args.metadata_json is not None:
            metadata_value = json.loads(args.metadata_json.read_text(encoding="utf-8"))
            if not isinstance(metadata_value, dict):
                raise ImagePackerError("--metadata-json root must be an object")
        else:
            metadata_value = args.metadata_raw.read_bytes()
        result = build_image(
            descriptor_bytes=args.descriptors.read_bytes(),
            logical_weight_bytes=args.weights.read_bytes(),
            global_parameter_record_bytes=args.parameters.read_bytes(),
            lut_used_prefix=args.lut.read_bytes(),
            model_metadata=metadata_value,
            model_id=args.model_id,
            program_id=args.program_id,
            flags=args.flags,
            section_alignment=args.alignment,
        )
        image_path, manifest_path = write_outputs(result, args.out_dir, force=args.force)
    except (ImagePackerError, abi.AbiError, OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    print(
        f"PASS: descriptors={result.manifest['descriptor_count']} "
        f"sections={len(result.sections)} bytes={len(result.image_bytes)} "
        f"schema_revision={abi.SCHEMA_REVISION}"
    )
    print(f"image: {image_path}")
    print(f"manifest: {manifest_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
