"""Recovery tests: byte fidelity, non-destructive conflicts, and unsafe paths."""
from pathlib import Path
import json
import unittest
import uuid

from tools.kws_revision_archive import ROOT, asset_path, create, load_verified, restore


class RevisionArchiveTests(unittest.TestCase):
    def setUp(self):
        self.work = ROOT / "build/revision-archive-tests" / uuid.uuid4().hex
        self.source = self.work / "source"
        self.target = self.work / "target"
        self.archive = self.work / "archive"
        self.source.mkdir(parents=True)
        self.target.mkdir()
        for name, raw in (("build/a.bin", b"\x00\xff\r\n"), ("build/sub/b.txt", b"exact\r\nbytes\n")):
            path = asset_path(self.source, name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
        self.selection = self.work / "selection.json"
        self.selection.write_text(json.dumps(["build/a.bin", "build/sub/b.txt"]), encoding="utf-8")
        create(self.source, self.selection, self.archive, "test")

    def test_restores_exact_bytes_and_is_idempotent(self):
        self.assertEqual(restore(self.target, self.archive), (2, 0))
        self.assertEqual(restore(self.target, self.archive), (0, 2))
        _, payloads = load_verified(self.target, self.archive)
        for path, raw in payloads:
            self.assertEqual(path.read_bytes(), raw)

    def test_conflict_rejected_before_other_files_are_written(self):
        conflicting = self.target / "build/sub/b.txt"
        conflicting.parent.mkdir(parents=True)
        conflicting.write_bytes(b"keep user data")
        with self.assertRaisesRegex(ValueError, "restore conflict"):
            restore(self.target, self.archive)
        self.assertFalse((self.target / "build/a.bin").exists())
        self.assertEqual(conflicting.read_bytes(), b"keep user data")

    def test_rejects_traversal_drives_and_source_code_paths(self):
        for name in ("../escape", "build/../rtl/x.sv", "build//x", "build/./x",
                     "C:/build/x", "build/C:x", "build\\x", "/build/x", "rtl/x.sv"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                asset_path(self.target, name)

    def test_parent_file_conflict_rejected_before_other_writes(self):
        blocker = self.target / "build/sub"
        blocker.parent.mkdir()
        blocker.write_bytes(b"keep parent file")
        with self.assertRaisesRegex(ValueError, "parent conflict"):
            restore(self.target, self.archive)
        self.assertFalse((self.target / "build/a.bin").exists())
        self.assertEqual(blocker.read_bytes(), b"keep parent file")

    def test_corrupt_archive_fails_before_restore(self):
        archive = self.archive / "assets.zip"
        archive.write_bytes(archive.read_bytes() + b"changed")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            restore(self.target, self.archive)
        self.assertFalse((self.target / "build").exists())


if __name__ == "__main__":
    unittest.main()
