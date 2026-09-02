#!/usr/bin/env python3
"""Tests for the generic ABI-2 banked image packer."""

from __future__ import annotations

import copy
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import shutil
import unittest
import uuid

try:
    import gen_npu_image_v2 as packer
except ModuleNotFoundError:  # Support ``python -m unittest tools.test_...``.
    from tools import gen_npu_image_v2 as packer


abi = packer.abi


def copy_descriptor(
    *, last: bool = False, param_base: int = abi.OP_HEADER_INDEX_MOD4
) -> bytes:
    return abi.pack_descriptor(
        {
            "opcode": "COPY",
            "engine": "NFU",
            "last": last,
            "phase_barrier": False,
            "swap_on_done": False,
            "has_shortcut": False,
            "fuse_bias": False,
            "fuse_bn": False,
            "fuse_ssn": False,
            "fuse_relu": False,
            "fuse_silu": False,
            "dilation_log2": 0,
            "pad_mode": "VALID",
            "stride_h_2": False,
            "stride_w_2": False,
            "kernel_h_code": "K1",
            "kernel_w_code": "K1",
            "cin": 1,
            "cout": 1,
            "hin": 1,
            "hout": 1,
            "width": 1,
            "src_base": 0,
            "dst_base": 0,
            "src_sel": "ACT_SRC",
            "dst_sel": "ACT_DST",
            "aux_sel": "ACT_SRC",
            "weight_base": 0,
            "param_base": param_base,
        }
    )


def parameter_prefix(*, output_channels: int = 1) -> bytes:
    header = abi.pack_parameter_record(
        "OP_HEADER",
        body_count=0,
        lut_id=0,
        branch_count_m1=0,
        output_channels=output_channels,
        group_count=0,
    )
    return bytes(abi.OP_HEADER_INDEX_MOD4 * abi.PARAMETER_RECORD_BYTES) + header


def build_fixture(*, count: int = 69, weights: bytes = b"") -> packer.PackedImage:
    descriptors = b"".join(copy_descriptor(last=index == count - 1) for index in range(count))
    return packer.build_image(
        descriptor_bytes=descriptors,
        logical_weight_bytes=weights,
        global_parameter_record_bytes=parameter_prefix(),
        lut_used_prefix=b"",
        model_metadata={"fixture": True, "name": "synthetic-69"},
        model_id=0x12345678,
        program_id=0x69,
    )


def resign_sidecar(
    result: packer.PackedImage, manifest: dict[str, object]
) -> tuple[bytes, bytes]:
    """Re-hash a forged sidecar and rebuild the image header CRC."""

    manifest_bytes = abi.canonical_json_bytes(manifest)
    old_header = abi.unpack_image_header(result.image_bytes[:abi.IMAGE_HEADER_BYTES])
    forged = bytearray(result.image_bytes)
    forged[:abi.IMAGE_HEADER_BYTES] = abi.pack_image_header(
        model_id=old_header["model_id"],
        program_id=old_header["program_id"],
        descriptor_count=old_header["descriptor_count"],
        section_count=old_header["section_count"],
        total_bytes=old_header["total_bytes"],
        manifest_hash128=abi.manifest_hash128(manifest_bytes),
        flags=old_header["flags"],
    )
    return bytes(forged), manifest_bytes


