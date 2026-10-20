#!/usr/bin/env python3
"""Round-trip and cross-language layout tests for the generated ABI-2 bindings."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "abi2"))
sys.path.insert(0, str(ROOT / "generated" / "abi2"))

import gen_abi2  # noqa: E402
import kws_npu_abi2 as abi  # noqa: E402


def descriptor_template(**updates: object) -> dict[str, object]:
    values: dict[str, object] = {
        "opcode": "PWCONV",
        "engine": "NFU",
        "last": False,
        "phase_barrier": False,
        "swap_on_done": False,
        "has_shortcut": False,
        "fuse_bias": True,
        "fuse_bn": False,
        "fuse_ssn": False,
        "fuse_relu": True,
        "fuse_silu": False,
        "dilation_log2": 0,
        "pad_mode": "VALID",
        "stride_h_2": False,
        "stride_w_2": False,
        "kernel_h_code": "K1",
        "kernel_w_code": "K1",
        "cin": 8,
        "cout": 12,
        "hin": 20,
        "hout": 20,
        "width": 101,
        "src_base": 0,
        "dst_base": 128,
        "src_sel": "ACT_SRC",
        "dst_sel": "ACT_DST",
        "aux_sel": "ACT_SRC",
        "weight_base": 256,
        "param_base": 3,
    }
    values.update(updates)
    return values


def build_valid_image(*, fuse_silu: bool = False,
                      lut_id: int = 0) -> tuple[bytes, bytes, dict[str, dict[str, int]]]:
    """Build a small semantic fixture inside full-capacity ABI-2 sections."""
    descriptors = b"".join(
        abi.pack_descriptor(descriptor_template(
            last=index == 68,
            fuse_relu=not fuse_silu,
            fuse_silu=fuse_silu,
        ))
        for index in range(69)
    )
    records = [bytes(16)] * 2048
    records[3] = abi.pack_parameter_record(
        "OP_HEADER", body_count=12 + int(fuse_silu),
        lut_id=lut_id if fuse_silu else 0, branch_count_m1=0,
        output_channels=12, group_count=0,
    )
    for record_index in range(4, 16):
        records[record_index] = abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        )
    if fuse_silu:
        records[16] = abi.pack_parameter_record(
            "LUT_META", lut_base_byte=lut_id * 256,
            lut_id=lut_id, lut_hash32=0,
        )
    parameter_banks = [bytearray(8192) for _ in range(4)]
    for record_index, record in enumerate(records):
        bank, row = abi.parameter_physical_location(record_index)
        offset = row * 16
        parameter_banks[bank][offset:offset + 16] = record
    payloads = {
        "DESCRIPTOR": descriptors,
        "WEIGHT_BANK0": bytes([1, 2, 3, 4]) + bytes(2048 - 4),
        "WEIGHT_BANK1": bytes([5, 6, 7, 8]) + bytes(2048 - 4),
        "WEIGHT_BANK2": bytes([9, 10, 11, 12]) + bytes(2048 - 4),
        "WEIGHT_BANK3": bytes([13, 14, 15, 16]) + bytes(2048 - 4),
        "PARAMETER_BANK0": bytes(parameter_banks[0]),
        "PARAMETER_BANK1": bytes(parameter_banks[1]),
        "PARAMETER_BANK2": bytes(parameter_banks[2]),
        "PARAMETER_BANK3": bytes(parameter_banks[3]),
        # A zero-valued LUT keeps used-prefix negative tests independent of
        # the full-capacity zero-tail check.
        "LUT_BACKING": bytes(3072),
        "MODEL_METADATA": b"{\"fixture\":true}\n",
    }
    used = {
        "WEIGHT_BANK0": 88, "WEIGHT_BANK1": 88,
        "WEIGHT_BANK2": 88, "WEIGHT_BANK3": 88,
        "PARAMETER_BANK0": 80 if fuse_silu else 64, "PARAMETER_BANK1": 64,
        "PARAMETER_BANK2": 64, "PARAMETER_BANK3": 64,
        "LUT_BACKING": (lut_id + 1) * 256 if fuse_silu else 256,
    }
    manifest_bytes = abi.canonical_json_bytes({
        "image_abi_major": 2,
        "section_used_bytes": used,
    })
    names = list(payloads)
    cursor = 64 + len(names) * 32
    entries: list[dict[str, object]] = []
    metadata: dict[str, dict[str, int]] = {}
    for table_index, name in enumerate(names):
        cursor = (cursor + 63) & ~63
        payload = payloads[name]
        entries.append({
            "section_type": name,
            "offset": cursor,
            "length": len(payload),
            "alignment": 64,
            "sha256_prefix128": abi.sha256_prefix128(payload),
        })
        metadata[name] = {
            "table_index": table_index,
            "offset": cursor,
            "length": len(payload),
            "used": used.get(name, len(payload)),
        }
        cursor += len(payload)
    image = bytearray(cursor)
    image[:64] = abi.pack_image_header(
        model_id=0x4B575332,
        program_id=0x4B570269,
        descriptor_count=69,
        section_count=len(entries),
        total_bytes=len(image),
        manifest_hash128=abi.manifest_hash128(manifest_bytes),
    )
    for table_index, (entry, name) in enumerate(zip(entries, names)):
        table_offset = 64 + table_index * 32
        image[table_offset:table_offset + 32] = abi.pack_section_entry(**entry)
        payload_offset = int(entry["offset"])
        image[payload_offset:payload_offset + len(payloads[name])] = payloads[name]
    return bytes(image), manifest_bytes, metadata


def bind_manifest(image: bytes | bytearray, manifest_object: dict[str, object]) -> tuple[bytes, bytes]:
    manifest = abi.canonical_json_bytes(manifest_object)
    raw = bytearray(image)
    header = abi.unpack_image_header(raw[:64])
    raw[:64] = abi.pack_image_header(
        model_id=header["model_id"], program_id=header["program_id"],
        descriptor_count=header["descriptor_count"],
        section_count=header["section_count"], total_bytes=header["total_bytes"],
        manifest_hash128=abi.manifest_hash128(manifest), flags=header["flags"],
        image_abi_minor=header["image_abi_minor"],
    )
    return bytes(raw), manifest


def resign_section(image: bytes | bytearray, info: dict[str, int]) -> bytes:
    raw = bytearray(image)
    payload = raw[info["offset"]:info["offset"] + info["length"]]
    table_hash = 64 + info["table_index"] * 32 + 16
    raw[table_hash:table_hash + 16] = abi.sha256_prefix128(payload)
    return bytes(raw)


class Abi2SchemaTest(unittest.TestCase):
    def test_checked_in_bindings_are_current(self) -> None:
        self.assertEqual(gen_abi2.main(["--check"]), 0)

    def test_schema_hash_is_embedded_in_all_bindings(self) -> None:
        digest = hashlib.sha256(
            (ROOT / "spec" / "abi2" / "kws_npu_abi2.json").read_bytes()
        ).hexdigest()
        self.assertEqual(abi.SCHEMA_SHA256, digest)
        for name in ("kws_npu_abi2.h", "kws_npu_abi2_pkg.sv"):
            self.assertIn(digest, (ROOT / "generated" / "abi2" / name).read_text())

    def test_schema_layout_validator_rejects_overlap(self) -> None:
        schema = json.loads(
            (ROOT / "spec" / "abi2" / "kws_npu_abi2.json").read_text()
        )
        gen_abi2.validate_schema(schema)
        broken = copy.deepcopy(schema)
        broken["image_header"]["fields"][1]["offset"] = 0
        with self.assertRaisesRegex(gen_abi2.SchemaError, "overlaps"):
            gen_abi2.validate_schema(broken)

    def test_schema_numeric_contract_is_exact(self) -> None:
        schema = json.loads(
            (ROOT / "spec" / "abi2" / "kws_npu_abi2.json").read_text()
        )
        broken = copy.deepcopy(schema)
        broken["numeric_contracts"]["pool"]["runtime_divide_count"] = 1
        with self.assertRaisesRegex(gen_abi2.SchemaError, "numeric semantics"):
            gen_abi2.validate_schema(broken)


class ImageObjectTest(unittest.TestCase):
    def test_causal_minor_capability_and_program_binding(self) -> None:
        args = dict(model_id=1, program_id=2, descriptor_count=1, section_count=1,
                    total_bytes=128, manifest_hash128=bytes(16))
        legacy = abi.pack_image_header(**args)
        self.assertEqual(abi.unpack_image_header(legacy)["image_abi_minor"], 0)
        causal = abi.pack_image_header(
            **args, image_abi_minor=1, flags=abi.IMAGE_FLAG_CAUSAL_W_REQUIRED)
        self.assertEqual(abi.unpack_image_header(causal)["image_abi_minor"], 1)
        for minor, flags in ((0, 2), (1, 0), (2, 2)):
            with self.subTest(minor=minor, flags=flags):
                with self.assertRaises(abi.AbiError):
                    abi.pack_image_header(**args, image_abi_minor=minor, flags=flags)
        for minor, flags in ((0, 2), (1, 0), (2, 2), (0, 4)):
            altered = bytearray(legacy)
            altered[11], altered[15] = minor, flags
            altered[48:52] = abi.crc32_iso_hdlc(altered[:48]).to_bytes(4, "little")
            with self.subTest(raw_minor=minor, raw_flags=flags):
                with self.assertRaises(abi.AbiError):
                    abi.unpack_image_header(altered)
        abi.validate_image_capabilities(0, 0, has_causal_w=False)
        abi.validate_image_capabilities(1, 2, has_causal_w=True)
        for minor, flags, present in ((0, 0, True), (1, 2, False)):
            with self.assertRaisesRegex(abi.AbiError, "does not match"):
                abi.validate_image_capabilities(minor, flags, has_causal_w=present)
        # A valid legacy program must also be rejected if falsely labelled causal,
        # after all header CRC and section hashes remain valid.
        image, manifest, _ = build_valid_image()
        header = abi.unpack_image_header(image[:64])
        altered = bytearray(image)
        altered[:64] = abi.pack_image_header(
            model_id=header["model_id"], program_id=header["program_id"],
            descriptor_count=header["descriptor_count"],
            section_count=header["section_count"], total_bytes=header["total_bytes"],
            manifest_hash128=header["manifest_hash128"], image_abi_minor=1, flags=2)
        with self.assertRaisesRegex(abi.AbiError, "does not match"):
            abi.validate_image(altered, manifest_bytes=manifest)
        image, manifest, metadata = build_valid_image()
        altered = bytearray(image)
        info = metadata["DESCRIPTOR"]
        desc = abi.unpack_descriptor(altered[info["offset"]:info["offset"] + 16])
        desc.update(opcode="CONV2D", pad_mode="SAME_ZERO", kernel_w_code="K3",
                    causal_w=1)
        altered[info["offset"]:info["offset"] + 16] = abi.pack_descriptor(desc)
        altered = resign_section(altered, info)
        manifest_object = json.loads(manifest)
        for bank in range(4):
            manifest_object["section_used_bytes"][f"WEIGHT_BANK{bank}"] = 136
        altered, manifest = bind_manifest(altered, manifest_object)
        with self.assertRaisesRegex(abi.AbiError, "does not match"):
            abi.validate_image(altered, manifest_bytes=manifest)
        header = abi.unpack_image_header(altered[:64])
        altered = bytearray(altered)
        altered[:64] = abi.pack_image_header(
            model_id=header["model_id"], program_id=header["program_id"],
            descriptor_count=header["descriptor_count"],
            section_count=header["section_count"], total_bytes=header["total_bytes"],
            manifest_hash128=header["manifest_hash128"], image_abi_minor=1, flags=2)
        validated = abi.validate_image(altered, manifest_bytes=manifest)
        self.assertEqual(sum(d["causal_w"] for d in validated["descriptors"]), 1)

    def test_crc_standard_check_vector(self) -> None:
        self.assertEqual(abi.crc32_iso_hdlc(b"123456789"), 0xCBF43926)

    def test_header_round_trip_and_fail_fast_profile(self) -> None:
        manifest_hash = bytes(range(16))
        raw = abi.pack_image_header(
            model_id=0x4B575332,
            program_id=0x4B570269,
            descriptor_count=69,
            section_count=11,
            total_bytes=0xC000,
            manifest_hash128=manifest_hash,
            flags=0,
        )
        self.assertEqual(len(raw), 64)
        self.assertEqual(raw[:8], b"KWSNPU2\0")
        decoded = abi.unpack_image_header(raw)
        self.assertEqual(decoded["numeric_profile"], 2)
        self.assertEqual(decoded["descriptor_count"], 69)
        self.assertEqual(decoded["manifest_hash128"], manifest_hash)

        legacy = bytearray(raw)
        legacy[14] = 1
        legacy[48:52] = abi.crc32_iso_hdlc(legacy[:48]).to_bytes(4, "little")
        with self.assertRaisesRegex(abi.AbiError, "numeric_profile"):
            abi.unpack_image_header(legacy)

        corrupt = bytearray(raw)
        corrupt[16] ^= 0x80
        with self.assertRaisesRegex(abi.AbiError, "CRC mismatch"):
            abi.unpack_image_header(corrupt)

    def test_section_round_trip_and_full_capacity_policy(self) -> None:
        payload = b"section payload"
        raw = abi.pack_section_entry(
            section_type="WEIGHT_BANK0",
            offset=512,
            length=abi.WEIGHT_BANK_SECTION_BYTES,
            alignment=64,
            sha256_prefix128=abi.sha256_prefix128(payload),
        )
        decoded = abi.unpack_section_entry(raw)
        self.assertEqual(len(raw), 32)
        self.assertEqual(decoded["section_type"], abi.SECTION_TYPES["WEIGHT_BANK0"])
        self.assertEqual(decoded["length"], 2048)
        self.assertEqual(decoded["sha256_prefix128"], hashlib.sha256(payload).digest()[:16])

    def test_complete_section_table_layout(self) -> None:
        section_names = [
            "DESCRIPTOR",
            "WEIGHT_BANK0", "WEIGHT_BANK1", "WEIGHT_BANK2", "WEIGHT_BANK3",
            "PARAMETER_BANK0", "PARAMETER_BANK1", "PARAMETER_BANK2", "PARAMETER_BANK3",
            "LUT_BACKING", "MODEL_METADATA",
        ]
        exact = {
            "DESCRIPTOR": 69 * 16,
            "WEIGHT_BANK0": 2048, "WEIGHT_BANK1": 2048,
            "WEIGHT_BANK2": 2048, "WEIGHT_BANK3": 2048,
            "PARAMETER_BANK0": 8192, "PARAMETER_BANK1": 8192,
            "PARAMETER_BANK2": 8192, "PARAMETER_BANK3": 8192,
            "LUT_BACKING": 3072,
            "MODEL_METADATA": 64,
        }
        cursor = 64 + len(section_names) * 32
        entries = []
        for name in section_names:
            cursor = (cursor + 63) & ~63
            entries.append({
                "section_type": abi.SECTION_TYPES[name],
                "flags": 0,
                "offset": cursor,
                "length": exact[name],
                "alignment": 64,
                "sha256_prefix128": bytes(16),
            })
            cursor += exact[name]
        header_raw = abi.pack_image_header(
            model_id=1,
            program_id=2,
            descriptor_count=69,
            section_count=len(entries),
            total_bytes=cursor,
            manifest_hash128=bytes(16),
        )
        abi.validate_image_layout(abi.unpack_image_header(header_raw), entries)

        used_prefix = copy.deepcopy(entries)
        used_prefix[1]["length"] = 1024
        with self.assertRaisesRegex(abi.AbiError, "full-capacity"):
            abi.validate_image_layout(abi.unpack_image_header(header_raw), used_prefix)

    def test_canonical_manifest_exact_bytes_and_hash(self) -> None:
        value = {"z": 1, "a": "量化"}
        expected = '{"a":"量化","z":1}\n'.encode("utf-8")
        self.assertEqual(abi.canonical_json_bytes(value), expected)
        self.assertEqual(abi.validate_manifest_bytes(expected), {"a": "量化", "z": 1})
        self.assertEqual(abi.manifest_hash128(expected), hashlib.sha256(expected).digest()[:16])
        with self.assertRaisesRegex(abi.AbiError, "canonical"):
            abi.validate_manifest_bytes(b'{"z":1, "a":2}\n')
        with self.assertRaisesRegex(abi.AbiError, "carriage"):
            abi.validate_manifest_bytes(b'{"a":2}\r\n')

    def test_complete_image_hash_tail_and_weight_validation(self) -> None:
        image, manifest, metadata = build_valid_image()
        result = abi.validate_image(image, manifest_bytes=manifest)
        self.assertEqual(result["header"]["descriptor_count"], 69)
        self.assertEqual(len(result["sections"]), 11)

        # Any payload mutation is caught by the section hash before loading.
        corrupt_hash = bytearray(image)
        corrupt_hash[metadata["LUT_BACKING"]["offset"]] ^= 1
        with self.assertRaisesRegex(abi.AbiError, "SHA-256"):
            abi.validate_image(corrupt_hash, manifest_bytes=manifest)

        # Re-sign a nonzero unused tail to prove zero-tail is independently checked.
        corrupt_tail = bytearray(image)
        info = metadata["WEIGHT_BANK0"]
        corrupt_tail[info["offset"] + info["used"]] = 1
        table_hash = 64 + info["table_index"] * 32 + 16
        payload = corrupt_tail[info["offset"]:info["offset"] + info["length"]]
        corrupt_tail[table_hash:table_hash + 16] = abi.sha256_prefix128(payload)
        with self.assertRaisesRegex(abi.AbiError, "tail"):
            abi.validate_image(corrupt_tail, manifest_bytes=manifest)

        # Signed W8 -128 is illegal even if the section hash is self-consistent.
        bad_weight = bytearray(image)
        bad_weight[info["offset"]] = 0x80
        payload = bad_weight[info["offset"]:info["offset"] + info["length"]]
        bad_weight[table_hash:table_hash + 16] = abi.sha256_prefix128(payload)
        with self.assertRaisesRegex(abi.AbiError, "-128"):
            abi.validate_image(bad_weight, manifest_bytes=manifest)

        wrong_manifest = abi.canonical_json_bytes({"section_used_bytes": {}})
        with self.assertRaisesRegex(abi.AbiError, "manifest_hash128"):
            abi.validate_image(image, manifest_bytes=wrong_manifest)

    def test_manifest_used_lengths_are_authoritative_and_aligned(self) -> None:
        image, manifest, _metadata = build_valid_image()
        manifest_object = abi.validate_manifest_bytes(manifest)
        asserted = dict(manifest_object["section_used_bytes"])
        asserted["WEIGHT_BANK0"] = 84
        with self.assertRaisesRegex(abi.AbiError, "differs from hash-bound"):
            abi.validate_image(
                image, manifest_bytes=manifest, used_lengths=asserted,
            )

        for section_name, misaligned in (
            ("WEIGHT_BANK0", 87),
            ("PARAMETER_BANK0", 63),
            ("LUT_BACKING", 255),
        ):
            with self.subTest(section=section_name):
                modified = copy.deepcopy(manifest_object)
                modified["section_used_bytes"][section_name] = misaligned
                rebound_image, rebound_manifest = bind_manifest(image, modified)
                with self.assertRaisesRegex(abi.AbiError, "used length violates"):
                    abi.validate_image(rebound_image, manifest_bytes=rebound_manifest)

    def test_image_reconstructs_parameter_banks_and_checks_weight_prefix(self) -> None:
        image, manifest, metadata = build_valid_image()

        # Global record 4 maps to parameter bank0,row1. Removing its AFFINE_OC
        # proves validate_image reconstructs global records before validation.
        bad_parameter = bytearray(image)
        pinfo = metadata["PARAMETER_BANK0"]
        record4_offset = pinfo["offset"] + 16
        bad_parameter[record4_offset:record4_offset + 16] = bytes(16)
        bad_parameter = bytearray(resign_section(bad_parameter, pinfo))
        with self.assertRaisesRegex(abi.AbiError, "parameter program"):
            abi.validate_image(bad_parameter, manifest_bytes=manifest)

        # The logical span is in range, but bank0's manifest high-water mark
        # no longer covers the final physical word used by that span.
        manifest_object = abi.validate_manifest_bytes(manifest)
        shortened = copy.deepcopy(manifest_object)
        shortened["section_used_bytes"]["WEIGHT_BANK0"] = 84
        short_image, short_manifest = bind_manifest(image, shortened)
        with self.assertRaisesRegex(abi.AbiError, "weight span exceeds bank used-prefix"):
            abi.validate_image(short_image, manifest_bytes=short_manifest)

    def test_image_requires_unique_final_last(self) -> None:
        image, manifest, metadata = build_valid_image()
        dinfo = metadata["DESCRIPTOR"]

        early = bytearray(image)
        first_offset = dinfo["offset"]
        first = abi.unpack_descriptor(early[first_offset:first_offset + 16])
        first["last"] = 1
        early[first_offset:first_offset + 16] = abi.pack_descriptor(first)
        early = resign_section(early, dinfo)
        with self.assertRaisesRegex(abi.AbiError, "last must be set only"):
            abi.validate_image(early, manifest_bytes=manifest)

        missing = bytearray(image)
        final_offset = dinfo["offset"] + 68 * 16
        final = abi.unpack_descriptor(missing[final_offset:final_offset + 16])
        final["last"] = 0
        missing[final_offset:final_offset + 16] = abi.pack_descriptor(final)
        missing = resign_section(missing, dinfo)
        with self.assertRaisesRegex(abi.AbiError, "last must be set only"):
            abi.validate_image(missing, manifest_bytes=manifest)

    def test_silu_lut_must_fit_manifest_used_prefix(self) -> None:
        image, manifest, _metadata = build_valid_image(fuse_silu=True, lut_id=1)
        abi.validate_image(image, manifest_bytes=manifest)
        manifest_object = abi.validate_manifest_bytes(manifest)
        for used in (0, 256):
            with self.subTest(lut_used=used):
                shortened = copy.deepcopy(manifest_object)
                shortened["section_used_bytes"]["LUT_BACKING"] = used
                rebound_image, rebound_manifest = bind_manifest(image, shortened)
                with self.assertRaisesRegex(abi.AbiError, "LUT_META range exceeds LUT used-prefix"):
                    abi.validate_image(rebound_image, manifest_bytes=rebound_manifest)


class DescriptorTest(unittest.TestCase):
    def test_causal_temporal_geometry_and_legacy_default(self) -> None:
        omitted = abi.pack_descriptor(descriptor_template())
        explicit = abi.pack_descriptor(descriptor_template(causal_w=0))
        self.assertEqual(omitted, explicit)
        self.assertEqual(abi.unpack_descriptor(omitted)["causal_w"], 0)
        for kw in (3, 5):
            for log_d in range(4):
                with self.subTest(kw=kw, dilation=1 << log_d):
                    values = descriptor_template(
                        opcode="DWCONV", cout=8, hin=1, hout=1,
                        pad_mode="SAME_ZERO", kernel_w_code=f"K{kw}",
                        dilation_log2=log_d, causal_w=1)
                    raw = abi.pack_descriptor(values)
                    self.assertTrue(int.from_bytes(raw[:4], "little") & (1 << 26))
                    self.assertEqual(abi.unpack_descriptor(raw)["causal_w"], 1)
        # Head retains SAME frequency padding and stride H2.
        abi.pack_descriptor(descriptor_template(
            opcode="CONV2D", engine="CIM", cin=1, cout=16, hin=40, hout=20,
            kernel_h_code="K5", kernel_w_code="K5", pad_mode="SAME_ZERO",
            stride_h_2=True, causal_w=1, dst_base=0))
        # Classifier retains VALID frequency padding.
        abi.pack_descriptor(descriptor_template(
            opcode="DWCONV", cin=16, cout=16, hin=5, hout=1,
            kernel_h_code="K5", kernel_w_code="K5",
            pad_mode="VALID_H_SAME_W", causal_w=1))
        invalid = (
            descriptor_template(causal_w=1),
            descriptor_template(opcode="CONV2D", causal_w=1),
            descriptor_template(opcode="CONV2D", kernel_w_code="K3",
                                pad_mode="VALID", causal_w=1),
            descriptor_template(opcode="CONV2D", kernel_w_code="K3",
                                pad_mode="SAME_ZERO", stride_w_2=True, causal_w=1),
            descriptor_template(opcode="CONV2D", engine="CIM", kernel_w_code="K3",
                                pad_mode="VALID_H_SAME_W", causal_w=1),
        )
        for values in invalid:
            with self.subTest(values=values):
                with self.assertRaises(abi.AbiError):
                    abi.pack_descriptor(values)
        # The old illegal pad code is still illegal with the causal extension.
        with self.assertRaises(abi.AbiError):
            abi.pack_descriptor(descriptor_template(pad_mode=3, causal_w=1))
        for bad in (2, -1, 1.0, 0.0, "1", None):
            with self.subTest(causal_w=bad):
                with self.assertRaisesRegex(abi.AbiError, "causal_w: expected boolean"):
                    abi.pack_descriptor(descriptor_template(causal_w=bad))

    def test_known_word_layout_and_text_order(self) -> None:
        values = descriptor_template(
            opcode="CONV2D",
            last=True,
            phase_barrier=True,
            swap_on_done=True,
            dilation_log2=1,
            pad_mode="SAME_ZERO",
            stride_h_2=True,
            kernel_h_code="K5",
            kernel_w_code="K3",
            hout=10,
            src_base=0x123,
            dst_base=0x234,
            weight_base=0x340,
            param_base=0x003,
        )
        raw = abi.pack_descriptor(values)
        w0, w1, w2, w3 = struct.unpack("<4I", raw)
        expected_w0 = (
            abi.OPCODES["CONV2D"]
            | (abi.ENGINES["NFU"] << 5)
            | (1 << 7) | (1 << 8) | (1 << 9)
            | (1 << 11) | (1 << 14)
            | (1 << 16) | (abi.PADS["SAME_ZERO"] << 18)
            | (1 << 20)
            | (abi.KERNEL_CODES["K5"] << 22)
            | (abi.KERNEL_CODES["K3"] << 24)
        )
        self.assertEqual(w0, expected_w0)
        self.assertEqual(w1, 8 | (12 << 6) | (20 << 12) | (10 << 18) | (101 << 24))
        self.assertEqual(w2, 0x123 | (0x234 << 13) | (1 << 28))
        self.assertEqual(w3, 0x340 | (3 << 13))
        self.assertEqual(abi.descriptor_from_text_hex(abi.descriptor_text_hex(raw)), raw)

    def test_sixty_nine_descriptor_round_trip(self) -> None:
        for index in range(69):
            values = descriptor_template(
                last=index == 68,
                phase_barrier=(index % 3) == 2,
                swap_on_done=(index % 6) == 5,
                src_base=index * 4,
                dst_base=512 + index * 4,
                weight_base=(index * 64) & 0x1FFF,
                param_base=index * 4 + 3,
            )
            raw = abi.pack_descriptor(values)
            decoded = abi.unpack_descriptor(raw)
            self.assertEqual(abi.pack_descriptor(decoded), raw)
            self.assertEqual(len(raw), 16)

    def test_reserved_stride_and_header_alignment_rejected(self) -> None:
        raw = bytearray(abi.pack_descriptor(descriptor_template()))
        word0 = int.from_bytes(raw[:4], "little") | (1 << 31)
        raw[:4] = word0.to_bytes(4, "little")
        with self.assertRaisesRegex(abi.AbiError, "reserved"):
            abi.unpack_descriptor(raw)

        with self.assertRaisesRegex(abi.AbiError, "stride_w_2"):
            abi.pack_descriptor(descriptor_template(stride_w_2=True))
        with self.assertRaisesRegex(abi.AbiError, "congruent to 3"):
            abi.pack_descriptor(descriptor_template(param_base=4))

    def test_a8_whc_c4_address_unit(self) -> None:
        self.assertEqual(abi.a8_spad_location(8, 2, 3, 5, 20, 12, "ACT_SRC"),
                         (1, 8 + (2 * 20 + 3) * 3 + 1, 34, 2))
        self.assertEqual(abi.a8_spad_location(8191, 0, 0, 0, 1, 1, "ACT_DST"),
                         (0, 8191, 2047, 3))
        self.assertEqual(abi.a8_spad_location(511, 0, 0, 0, 1, 1, "F1_P0"),
                         (0, 511, 127, 3))
        with self.assertRaisesRegex(abi.AbiError, "capacity"):
            abi.a8_spad_location(8192, 0, 0, 0, 1, 1, "ACT_SRC")
        with self.assertRaisesRegex(abi.AbiError, "capacity"):
            abi.a8_spad_location(512, 0, 0, 0, 1, 1, "F1_P1")

    def test_weight_mapping_alignment_and_known_answers(self) -> None:
        for kat in abi.WEIGHT_MAPPING_KAT:
            self.assertEqual(
                abi.weight_physical_location(kat["address"]),
                (kat["row"], kat["bank"], kat["byte"]),
            )
        abi.validate_weight_base(0x340, "PWCONV")
        abi.validate_weight_base(0x344, "DWCONV")
        with self.assertRaisesRegex(abi.AbiError, "16-byte"):
            abi.validate_weight_base(0x344, "FC")
        with self.assertRaisesRegex(abi.AbiError, "4-byte"):
            abi.validate_weight_base(0x342, "DWCONV")
        with self.assertRaisesRegex(abi.AbiError, "16-byte"):
            abi.pack_descriptor(descriptor_template(weight_base=4))

    def test_weight_layout_transpose_known_answers(self) -> None:
        dense = abi.WEIGHT_LAYOUT_KAT["dense_oihw_to_ohwi"]
        dshape = dense["shape"]
        self.assertEqual(
            abi.pack_weight_oihw(dense["source"], **dshape),
            bytes(dense["target"]),
        )
        depthwise = abi.WEIGHT_LAYOUT_KAT["depthwise_c1hw_to_hwc"]
        wshape = depthwise["shape"]
        self.assertEqual(
            abi.pack_weight_depthwise_c1hw(depthwise["source"], **wshape),
            bytes(depthwise["target"]),
        )
        self.assertEqual(abi.pack_weight_oihw([-1], 1, 1, 1, 1), b"\xff")
        with self.assertRaisesRegex(abi.AbiError, "-127..127"):
            abi.pack_weight_oihw([-128], 1, 1, 1, 1)

    def test_descriptor_a8_footprint_special_cases_and_overflow(self) -> None:
        with self.assertRaisesRegex(abi.AbiError, "src per-bank"):
            abi.pack_descriptor(descriptor_template(src_base=5000))
        with self.assertRaisesRegex(abi.AbiError, "aux per-bank"):
            abi.pack_descriptor(descriptor_template(
                opcode="RESADD", cin=12, cout=12, fuse_bias=False, src_base=500,
                aux_sel="F1_P0",
            ))

        # AVGPOOL writes one W-by-C/4 F1 plane rather than Hout*W generic ACT.
        abi.pack_descriptor(descriptor_template(
            opcode="AVGPOOL_H", cin=8, cout=8, hout=1,
            dst_sel="F1_P0", weight_base=0, fuse_bias=False,
        ))
        # GAP reads an H=1 F1 W-plane but writes one spatial result.
        abi.pack_descriptor(descriptor_template(
            opcode="GAP_W", cin=12, cout=12, hin=1, hout=1,
            src_sel="F1_P0", dst_sel="ACT_DST", weight_base=0,
            fuse_bias=False,
        ))
        # FC consumes and produces a single spatial item.
        abi.pack_descriptor(descriptor_template(
            opcode="FC", cin=12, cout=12, hin=1, hout=1, width=1,
            src_sel="F1_P0", dst_sel="ACT_DST", weight_base=256,
        ))

    def test_dense_weight_span_and_depthwise_channel_contract(self) -> None:
        with self.assertRaisesRegex(abi.AbiError, "dense weight span"):
            abi.pack_descriptor(descriptor_template(
                opcode="CONV2D", cin=32, cout=32,
                hin=1, hout=1, width=1,
                pad_mode="SAME_ZERO",
                kernel_h_code="K5", kernel_w_code="K5", weight_base=0,
            ))
        with self.assertRaisesRegex(abi.AbiError, "DWCONV geometry"):
            abi.pack_descriptor(descriptor_template(
                opcode="DWCONV", cin=8, cout=12, weight_base=0,
            ))

    def test_opcode_geometry_and_nop_flag_rejections(self) -> None:
        with self.assertRaisesRegex(abi.AbiError, "PWCONV geometry"):
            abi.pack_descriptor(descriptor_template(kernel_h_code="K5"))
        with self.assertRaisesRegex(abi.AbiError, "AVGPOOL_H geometry"):
            abi.pack_descriptor(descriptor_template(
                opcode="AVGPOOL_H", cin=8, cout=8, hout=2, weight_base=0,
                fuse_bias=False,
            ))
        with self.assertRaisesRegex(abi.AbiError, "NOP carries illegal"):
            abi.pack_descriptor(descriptor_template(
                opcode="NOP", engine="CTRL", last=True,
                fuse_bias=False, fuse_relu=False, weight_base=0,
            ))

    def test_fusion_opcode_contract(self) -> None:
        copy = descriptor_template(
            opcode="COPY", cin=8, cout=8, engine="NFU",
            fuse_bias=False, fuse_relu=False, fuse_silu=False,
            weight_base=0,
        )
        abi.pack_descriptor(copy)
        with self.assertRaisesRegex(abi.AbiError, "COPY arithmetic fuse flags"):
            abi.pack_descriptor({**copy, "fuse_relu": True})
        with self.assertRaisesRegex(abi.AbiError, "fuse_silu is weighted-affine-only"):
            abi.pack_descriptor({**copy, "fuse_silu": True})
        with self.assertRaisesRegex(abi.AbiError, "fuse_bias is weighted-affine-only"):
            abi.pack_descriptor({**copy, "fuse_bias": True})

        residual = descriptor_template(
            opcode="RESADD", cin=12, cout=12,
            fuse_bias=False, fuse_relu=False, weight_base=0, aux_sel="F1_P0",
        )
        with self.assertRaisesRegex(abi.AbiError, "fuse_silu is weighted-affine-only"):
            abi.pack_descriptor({**residual, "fuse_silu": True})

        ssn_relu = descriptor_template(
            opcode="DWCONV", cin=8, cout=8,
            fuse_bias=False, fuse_ssn=True, fuse_relu=True,
            weight_base=256,
        )
        abi.pack_descriptor(ssn_relu)
        with self.assertRaisesRegex(abi.AbiError, "fuse_bias must be zero"):
            abi.pack_descriptor({**ssn_relu, "fuse_bias": True})
        with self.assertRaisesRegex(abi.AbiError, "fuse_silu and fuse_ssn"):
            abi.pack_descriptor({**ssn_relu, "fuse_relu": False, "fuse_silu": True})

    def test_resadd_branch_selector_contract(self) -> None:
        valid = descriptor_template(
            opcode="RESADD", cin=12, cout=12,
            fuse_bias=False, aux_sel="F1_P1", weight_base=0,
        )
        abi.pack_descriptor(valid)
        with self.assertRaisesRegex(abi.AbiError, "branch0 aux_sel must be F1"):
            abi.pack_descriptor({**valid, "aux_sel": "ACT_SRC"})


class ParameterRecordTest(unittest.TestCase):
    def round_trip(self, ptype: str, **values: int) -> dict[str, object]:
        raw = abi.pack_parameter_record(ptype, **values)
        self.assertEqual(len(raw), 16)
        decoded = abi.unpack_parameter_record(raw)
        repack_values = dict(decoded)
        repack_values.pop("ptype")
        repack_values.pop("pversion")
        self.assertEqual(abi.pack_parameter_record(ptype, **repack_values), raw)
        return decoded

    def test_all_typed_records_round_trip(self) -> None:
        header = self.round_trip(
            "OP_HEADER", body_count=32, lut_id=3, branch_count_m1=1,
            output_channels=32, group_count=5,
        )
        self.assertEqual(header["op_profile"], 2)
        self.round_trip(
            "AFFINE_OC", bias=-(1 << 31), multiplier=(1 << 31) - 1,
            shift=63, flags=0,
        )
        self.round_trip(
            "SSN_CG", multiplier=-1234567, offset=-(1 << 63),
            shift=63, flags=0,
        )
        self.round_trip(
            "SCALE", multiplier=0x12345678, shift=17, divisor=255,
            branch_id=2, flags=0,
        )
        self.round_trip(
            "LUT_META", lut_base_byte=0xA00, lut_id=10,
            lut_hash32=0x89ABCDEF,
        )

    def test_record_version_reserved_bits_and_fixed_values(self) -> None:
        raw = bytearray(abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        ))
        raw[15] |= 1
        with self.assertRaisesRegex(abi.AbiError, "pversion"):
            abi.unpack_parameter_record(raw)

        raw = bytearray(abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        ))
        raw[9] |= 0x02
        with self.assertRaisesRegex(abi.AbiError, "undefined payload"):
            abi.unpack_parameter_record(raw)

        with self.assertRaisesRegex(abi.AbiError, "fixed value"):
            abi.pack_parameter_record(
                "LUT_META", lut_base_byte=0, lut_id=0,
                lut_bytes=255, lut_hash32=0,
            )

    def test_parameter_bank_alignment_and_ssn_group_major_order(self) -> None:
        abi.validate_op_header_index(3, 160)
        self.assertEqual(abi.parameter_physical_location(3), (3, 0))
        self.assertEqual(abi.parameter_physical_location(4), (0, 1))
        self.assertEqual(abi.ssn_cg_record_index(3, 0, 0, 20), 4)
        self.assertEqual(abi.ssn_cg_record_index(3, 1, 2, 20), 26)
        self.assertEqual(abi.parameter_physical_location(26), (2, 6))
        with self.assertRaisesRegex(abi.AbiError, "invalid SSN"):
            abi.ssn_cg_record_index(3, 5, 0, 20)

    def test_parameter_program_affine_lut_and_residual_rules(self) -> None:
        records = [bytes(16)] * 2048
        records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=2, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        records[4] = abi.pack_parameter_record(
            "AFFINE_OC", bias=1, multiplier=2, shift=3, flags=0,
        )
        records[5] = abi.pack_parameter_record(
            "AFFINE_OC", bias=4, multiplier=5, shift=6, flags=0,
        )
        affine_desc = descriptor_template(cout=2)
        result = abi.validate_parameter_program(affine_desc, records)
        self.assertEqual([item["ptype"] for item in result["body"]],
                         ["AFFINE_OC", "AFFINE_OC"])
        self.assertEqual(result["end_index"], 6)

        non_silu_lut_id = list(records)
        non_silu_lut_id[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=2, lut_id=1, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "non-SiLU OP_HEADER lut_id"):
            abi.validate_parameter_program(affine_desc, non_silu_lut_id)

        lut_records = list(records)
        lut_records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=3, lut_id=3, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        lut_records[6] = abi.pack_parameter_record(
            "LUT_META", lut_base_byte=3 * 256, lut_id=3, lut_hash32=0x12345678,
        )
        lut_desc = descriptor_template(cout=2, fuse_relu=False, fuse_silu=True)
        result = abi.validate_parameter_program(lut_desc, lut_records)
        self.assertEqual(result["body"][-1]["ptype"], "LUT_META")

        missing_lut = list(records)
        with self.assertRaisesRegex(abi.AbiError, "body_count"):
            abi.validate_parameter_program(lut_desc, missing_lut)

        bad_lut = list(lut_records)
        bad_lut[6] = abi.pack_parameter_record(
            "LUT_META", lut_base_byte=2 * 256, lut_id=3, lut_hash32=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "base must equal"):
            abi.validate_parameter_program(lut_desc, bad_lut)

        residual = [bytes(16)] * 2048
        residual[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=2, lut_id=0, branch_count_m1=1,
            output_channels=12, group_count=0,
        )
        residual[4] = abi.pack_parameter_record(
            "SCALE", multiplier=1, shift=0, divisor=1, branch_id=0, flags=0,
        )
        residual[5] = abi.pack_parameter_record(
            "SCALE", multiplier=1, shift=0, divisor=1, branch_id=1, flags=0,
        )
        res_desc = descriptor_template(
            opcode="RESADD", cin=12, cout=12,
            has_shortcut=False, fuse_bias=False, aux_sel="F1_P0",
        )
        abi.validate_parameter_program(res_desc, residual)
        swapped = list(residual)
        swapped[4], swapped[5] = swapped[5], swapped[4]
        with self.assertRaisesRegex(abi.AbiError, "branch_id/order"):
            abi.validate_parameter_program(res_desc, swapped)
        bad_res_divisor = list(residual)
        bad_res_divisor[4] = abi.pack_parameter_record(
            "SCALE", multiplier=1, shift=0, divisor=2, branch_id=0, flags=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "divisor must be one"):
            abi.validate_parameter_program(res_desc, bad_res_divisor)
        with self.assertRaisesRegex(abi.AbiError, r"2\+has_shortcut"):
            abi.validate_parameter_program(
                descriptor_template(
                    opcode="RESADD", cin=12, cout=12,
                    has_shortcut=True, fuse_bias=False, aux_sel="F1_P0",
                ),
                residual,
            )

        for opcode, descriptor_updates, expected_divisor, field_name in (
            ("AVGPOOL_H", {"cin": 8, "cout": 8, "hout": 1}, 20, "hin"),
            ("GAP_W", {"cin": 8, "cout": 8, "hin": 1, "hout": 1}, 101, "width"),
        ):
            with self.subTest(pool_opcode=opcode):
                pool_records = [bytes(16)] * 2048
                pool_records[3] = abi.pack_parameter_record(
                    "OP_HEADER", body_count=1, lut_id=0, branch_count_m1=0,
                    output_channels=8, group_count=0,
                )
                pool_records[4] = abi.pack_parameter_record(
                    "SCALE", multiplier=1, shift=0, divisor=expected_divisor,
                    branch_id=0, flags=0,
                )
                pool_desc = descriptor_template(
                    opcode=opcode, fuse_bias=False, weight_base=0,
                    **descriptor_updates,
                )
                abi.validate_parameter_program(pool_desc, pool_records)
                pool_records[4] = abi.pack_parameter_record(
                    "SCALE", multiplier=1, shift=0,
                    divisor=expected_divisor - 1, branch_id=0, flags=0,
                )
                with self.assertRaisesRegex(
                        abi.AbiError, f"must equal descriptor {field_name}"):
                    abi.validate_parameter_program(pool_desc, pool_records)

        ssn = [bytes(16)] * 2048
        ssn[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=10, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=5,
        )
        for index in range(10):
            ssn[4 + index] = abi.pack_parameter_record(
                "SSN_CG", multiplier=index + 1, offset=index,
                shift=0, flags=0,
            )
        ssn_desc = descriptor_template(
            opcode="DWCONV", cin=2, cout=2, fuse_bias=False,
            fuse_ssn=True, fuse_relu=False,
        )
        ssn_result = abi.validate_parameter_program(ssn_desc, ssn)
        self.assertEqual(
            [item["multiplier"] for item in ssn_result["body"]],
            list(range(1, 11)),
        )
        group2 = list(ssn)
        group2[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=4, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=2,
        )
        with self.assertRaisesRegex(abi.AbiError, "group_count must be exactly 5"):
            abi.validate_parameter_program(ssn_desc, group2)
        with self.assertRaisesRegex(abi.AbiError, "only on DWCONV"):
            abi.pack_descriptor(descriptor_template(
                fuse_bias=False, fuse_ssn=True, fuse_relu=False,
            ))

    def test_parameter_program_rejects_range_type_flags_and_divisor(self) -> None:
        with self.assertRaisesRegex(abi.AbiError, "below minimum"):
            abi.pack_parameter_record(
                "SCALE", multiplier=1, shift=0, divisor=0, branch_id=0, flags=0,
            )
        for ptype, fields in (
            ("AFFINE_OC", {"bias": 0, "multiplier": -1, "shift": 0, "flags": 0}),
            ("SCALE", {"multiplier": -1, "shift": 0, "divisor": 1,
                       "branch_id": 0, "flags": 0}),
        ):
            with self.subTest(ptype=ptype), self.assertRaisesRegex(
                    abi.AbiError, "below minimum"):
                abi.pack_parameter_record(ptype, **fields)
        abi.pack_parameter_record(
            "SSN_CG", multiplier=-1, offset=0, shift=0, flags=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "range exceeds"):
            abi.validate_op_header_index(2047, 1)

        records = [bytes(16)] * 2048
        records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=1, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        records[4] = abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        )
        negative_affine = bytearray(records[4])
        negative_affine[4:8] = bytes([0xFF]) * 4
        records[4] = bytes(negative_affine)
        records[5] = abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        )
        records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=2, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "below minimum"):
            abi.validate_parameter_program(descriptor_template(cout=2), records)

        records[4] = abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        )
        records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=1, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "body_count"):
            abi.validate_parameter_program(descriptor_template(cout=2), records)

        records[3] = abi.pack_parameter_record(
            "OP_HEADER", body_count=2, lut_id=0, branch_count_m1=0,
            output_channels=2, group_count=0,
        )
        bad_flags = bytearray(records[4])
        bad_flags[8] |= 0x40
        records[4] = bytes(bad_flags)
        records[5] = abi.pack_parameter_record(
            "AFFINE_OC", bias=0, multiplier=1, shift=0, flags=0,
        )
        with self.assertRaisesRegex(abi.AbiError, "fixed value"):
            abi.validate_parameter_program(descriptor_template(cout=2), records)

    def test_ssn_fold_contract_and_int64_overflow(self) -> None:
        self.assertEqual(abi.ssn_fold_offset(7, -3, 5), -8)
        self.assertEqual(
            abi.ssn_fold_offset(-(1 << 63), 1, 1),
            -(1 << 63) + 1,
        )
        with self.assertRaisesRegex(abi.AbiError, "INT64"):
            abi.ssn_fold_offset((1 << 63) - 1, 1, 1)


class NumericContractTest(unittest.TestCase):
    def test_signed_rne_known_answers(self) -> None:
        for kat in abi.NUMERIC_OUTPUT_KAT["signed_rne"]:
            with self.subTest(kat=kat["name"]):
                self.assertEqual(
                    abi.signed_rne(kat["numerator"], kat["shift"]),
                    kat["result"],
                )

    def test_operator_output_known_answers(self) -> None:
        kat = abi.NUMERIC_OUTPUT_KAT
        ordinary = kat["ordinary"]
        self.assertEqual(
            abi.ordinary_requantize(
                ordinary["mac_sum"], ordinary["bias"], ordinary["multiplier"],
                ordinary["shift"], ordinary["relu"],
            ),
            ordinary["result"],
        )
        saturation = kat["ordinary_saturation"]
        self.assertEqual(
            abi.ordinary_requantize(
                saturation["mac_sum"], saturation["bias"],
                saturation["multiplier"], saturation["shift"],
                saturation["relu"],
            ),
            saturation["result"],
        )

        for item in kat["ssn_group"]:
            self.assertEqual(abi.ssn_group_index(item["h"], item["hout"]),
                             item["group"])
        ssn = kat["ssn"]
        self.assertEqual(
            abi.ssn_requantize(
                ssn["mac_sum"], ssn["multiplier"], ssn["offset_prime"],
                ssn["shift"], ssn["relu"],
            ),
            ssn["result"],
        )

        residual = kat["resadd"]
        self.assertEqual(
            abi.resadd_common_numerator(
                residual["inputs"], residual["multipliers"], residual["shifts"],
            ),
            (residual["common_shift"], residual["numerator"]),
        )
        self.assertEqual(
            abi.resadd_requantize(
                residual["inputs"], residual["multipliers"], residual["shifts"],
                residual["relu"],
            ),
            residual["result"],
        )

        pool = kat["pool_no_double_divide"]
        self.assertEqual(
            abi.pool_requantize(
                pool["sum"], pool["multiplier"], pool["shift"],
                pool["divisor"], pool["relu"],
            ),
            pool["result"],
        )
        # Divisor is audit metadata: changing it never performs a second divide.
        self.assertEqual(
            abi.pool_requantize(pool["sum"], pool["multiplier"],
                                pool["shift"], 1, pool["relu"]),
            pool["result"],
        )

        for item in kat["lut_address"]:
            self.assertEqual(abi.lut_address_a8(item["input"]), item["address"])
        temporal = kat["temporal_lut"]
        lut = bytearray(256)
        lut[temporal["address"]] = temporal["lut_output"] & 0xFF
        pre_lut = abi.ordinary_requantize(
            temporal["mac_sum"], temporal["bias"], temporal["multiplier"],
            temporal["shift"], False,
        )
        self.assertEqual(pre_lut, temporal["pre_lut"])
        self.assertEqual(
            abi.temporal_lut_output(
                temporal["mac_sum"], temporal["bias"], temporal["multiplier"],
                temporal["shift"], lut,
            ),
            temporal["lut_output"],
        )
        self.assertEqual(abi.copy_a8(kat["copy"]["input"]),
                         kat["copy"]["result"])

    def test_numeric_overflow_and_range_rejection(self) -> None:
        with self.assertRaisesRegex(abi.AbiError, "runtime wrap is forbidden"):
            abi.signed_rne(1 << 63, 0)
        with self.assertRaisesRegex(abi.AbiError, "biased accumulator"):
            abi.ordinary_requantize((1 << 31) - 1, 1, 1, 0)
        with self.assertRaisesRegex(abi.AbiError, "aligned numerator"):
            abi.resadd_requantize(
                [127, 127], [(1 << 31) - 1, (1 << 31) - 1], [0, 63],
            )
        with self.assertRaisesRegex(abi.AbiError, "pool multiplier"):
            abi.pool_requantize(1, -1, 0, 1)


class CrossLanguageLayoutTest(unittest.TestCase):
    def test_c_and_sv_publish_critical_layout_constants(self) -> None:
        c_text = (ROOT / "generated" / "abi2" / "kws_npu_abi2.h").read_text()
        sv_text = (ROOT / "generated" / "abi2" / "kws_npu_abi2_pkg.sv").read_text()
        expected = {
            "DESC_SRC_BASE_SHIFT": 0,
            "DESC_DST_BASE_SHIFT": 13,
            "DESC_PARAM_BASE_SHIFT": 13,
            "PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB": 22,
            "PARAM_SSN_CG_OFFSET_LSB": 32,
        }
        for name, value in expected.items():
            self.assertRegex(c_text, rf"KWS_NPU_{re.escape(name)}\s+{value}u")
            self.assertRegex(sv_text, rf"\b{re.escape(name)}\s*=\s*{value};")
        self.assertIn("KWS_NPU_PARAMETER_BANK_SECTION_BYTES 8192u", c_text)
        self.assertIn("PARAMETER_BANK_SECTION_BYTES = 8192;", sv_text)
        self.assertIn("KWS_NPU_DESCRIPTOR_COUNT_MAX 96u", c_text)
        self.assertIn("KWS_NPU_PRODUCTION_DESCRIPTOR_COUNT 69u", c_text)
        self.assertIn("DESCRIPTOR_COUNT_MAX = 96;", sv_text)
        self.assertIn("PRODUCTION_DESCRIPTOR_COUNT = 69;", sv_text)
        self.assertIn("KWS_NPU_IMAGE_MAGIC_LE UINT64_C(0x003255504e53574b)", c_text)
        self.assertIn("IMAGE_MAGIC_LE = 64'h003255504e53574b;", sv_text)
        self.assertIn("KWS_NPU_HEADER_CRC32_CHECK UINT32_C(0xcbf43926)", c_text)
        self.assertIn("HEADER_CRC32_CHECK = 32'hcbf43926;", sv_text)
        self.assertIn("KWS_NPU_PARAMETER_TYPE_LSB 124u", c_text)
        self.assertIn("PARAMETER_TYPE_LSB = 124;", sv_text)
        self.assertIn("KWS_NPU_PARAMETER_RECORD_VERSION 0u", c_text)
        self.assertIn("PARAMETER_RECORD_VERSION = 4'h0;", sv_text)
        self.assertIn("KWS_NPU_SSN_GROUP_COUNT 5u", c_text)
        self.assertIn("SSN_GROUP_COUNT = 5;", sv_text)
        self.assertIn("KWS_NPU_INPUT_ELEMENTS 4040u", c_text)
        self.assertIn("KWS_NPU_OUTPUT_ELEMENTS 12u", c_text)
        self.assertIn("INPUT_ELEMENTS = 4040;", sv_text)
        self.assertIn("OUTPUT_ELEMENTS = 12;", sv_text)
        self.assertIn("KWS_NPU_DESC_CIN_MIN 1u", c_text)
        self.assertIn("KWS_NPU_DESC_CIN_MAX 32u", c_text)
        self.assertIn("KWS_NPU_DESC_WIDTH_MAX 101u", c_text)
        self.assertIn("DESC_CIN_MIN = 1;", sv_text)
        self.assertIn("DESC_CIN_MAX = 32;", sv_text)
        self.assertIn("DESC_WIDTH_MAX = 101;", sv_text)
        self.assertIn("DESC_FUSE_BN_REQUIRED_VALUE = 0;", sv_text)
        self.assertIn("DESC_STRIDE_W_2_REQUIRED_VALUE = 0;", sv_text)
        self.assertIn("KWS_NPU_PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE 2u", c_text)
        self.assertIn("KWS_NPU_PARAM_AFFINE_OC_MULTIPLIER_MIN 0u", c_text)
        self.assertIn("KWS_NPU_PARAM_SCALE_DIVISOR_MIN 1u", c_text)
        self.assertIn("KWS_NPU_PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF 256u", c_text)
        self.assertIn("PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE = 2;", sv_text)
        self.assertIn("PARAM_AFFINE_OC_MULTIPLIER_MIN = 0;", sv_text)
        self.assertIn("PARAM_SCALE_DIVISOR_MIN = 1;", sv_text)
        self.assertIn("PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF = 256;", sv_text)
        self.assertIn("KWS_NPU_WEIGHT_LAYOUT_DENSE_OHWI = 0x0u", c_text)
        self.assertIn("KWS_NPU_WEIGHT_LAYOUT_DEPTHWISE_HWC = 0x1u", c_text)
        self.assertIn("ABI2_WEIGHT_LAYOUT_DENSE_OHWI = 2'h0", sv_text)
        self.assertIn("ABI2_WEIGHT_LAYOUT_DEPTHWISE_HWC = 2'h1", sv_text)
        self.assertIn("KWS_NPU_OUTPUT_MATH_VERSION 1u", c_text)
        self.assertIn("OUTPUT_MATH_VERSION = 1;", sv_text)
        self.assertIn("KWS_NPU_RNE_SHIFT_MAX 63u", c_text)
        self.assertIn("RNE_SHIFT_MAX = 63;", sv_text)
        self.assertIn("KWS_NPU_POOL_RUNTIME_DIVIDE_COUNT 0u", c_text)
        self.assertIn("POOL_RUNTIME_DIVIDE_COUNT = 0;", sv_text)
        self.assertIn("KWS_NPU_LUT_ADDRESS_BIAS 128u", c_text)
        self.assertIn("LUT_ADDRESS_BIAS = 128;", sv_text)
        self.assertIn("KWS_NPU_RNE_KAT_NEG_HALF_ODD_RESULT (-INT64_C(4))", c_text)
        self.assertIn("RNE_KAT_NEG_HALF_ODD_RESULT = -64'sd4;", sv_text)
        self.assertEqual(abi.OUTPUT_MATH_VERSION, 1)
        self.assertEqual(abi.POOL_RUNTIME_DIVIDE_COUNT, 0)
        self.assertEqual(abi.SSN_GROUP_COUNT, 5)
        self.assertEqual(abi.INPUT_ELEMENTS, 4040)
        self.assertEqual(abi.OUTPUT_ELEMENTS, 12)
        self.assertEqual(abi.DESC_CIN_MIN, 1)
        self.assertEqual(abi.DESC_CIN_MAX, 32)
        self.assertEqual(abi.DESC_WIDTH_MAX, 101)
        self.assertEqual(abi.PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE, 2)
        self.assertEqual(abi.PARAM_AFFINE_OC_MULTIPLIER_MIN, 0)
        self.assertEqual(abi.PARAM_SCALE_DIVISOR_MIN, 1)
        self.assertEqual(abi.PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF, 256)
        self.assertEqual(abi.DENSE_WEIGHT_LAYOUT, 0)
        self.assertEqual(abi.DEPTHWISE_WEIGHT_LAYOUT, 1)
        self.assertIn("kws_npu_abi2_weight_row", c_text)
        self.assertIn("function automatic logic [8:0] weight_row", sv_text)
        for index, kat in enumerate(abi.WEIGHT_MAPPING_KAT):
            self.assertIn(f"KWS_NPU_WEIGHT_KAT{index}_ROW {kat['row']}u", c_text)
            self.assertIn(f"WEIGHT_KAT{index}_ROW = 9'd{kat['row']};", sv_text)

    def test_c_header_compiles_when_gcc_is_available(self) -> None:
        gcc = shutil.which("gcc")
        if gcc is None:
            self.skipTest("gcc is not installed")
        source = r'''
#include "kws_npu_abi2.h"
int main(void) {
  struct kws_npu_abi2_descriptor d = {{0}};
  if (kws_npu_abi2_desc_field(
      &d, KWS_NPU_DESC_OPCODE_WORD, KWS_NPU_DESC_OPCODE_MASK,
      KWS_NPU_DESC_OPCODE_SHIFT) != 0u) return 1;
  if (kws_npu_abi2_parameter_bank(3u) != 3u) return 2;
  if (!kws_npu_abi2_op_header_range_valid(3u, 160u)) return 3;
  if (kws_npu_abi2_op_header_range_valid(2047u, 1u)) return 4;
  if (!kws_npu_abi2_weight_base_valid(16u, KWS_NPU_OPCODE_PWCONV)) return 5;
  if (kws_npu_abi2_weight_base_valid(4u, KWS_NPU_OPCODE_PWCONV)) return 6;
  if (kws_npu_abi2_weight_row(KWS_NPU_WEIGHT_KAT5_ADDRESS) != KWS_NPU_WEIGHT_KAT5_ROW) return 7;
  if (kws_npu_abi2_weight_bank(KWS_NPU_WEIGHT_KAT5_ADDRESS) != KWS_NPU_WEIGHT_KAT5_BANK) return 8;
  if (kws_npu_abi2_weight_byte(KWS_NPU_WEIGHT_KAT5_ADDRESS) != KWS_NPU_WEIGHT_KAT5_BYTE) return 9;
  if (KWS_NPU_SSN_GROUP_COUNT != 5u) return 10;
  if (KWS_NPU_DENSE_WEIGHT_LAYOUT_ID != KWS_NPU_WEIGHT_LAYOUT_DENSE_OHWI) return 11;
  if (KWS_NPU_DEPTHWISE_WEIGHT_LAYOUT_ID != KWS_NPU_WEIGHT_LAYOUT_DEPTHWISE_HWC) return 12;
  if (KWS_NPU_OUTPUT_MATH_VERSION != 1u) return 13;
  if (KWS_NPU_RNE_SHIFT_MAX != 63u) return 14;
  if (KWS_NPU_POOL_RUNTIME_DIVIDE_COUNT != 0u) return 15;
  if (KWS_NPU_LUT_ADDRESS_BIAS != 128u) return 16;
  if (KWS_NPU_RNE_KAT_POS_HALF_ODD_RESULT != INT64_C(4)) return 17;
  if (KWS_NPU_RNE_KAT_NEG_HALF_ODD_RESULT != -INT64_C(4)) return 18;
  return 0;
}
'''
        # Avoid tempfile.TemporaryDirectory here: its Windows ACL hardening can
        # conflict with managed runners even when the parent is writable.
        source_path = ROOT / "tmp" / "abi2_header_smoke.c"
        executable_path = ROOT / "tmp" / "abi2_header_smoke.exe"
        try:
            source_path.write_text(source, encoding="utf-8")
            result = subprocess.run(
                [gcc, "-std=c11", "-Wall", "-Wextra", "-Werror",
                 "-I", str(ROOT / "generated" / "abi2"), str(source_path),
                 "-o", str(executable_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            run = subprocess.run(
                [str(executable_path)], capture_output=True, text=True, check=False,
            )
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        finally:
            source_path.unlink(missing_ok=True)
            executable_path.unlink(missing_ok=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
