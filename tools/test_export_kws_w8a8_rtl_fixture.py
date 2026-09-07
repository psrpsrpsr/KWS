#!/usr/bin/env python3
"""Tests for the authenticated ABI2/W8A8 RTL fixture exporter."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import shutil
import sys
import unittest
import uuid


ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import export_kws_w8a8_rtl_fixture as exporter


REAL_IMAGE = ROOT / "build" / "w8a8_program" / "model_image.bin"
REAL_MANIFEST = ROOT / "build" / "w8a8_program" / "manifest.json"
REAL_GOLDEN = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1\golden"
)
REAL_AVAILABLE = (
    REAL_IMAGE.is_file()
    and REAL_MANIFEST.is_file()
    and (REAL_GOLDEN / "manifest.json").is_file()
)

IMAGE_SHA256 = "0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f"
IMAGE_MANIFEST_SHA256 = "70bc8105849feec8d37a8095ea33039d92dae5ef0717287762e2c56a5c0a9cab"
GOLDEN_BUNDLE_SHA256 = "0259f5964d693d363f9f8d2192cb676f25a5ff4cf8c52967088fc6545e22653c"
FIXTURE_SAMPLE0_SHA256 = "098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22"


def _workspace_temp(name: str) -> Path:
    """Create a unique workspace-ACL directory for managed Windows runners."""

    base = ROOT / "tmp"
    base.mkdir(exist_ok=True)
    while True:
        result = base / f"{name}_{uuid.uuid4().hex}"
        try:
            result.mkdir()
            return result
        except FileExistsError:
            continue


class EncodingUnitTests(unittest.TestCase):
    def test_mem_words_are_printed_as_little_endian_values(self) -> None:
        self.assertEqual(
            exporter._mem_bytes(bytes.fromhex("01020304a0b0c0d0"), 4),
            b"04030201\nd0c0b0a0\n",
        )
        self.assertEqual(exporter._mem_bytes(bytes((0x80, 0xFF, 0x7F)), 1), b"80\nff\n7f\n")

    def test_nchw_sample_is_flattened_w_h_c_with_c_fastest(self) -> None:
        # Two samples, C=2, H=2, W=3.  Sample 1 is C0=10..15, C1=20..25.
        payload = bytes(range(12)) + bytes((10, 11, 12, 13, 14, 15, 20, 21, 22, 23, 24, 25))
        whc, shape_nchw, shape_whc = exporter._nchw_sample_to_whc(
            payload, (2, 2, 2, 3), 1
        )
        self.assertEqual(shape_nchw, (1, 2, 2, 3))
        self.assertEqual(shape_whc, (3, 2, 2))
        self.assertEqual(
            whc,
            bytes((10, 20, 13, 23, 11, 21, 14, 24, 12, 22, 15, 25)),
        )

    def test_publish_refuses_overwrite_and_check_is_read_only(self) -> None:
        fixture = exporter.Fixture(
            files={"one.mem": b"01\n", "two.json": b"{}\n"},
            manifest={},
            manifest_sha256=hashlib.sha256(b"{}\n").hexdigest(),
        )
        root = _workspace_temp("w8a8_fixture_publish")
        try:
            exporter.publish_fixture(fixture, root)
            exporter.publish_fixture(fixture, root, check=True)
            with self.assertRaisesRegex(exporter.FixtureExportError, "refusing to overwrite"):
                exporter.publish_fixture(fixture, root)
            (root / "one.mem").write_bytes(b"02\n")
            with self.assertRaisesRegex(exporter.FixtureExportError, "byte mismatch"):
                exporter.publish_fixture(fixture, root, check=True)
            exporter.publish_fixture(fixture, root, force=True)
            exporter.publish_fixture(fixture, root, check=True)
        finally:
            shutil.rmtree(root)


@unittest.skipUnless(REAL_AVAILABLE, "local signed W8A8 program/golden bundle are unavailable")
class RealFixtureIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.fixture = exporter.build_fixture(
            REAL_IMAGE, REAL_MANIFEST, REAL_GOLDEN, sample_index=0
        )
        cls.manifest = cls.fixture.manifest

    def test_source_hashes_and_fixture_hash_are_frozen(self) -> None:
        sources = self.manifest["sources"]
        self.assertEqual(sources["model_image"]["sha256"], IMAGE_SHA256)
        self.assertEqual(sources["image_manifest"]["sha256"], IMAGE_MANIFEST_SHA256)
        self.assertEqual(
            sources["golden_bundle"]["bundle_sha256"], GOLDEN_BUNDLE_SHA256
        )
        self.assertEqual(self.fixture.manifest_sha256, FIXTURE_SAMPLE0_SHA256)
        self.assertEqual(
            hashlib.sha256(self.fixture.files[exporter.FIXTURE_MANIFEST]).hexdigest(),
            FIXTURE_SAMPLE0_SHA256,
        )

    def test_exact_69_post_and_12_pre_lut_map_covers_all_81_nodes(self) -> None:
        post = json.loads(self.fixture.files[exporter.POST_INDEX])
        pre = json.loads(self.fixture.files[exporter.PRE_LUT_INDEX])
        self.assertEqual(post["count"], 69)
        self.assertEqual(pre["count"], 12)
        self.assertEqual(post["total_elements"], 418_588)
        self.assertEqual(pre["total_elements"], 18_584)
        pre_by_descriptor = {
            entry["descriptor_index"]: entry for entry in pre["entries"]
        }
        flattened: list[int] = []
        for entry in post["entries"]:
            descriptor_index = entry["descriptor_index"]
            if descriptor_index in pre_by_descriptor:
                flattened.append(pre_by_descriptor[descriptor_index]["graph_node_index"])
            flattened.append(entry["graph_node_index"])
        self.assertEqual(flattened, list(range(81)))
        self.assertTrue(
            all(
                entry["offset_elements"] == entry["offset_bytes"]
                for entry in post["entries"] + pre["entries"]
            )
        )

    def test_memory_depths_and_whc_input_are_rtl_ready(self) -> None:
        files = self.fixture.files
        self.assertEqual(len(files[exporter.DESCRIPTOR_MEM].splitlines()), 69)
        for filename in exporter.WEIGHT_MEMS:
            self.assertEqual(len(files[filename].splitlines()), 512)
            self.assertTrue(all(len(line) == 8 for line in files[filename].splitlines()))
        for filename in exporter.PARAMETER_MEMS:
            self.assertEqual(len(files[filename].splitlines()), 512)
            self.assertTrue(all(len(line) == 32 for line in files[filename].splitlines()))
        self.assertEqual(len(files[exporter.LUT_MEM].splitlines()), 3072)
        self.assertEqual(len(files[exporter.INPUT_MEM].splitlines()), 4040)
        self.assertEqual(self.manifest["input"]["source_shape_nchw"], [1, 1, 40, 101])
        self.assertEqual(self.manifest["input"]["export_shape_whc"], [101, 40, 1])
        self.assertEqual(
            self.manifest["layout_contract"]["fastest_to_slowest"], ["C", "H", "W"]
        )

    def test_export_then_check_is_byte_deterministic(self) -> None:
        root = _workspace_temp("w8a8_fixture_real")
        try:
            output = root / "fixture"
            exporter.publish_fixture(self.fixture, output)
            exporter.publish_fixture(self.fixture, output, check=True)
            reloaded = {
                path.name: path.read_bytes() for path in output.iterdir() if path.is_file()
            }
            self.assertEqual(reloaded, self.fixture.files)
        finally:
            shutil.rmtree(root)


if __name__ == "__main__":
    unittest.main()