class MappingTests(unittest.TestCase):
    def test_weight_mapping_known_answers_and_zero_tail(self) -> None:
        logical = bytes(range(1, 33))
        result = packer.pack_weight_banks(logical)
        self.assertEqual(len(result.payloads), 4)
        self.assertEqual(result.used_bytes, (8, 8, 8, 8))
        self.assertEqual(result.payloads[0][:8], bytes((1, 2, 3, 4, 17, 18, 19, 20)))
        self.assertEqual(result.payloads[1][:8], bytes((5, 6, 7, 8, 21, 22, 23, 24)))
        self.assertEqual(result.payloads[2][:8], bytes((9, 10, 11, 12, 25, 26, 27, 28)))
        self.assertEqual(result.payloads[3][:8], bytes((13, 14, 15, 16, 29, 30, 31, 32)))
        for payload, used in zip(result.payloads, result.used_bytes):
            self.assertEqual(len(payload), abi.WEIGHT_BANK_SECTION_BYTES)
            self.assertFalse(any(payload[used:]))

    def test_weight_boundaries_and_minus_128_rejection(self) -> None:
        full = packer.pack_weight_banks(bytes([127]) * abi.WEIGHT_BYTES)
        self.assertEqual(full.used_bytes, (abi.WEIGHT_BANK_SECTION_BYTES,) * 4)
        with self.assertRaisesRegex(packer.ImagePackerError, "capacity"):
            packer.pack_weight_banks(bytes(abi.WEIGHT_BYTES + 1))
        with self.assertRaisesRegex(packer.ImagePackerError, "-128"):
            packer.pack_weight_banks(b"\x01\x80")

    def test_parameter_interleave_and_capacity(self) -> None:
        records = b"".join(
            bytes([index + 1]) * abi.PARAMETER_RECORD_BYTES for index in range(5)
        )
        result = packer.pack_parameter_banks(records)
        self.assertEqual(result.used_bytes, (32, 16, 16, 16))
        self.assertEqual(result.payloads[0][:32], bytes([1]) * 16 + bytes([5]) * 16)
        self.assertEqual(result.payloads[1][:16], bytes([2]) * 16)
        for payload, used in zip(result.payloads, result.used_bytes):
            self.assertEqual(len(payload), abi.PARAMETER_BANK_SECTION_BYTES)
            self.assertFalse(any(payload[used:]))
        with self.assertRaisesRegex(packer.ImagePackerError, "whole number"):
            packer.pack_parameter_banks(b"\0")
        with self.assertRaisesRegex(packer.ImagePackerError, "capacity"):
            packer.pack_parameter_banks(
                bytes((abi.PARAMETER_RECORD_COUNT + 1) * abi.PARAMETER_RECORD_BYTES)
            )

    def test_lut_boundary_and_padding(self) -> None:
        prefix = bytes(range(256))
        payload, used = packer.pack_lut_backing(prefix)
        self.assertEqual(payload[:used], prefix)
        self.assertEqual(len(payload), abi.LUT_BACKING_SECTION_BYTES)
        self.assertFalse(any(payload[used:]))
        with self.assertRaisesRegex(packer.ImagePackerError, "capacity"):
            packer.pack_lut_backing(bytes(abi.LUT_BACKING_SECTION_BYTES + 1))
        with self.assertRaisesRegex(packer.ImagePackerError, "multiple"):
            packer.pack_lut_backing(b"\0")


