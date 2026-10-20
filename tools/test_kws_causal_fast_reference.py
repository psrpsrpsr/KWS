"""Exact-carrier and signed boundary checks for bulk evaluation only."""
from pathlib import Path
import unittest

import numpy as np
import torch

from tools.kws_causal_graph_reference import CausalGraphReference, rne
from tools.kws_causal_fast_reference import FastCausalReference, affine, rne64

ROOT = Path(__file__).resolve().parents[1]


class NativeArithmeticTests(unittest.TestCase):
    def test_signed_full_width_ties_and_shift_zero(self):
        values = [-(1 << 63), -(1 << 63)+1, -1, 0, 1, (1 << 63)-1]
        for shift in range(1, 64):
            half = 1 << (shift-1)
            values += [-half-1, -half, -half+1, half-1, half, half+1]
        a = np.array(values, np.int64)[:, None]
        shifts = np.arange(64)[None, :]
        np.testing.assert_array_equal(rne64(a, shifts), rne(a, shifts))

    def test_overflow_fails_before_native_arithmetic(self):
        with self.assertRaises(OverflowError):
            affine(np.array([1 << 62], np.int64), 4)
        with self.assertRaises(OverflowError):
            affine(np.array([(1 << 63)-1], np.int64), 1, 1)

    def test_old_bundle_all_boundaries_extremes_and_noise(self):
        torch.set_num_threads(1)
        bundle = ROOT/"build/kws_causal_v1/bundle"
        self.assertTrue((bundle/"manifest.json").exists(), "Restore causal release assets first")
        slow, fast = CausalGraphReference(bundle), FastCausalReference(bundle)
        rng = np.random.default_rng(20261020)
        data = rng.integers(-128, 128, size=(4, 1, 40, 101), dtype=np.int16).astype(np.int8)
        data[0] = -128
        data[1] = 127
        data[2] = 0
        expected, columns = slow.run(data)
        actual, accelerated, _ = fast.run(data, capture=True)
        np.testing.assert_array_equal(actual, expected)
        self.assertEqual(len(columns), 81)
        for name, value in columns.items():
            np.testing.assert_array_equal(accelerated[name], value, err_msg=name)


if __name__ == "__main__":
    unittest.main()
