"""Contract checks for fixed-FE calibration and explicit ABI scale overrides."""
import json
import unittest

import numpy as np
import torch

from tools.calibrate_kws_fixed_fe import HistogramObserver, boundary_modules, load_float_model
from tools.export_kws_causal_w8a8_bundle import DEFAULT_SOURCE, GraphBuilder


class CalibrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        setup = DEFAULT_SOURCE / "project/t/a/rtl/v1/research/bcresnet_setup"
        cls.cp = torch.load(DEFAULT_SOURCE / "runtime/runs/gscv2_causal_full_seed0/best.pth",
                            map_location="cpu", weights_only=False)
        cls.quant = torch.load(setup / "v2_full_mse_diagnosis/int8_weights_scales.pth",
                               map_location="cpu", weights_only=False)
        cls.network = json.loads((setup / "exports/v2_full_integer_seed0/network.json").read_text())

    def builder(self, calibration=None):
        builder = GraphBuilder(self.cp["model"], self.quant, self.network, calibration)
        graph = builder.build()
        return builder, graph

    def test_81_hooks_match_all_graph_boundaries(self):
        hooks, _ = boundary_modules(load_float_model())
        _, graph = self.builder()
        self.assertEqual(set(hooks), {n["name"] for n in graph["nodes"]})
        self.assertEqual(len(hooks), 81)

    def test_overrides_drive_requant_and_lut_not_only_metadata(self):
        original, _ = self.builder()
        calibration = dict(
            input_scale=0.1087835505604744,
            activation_scales={name: value[0] * .73 for name, value in original.outputs.items() if name != "input"})
        new, graph = self.builder(calibration)
        self.assertEqual(new.input_scale, calibration["input_scale"])
        for node in graph["nodes"]:
            spec = node["spec"]
            name = node["name"]
            scale = calibration["activation_scales"][name]
            self.assertEqual(float(new.arrays[spec["output_quant"]["scale"]["tensor"]]), scale)
            if node["op"] == "avg_pool2d":
                q = spec["requant"]
                m = float(new.arrays[q["multiplier"]["tensor"]])
                s = float(new.arrays[q["shift"]["tensor"]])
                expected = new.outputs[node["inputs"][0]][0] / scale / np.prod(spec["kernel_size"])
                self.assertAlmostEqual(m / 2**s, expected, delta=2**-s)
            elif node["op"] == "lut":
                x = np.arange(-128, 128) * new.outputs[node["inputs"][0]][0]
                expected = np.clip(np.rint(x * np.exp(-np.logaddexp(0., -x)) / scale), -128, 127).astype(np.int8)
                np.testing.assert_array_equal(new.arrays[spec["table"]["tensor"]], expected)
            elif node["op"] == "conv2d":
                q = spec["requant"]
                m, s = (new.arrays[q[k]["tensor"]] for k in ("multiplier", "shift"))
                weights = new.arrays[spec["weight_quant"]["scale"]["tensor"]]
                expected = new.outputs[node["inputs"][0]][0] * weights / scale
                np.testing.assert_array_less(np.abs(m * np.exp2(-s) - expected), np.exp2(-s))

    def test_observer_counts_negative_clipping_after_rounding(self):
        observer = HistogramObserver()
        observer.mode = "selected_scale_audit"
        observer.scales["x"] = 1.0
        observer.stats["x"] = {}
        x = torch.tensor([-129., -128.5, -128., -.5, .5, 127., 127.5, 128.])
        observer("x", x)
        # -128.5 ties to -128 and is not clipped; +127.5 ties to128 and is clipped.
        self.assertEqual(observer.stats["x"]["clipped_values"], 3)
        self.assertEqual(observer.stats["x"]["rail_values"], 6)

    def test_incomplete_scale_map_is_rejected(self):
        original, _ = self.builder()
        calibration = dict(input_scale=original.input_scale,
                           activation_scales={name: value[0] for name, value in original.outputs.items()
                                              if name not in ("input", "logits")})
        with self.assertRaises(KeyError):
            self.builder(calibration)


if __name__ == "__main__":
    unittest.main()
