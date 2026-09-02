#!/usr/bin/env python3
"""ABI-1.2 generator contracts and end-to-end integer-model checks."""

from __future__ import annotations

import json
from pathlib import Path
import unittest

import gen_npu_image as image


ROOT = Path(__file__).resolve().parents[1]


def identity_record(post_add: int = 0) -> dict[str, object]:
    return {
        "post_mult": 1,
        "post_shift": 0,
        "post_round": "ARSHIFT",
        "post_add": post_add,
    }


def descriptor(
    name: str,
    opcode: str,
    *,
    last: bool,
    width: int,
    hin: int,
    hout: int,
    cin: int,
    cout: int,
    src: str,
    dst: str,
    weight_base: int = 0,
    param_base: int = 0,
    phase_barrier: bool = False,
    swap_on_done: bool = False,
) -> dict[str, object]:
    return {
        "name": name,
        "opcode": opcode,
        "engine": "NFU",
        "last": last,
        "phase_barrier": phase_barrier,
        "swap_on_done": swap_on_done,
        "kernel_h": 1,
        "kernel_w": 1,
        "pad": "VALID",
        "cin": cin,
        "cout": cout,
        "hin": hin,
        "hout": hout,
        "width": width,
        "src_base": 0,
        "dst_base": 0,
        "src": src,
        "dst": dst,
        "aux": "ACT_SRC",
        "weight_base": weight_base,
        "param_base": param_base,
    }


class Abi12GeometryTest(unittest.TestCase):
    def test_asymmetric_classifier_padding(self) -> None:
        self.assertEqual(
            image.convolution_output_size(
                5, 5, 1, 1, "VALID_H_SAME_W", "h"),
            1,
        )
        self.assertEqual(
            image.convolution_output_size(
                101, 5, 1, 1, "VALID_H_SAME_W", "w"),
            101,
        )
        raw = descriptor(
            "classifier_dw5x5_shift",
            "DWCONV",
            last=True,
            width=101,
            hin=5,
            hout=1,
            cin=20,
            cout=20,
            src="ACT_SRC",
            dst="ACT_DST",
            phase_barrier=True,
            swap_on_done=True,
        )
        raw.update({"kernel_h": 5, "kernel_w": 5,
                    "pad": "VALID_H_SAME_W"})
        decoded = image.decode_descriptor(
            raw, 0, 1, require_expected_raw=False)
        self.assertEqual(decoded.pad, "VALID_H_SAME_W")
        self.assertEqual((decoded.words[0] >> 18) & 0x3, 2)
        self.assertEqual(decoded.expected_output_count, 2020)

    def test_asymmetric_padding_rejects_wrong_engine_or_opcode(self) -> None:
        raw = descriptor(
            "bad_pad", "CONV2D", last=True, width=101, hin=5, hout=1,
            cin=1, cout=20, src="ACT_SRC", dst="ACT_DST",
            phase_barrier=True, swap_on_done=True,
        )
        raw.update({"kernel_h": 5, "kernel_w": 5,
                    "pad": "VALID_H_SAME_W", "engine": "CIM"})
        with self.assertRaisesRegex(
                image.ImageError, "NFU CONV2D/DWCONV-only"):
            image.decode_descriptor(
                raw, 0, 1, require_expected_raw=False)

        raw["engine"] = "NFU"
        raw["opcode"] = "PWCONV"
        raw.update({"kernel_h": 1, "kernel_w": 1, "hin": 1, "hout": 1,
                    "cin": 20, "cout": 20})
        with self.assertRaisesRegex(
                image.ImageError, "NFU CONV2D/DWCONV-only"):
            image.decode_descriptor(
                raw, 0, 1, require_expected_raw=False)


class ExplicitImageTest(unittest.TestCase):
    def test_explicit_weight_bytes_and_parameter_records(self) -> None:
        weight_spec = {
            "weight_images": [{
                "name": "bytes",
                "layout": "explicit_bytes",
                "base": 7,
                "values": [-128, -1, 0, 1, 127],
            }]
        }
        _, linear_weights = image.build_weights(weight_spec, [])
        self.assertEqual(
            list(linear_weights[7:12]), [0x80, 0xFF, 0x00, 0x01, 0x7F])

        parameter_spec = {
            "parameter_images": [{
                "name": "records",
                "base": 11,
                "records": [identity_record(3), identity_record(-4)],
            }]
        }
        _, records = image.build_params(parameter_spec, [])
        self.assertEqual(image.decode_param(records[11]), (1, 0, 0, 3))
        self.assertEqual(image.decode_param(records[12]), (1, 0, 0, -4))

    def test_explicit_lut_alias(self) -> None:
        values = list(range(256))
        self.assertEqual(
            image.build_lut({"lut": {"kind": "explicit",
                                      "values": values}}),
            values,
        )


