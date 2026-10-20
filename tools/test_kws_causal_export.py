"""Numerical and provenance tests for the causal characterization exporter."""
from __future__ import annotations

import json
from contextlib import contextmanager
from pathlib import Path
import unittest
import uuid

import numpy as np

from tools.export_kws_causal_w8a8_bundle import (
    DEFAULT_SOURCE, GraphBuilder, coefficients, write_bundle,
)
from tools.kws_causal_graph_reference import CausalGraphReference, convolution, rne
from tools.w8a8_bundle_reader import load_bundle, BundleIntegrityError


@contextmanager
def test_directory():
    # Inherit workspace ACLs; mode-0700 tempfile dirs reject the Windows sandbox
    # secondary token. Retain the small test output for inspection.
    path = Path(__file__).resolve().parents[1] / "build/kws_causal_v1/export_tests" / uuid.uuid4().hex
    path.mkdir(parents=True)
    yield path


class CausalArithmeticTests(unittest.TestCase):
    def test_signed_rne_extremes(self):
        np.testing.assert_array_equal(
            rne([-7, -5, -3, -1, 1, 3, 5, 7], 1), [-4, -2, -2, 0, 0, 2, 2, 4]
        )
        np.testing.assert_array_equal(rne([-(1 << 63), (1 << 63) - 1], 63), [-1, 1])
        np.testing.assert_array_equal(rne([-128, 127], 0), [-128, 127])

    def test_coefficients_signed_and_precision(self):
        x = np.array([-2.13, -0.0001, 0.0, 1.0 / 101, 23.2])
        m, s = coefficients(x)
        np.testing.assert_allclose(m * np.exp2(-s), x, rtol=1e-7, atol=1e-9)
        with self.assertRaises(OverflowError):
            coefficients([1e12])

    def test_causal_tap_order_dilation_and_frequency(self):
        x = np.arange(1, 16, dtype=np.int8).reshape(1, 1, 3, 5)
        weight = np.array([[[[1, 10, 100]]]], np.int8)
        spec = dict(stride=[1, 1], dilation=[1, 2], padding=[0, 2], causal_w=True, groups=1)
        actual = convolution(x, weight, spec)
        expected = np.zeros_like(actual)
        for f in range(3):
            for t in range(5):
                expected[0, 0, f, t] = sum(
                    int(x[0, 0, f, t + 2 * k - 4]) * int(weight[0, 0, 0, k])
                    for k in range(3) if t + 2 * k - 4 >= 0
                )
        np.testing.assert_array_equal(actual, expected)
        altered = x.copy()
        altered[..., 3:] = -127
        np.testing.assert_array_equal(convolution(altered, weight, spec)[..., :3], actual[..., :3])
        self.assertEqual(actual.shape, x.shape)

    def test_head_same_h_and_classifier_valid_h(self):
        x = np.ones((1, 1, 5, 7), np.int8)
        w = np.ones((1, 1, 5, 5), np.int8)
        head = dict(stride=[2, 1], dilation=[1, 1], padding=[2, 2], causal_w=True, groups=1)
        classifier = dict(stride=[1, 1], dilation=[1, 1], padding=[0, 2], causal_w=True, groups=1)
        self.assertEqual(convolution(x, w, head).shape, (1, 1, 3, 7))
        self.assertEqual(convolution(x, w, classifier).shape, (1, 1, 1, 7))
        self.assertEqual(int(convolution(x, w, classifier)[0, 0, 0, 0]), 5)

    def test_bundle_writer_integrity_and_no_overwrite(self):
        with test_directory() as tmp:
            path = Path(tmp) / "bundle"
            write_bundle(path, {"payload": np.array([-128, 0, 127], np.int8)}, {})
            self.assertEqual(load_bundle(path).read_values("payload"), (-128, 0, 127))
            with self.assertRaises(FileExistsError):
                write_bundle(path, {"payload": np.array([1], np.int8)}, {})
            file = path / "0000_payload.bin"
            file.write_bytes(b"\x00\x00\x7f")
            with self.assertRaises(BundleIntegrityError):
                load_bundle(path)

    def test_residual_rounds_once_after_branch_alignment(self):
        arrays = dict(m=np.asarray(1, "<i4"), s=np.asarray(1, "<i4"))
        quant = dict(multiplier={"tensor": "m"}, shift={"tensor": "s"})
        node = dict(name="test", op="add", inputs=["input", "input"],
                    spec=dict(requants=[quant, quant], relu=False))
        with test_directory() as tmp:
            path = tmp / "bundle"
            write_bundle(path, arrays, {}, dict(nodes=[node]))
            x = np.ones((1, 1, 40, 1), np.int8)
            x[:, :, 20:] = -1
            actual, _ = CausalGraphReference(path).run(x, stop_after="test")
            # round(0.5+0.5)=1 and round(-0.5-0.5)=-1, rather than 0+0.
            np.testing.assert_array_equal(actual, x)

    def test_ssn_uses_frequency_group_not_time_group(self):
        arrays = dict(w=np.ones((1, 1, 1, 1), np.int8), bias=np.zeros(1, "<i4"),
                      m=np.ones((1, 5), "<i4"), s=np.zeros((1, 5), "<i4"),
                      offset=np.asarray([[10, 20, 30, 40, 50]], "<i8"))
        spec = dict(weight={"tensor": "w"}, bias={"tensor": "bias"},
                    multiplier={"tensor": "m"}, shift={"tensor": "s"}, offset={"tensor": "offset"},
                    stride=[1, 1], dilation=[1, 1], padding=[0, 0], groups=1,
                    frequency_groups=5, relu=False)
        node = dict(name="test", op="ssn_conv2d", inputs=["input"], spec=spec)
        with test_directory() as tmp:
            path = tmp / "bundle"
            write_bundle(path, arrays, {}, dict(nodes=[node]))
            x = np.ones((1, 1, 40, 3), np.int8)
            actual, _ = CausalGraphReference(path).run(x, stop_after="test")
            expected = np.broadcast_to((11 + 10 * (np.arange(40) // 8))[None, None, :, None], x.shape)
            np.testing.assert_array_equal(actual, expected)


class FrozenCausalSourceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import torch
        setup = DEFAULT_SOURCE / "project/t/a/rtl/v1/research/bcresnet_setup"
        cls.cp = torch.load(DEFAULT_SOURCE / "runtime/runs/gscv2_causal_full_seed0/best.pth",
                            map_location="cpu", weights_only=False)
        cls.q = torch.load(setup / "v2_full_mse_diagnosis/int8_weights_scales.pth",
                          map_location="cpu", weights_only=False)
        cls.network = json.loads((setup / "exports/v2_full_integer_seed0/network.json").read_text())

    def build(self):
        builder = GraphBuilder(self.cp["model"], self.q, self.network)
        graph = builder.build()
        return builder, graph

    def test_topology_boundaries_and_finite_future_independence(self):
        builder, graph = self.build()
        self.assertEqual(len(graph["nodes"]), 81)
        self.assertEqual(sum(n["spec"].get("causal_w", False) for n in graph["nodes"]), 14)
        analytic = [x for x in builder.ledger if x["provenance"].startswith("analytical")]
        self.assertEqual(len(analytic), 25)  # 12 pre-LUT, 12 pointwise, 1 logits.
        self.assertEqual(sum(x.size for n, x in builder.arrays.items() if n.endswith(".weight")), 6804)
        with test_directory() as tmp:
            path = Path(tmp) / "bundle"
            write_bundle(path, builder.arrays, {}, graph)
            oracle = CausalGraphReference(path)
            rng = np.random.default_rng(20261020)
            x = rng.integers(-128, 128, (1, 1, 40, 117), dtype=np.int16).astype(np.int8)
            changed = x.copy()
            changed[..., 80:] = rng.integers(-128, 128, changed[..., 80:].shape, dtype=np.int16).astype(np.int8)
            with self.assertRaisesRegex(ValueError, "requires 101 frames"):
                oracle.run(x)
            with self.assertRaisesRegex(ValueError, "Unknown stop_after"):
                oracle.run(x, stop_after="missing_node")
            _, captures = oracle.run(x, stop_after="classifier_project")
            _, altered = oracle.run(changed, stop_after="classifier_project")
            self.assertEqual(len(captures), 79)
            comparisons = 0
            for key in captures:
                np.testing.assert_array_equal(captures[key][..., :80], altered[key][..., :80], err_msg=key)
                comparisons += captures[key][..., :80].size
            self.assertGreater(comparisons, 300000)
            self.assertEqual(captures["classifier_project"].shape, (1, 32, 1, 117))

    def test_export_is_deterministic_without_reading_golden(self):
        a, ga = self.build()
        b, gb = self.build()
        self.assertEqual(ga, gb)
        self.assertEqual(a.ledger, b.ledger)
        for name in a.arrays:
            np.testing.assert_array_equal(a.arrays[name], b.arrays[name])
        # Zero-gamma BN channels must be finite encoded constants, not overflow.
        biases = [x for name, x in a.arrays.items() if name.endswith(".bias")]
        self.assertTrue(all(x.dtype == np.dtype("<i4") for x in biases))
        self.assertTrue(all(np.max(np.abs(x.astype(np.int64))) < 1 << 31 for x in biases))

    def test_wrong_source_weights_rejected(self):
        altered = {**self.q, "weights": dict(self.q["weights"])}
        source = "classifier.5"
        wrong = dict(altered["weights"][source])
        wrong["q"] = wrong["q"].clone()
        wrong["q"][0, 0, 0, 0] = -127 if int(wrong["q"][0, 0, 0, 0]) != -127 else 127
        altered["weights"][source] = wrong
        with self.assertRaisesRegex(ValueError, "do not belong to checkpoint"):
            GraphBuilder(self.cp["model"], altered, self.network).build()


if __name__ == "__main__":
    unittest.main()
