#!/usr/bin/env python3
"""Tests for the compact ABI2 compile-once/run-many logits fixture."""

from __future__ import annotations

import hashlib
from pathlib import Path
import shutil
import sys
import unittest
import uuid


ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import export_kws_w8a8_logits_fixture as exporter


REAL_IMAGE = ROOT / "build" / "w8a8_program" / "model_image.bin"
REAL_MANIFEST = ROOT / "build" / "w8a8_program" / "manifest.json"
REAL_GOLDEN = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1\golden"
)
REAL_REFERENCE_ROOT = Path(r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main")
REAL_QAT_CHECKPOINT = REAL_REFERENCE_ROOT / "checkpoints/hw_qat_w8a8/best.pth"
REAL_SOURCE_CHECKPOINT = REAL_REFERENCE_ROOT / "bcresnet_v1_tau1.0_best_1118.pth"
REAL_DATA_ROOT = REAL_REFERENCE_ROOT / "data/speech_commands_v0.01/test_12class"
REAL_AVAILABLE = (
    REAL_IMAGE.is_file()
    and REAL_MANIFEST.is_file()
    and (REAL_GOLDEN / "manifest.json").is_file()
)
REAL_AUDIO_AVAILABLE = (
    REAL_IMAGE.is_file()
    and REAL_MANIFEST.is_file()
    and REAL_QAT_CHECKPOINT.is_file()
    and REAL_SOURCE_CHECKPOINT.is_file()
    and REAL_DATA_ROOT.is_dir()
)


def _workspace_temp(name: str) -> Path:
    base = ROOT / "tmp"
    base.mkdir(exist_ok=True)
    while True:
        result = base / f"{name}_{uuid.uuid4().hex}"
        try:
            result.mkdir()
            return result
        except FileExistsError:
            continue


class CompactEncodingUnitTests(unittest.TestCase):
    def test_argmax_is_signed_and_uses_lowest_tie(self) -> None:
        self.assertEqual(exporter._argmax_signed(bytes((0xFF, 0x7F) + (0,) * 10)), 1)
        self.assertEqual(exporter._argmax_signed(bytes((4, 9, 9) + (0,) * 9)), 1)
        with self.assertRaisesRegex(exporter.FixtureExportError, "not 12 bytes"):
            exporter._argmax_signed(bytes(11))

    def test_sample_range_validation_is_fail_closed(self) -> None:
        with self.assertRaisesRegex(exporter.FixtureExportError, "sample_count"):
            exporter.build_fixture(
                "missing.bin",
                "missing.json",
                sample_start=0,
                sample_count=0,
                golden_bundle="missing",
            )


@unittest.skipUnless(REAL_AVAILABLE, "local signed W8A8 program/golden bundle are unavailable")
class RealCompactFixtureIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.fixture = exporter.build_fixture(
            REAL_IMAGE,
            REAL_MANIFEST,
            sample_start=0,
            sample_count=2,
            golden_bundle=REAL_GOLDEN,
        )

    def test_payload_is_exactly_4040_input_and_12_logits_bytes_per_sample(self) -> None:
        files = self.fixture.files
        manifest = self.fixture.manifest
        self.assertEqual(len(files[exporter.INPUTS_BIN]), 2 * 4_040)
        self.assertEqual(len(files[exporter.LOGITS_BIN]), 2 * 12)
        self.assertEqual(len(files[exporter.LABELS_BIN]), 2)
        self.assertEqual(manifest["vectors"]["input_bytes_per_sample"], 4_040)
        self.assertEqual(manifest["vectors"]["logits_bytes_per_sample"], 12)
        self.assertEqual(manifest["vectors"]["packed_reference_bit_exact_samples"], 2)
        self.assertTrue(
            all(
                item["packed_reference_bit_exact"]
                for item in manifest["vectors"]["samples"]
            )
        )

    def test_program_is_stored_once_for_two_runtime_jobs(self) -> None:
        contract = self.fixture.manifest["execution_contract"]
        self.assertEqual(contract["compile_elaborate_count"], 1)
        self.assertEqual(contract["model_load_count"], 1)
        self.assertEqual(contract["descriptor_commit_count"], 1)
        self.assertEqual(contract["job_count"], 2)
        self.assertFalse(contract["reset_between_jobs"])
        self.assertEqual(len(self.fixture.files[exporter.DESCRIPTOR_MEM].splitlines()), 69)

    def test_manifest_hashes_every_binary_artifact(self) -> None:
        for artifact in self.fixture.manifest["artifacts"]:
            payload = self.fixture.files[artifact["file"]]
            self.assertEqual(len(payload), artifact["bytes"])
            self.assertEqual(hashlib.sha256(payload).hexdigest(), artifact["sha256"])

    def test_export_then_check_is_byte_deterministic(self) -> None:
        root = _workspace_temp("w8a8_logits_fixture")
        try:
            output = root / "fixture"
            exporter.publish_fixture(self.fixture, output)
            exporter.publish_fixture(self.fixture, output, check=True)
            (output / exporter.LOGITS_BIN).write_bytes(bytes(24))
            with self.assertRaisesRegex(exporter.FixtureExportError, "byte mismatch"):
                exporter.publish_fixture(self.fixture, output, check=True)
        finally:
            shutil.rmtree(root)


@unittest.skipUnless(REAL_AUDIO_AVAILABLE, "local real-speech W8A8 assets are unavailable")
class RealAudioCompactFixtureIntegrationTests(unittest.TestCase):
    def test_two_real_wavs_export_in_single_sample_chunks(self) -> None:
        fixture = exporter.build_fixture(
            REAL_IMAGE,
            REAL_MANIFEST,
            sample_start=0,
            sample_count=2,
            audio_reference_root=REAL_REFERENCE_ROOT,
            checkpoint=REAL_QAT_CHECKPOINT,
            source_checkpoint=REAL_SOURCE_CHECKPOINT,
            data_root=REAL_DATA_ROOT,
            dataset_version=1,
            dataset_seed=0,
            reference_batch_size=1,
        )
        self.assertEqual(
            hashlib.sha256(fixture.files[exporter.INPUTS_BIN]).hexdigest(),
            "9c1ab5acb71bcc436828a98dad6cdaf91302e32f409fe332d66107944b37e1e2",
        )
        self.assertEqual(
            hashlib.sha256(fixture.files[exporter.LOGITS_BIN]).hexdigest(),
            "ff136efe9f564370a34a4500adf2a93e7cc4f9c6d61a096e5258547cd5a6b073",
        )
        self.assertEqual(fixture.files[exporter.LABELS_BIN], bytes((2, 6)))
        self.assertEqual(
            fixture.manifest["sources"]["vectors"]["kind"],
            "deterministic_real_speech_integer_reference",
        )


if __name__ == "__main__":
    unittest.main()