class ImageTests(unittest.TestCase):
    def test_69_descriptor_image_round_trip_and_parameter_programs(self) -> None:
        result = build_fixture()
        validated = packer.validate_image(
            result.image_bytes, manifest_bytes=result.manifest_bytes
        )
        self.assertEqual(validated["header"]["descriptor_count"], 69)
        self.assertEqual(len(validated["sections"]), 11)
        self.assertEqual(result.manifest["abi_schema_sha256"], abi.SCHEMA_SHA256)

        records = [
            parameter_prefix()[offset:offset + abi.PARAMETER_RECORD_BYTES]
            for offset in range(0, len(parameter_prefix()), abi.PARAMETER_RECORD_BYTES)
        ]
        for index in range(69):
            start = index * abi.DESCRIPTOR_BYTES
            abi.validate_parameter_program(
                result.sections[0].payload[start:start + abi.DESCRIPTOR_BYTES], records
            )

    def test_section_alignment_capacities_and_zero_padding(self) -> None:
        result = build_fixture(weights=bytes(range(1, 18)))
        table_end = abi.IMAGE_HEADER_BYTES + len(result.sections) * abi.SECTION_ENTRY_BYTES
        cursor = table_end
        exact_names = {
            name for name, code in abi.SECTION_TYPES.items() if code in abi.SECTION_EXACT_BYTES
        }
        for section in result.sections:
            self.assertEqual(section.offset % abi.IMAGE_HEADER_BYTES, 0)
            self.assertFalse(any(result.image_bytes[cursor:section.offset]))
            if section.name in exact_names:
                self.assertEqual(section.length, abi.SECTION_EXACT_BYTES[section.section_type])
                self.assertFalse(any(section.payload[section.used_bytes:]))
            cursor = section.offset + section.length
        self.assertEqual(cursor, len(result.image_bytes))

    def test_descriptor_and_alignment_boundaries(self) -> None:
        with self.assertRaisesRegex(packer.ImagePackerError, "one or more"):
            packer.build_image(
                descriptor_bytes=b"",
                logical_weight_bytes=b"",
                global_parameter_record_bytes=parameter_prefix(),
                lut_used_prefix=b"",
                model_metadata={"fixture": True},
                model_id=1,
                program_id=2,
            )
        too_many = b"".join(
            copy_descriptor(last=index == abi.DESC_COUNT_MAX)
            for index in range(abi.DESC_COUNT_MAX + 1)
        )
        with self.assertRaisesRegex(packer.ImagePackerError, "maximum"):
            packer.build_image(
                descriptor_bytes=too_many,
                logical_weight_bytes=b"",
                global_parameter_record_bytes=parameter_prefix(),
                lut_used_prefix=b"",
                model_metadata={"fixture": True},
                model_id=1,
                program_id=2,
            )
        with self.assertRaisesRegex(packer.ImagePackerError, "power of two"):
            packer.build_image(
                descriptor_bytes=copy_descriptor(last=True),
                logical_weight_bytes=b"",
                global_parameter_record_bytes=parameter_prefix(),
                lut_used_prefix=b"",
                model_metadata={"fixture": True},
                model_id=1,
                program_id=2,
                section_alignment=48,
            )

    def test_build_is_deterministic_and_metadata_is_canonical(self) -> None:
        first = build_fixture()
        second = build_fixture()
        self.assertEqual(first.image_bytes, second.image_bytes)
        self.assertEqual(first.manifest_bytes, second.manifest_bytes)
        metadata = next(section for section in first.sections if section.name == "MODEL_METADATA")
        self.assertEqual(metadata.payload, abi.canonical_json_bytes({"fixture": True, "name": "synthetic-69"}))
        self.assertEqual(first.manifest_bytes, abi.canonical_json_bytes(first.manifest))

    def test_invalid_parameter_program_is_rejected(self) -> None:
        with self.assertRaisesRegex(packer.ImagePackerError, "output_channels"):
            packer.build_image(
                descriptor_bytes=copy_descriptor(last=True),
                logical_weight_bytes=b"",
                global_parameter_record_bytes=parameter_prefix(output_channels=2),
                lut_used_prefix=b"",
                model_metadata=b"raw-metadata",
                model_id=1,
                program_id=2,
            )

    def test_payload_corruption_is_rejected(self) -> None:
        result = build_fixture()
        corrupt = bytearray(result.image_bytes)
        metadata = next(section for section in result.sections if section.name == "MODEL_METADATA")
        corrupt[metadata.offset] ^= 1
        with self.assertRaisesRegex(abi.AbiError, "SHA-256"):
            packer.validate_image(corrupt, manifest_bytes=result.manifest_bytes)

    def test_sidecar_corruption_is_rejected(self) -> None:
        result = build_fixture()
        manifest = dict(result.manifest)
        manifest["program_id"] += 1
        corrupt_manifest = abi.canonical_json_bytes(manifest)
        with self.assertRaisesRegex(abi.AbiError, "manifest_hash128"):
            packer.validate_image(result.image_bytes, manifest_bytes=corrupt_manifest)

    def test_resigned_sidecar_cannot_forge_image_abi_version(self) -> None:
        result = build_fixture()
        manifest = copy.deepcopy(result.manifest)
        manifest["image_abi_major"] = 999
        image, manifest_bytes = resign_sidecar(result, manifest)
        abi.validate_image(image, manifest_bytes=manifest_bytes)
        with self.assertRaisesRegex(packer.ImagePackerError, "image_abi_major"):
            packer.validate_image(image, manifest_bytes=manifest_bytes)

    def test_resigned_sidecar_cannot_zero_nonfull_used_lengths(self) -> None:
        result = build_fixture()
        manifest = copy.deepcopy(result.manifest)
        for name in ("DESCRIPTOR", "MODEL_METADATA"):
            manifest["section_used_bytes"][name] = 0
            next(section for section in manifest["sections"] if section["name"] == name)[
                "used_bytes"
            ] = 0
        image, manifest_bytes = resign_sidecar(result, manifest)
        abi.validate_image(image, manifest_bytes=manifest_bytes)
        with self.assertRaisesRegex(packer.ImagePackerError, "non-full-capacity"):
            packer.validate_image(image, manifest_bytes=manifest_bytes)

    def test_resigned_sidecar_cannot_shorten_nonzero_logical_weights(self) -> None:
        result = build_fixture(weights=b"\x01\x02\x03\x04")
        manifest = copy.deepcopy(result.manifest)
        manifest["logical_used_bytes"]["weights"] = 1
        image, manifest_bytes = resign_sidecar(result, manifest)
        abi.validate_image(image, manifest_bytes=manifest_bytes)
        with self.assertRaisesRegex(packer.ImagePackerError, "nonzero padding"):
            packer.validate_image(image, manifest_bytes=manifest_bytes)


