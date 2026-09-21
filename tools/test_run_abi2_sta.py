#!/usr/bin/env python3
"""EDA-free tests for isolated ABI2 timing-baseline orchestration."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest import mock
import uuid


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import run_abi2_sta as runner


class StaRunnerTests(unittest.TestCase):
    def setUp(self):
        test_base = (ROOT / "tmp").resolve()
        test_base.mkdir(exist_ok=True)
        # mkdir's inherited ACL is compatible with the restricted Windows host;
        # tempfile's mode-0700 directory can exclude its sandbox identity.
        self.temp_path = test_base / f"abi2-sta-test-{uuid.uuid4().hex}"
        self.temp_path.mkdir()
        self.addCleanup(self.cleanup_temp, test_base)
        self.root = self.temp_path / "repo"
        self.root.mkdir()
        self.sources = {
            runner.FILELIST: b"# frozen sources\nrtl/v1/abi2/test.sv\n",
            runner.TCL: b"# fixture Tcl\n",
            runner.XDC: b"# fixture constraints\n",
            "rtl/v1/abi2/test.sv": b"module test; endmodule\n",
        }
        for name, payload in self.sources.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(payload)
        self.git = mock.patch.object(runner, "git_state", return_value={
            "head": "012345", "dirty": True, "status_porcelain": " M example.sv"})
        self.git.start()
        self.addCleanup(self.git.stop)

    def cleanup_temp(self, test_base):
        target = self.temp_path.resolve()
        if target.parent != test_base or not target.name.startswith("abi2-sta-test-"):
            raise ValueError("unsafe test cleanup target")
        shutil.rmtree(target)

    def args(self, *extra):
        return runner.argument_parser().parse_args(["--run-dir", "build/test", *extra])

    def invoke(self, args):
        with contextlib.redirect_stdout(io.StringIO()):
            return runner.run(args, self.root)

    def summary(self):
        return json.loads((self.root / "build/test/summary.json").read_text())

    def test_snapshot_exact_bytes_hashes_and_git(self):
        run_dir = self.root / "build/test"
        manifest = runner.create_snapshot(self.root, run_dir)
        self.assertEqual(manifest["git"]["head"], "012345")
        self.assertTrue(manifest["git"]["dirty"])
        entries = {item["path"]: item for item in manifest["files"]}
        self.assertEqual(set(entries), set(self.sources))
        for name, payload in self.sources.items():
            self.assertEqual((run_dir / "snapshot" / name).read_bytes(), payload)
            self.assertEqual(entries[name]["sha256"], hashlib.sha256(payload).hexdigest())
            self.assertEqual(entries[name]["bytes"], len(payload))
        (self.root / "rtl/v1/abi2/test.sv").write_bytes(b"later change")
        self.assertEqual((run_dir / "snapshot/rtl/v1/abi2/test.sv").read_bytes(),
                         self.sources["rtl/v1/abi2/test.sv"])

    def test_nonempty_run_dir_is_never_reused(self):
        run_dir = self.root / "build/test"
        run_dir.mkdir(parents=True)
        marker = run_dir / "preserve.txt"
        marker.write_text("user data")
        with self.assertRaisesRegex(ValueError, "nonempty"):
            runner.create_snapshot(self.root, run_dir)
        self.assertEqual(marker.read_text(), "user data")

    def test_empty_run_dir_is_allowed(self):
        run_dir = self.root / "build/test"
        run_dir.mkdir(parents=True)
        runner.create_snapshot(self.root, run_dir)
        self.assertTrue((run_dir / "manifest.json").is_file())

    def test_traversal_absolute_and_drive_paths_rejected(self):
        for unsafe in ("../outside.sv", "rtl/../outside.sv", "/tmp/outside.sv",
                       "C:/outside.sv", "C:outside.sv", "..\\outside.sv",
                       "\\\\host\\share\\outside.sv"):
            with self.subTest(path=unsafe):
                (self.root / runner.FILELIST).write_text(unsafe + "\n")
                with self.assertRaisesRegex(ValueError, "unsafe"):
                    runner.create_snapshot(self.root, self.root / "build/test")
                self.assertFalse((self.root / "build/test").exists())

    def test_symlink_escape_rejected_if_supported(self):
        outside = self.temp_path / "outside.sv"
        outside.write_text("external")
        link = self.root / "linked.sv"
        try:
            link.symlink_to(outside)
        except OSError:
            self.skipTest("symlinks unavailable")
        with self.assertRaisesRegex(ValueError, "escapes"):
            runner.source_path(self.root, "linked.sv")

    def test_missing_source_rejected_before_output(self):
        (self.root / runner.XDC).unlink()
        with self.assertRaisesRegex(ValueError, "missing"):
            runner.create_snapshot(self.root, self.root / "build/test")
        self.assertFalse((self.root / "build/test").exists())

    def test_default_arguments_and_invalid_numeric_values(self):
        args = runner.argument_parser().parse_args([])
        self.assertEqual(args.tops, ["nfu", "postop", "core"])
        self.assertEqual(args.threads, 1)
        self.assertEqual(args.period_ns, 10.0)
        for flag, value in (("--period-ns", "0"), ("--period-ns", "nan"),
                            ("--period-ns", "inf"), ("--threads", "0"),
                            ("--threads", "9"),
                            ("--tops", "unknown")):
            with self.subTest(flag=flag, value=value), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    runner.argument_parser().parse_args([flag, value])

    def test_dry_run_does_not_launch_eda_or_claim_pass(self):
        with mock.patch.object(runner.subprocess, "run") as launch:
            self.assertEqual(self.invoke(self.args("--dry-run", "--tops", "nfu", "core")), 0)
            launch.assert_not_called()
        result = self.summary()
        self.assertEqual(result["execution_status"], "dry_run")
        self.assertEqual(result["timing_assessment"], "not_assessed_by_runner")
        self.assertEqual([target["top"] for target in result["targets"]],
                         ["abi2_nfu_engine", "abi2_kws_core"])
        self.assertNotIn("PASS", json.dumps(result))
        command = result["targets"][0]["command"]
        tail = command[command.index("-tclargs") + 1:]
        self.assertEqual(len(tail), 6)
        self.assertEqual(tail[2:], ["abi2_nfu_engine", "xc7a100tcsg324-1", "10", "1"])

    def test_failed_top_continues_and_negative_slack_is_not_pass(self):
        calls = []

        def launch(command, **kwargs):
            tail = command[command.index("-tclargs") + 1:]
            calls.append(tail[2])
            self.assertEqual(Path(tail[0]), kwargs["cwd"])
            report_dir = Path(tail[1])
            if tail[2] == "abi2_nfu_engine":
                return subprocess.CompletedProcess(command, 1)
            (report_dir / "metrics.tsv").write_text("key\tvalue\nstatus\tcompleted\nwns_ns\t-3.125\ntns_ns\t-50\n")
            return subprocess.CompletedProcess(command, 0)

        with mock.patch.object(runner.subprocess, "run", side_effect=launch):
            self.assertEqual(self.invoke(self.args("--tops", "nfu", "postop")), 1)
        result = self.summary()
        self.assertEqual(calls, ["abi2_nfu_engine", "abi2_shared_postop"])
        self.assertEqual(result["execution_status"], "failed")
        self.assertEqual(result["targets"][1]["execution_status"], "completed")
        self.assertEqual(result["targets"][1]["metrics"]["wns_ns"], "-3.125")
        self.assertNotIn("PASS", json.dumps(result))

    def test_zero_exit_without_metrics_is_incomplete(self):
        with mock.patch.object(runner.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
            self.assertEqual(self.invoke(self.args("--tops", "nfu")), 1)
        self.assertEqual(self.summary()["targets"][0]["execution_status"], "incomplete")

    def test_missing_metrics_completion_status_is_failure(self):
        def launch(command, **kwargs):
            tail = command[command.index("-tclargs") + 1:]
            (Path(tail[1]) / "metrics.tsv").write_text("wns_ns\t1.0\n")
            return subprocess.CompletedProcess(command, 0)
        with mock.patch.object(runner.subprocess, "run", side_effect=launch):
            self.assertEqual(self.invoke(self.args("--tops", "nfu")), 1)
        target = self.summary()["targets"][0]
        self.assertEqual(target["execution_status"], "failed")
        self.assertIn("status=completed", target["error"])

    def test_duplicate_tops_are_only_run_once(self):
        self.assertEqual(self.invoke(self.args("--dry-run", "--tops", "nfu", "nfu")), 0)
        self.assertEqual(len(self.summary()["targets"]), 1)

    def test_malformed_or_duplicate_metrics_rejected(self):
        path = self.root / "metrics.tsv"
        for payload in ("bad-line\n", "wns\t1\nwns\t2\n", "key\tvalue\n"):
            path.write_text(payload)
            with self.assertRaises(ValueError):
                runner.read_metrics(path)


if __name__ == "__main__":
    unittest.main()
