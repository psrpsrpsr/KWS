#!/usr/bin/env python3
"""Tests for the read-only packed KWS W8A8 signoff CLI."""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import shutil
from types import SimpleNamespace
import unittest
from unittest import mock
import uuid

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
import sys

if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import kws_abi2_reference as reference
import verify_kws_w8a8_program as verifier


REAL_IMAGE = ROOT / "build" / "w8a8_program" / "model_image.bin"
REAL_MANIFEST = ROOT / "build" / "w8a8_program" / "manifest.json"
REAL_GOLDEN = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1\golden"
)


@dataclass(frozen=True)
class _Record:
    name: str
    dtype: str
    shape: tuple[int, ...]
    nbytes: int
    sha256: str


class _FakeGolden:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.root.mkdir(parents=True)
        (self.root / "manifest.json").write_bytes(b'{"fixture":"golden"}\n')
        self._payloads: dict[str, bytes] = {}
        self._records: dict[str, _Record] = {}

        inputs = np.arange(verifier.REQUIRED_SAMPLES, dtype=np.int8).reshape(8, 1, 1, 1)
        self._add("input", inputs)
        captures: list[dict[str, object]] = []
        for node_index in range(verifier.CHECKS_PER_SAMPLE):
            values = (
                np.arange(verifier.REQUIRED_SAMPLES, dtype=np.int16) + node_index
            ).astype(np.int8).reshape(8, 1, 1, 1)
            name = f"node.{node_index:03d}"
            self._add(name, values)
            captures.append(
                {
                    "index": node_index,
                    "node": name,
                    "op": "fixture",
                    "shape": [8, 1, 1, 1],
                    "tensor": name,
                }
            )
        logits = np.frombuffer(
            self._payloads["node.080"], dtype=np.int8
        ).reshape(8, 1)
        self._add("logits", logits)
        self.manifest = {
            "bundle_sha256": "a" * 64,
            "metadata": {
                "format": "bcresnet_integer_golden_v1",
                "input_tensor": "input",
                "logits_tensor": "logits",
                "node_capture_count": 81,
                "node_captures": captures,
                "num_samples": 8,
            },
        }

    def _add(self, name: str, value: np.ndarray) -> None:
        payload = np.ascontiguousarray(value, dtype=np.int8).tobytes()
        self._payloads[name] = payload
        self._records[name] = _Record(
            name=name,
            dtype="|i1",
            shape=tuple(value.shape),
            nbytes=len(payload),
            sha256=hashlib.sha256(payload).hexdigest(),
        )

    def record(self, name: str) -> _Record:
        return self._records[name]

    def read_bytes(self, name: str) -> bytes:
        return self._payloads[name]


class _FakeProgram:
    def __init__(
        self, mismatch: tuple[int, int, str] | None = None
    ) -> None:
        self.model_id = 0x12345678
        self.program_id = 0x9ABCDEF0
        self.mismatch = mismatch
        self.node_map: list[list[int]] = []
        next_node = 0
        for descriptor_index in range(verifier.POST_CHECKS_PER_SAMPLE):
            count = 2 if descriptor_index < verifier.PRE_LUT_CHECKS_PER_SAMPLE else 1
            nodes = list(range(next_node, next_node + count))
            next_node += count
            self.node_map.append(nodes)
        assert next_node == verifier.CHECKS_PER_SAMPLE
        self.descriptors = tuple(
            {"fuse_silu": len(nodes) == 2} for nodes in self.node_map
        )
        self.model_metadata = {
            "allocation": {
                "descriptors": [
                    {
                        "descriptor_index": descriptor_index,
                        "graph_node_indices": nodes,
                    }
                    for descriptor_index, nodes in enumerate(self.node_map)
                ]
            },
            "format": "kws_npu_w8a8_abi2_program",
            "status": "PASS",
            "version": 1,
        }

    @staticmethod
    def _value(sample_index: int, node_index: int) -> np.ndarray:
        return np.asarray([[[[sample_index + node_index]]]], dtype=np.int8)

    def run(
        self, input_tensor: np.ndarray, *, capture_tensors: bool
    ) -> SimpleNamespace:
        assert capture_tensors
        sample_index = int(input_tensor[0, 0, 0, 0])
        outputs: list[np.ndarray] = []
        pre_lut: list[tuple[int, np.ndarray]] = []
        for descriptor_index, nodes in enumerate(self.node_map):
            post = self._value(sample_index, nodes[-1])
            if self.mismatch == (sample_index, descriptor_index, "post"):
                post = (post.astype(np.int16) + 1).astype(np.int8)
            outputs.append(post)
            if len(nodes) == 2:
                pre = self._value(sample_index, nodes[0])
                if self.mismatch == (sample_index, descriptor_index, "pre"):
                    pre = (pre.astype(np.int16) + 1).astype(np.int8)
                pre_lut.append((descriptor_index, pre))
        return SimpleNamespace(
            descriptor_outputs=tuple(outputs),
            pre_lut_tensors=tuple(pre_lut),
            output_nchw=outputs[-1],
        )