class GoldenReductionTest(unittest.TestCase):
    def test_copy_gap_fc_and_gap_parameter_broadcast(self) -> None:
        raw_descriptors = [
            descriptor(
                "copy", "COPY", last=False, width=2, hin=1, hout=1,
                cin=2, cout=2, src="ACT_SRC", dst="ACT_DST",
                param_base=0, phase_barrier=True, swap_on_done=True,
            ),
            descriptor(
                "gap", "GAP_W", last=False, width=2, hin=1, hout=1,
                cin=2, cout=2, src="ACT_SRC", dst="F1_P0",
                param_base=2,
            ),
            descriptor(
                "fc", "FC", last=True, width=1, hin=1, hout=1,
                cin=2, cout=12, src="F1_P0", dst="ACT_DST",
                weight_base=0, param_base=3,
                phase_barrier=True, swap_on_done=True,
            ),
        ]
        descriptors = [
            image.decode_descriptor(
                item, index, len(raw_descriptors),
                require_expected_raw=False,
            )
            for index, item in enumerate(raw_descriptors)
        ]
        weights = []
        for output_channel in range(12):
            weights.extend(
                [1, 0] if (output_channel & 1) == 0 else [0, 1])
        spec = {
            "weight_images": [{
                "name": "fc_weights",
                "layout": "explicit_bytes",
                "base": 0,
                "values": weights,
            }],
            "parameter_images": [{
                "name": "identity",
                "base": 0,
                "records": [identity_record() for _ in range(15)],
            }],
            "lut": {"kind": "constant", "value": 0},
            "golden": {
                "input_shape": {"width": 2, "height": 1, "channels": 2},
                "input_formula": {
                    "w_mul": 10,
                    "h_mul": 0,
                    "c_mul": 1,
                    "offset": 0,
                    "modulus": 100,
                    "subtract": 0,
                },
                "expected": {
                    "dma_output": [10, 12] * 6,
                    "final_checksum": 132,
                    "final_nonzero": 12,
                    "final_min": 10,
                    "final_max": 12,
                },
            },
        }
        _, linear_weights = image.build_weights(spec, descriptors)
        _, linear_params = image.build_params(spec, descriptors)
        lut = image.build_lut(spec)
        golden = image.execute_program(
            spec, descriptors, linear_weights, linear_params, lut)
        self.assertEqual(golden["dma_output"], [10, 12] * 6)
        self.assertEqual(image.parameter_index(descriptors[1], 0, 0), 2)
        self.assertEqual(image.parameter_index(descriptors[1], 0, 1), 2)


class CheckedSpecCompatibilityTest(unittest.TestCase):
    def test_committed_v12_specs_build_with_generic_tb_artifacts(self) -> None:
        paths = [
            "transition_block2_w101_e2e.json",
            "transition_block4_w101_e2e.json",
            "transition_block8_w101_e2e.json",
            "classifier_w101_e2e.json",
            "kws_nfu69.json",
        ]
        for filename in paths:
            with self.subTest(spec=filename):
                spec, raw = image.load_spec(ROOT / "model/v1/specs" / filename)
                contents = image.build_image(spec, raw)
                self.assertEqual(set(contents), image.V12_OUTPUT_NAMES)
                manifest = json.loads(contents["manifest.json"])
                self.assertEqual(manifest["npu_abi_version"], "1.2")
                self.assertEqual(len(contents["dma_output.mem"].splitlines()), 12)
                self.assertEqual(
                    len(contents["final_tensor.mem"].splitlines()),
                    len(manifest["golden"]["final_tensor"]))
                self.assertTrue(
                    all(len(line) == 8
                        for line in contents["input.mem"].splitlines()))
                self.assertTrue(
                    all(len(line) == 6
                        for line in contents["dma_output.mem"].splitlines()))
                self.assertTrue(
                    all(len(line) == 6
                        for line in contents["final_tensor.mem"].splitlines()))

    def test_legacy_spec_keeps_v11_byte_set_and_manifest(self) -> None:
        spec, raw = image.load_spec(
            ROOT / "model/v1/specs/header_w101_e2e.json")
        contents = image.build_image(spec, raw)
        self.assertEqual(set(contents), image.LEGACY_OUTPUT_NAMES)
        manifest = json.loads(contents["manifest.json"])
        self.assertEqual(manifest["npu_abi_version"], "1.1")


if __name__ == "__main__":
    unittest.main()
