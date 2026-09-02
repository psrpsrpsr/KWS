#!/usr/bin/env python3
"""Boundary checks for the ABI-1.2 parameter-image address contract."""

from __future__ import annotations

import unittest

import gen_npu_image as image


class ParameterCapacityTest(unittest.TestCase):
    def test_capacity_constants(self) -> None:
        self.assertEqual(image.PARAM_BANK_DEPTH, 512)
        self.assertEqual(image.PARAM_RECORDS, 2048)
        self.assertEqual(image.PARAM_INDEX_BITS, 11)
        self.assertEqual(image.NPU_ABI_VERSION, "1.2")
        self.assertEqual(image.LEGACY_NPU_ABI_VERSION, "1.1")
        self.assertEqual(image.PADS["VALID_H_SAME_W"], 2)

    def test_index_encoding_boundaries(self) -> None:
        expected_rows = {511: 127, 512: 128, 2047: 511}
        for index, expected_row in expected_rows.items():
            with self.subTest(index=index):
                self.assertEqual(
                    image.unsigned_range(index, image.PARAM_INDEX_BITS, "index"),
                    index,
                )
                self.assertEqual(index >> 2, expected_row)
        with self.assertRaisesRegex(image.ImageError, "does not fit unsigned 11-bit"):
            image.unsigned_range(2048, image.PARAM_INDEX_BITS, "index")

    def test_end_exclusive_capacity_boundary(self) -> None:
        image.validate_parameter_range(511, 1, "record511")
        image.validate_parameter_range(512, 1, "record512")
        image.validate_parameter_range(2047, 1, "record2047")
        image.validate_parameter_range(1988, 60, "end2048")
        with self.assertRaisesRegex(image.ImageError, "parameter range overflow"):
            image.validate_parameter_range(2047, 2, "past2048")


if __name__ == "__main__":
    unittest.main()