class SyntheticVerificationTests(unittest.TestCase):
    def setUp(self) -> None:
        base = ROOT / "tmp"
        base.mkdir(exist_ok=True)
        self.root = base / f"verify_kws_w8a8_{uuid.uuid4().hex}"
        self.root.mkdir()
        self.image = self.root / "model_image.bin"
        self.manifest = self.root / "manifest.json"
        self.report = self.root / "verification_report.json"
        self.image.write_bytes(b"fixture-image")
        self.manifest.write_bytes(b"fixture-manifest\n")
        self.golden = _FakeGolden(self.root / "golden")

    def tearDown(self) -> None:
        shutil.rmtree(self.root, ignore_errors=True)

    def _patch_inputs(self, program: _FakeProgram):
        return (
            mock.patch.object(
                verifier.reference.PackedProgram,
                "from_files",
                return_value=program,
            ),
            mock.patch.object(
                verifier.bundle_reader,
                "load_bundle",
                return_value=self.golden,
            ),
        )

    def test_pass_report_is_canonical_and_counts_all_648_checks(self) -> None:
        program = _FakeProgram()
        program_patch, golden_patch = self._patch_inputs(program)
        with program_patch as from_files, golden_patch:
            report = verifier.verify_program(self.image, self.manifest, self.golden.root)
        from_files.assert_called_once_with(self.image.resolve(), self.manifest.resolve())
        self.assertEqual(report["status"], "PASS")
        self.assertIsNone(report["first_mismatch"])
        self.assertEqual(report["sample_count"], 8)
        self.assertEqual(report["comparison_count"], 648)
        self.assertEqual(report["comparisons_by_kind"], {"post_descriptor": 552, "pre_lut": 96})
        self.assertEqual(len(report["final_logits_hashes"]), 8)
        self.assertTrue(
            all(
                item["actual_sha256"] == item["golden_sha256"]
                for item in report["final_logits_hashes"]
            )
        )
        self.assertEqual(
            report["artifacts"]["model_image"]["sha256"],
            hashlib.sha256(b"fixture-image").hexdigest(),
        )
        raw = verifier.canonical_report_bytes(report)
        self.assertTrue(raw.endswith(b"\n"))
        self.assertNotIn(b"\r", raw)
        self.assertEqual(json.loads(raw), report)
        self.assertEqual(verifier.canonical_report_bytes(json.loads(raw)), raw)

    def test_numerical_failure_returns_one_and_atomically_replaces_report(self) -> None:
        self.report.write_bytes(b"old-report\n")
        image_before = self.image.read_bytes()
        manifest_before = self.manifest.read_bytes()
        program = _FakeProgram(mismatch=(2, 5, "post"))
        program_patch, golden_patch = self._patch_inputs(program)
        with program_patch, golden_patch:
            return_code = verifier.main(
                [
                    "--image",
                    str(self.image),
                    "--manifest",
                    str(self.manifest),
                    "--golden-bundle",
                    str(self.golden.root),
                    "--report",
                    str(self.report),
                ]
            )
        self.assertEqual(return_code, 1)
        raw = self.report.read_bytes()
        parsed = json.loads(raw)
        self.assertEqual(parsed["status"], "FAIL")
        self.assertEqual(parsed["comparison_count"], 648)
        self.assertEqual(parsed["first_mismatch"]["sample_index"], 2)
        self.assertEqual(parsed["first_mismatch"]["descriptor_index"], 5)
        self.assertEqual(parsed["first_mismatch"]["checkpoint"], "POST_DESCRIPTOR")
        self.assertEqual(raw, verifier.canonical_report_bytes(parsed))
        self.assertEqual(self.image.read_bytes(), image_before)
        self.assertEqual(self.manifest.read_bytes(), manifest_before)
        self.assertFalse(list(self.root.glob(f".{self.report.name}.*.tmp")))

    def test_setup_failure_is_nonzero_and_still_writes_error_report(self) -> None:
        with mock.patch.object(
            verifier.reference.PackedProgram,
            "from_files",
            side_effect=reference.ReferenceModelError("bad packed image"),
        ):
            return_code = verifier.main(
                [
                    "--image",
                    str(self.image),
                    "--manifest",
                    str(self.manifest),
                    "--golden-bundle",
                    str(self.golden.root),
                    "--report",
                    str(self.report),
                ]
            )
        self.assertEqual(return_code, 2)
        raw = self.report.read_bytes()
        parsed = json.loads(raw)
        self.assertEqual(parsed["status"], "ERROR")
        self.assertEqual(parsed["comparison_count"], 0)
        self.assertEqual(parsed["first_mismatch"]["detail"]["kind"], "ReferenceModelError")
        self.assertEqual(raw, verifier.canonical_report_bytes(parsed))

    def test_failed_replace_preserves_old_report_and_removes_temporary(self) -> None:
        self.report.write_bytes(b"old-report\n")
        with mock.patch.object(verifier.os, "replace", side_effect=OSError("fixture")):
            with self.assertRaisesRegex(OSError, "fixture"):
                verifier.write_report_atomic({"status": "PASS"}, self.report)
        self.assertEqual(self.report.read_bytes(), b"old-report\n")
        self.assertFalse(list(self.root.glob(f".{self.report.name}.*.tmp")))

    def test_report_cannot_alias_inputs_or_enter_golden_bundle(self) -> None:
        with self.assertRaisesRegex(verifier.VerificationError, "must not alias"):
            verifier._guard_report_destination(
                self.image, self.image, self.manifest, self.golden.root
            )
        with self.assertRaisesRegex(verifier.VerificationError, "outside"):
            verifier._guard_report_destination(
                self.golden.root / "report.json",
                self.image,
                self.manifest,
                self.golden.root,
            )


