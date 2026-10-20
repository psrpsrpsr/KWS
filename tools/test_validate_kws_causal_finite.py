"""Guards for the finite migration comparator, including false-pass prevention."""
import unittest
import numpy as np
from tools.validate_kws_causal_finite import ComparisonError, compare_capture


class FiniteComparatorTests(unittest.TestCase):
    def test_single_bit_corruption_is_numeric_failure(self):
        expected = np.array([[-128, -1, 0, 127]], np.int8)
        actual = expected.copy()
        actual[0, 1] = -2
        with self.assertRaisesRegex(ComparisonError, "PRE_LUT: mismatch at"):
            compare_capture(actual, expected, "PRE_LUT")

    def test_empty_and_broadcast_shapes_do_not_pass(self):
        with self.assertRaisesRegex(ComparisonError, "empty comparison"):
            compare_capture(np.array([], np.int8), np.array([], np.int8), "EMPTY")
        with self.assertRaisesRegex(ComparisonError, "shape"):
            compare_capture(np.zeros((2, 1), np.int8), np.zeros((2,), np.int8), "SHAPE")

    def test_equal_bytes_with_wrong_signedness_do_not_pass(self):
        with self.assertRaisesRegex(ComparisonError, "signed INT8"):
            compare_capture(np.array([255], np.uint8), np.array([-1], np.int8), "DTYPE")


if __name__ == "__main__":
    unittest.main()
