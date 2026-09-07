#!/usr/bin/env python3
"""Tests for the audited BC-ResNet W8A8 ABI-2 program compiler."""

from __future__ import annotations

import copy
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import shutil
import sys
import unittest
import uuid
from types import MappingProxyType


ROOT = Path(__file__).resolve().parents[1]
for path in (ROOT / "tools", ROOT / "generated" / "abi2"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

import compile_kws_w8a8 as compiler
import gen_npu_image_v2 as image_packer
import kws_npu_abi2 as abi
import lower_kws_w8a8 as lowering_mod
import w8a8_bundle_reader as bundle_reader


CANONICAL = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1"
)
GOLDEN = CANONICAL / "golden"
BASELINE = ROOT / "model" / "v1" / "specs" / "kws_nfu69.json"
MODEL_ID = 0x4B575369
PROGRAM_ID = 0x4B571069
CANONICAL_BUNDLE_SHA256 = "196c0577b0aecaf5943b672b24e0b450bc4fe9ad78aaa70001b0bb7fe51b9f07"
GOLDEN_BUNDLE_SHA256 = "0259f5964d693d363f9f8d2192cb676f25a5ff4cf8c52967088fc6545e22653c"
CANONICAL_MANIFEST_SHA256 = "f4893bbff1696393b384129598173977eb948e0f56b8d2ebd513314c61e1f282"
GOLDEN_MANIFEST_SHA256 = "b99f4f9a000dda147c57b23a474610f1239481706ba2d12291794c691e9a83ee"
DESCRIPTOR_SHA256 = "b9653ecf20d04b69bc6b7215f5014de8c2055122c2077ab93cd8a0be8fafcd91"
LOGICAL_WEIGHT_SHA256 = "8263fa82db61f15866c8f491eb7047e711b0f30459fbe255266739c0ca588f87"
PARAMETER_RECORD_SHA256 = "13201ebe3db7dd8639283ec8659fdbdbe935fe82f7611ba4da6eb8e27f70e71e"
LUT_SHA256 = "28237731da3c2ff370c5e8a7572c5000d5456bb32c4ce6668aad6dd9b7d70318"


class SyntheticKnownAnswerTests(unittest.TestCase):
    def test_dense_and_depthwise_weight_layout_known_answers(self) -> None:
        dense = abi.WEIGHT_LAYOUT_KAT["dense_oihw_to_ohwi"]
        shape = dense["shape"]
        self.assertEqual(
            list(
                abi.pack_weight_oihw(
                    dense["source"], shape["cout"], shape["cin"],
                    shape["kernel_h"], shape["kernel_w"],
                )
            ),
            dense["target"],
        )
        depthwise = abi.WEIGHT_LAYOUT_KAT["depthwise_c1hw_to_hwc"]
        shape = depthwise["shape"]
        self.assertEqual(
            list(
                abi.pack_weight_depthwise_c1hw(
                    depthwise["source"], shape["channels"],
                    shape["kernel_h"], shape["kernel_w"],
                )
            ),
            depthwise["target"],
        )

    def test_signed_interval_known_answers_and_overflow_gate(self) -> None:
        # a0*2 + a1*(-3), each a in [-128,127].
        self.assertEqual(compiler._a8_weighted_dot_interval((2, -3)), (-637, 638))
        self.assertEqual(compiler._required_signed_bits(-637, 638), 11)
        compiler._require_interval_bits(compiler._interval(-(1 << 31), (1 << 31) - 1), 32, "KAT")
        with self.assertRaisesRegex(compiler.ProgramCompileError, "needs 33 signed bits"):
            compiler._require_interval_bits(compiler._interval(-(1 << 31) - 1, 0), 32, "KAT")

    def test_ssn_fold_pool_and_resadd_numeric_contracts(self) -> None:
        self.assertEqual(abi.ssn_fold_offset(100, -3, 7), 79)
        self.assertEqual(abi.OUTPUT_MATH_VERSION, 1)
        self.assertTrue(abi.NUMERIC_OUTPUT_KAT)
        pool = compiler._pool_numeric_proof(
            0, {"multiplier": 11, "shift": 5, "divisor": 20}
        )
        self.assertFalse(pool["runtime_second_division"])
        self.assertEqual(pool["acc32"]["lower"], -2560)
        self.assertEqual(pool["numerator_int64"]["lower"], -28160)
        residual = compiler._resadd_numeric_proof(
            0,
            (
                {"branch_id": 0, "multiplier": 3, "shift": 2},
                {"branch_id": 1, "multiplier": -5, "shift": 4},
            ),
        )
        self.assertEqual(residual["common_shift"], 4)
        self.assertEqual(residual["branches"][0]["left_align_by"], 2)
        self.assertEqual(residual["rounding_points"], 1)


