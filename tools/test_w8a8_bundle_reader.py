#!/usr/bin/env python3
"""Tests for the dependency-free W8A8 bundle reader."""

from __future__ import annotations

from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import shutil
import struct
import unittest
import uuid

try:
    import w8a8_bundle_reader as reader
except ModuleNotFoundError:  # Support ``python -m unittest tools.test_...``.
    from tools import w8a8_bundle_reader as reader


REAL_BUNDLE_ROOT = Path(
    r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1"
)


class SyntheticBundle:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.payloads = {
            "a_i1": ("a_i1.bin", "|i1", [4], struct.pack("<bbbb", -128, -1, 0, 127)),
            "b_i4": ("b_i4.bin", "<i4", [2], struct.pack("<ii", -2, 3)),
            "c_i8": ("c_i8.bin", "<i8", [], struct.pack("<q", -(1 << 40))),
            "d_f8": ("d_f8.bin", "<f8", [2], struct.pack("<dd", 1.25, -2.5)),
        }
        self.manifest = self._base_manifest()
        self.write_all()

    def _base_manifest(self) -> dict[str, object]:
        tensors = []
        bundle_digest = hashlib.sha256()
        for name, (filename, dtype, shape, data) in sorted(self.payloads.items()):
            (self.root / filename).write_bytes(data)
            tensors.append(
                {
                    "name": name,
                    "file": filename,
                    "dtype": dtype,
                    "shape": shape,
                    "nbytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                }
            )
            encoded_name = name.encode("utf-8")
            bundle_digest.update(struct.pack("<I", len(encoded_name)))
            bundle_digest.update(encoded_name)
            bundle_digest.update(struct.pack("<Q", len(data)))
            bundle_digest.update(data)
        return {
            "format": reader.FORMAT_NAME,
            "version": reader.FORMAT_VERSION,
            "endianness": "little",
            "bundle_sha256": bundle_digest.hexdigest(),
            "tensors": tensors,
            "graph": {"nodes": [{"id": 0}]},
            "metadata": {"format": "synthetic_test"},
        }

    def write_manifest(self) -> None:
        encoded = (json.dumps(self.manifest, sort_keys=True, separators=(",", ":")) + "\n").encode(
            "utf-8"
        )
        (self.root / reader.MANIFEST_FILENAME).write_bytes(encoded)
        digest = hashlib.sha256(encoded).hexdigest()
        (self.root / reader.MANIFEST_HASH_FILENAME).write_text(
            f"{digest}  {reader.MANIFEST_FILENAME}\n", encoding="ascii"
        )

    def write_all(self) -> None:
        self.write_manifest()


class BundleReaderTests(unittest.TestCase):
    def setUp(self) -> None:
        # Avoid tempfile.TemporaryDirectory: its Windows ACL hardening can make
        # the child inaccessible to a managed runner even when the parent is
        # writable.  mkdir inherits the workspace ACL.
        base = Path(__file__).resolve().parents[1] / "tmp"
        base.mkdir(exist_ok=True)
        while True:
            self.root = base / f"w8a8_bundle_reader_test_{uuid.uuid4().hex}"
            try:
                self.root.mkdir()
                break
            except FileExistsError:
                continue
        self.fixture = SyntheticBundle(self.root)

    def tearDown(self) -> None:
        shutil.rmtree(self.root)

    def test_valid_bundle_reads_raw_and_typed_values(self) -> None:
        bundle = reader.load_bundle(self.root)
        self.assertEqual(bundle.names, ("a_i1", "b_i4", "c_i8", "d_f8"))
        self.assertEqual(bundle.read_bytes("a_i1"), struct.pack("<bbbb", -128, -1, 0, 127))
        self.assertEqual(bundle.read_values("a_i1"), (-128, -1, 0, 127))
        self.assertEqual(bundle.read_values("b_i4"), (-2, 3))
        self.assertEqual(bundle.read_values("c_i8"), (-(1 << 40),))
        self.assertEqual(bundle.read_values("d_f8"), (1.25, -2.5))
        self.assertEqual(bundle.record("c_i8").shape, ())
        with self.assertRaises(KeyError):
            bundle.read_bytes("missing")

        summary = reader.audit_summary(bundle)
        self.assertEqual(summary["status"], "PASS")
        self.assertEqual(summary["kind"], "canonical")
        self.assertEqual(summary["tensor_count"], 4)
        self.assertEqual(summary["graph_node_count"], 1)

    def test_cli_emits_audit_summary(self) -> None:
        output = io.StringIO()
        with redirect_stdout(output):
            result = reader.main([str(self.root), "--json"])
        self.assertEqual(result, 0)
        summary = json.loads(output.getvalue())
        self.assertEqual(summary["status"], "PASS")
        self.assertEqual(summary["tensor_count"], 4)

    def test_rejects_payload_tampering(self) -> None:
        payload_path = self.root / "a_i1.bin"
        data = bytearray(payload_path.read_bytes())
        data[0] ^= 0x01
        payload_path.write_bytes(data)
        with self.assertRaisesRegex(reader.BundleIntegrityError, "tensor 'a_i1' SHA256 mismatch"):
            reader.load_bundle(self.root)

    def test_rejects_manifest_tampering_before_semantic_parse(self) -> None:
        manifest_path = self.root / reader.MANIFEST_FILENAME
        manifest_path.write_bytes(manifest_path.read_bytes() + b" ")
        with self.assertRaisesRegex(reader.BundleIntegrityError, "manifest SHA256 mismatch"):
            reader.load_bundle(self.root)

    def test_rejects_ambiguous_or_nonfinite_json(self) -> None:
        manifest_path = self.root / reader.MANIFEST_FILENAME
        hash_path = self.root / reader.MANIFEST_HASH_FILENAME
        for replacement, message in (
            ('"version":1,"version":1', "duplicate JSON key 'version'"),
            ('"version":NaN', "non-finite JSON constant NaN"),
        ):
            with self.subTest(replacement=replacement):
                encoded = manifest_path.read_text(encoding="utf-8").replace(
                    '"version":1', replacement, 1
                ).encode("utf-8")
                manifest_path.write_bytes(encoded)
                hash_path.write_text(
                    f"{hashlib.sha256(encoded).hexdigest()}  {reader.MANIFEST_FILENAME}\n",
                    encoding="ascii",
                )
                with self.assertRaisesRegex(reader.BundleError, message):
                    reader.load_bundle(self.root)
                self.fixture.write_manifest()

    def test_rejects_empty_bundle_and_invalid_unicode_name(self) -> None:
        self.fixture.manifest["tensors"] = []
        self.fixture.manifest["bundle_sha256"] = hashlib.sha256().hexdigest()
        self.fixture.write_manifest()
        with self.assertRaisesRegex(reader.BundleError, "non-empty JSON array"):
            reader.load_bundle(self.root)

        self.fixture = SyntheticBundle(self.root)
        self.fixture.manifest["tensors"][0]["name"] = "\ud800"
        self.fixture.write_manifest()
        with self.assertRaisesRegex(reader.BundleError, "not valid Unicode"):
            reader.load_bundle(self.root)

    def test_rejects_path_escape_even_if_external_file_exists(self) -> None:
        outside = self.root.parent / "outside_w8a8_test.bin"
        outside.write_bytes(self.fixture.payloads["a_i1"][3])
        try:
            tensor = self.fixture.manifest["tensors"][0]
            tensor["file"] = "../outside_w8a8_test.bin"
            self.fixture.write_manifest()
            with self.assertRaisesRegex(reader.BundleError, "forbidden path component"):
                reader.load_bundle(self.root)
        finally:
            outside.unlink(missing_ok=True)

    def test_rejects_unsupported_dtype(self) -> None:
        tensor = self.fixture.manifest["tensors"][1]
        tensor["dtype"] = "<u4"
        self.fixture.write_manifest()
        with self.assertRaisesRegex(reader.BundleError, "dtype.*unsupported"):
            reader.load_bundle(self.root)

    def test_rejects_shape_nbytes_disagreement(self) -> None:
        tensor = self.fixture.manifest["tensors"][1]
        tensor["shape"] = [3]
        self.fixture.write_manifest()
        with self.assertRaisesRegex(reader.BundleError, "dtype/shape requires 12 bytes"):
            reader.load_bundle(self.root)

    def test_rejects_wrong_bundle_digest(self) -> None:
        self.fixture.manifest["bundle_sha256"] = "0" * 64
        self.fixture.write_manifest()
        with self.assertRaisesRegex(reader.BundleIntegrityError, "bundle SHA256 mismatch"):
            reader.load_bundle(self.root)

    def test_cli_failure_is_nonzero_and_concise(self) -> None:
        self.fixture.manifest["version"] = 2
        self.fixture.write_manifest()
        errors = io.StringIO()
        with redirect_stderr(errors):
            result = reader.main([str(self.root)])
        self.assertEqual(result, 2)
        self.assertIn("unsupported manifest.version", errors.getvalue())

    @unittest.skipUnless(
        (REAL_BUNDLE_ROOT / reader.MANIFEST_FILENAME).is_file(),
        "local W8A8 canonical bundle is not installed",
    )
    def test_real_canonical_bundle(self) -> None:
        canonical = reader.load_bundle(REAL_BUNDLE_ROOT)
        self.assertEqual(len(canonical.records), 416)
        self.assertEqual(len(canonical.read_values("graph.nodes.0.spec.bias")), 16)
        first_weight = canonical.record("graph.nodes.0.spec.weight")
        self.assertEqual(first_weight.dtype, "|i1")
        self.assertEqual(first_weight.shape, (16, 1, 5, 5))
        self.assertEqual(reader.audit_summary(canonical)["graph_node_count"], 81)

    @unittest.skipUnless(
        (REAL_BUNDLE_ROOT / "golden" / reader.MANIFEST_FILENAME).is_file(),
        "local W8A8 golden bundle is not installed",
    )
    def test_real_golden_bundle(self) -> None:
        golden_root = REAL_BUNDLE_ROOT / "golden"
        golden = reader.load_bundle(golden_root)
        self.assertEqual(len(golden.records), 85)
        self.assertEqual(golden.record("input").shape, (8, 1, 40, 101))
        summary = reader.audit_summary(golden)
        self.assertEqual(summary["kind"], "golden")
        self.assertEqual(summary["sample_count"], 8)
        self.assertEqual(summary["capture_count"], 81)


if __name__ == "__main__":
    unittest.main(verbosity=2)
