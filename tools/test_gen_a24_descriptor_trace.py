#!/usr/bin/env python3
"""Unit tests for the simulation-only legacy-A24 trace staging helper."""

from __future__ import annotations

import copy
import json
from pathlib import Path
import unittest

from gen_a24_descriptor_trace import (
    COUNT_FILE,
    HASH_FILE,
    NAMES_FILE,
    TRACE_FILE,
    TraceError,
    build_trace,
)


ROOT = Path(__file__).resolve().parents[1]
FULL69_MANIFEST = ROOT / "model/v1/generated/kws_nfu69/manifest.json"


def minimal_manifest() -> dict[str, object]:
    return {
        "npu_abi_version": "1.2",
        "model": {"profile": 1, "descriptor_count": 1},
        "descriptors": [
            {
                "index": 0,
                "name": "op0",
                "expected_output_count": 2,
            }
        ],
        "golden": {"intermediates": {"op0": [-1, 2]}},
    }


class DescriptorTraceTests(unittest.TestCase):
    def test_real_full69_manifest(self) -> None:
        manifest = json.loads(FULL69_MANIFEST.read_text(encoding="utf-8"))
        artifacts = build_trace(manifest)
        counts = artifacts[COUNT_FILE].splitlines()
        hashes = artifacts[HASH_FILE].splitlines()
        names = artifacts[NAMES_FILE].splitlines()

        self.assertEqual(len(counts), 69)
        self.assertEqual(len(hashes), 69)
        self.assertEqual(len(names), 69)
        self.assertEqual(sum(int(value, 16) for value in counts), 418_588)
        self.assertEqual(artifacts[TRACE_FILE].count("\n"), 418_588)
        self.assertEqual(names[0], "00 header_conv5x5_bn_relu")
        self.assertEqual(names[-1], "68 classifier_fc_bias")
        self.assertEqual(hashes[0], "f4ec924c6eb809fd")
        self.assertEqual(hashes[-1], "a333e528833668b8")

    def test_rejects_nonlegacy_abi_or_profile(self) -> None:
        for field, value in (("profile", 2), ("abi", "2.0")):
            with self.subTest(field=field):
                manifest = minimal_manifest()
                if field == "profile":
                    manifest["model"]["profile"] = value  # type: ignore[index]
                else:
                    manifest["npu_abi_version"] = value
                with self.assertRaisesRegex(TraceError, "legacy profile 1 / ABI 1.2"):
                    build_trace(manifest)

    def test_rejects_a24_element_overflow(self) -> None:
        for value in (-(1 << 23) - 1, 1 << 23):
            with self.subTest(value=value):
                manifest = minimal_manifest()
                manifest["golden"]["intermediates"]["op0"][0] = value  # type: ignore[index]
                with self.assertRaisesRegex(TraceError, "outside signed A24"):
                    build_trace(manifest)

    def test_rejects_count_or_name_mismatch(self) -> None:
        bad_count = minimal_manifest()
        bad_count["descriptors"][0]["expected_output_count"] = 3  # type: ignore[index]
        with self.assertRaisesRegex(TraceError, "tensor length 2 != expected count 3"):
            build_trace(bad_count)

        missing_name = minimal_manifest()
        missing_name["descriptors"][0]["name"] = "absent"  # type: ignore[index]
        with self.assertRaisesRegex(TraceError, "missing golden.intermediates"):
            build_trace(missing_name)

        no_name_field = copy.deepcopy(minimal_manifest())
        del no_name_field["descriptors"][0]["name"]  # type: ignore[index]
        with self.assertRaisesRegex(TraceError, "name must be non-empty"):
            build_trace(no_name_field)


if __name__ == "__main__":
    unittest.main()