@unittest.skipUnless(
    CANONICAL.is_dir() and GOLDEN.is_dir() and BASELINE.is_file(),
    "local canonical/golden BC-ResNet W8A8 artifacts are unavailable",
)
class RealBundleIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.bundle = bundle_reader.load_bundle(CANONICAL)
        cls.golden = bundle_reader.load_bundle(GOLDEN)
        cls.lowering = lowering_mod.lower_bundle(cls.bundle)
        cls.program = compiler.compile_program(
            canonical_bundle=cls.bundle,
            lowering_ir=cls.lowering,
            baseline_spec=BASELINE,
            golden_bundle=cls.golden,
            model_id=MODEL_ID,
            program_id=PROGRAM_ID,
        )

    def _tempdir(self) -> Path:
        base = ROOT / "tmp"
        base.mkdir(exist_ok=True)
        while True:
            path = base / f"compile_kws_w8a8_test_{uuid.uuid4().hex}"
            try:
                path.mkdir()
                break
            except FileExistsError:
                continue
        self.addCleanup(shutil.rmtree, path, True)
        return path

    def test_production_counts_routes_and_every_parameter_program(self) -> None:
        program = self.program
        self.assertEqual(len(program.descriptor_bytes), 69 * abi.DESCRIPTOR_BYTES)
        self.assertEqual(len(program.logical_weight_bytes), 6864)
        self.assertEqual(len(program.global_parameter_record_bytes), 1700 * 16)
        self.assertEqual(len(program.lut_bytes), 12 * 256)
        records = [
            program.global_parameter_record_bytes[offset:offset + 16]
            for offset in range(0, len(program.global_parameter_record_bytes), 16)
        ]
        descriptors = [
            program.descriptor_bytes[offset:offset + 16]
            for offset in range(0, len(program.descriptor_bytes), 16)
        ]
        decoded = [abi.unpack_descriptor(raw) for raw in descriptors]
        dense_codes = {
            abi.OPCODES["CONV2D"], abi.OPCODES["PWCONV"], abi.OPCODES["FC"],
        }
        self.assertEqual(
            sum(item["engine"] == abi.ENGINES["CIM"] for item in decoded), 19
        )
        self.assertEqual(
            sum(item["engine"] == abi.ENGINES["NFU"] for item in decoded), 50
        )
        for item in decoded:
            self.assertEqual(
                item["engine"],
                abi.ENGINES["CIM"] if item["opcode"] in dense_codes
                else abi.ENGINES["NFU"],
            )
        self.assertEqual(sum(bool(item["phase_barrier"]) for item in decoded), 44)
        self.assertEqual(sum(bool(item["swap_on_done"]) for item in decoded), 20)
        self.assertEqual(sum(bool(item["fuse_silu"]) for item in decoded), 12)
        self.assertEqual([i for i, item in enumerate(decoded) if item["last"]], [68])
        self.assertTrue(all(item["src_base"] == item["dst_base"] == 0 for item in decoded))
        for raw in descriptors:
            validated = abi.validate_parameter_program(raw, records)
            self.assertEqual(validated["header_index"] & 3, 3)

    def test_exact_weight_parameter_lut_hashes_and_layouts(self) -> None:
        artifacts = self.program.program_report["artifacts"]
        self.assertEqual(self.bundle.manifest["bundle_sha256"], CANONICAL_BUNDLE_SHA256)
        self.assertEqual(self.golden.manifest["bundle_sha256"], GOLDEN_BUNDLE_SHA256)
        source = self.program.embedded_metadata["source"]
        self.assertEqual(source["canonical_manifest_sha256"], CANONICAL_MANIFEST_SHA256)
        self.assertEqual(source["golden_manifest_sha256"], GOLDEN_MANIFEST_SHA256)
        self.assertEqual(artifacts["descriptor_sha256"], DESCRIPTOR_SHA256)
        self.assertEqual(
            hashlib.sha256(self.program.logical_weight_bytes).hexdigest(),
            artifacts["logical_weight_sha256"],
        )
        self.assertEqual(artifacts["logical_weight_sha256"], LOGICAL_WEIGHT_SHA256)
        self.assertEqual(
            hashlib.sha256(self.program.global_parameter_record_bytes).hexdigest(),
            artifacts["parameter_record_sha256"],
        )
        self.assertEqual(artifacts["parameter_record_sha256"], PARAMETER_RECORD_SHA256)
        self.assertEqual(
            hashlib.sha256(self.program.lut_bytes).hexdigest(), artifacts["lut_sha256"]
        )
        self.assertEqual(artifacts["lut_sha256"], LUT_SHA256)
        allocation = self.program.embedded_metadata["allocation"]
        self.assertEqual(allocation["weights"]["source_payload_bytes"], 6804)
        self.assertEqual(allocation["weights"]["logical_image_bytes"], 6864)
        self.assertEqual(allocation["weights"]["alignment_padding_bytes"], 60)
        self.assertEqual(allocation["parameters"]["global_records"], 1700)
        self.assertEqual(allocation["parameters"]["padding_records"], 150)
        self.assertEqual([entry["lut_id"] for entry in allocation["luts"]], list(range(12)))

    def test_numeric_proof_covers_every_descriptor_and_stays_in_range(self) -> None:
        proof = self.program.embedded_metadata["numeric_safety"]
        self.assertEqual(len(proof["descriptors"]), 69)
        self.assertLessEqual(proof["max_acc32_required_signed_bits"], 32)
        self.assertLessEqual(proof["max_numerator_required_signed_bits"], 64)
        self.assertEqual(proof["max_acc32_required_signed_bits"], 23)
        self.assertEqual(proof["max_numerator_required_signed_bits"], 54)
        temporal = [
            item for item in proof["descriptors"]
            if item.get("pre_lut_boundary") == "requantize_and_saturate_A8_before_LUT"
        ]
        self.assertEqual(len(temporal), 12)
        pools = [item for item in proof["descriptors"] if item["kind"] == "POOL_SCALE"]
        self.assertEqual(len(pools), 13)
        self.assertTrue(all(item["runtime_second_division"] is False for item in pools))

    def test_full_image_round_trip_and_report_binds_final_hashes(self) -> None:
        validated = image_packer.validate_image(
            self.program.packed_image.image_bytes,
            manifest_bytes=self.program.packed_image.manifest_bytes,
        )
        self.assertEqual(validated["header"]["descriptor_count"], 69)
        artifacts = self.program.program_report["artifacts"]
        self.assertEqual(
            hashlib.sha256(self.program.packed_image.image_bytes).hexdigest(),
            artifacts["image_sha256"],
        )
        self.assertEqual(
            hashlib.sha256(self.program.packed_image.manifest_bytes).hexdigest(),
            artifacts["manifest_sha256"],
        )
        self.assertEqual(artifacts["abi_schema_sha256"], abi.SCHEMA_SHA256)
        self.assertEqual(
            artifacts["production_attestation_sha256"],
            self.program.embedded_metadata["source"]["production_attestation_sha256"],
        )
        recomputed_attestation = abi.canonical_json_bytes(
            self.program.program_report["production_attestation"]
        )
        self.assertEqual(
            hashlib.sha256(recomputed_attestation).hexdigest(),
            artifacts["production_attestation_sha256"],
        )
        self.assertEqual(
            artifacts["production_attestation_hash_encoding"],
            "sorted compact UTF-8 JSON plus one LF",
        )

    def test_compilation_is_deterministic(self) -> None:
        second = compiler.compile_program(
            canonical_bundle=self.bundle,
            lowering_ir=self.lowering,
            baseline_spec=BASELINE,
            golden_bundle=self.golden,
            model_id=MODEL_ID,
            program_id=PROGRAM_ID,
        )
        self.assertEqual(second.packed_image.image_bytes, self.program.packed_image.image_bytes)
        self.assertEqual(second.packed_image.manifest_bytes, self.program.packed_image.manifest_bytes)
        self.assertEqual(second.program_report_bytes, self.program.program_report_bytes)
        alternate_baseline = self._tempdir() / "same_bytes_different_absolute_path.json"
        alternate_baseline.write_bytes(BASELINE.read_bytes())
        relocated = compiler.compile_program(
            canonical_bundle=self.bundle,
            lowering_ir=self.lowering,
            baseline_spec=alternate_baseline,
            golden_bundle=self.golden,
            model_id=MODEL_ID,
            program_id=PROGRAM_ID,
        )
        self.assertEqual(relocated.packed_image.image_bytes, self.program.packed_image.image_bytes)
        self.assertEqual(relocated.program_report_bytes, self.program.program_report_bytes)
        self.assertNotIn("baseline_path", relocated.production_attestation["baseline_audit"])
        self.assertEqual(
            relocated.production_attestation["baseline_audit"]["baseline_role"],
            "reviewed_v1_full69_control_schedule",
        )

    def test_mutated_nested_loaded_manifest_is_rejected_before_compilation(self) -> None:
        forged_manifest = copy.deepcopy(dict(self.bundle.manifest))
        original = forged_manifest["graph"]["nodes"][0]["spec"]["relu"]
        forged_manifest["graph"]["nodes"][0]["spec"]["relu"] = not original
        forged_bundle = replace(
            self.bundle, manifest=MappingProxyType(forged_manifest)
        )
        forged_lowering = lowering_mod.lower_bundle(forged_bundle)
        with self.assertRaisesRegex(
            compiler.ProgramCompileError, "manifest tree differs from its authenticated disk snapshot"
        ):
            compiler.compile_program(
                canonical_bundle=forged_bundle,
                lowering_ir=forged_lowering,
                baseline_spec=BASELINE,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )

    def test_disk_manifest_replacement_after_load_is_rejected(self) -> None:
        replacement_root = self._tempdir()
        changed = copy.deepcopy(dict(self.bundle.manifest))
        changed["graph"]["nodes"][0]["spec"]["relu"] = False
        changed_bytes = abi.canonical_json_bytes(changed)
        (replacement_root / "manifest.json").write_bytes(changed_bytes)
        (replacement_root / "manifest.sha256").write_text(
            hashlib.sha256(changed_bytes).hexdigest() + "  manifest.json\n",
            encoding="ascii",
        )
        disk_replaced_view = replace(self.bundle, root=replacement_root)
        with self.assertRaisesRegex(
            compiler.ProgramCompileError, "cannot authenticate|manifest tree differs from its authenticated disk snapshot"
        ):
            compiler.compile_program(
                canonical_bundle=disk_replaced_view,
                lowering_ir=self.lowering,
                baseline_spec=BASELINE,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )

    def test_mutated_loaded_payload_is_rejected_before_compilation(self) -> None:
        changed_payloads = dict(self.bundle._payloads)
        tensor_name = "graph.nodes.0.spec.weight"
        changed = bytearray(changed_payloads[tensor_name])
        changed[0] = 0
        changed_payloads[tensor_name] = bytes(changed)
        forged_bundle = replace(
            self.bundle, _payloads=MappingProxyType(changed_payloads)
        )
        forged_lowering = lowering_mod.lower_bundle(forged_bundle)
        with self.assertRaisesRegex(
            compiler.ProgramCompileError, "payload .* differs from authenticated disk snapshot"
        ):
            compiler.compile_program(
                canonical_bundle=forged_bundle,
                lowering_ir=forged_lowering,
                baseline_spec=BASELINE,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )

    def test_forged_lowering_schedule_and_reordered_binding_are_rejected(self) -> None:
        schedule_tamper = copy.deepcopy(self.lowering)
        schedule_tamper["descriptors"][0]["schedule"]["phase_barrier"] = False
        with self.assertRaisesRegex(compiler.ProgramCompileError, "not the exact lower_bundle"):
            compiler.compile_program(
                canonical_bundle=self.bundle,
                lowering_ir=schedule_tamper,
                baseline_spec=BASELINE,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )
        binding_tamper = copy.deepcopy(self.lowering)
        bindings = binding_tamper["descriptors"][0]["operator_components"][0]["parameter_bindings"]
        bindings[4], bindings[5] = bindings[5], bindings[4]
        # Re-number too: the semantic/order check must not rely only on stale indexes.
        for index, binding in enumerate(bindings):
            binding["binding_index"] = index
        with self.assertRaisesRegex(compiler.ProgramCompileError, "not the exact lower_bundle"):
            compiler.compile_program(
                canonical_bundle=self.bundle,
                lowering_ir=binding_tamper,
                baseline_spec=BASELINE,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )

    def test_forged_buffer_route_is_rejected(self) -> None:
        baseline = json.loads(BASELINE.read_text(encoding="utf-8"))
        baseline["descriptors"][3]["dst"] = "F1_P1"
        path = self._tempdir() / "wrong_route.json"
        path.write_text(json.dumps(baseline, sort_keys=True), encoding="utf-8")
        with self.assertRaisesRegex(compiler.ProgramCompileError, "audit failed|topology mismatch"):
            compiler.compile_program(
                canonical_bundle=self.bundle,
                lowering_ir=self.lowering,
                baseline_spec=path,
                golden_bundle=self.golden,
                model_id=MODEL_ID,
                program_id=PROGRAM_ID,
            )

    def test_three_named_outputs_and_no_implicit_overwrite(self) -> None:
        temporary = self._tempdir()
        paths = compiler.write_outputs(self.program, temporary)
        self.assertEqual([path.name for path in paths], ["model_image.bin", "manifest.json", "program_report.json"])
        self.assertEqual(paths[0].read_bytes(), self.program.packed_image.image_bytes)
        self.assertEqual(paths[1].read_bytes(), self.program.packed_image.manifest_bytes)
        self.assertEqual(paths[2].read_bytes(), self.program.program_report_bytes)
        self.assertFalse(list(temporary.glob(".*.tmp")))
        with self.assertRaisesRegex(compiler.ProgramCompileError, "refusing to overwrite"):
            compiler.write_outputs(self.program, temporary)
        compiler.write_outputs(self.program, temporary, force=True)
        self.assertFalse(list(temporary.glob(".*.tmp")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