@unittest.skipUnless(
    REAL_IMAGE.is_file() and REAL_MANIFEST.is_file() and REAL_GOLDEN.is_dir(),
    "real packed W8A8 program/golden bundle are unavailable",
)
class RealPackedProgramSignoffTests(unittest.TestCase):
    def test_existing_image_matches_all_eight_samples_and_81_boundaries(self) -> None:
        report = verifier.verify_program(REAL_IMAGE, REAL_MANIFEST, REAL_GOLDEN)
        self.assertEqual(report["status"], "PASS")
        self.assertIsNone(report["first_mismatch"])
        self.assertEqual(report["sample_count"], 8)
        self.assertEqual(report["comparison_count"], 8 * 81)
        self.assertEqual(report["comparisons_by_kind"]["post_descriptor"], 8 * 69)
        self.assertEqual(report["comparisons_by_kind"]["pre_lut"], 8 * 12)
        self.assertEqual(len(report["final_logits_hashes"]), 8)
        for item in report["final_logits_hashes"]:
            self.assertEqual(item["actual_sha256"], item["golden_sha256"])
        self.assertEqual(
            report["artifacts"]["model_image"]["sha256"],
            hashlib.sha256(REAL_IMAGE.read_bytes()).hexdigest(),
        )
        self.assertEqual(
            report["artifacts"]["manifest"]["sha256"],
            hashlib.sha256(REAL_MANIFEST.read_bytes()).hexdigest(),
        )

    def test_one_bit_image_tamper_is_nonzero_and_writes_error_report(self) -> None:
        base = ROOT / "tmp"
        base.mkdir(exist_ok=True)
        root = base / f"verify_kws_w8a8_tamper_{uuid.uuid4().hex}"
        root.mkdir()
        image = root / "model_image.bin"
        manifest = root / "manifest.json"
        report_path = root / "verification_report.json"
        try:
            tampered = bytearray(REAL_IMAGE.read_bytes())
            tampered[-1] ^= 0x01
            image.write_bytes(tampered)
            manifest.write_bytes(REAL_MANIFEST.read_bytes())
            image_before = image.read_bytes()
            manifest_before = manifest.read_bytes()
            return_code = verifier.main(
                [
                    "--image",
                    str(image),
                    "--manifest",
                    str(manifest),
                    "--golden-bundle",
                    str(REAL_GOLDEN),
                    "--report",
                    str(report_path),
                ]
            )
            self.assertEqual(return_code, 2)
            raw = report_path.read_bytes()
            report = json.loads(raw)
            self.assertEqual(report["status"], "ERROR")
            self.assertEqual(report["comparison_count"], 0)
            self.assertEqual(
                report["first_mismatch"]["detail"]["kind"],
                "ReferenceModelError",
            )
            self.assertEqual(raw, verifier.canonical_report_bytes(report))
            self.assertEqual(image.read_bytes(), image_before)
            self.assertEqual(manifest.read_bytes(), manifest_before)
            self.assertFalse(list(root.glob(f".{report_path.name}.*.tmp")))
        finally:
            shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