class CliTests(unittest.TestCase):
    def setUp(self) -> None:
        base = Path(__file__).resolve().parents[1] / "tmp"
        base.mkdir(exist_ok=True)
        while True:
            self.root = base / f"gen_npu_image_v2_test_{uuid.uuid4().hex}"
            try:
                self.root.mkdir()
                break
            except FileExistsError:
                continue

    def tearDown(self) -> None:
        shutil.rmtree(self.root)

    def test_cli_writes_named_outputs_and_refuses_implicit_overwrite(self) -> None:
        descriptor_path = self.root / "descriptors.bin"
        weight_path = self.root / "weights.bin"
        parameter_path = self.root / "parameters.bin"
        lut_path = self.root / "lut.bin"
        metadata_path = self.root / "metadata.json"
        output_dir = self.root / "out"
        descriptor_path.write_bytes(copy_descriptor(last=True))
        weight_path.write_bytes(b"")
        parameter_path.write_bytes(parameter_prefix())
        lut_path.write_bytes(b"")
        metadata_path.write_text('{"fixture": true}', encoding="utf-8")
        argv = [
            "--descriptors", str(descriptor_path),
            "--weights", str(weight_path),
            "--parameters", str(parameter_path),
            "--lut", str(lut_path),
            "--metadata-json", str(metadata_path),
            "--model-id", "0x1",
            "--program-id", "2",
            "--out-dir", str(output_dir),
        ]
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(packer.main(argv), 0)
        self.assertIn("PASS", output.getvalue())
        image = (output_dir / packer.IMAGE_FILENAME).read_bytes()
        manifest = (output_dir / packer.MANIFEST_FILENAME).read_bytes()
        packer.validate_image(image, manifest_bytes=manifest)
        self.assertEqual(json.loads(manifest)["descriptor_count"], 1)
        errors = io.StringIO()
        with redirect_stderr(errors):
            self.assertEqual(packer.main(argv), 2)
        self.assertIn("refusing to overwrite", errors.getvalue())
        with redirect_stdout(io.StringIO()):
            self.assertEqual(packer.main([*argv, "--force"]), 0)
        self.assertFalse(any(output_dir.glob(".*.tmp")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
