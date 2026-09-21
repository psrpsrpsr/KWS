#!/usr/bin/env python3
"""Tests for the ABI2 compile-once/run-many RTL logits runner."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time
import unittest
from unittest import mock
import uuid


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))

import run_abi2_rtl_logits as runner


PRODUCTION_IMAGE_AVAILABLE = (
    runner.PRODUCTION_IMAGE.is_file()
    and runner.PRODUCTION_IMAGE_MANIFEST.is_file()
)
REAL_AUDIO_FIXTURE = ROOT / "build/w8a8_rtl_logits_fixture_100"
REAL_AUDIO_FIXTURE_AVAILABLE = (
    PRODUCTION_IMAGE_AVAILABLE
    and (REAL_AUDIO_FIXTURE / "fixture_manifest.json").is_file()
)


def _sha256(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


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


def _make_fixture(root: Path) -> tuple[Path, dict[str, object]]:
    fixture = root / "fixture"
    fixture.mkdir()
    payloads = {name: b"\n" for name in runner.EXPECTED_ARTIFACTS}
    inputs = bytes(2 * 4_040)
    logits = bytes((1, 9) + (0,) * 10 + (8, 2) + (0,) * 10)
    labels = bytes((1, 0))
    payloads.update(
        {
            "inputs.bin": inputs,
            "golden_logits.bin": logits,
            "labels.bin": labels,
        }
    )
    artifacts = []
    for filename, payload in sorted(payloads.items()):
        (fixture / filename).write_bytes(payload)
        artifacts.append(
            {
                "bytes": len(payload),
                "file": filename,
                "sha256": _sha256(payload),
            }
        )
    samples = []
    for index in range(2):
        input_payload = inputs[index * 4_040 : (index + 1) * 4_040]
        logits_payload = logits[index * 12 : (index + 1) * 12]
        prediction = (1, 0)[index]
        samples.append(
            {
                "fixture_index": index,
                "source_index": index,
                "source": {"path": f"sample{index}.wav"},
                "label": labels[index],
                "expected_prediction": prediction,
                "input_whc_sha256": _sha256(input_payload),
                "logits_sha256": _sha256(logits_payload),
                "packed_reference_bit_exact": True,
            }
        )
    manifest: dict[str, object] = {
        "artifacts": artifacts,
        "execution_contract": {
            "compile_elaborate_count": 1,
            "model_load_count": 1,
            "descriptor_commit_count": 1,
            "job_count": 2,
            "reset_between_jobs": False,
            "output_physical_bytes_per_job": 16,
            "output_zero_pad_bytes_per_job": 4,
        },
        "format": runner.FIXTURE_FORMAT,
        "program": {
            "abi_schema_revision": 7,
            "abi_schema_sha256": runner.ABI_SCHEMA_SHA256,
            "descriptor_count": 69,
            "model_id": 0x4B575369,
            "program_id": 0x4B571069,
            "image_abi_major": 2,
            "image_abi_minor": 0,
            "numeric_profile": 2,
        },
        "sources": {
            "model_image": {"sha256": runner.IMAGE_SHA256},
            "image_manifest": {"sha256": runner.IMAGE_MANIFEST_SHA256},
            "embedded_compile_audit": {},
        },
        "vectors": {
            "count": 2,
            "sample_start": 0,
            "input_file": "inputs.bin",
            "input_bytes_per_sample": 4_040,
            "input_payload_sha256": _sha256(inputs),
            "logits_file": "golden_logits.bin",
            "logits_bytes_per_sample": 12,
            "logits_payload_sha256": _sha256(logits),
            "labels_file": "labels.bin",
            "labels_bytes_per_sample": 1,
            "labels_payload_sha256": _sha256(labels),
            "packed_reference_bit_exact_samples": 2,
            "expected_correct": 2,
            "samples": samples,
        },
        "version": runner.FIXTURE_VERSION,
    }
    encoded = (json.dumps(manifest, sort_keys=True, separators=(",", ":")) + "\n").encode()
    (fixture / "fixture_manifest.json").write_bytes(encoded)
    (fixture / "fixture_manifest.sha256").write_text(
        f"{_sha256(encoded)}  fixture_manifest.json\n", encoding="ascii"
    )
    return fixture, manifest


class FixtureVerifierTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = _workspace_temp("abi2_logits_runner")
        self.fixture, self.manifest = _make_fixture(self.root)

    def tearDown(self) -> None:
        shutil.rmtree(self.root)

    def test_valid_compact_fixture_is_accepted(self) -> None:
        root, manifest, digest = runner.verify_fixture(self.fixture)
        self.assertEqual(root, self.fixture.resolve())
        self.assertEqual(manifest["vectors"]["count"], 2)
        self.assertEqual(len(digest), 64)

    def test_tampered_logit_is_rejected_before_simulation(self) -> None:
        path = self.fixture / "golden_logits.bin"
        payload = bytearray(path.read_bytes())
        payload[0] ^= 1
        path.write_bytes(payload)
        with self.assertRaisesRegex(runner.FixtureVerificationError, "artifact SHA256 drift"):
            runner.verify_fixture(self.fixture)

    @unittest.skipUnless(
        PRODUCTION_IMAGE_AVAILABLE, "local pinned production image is unavailable"
    )
    def test_self_signed_fake_program_is_not_bound_to_production_image(self) -> None:
        root, manifest, _digest = runner.verify_fixture(self.fixture)
        with self.assertRaisesRegex(
            runner.FixtureVerificationError, "not derived from the pinned image"
        ):
            runner.verify_production_binding(root, manifest)

    def test_runner_compiles_and_elaborates_once_for_two_jobs(self) -> None:
        report = self.root / "report.json"
        calls: list[list[str]] = []

        def fake_run(command: list[str], cwd: Path, timeout: int = 180):
            calls.append(command)
            if command[:3] == ["git", "rev-parse", "HEAD"]:
                output = "a" * 40 + "\n"
            else:
                output = ""
            return subprocess.CompletedProcess(command, 0, output)

        simulation_output = (
            "ABI2_LOGITS_SAMPLE PASS fixture_index=0 label=1 prediction=1 cycles=100\n"
            "ABI2_LOGITS_SAMPLE PASS fixture_index=1 label=0 prediction=0 cycles=101\n"
            f"{runner.PASS_MARKER} samples=2\n"
        )
        with (
            mock.patch.object(runner, "verify_production_binding", return_value=2),
            mock.patch.object(
                runner,
                "verify_vector_source_binding",
                return_value={"kind": "unit_test_fixture"},
            ),
            mock.patch.object(runner.regression, "rtl_sources", return_value=[]),
            mock.patch.object(runner.regression, "find_xsim_bin", return_value=ROOT),
            mock.patch.object(runner.regression, "executable_in", side_effect=lambda _d, n: Path(n)),
            mock.patch.object(runner.regression, "run", side_effect=fake_run),
            mock.patch.object(
                runner,
                "_stream_process",
                return_value=(0, simulation_output, 0.25, False),
            ) as simulate,
        ):
            result = runner.main(
                ["--fixture-dir", str(self.fixture), "--report", str(report)]
            )
        self.assertEqual(result, 0)
        tool_calls = [Path(command[0]).name for command in calls if command[0] != "git"]
        self.assertEqual(tool_calls.count("xvlog"), 1)
        self.assertEqual(tool_calls.count("xelab"), 1)
        self.assertEqual(simulate.call_count, 1)
        decoded = json.loads(report.read_text(encoding="utf-8"))
        self.assertEqual(decoded["sample_count"], 2)
        self.assertEqual(decoded["completed_samples"], 2)
        self.assertEqual(decoded["compile_invocations"], 1)
        self.assertEqual(decoded["elaborate_invocations"], 1)
        self.assertEqual(decoded["simulation_invocations"], 1)
        self.assertEqual(decoded["packed_reference_bound_samples"], 2)

    def test_stream_process_enforces_timeout_without_output(self) -> None:
        started = time.monotonic()
        return_code, output, elapsed, timed_out = runner._stream_process(
            [sys.executable, "-c", "import time; time.sleep(10)"],
            self.root,
            timeout=1,
        )
        self.assertTrue(timed_out)
        self.assertNotEqual(return_code, 0)
        self.assertEqual(output, "")
        self.assertLess(elapsed, 5)
        self.assertLess(time.monotonic() - started, 5)

    @unittest.skipUnless(
        REAL_AUDIO_FIXTURE_AVAILABLE, "local 100-speech compact fixture is unavailable"
    )
    def test_real_100_wavs_are_bound_to_pinned_dataset_and_frontend(self) -> None:
        root, manifest, _digest = runner.verify_fixture(REAL_AUDIO_FIXTURE)
        attestation = runner.verify_vector_source_binding(root, manifest)
        self.assertEqual(attestation["dataset_samples"], 3_081)
        self.assertEqual(attestation["wav_to_a8_bit_exact_samples"], 100)
        self.assertEqual(attestation["dataset_index_sha256"], runner.DATASET_INDEX_SHA256)


if __name__ == "__main__":
    unittest.main()
