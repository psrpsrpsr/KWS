from pathlib import Path
import json
import os
import subprocess
import sys
import unittest
from unittest.mock import patch, MagicMock
import uuid

from scripts.kws_subprocess import run_logged, ProcessTreeCleanupError


ROOT = Path(__file__).resolve().parents[1]


class LoggedProcessTests(unittest.TestCase):
    def setUp(self):
        self.work = ROOT / "build" / "process-tests" / uuid.uuid4().hex
        self.work.mkdir(parents=True)
        self.log = self.work / "process.log"

    def record(self):
        return json.loads(self.log.with_suffix(".command.json").read_text())

    def test_success_and_nonzero_preserve_output_and_exit_code(self):
        result = run_logged([sys.executable, "-c", "print('hello',flush=True)"],
                            self.work, 10, self.log)
        self.assertEqual(result.returncode, 0)
        self.assertIn("hello", result.stdout)
        self.assertEqual(self.record()["returncode"], 0)
        result = run_logged([sys.executable, "-c", "print('bad');raise SystemExit(7)"],
                            self.work, 10, self.log)
        self.assertEqual(result.returncode, 7)
        self.assertIn("bad", result.stdout)
        self.assertFalse(self.record()["timed_out"])

    def test_timeout_kills_owned_child_and_preserves_live_output(self):
        # A grandchild inherits stdout. PIPE communicate would hang if only the
        # parent was killed. Its delayed sentinel must never be written.
        sentinel = self.work / "child_survived.txt"
        child = ("import time,pathlib; time.sleep(4); "
                 f"pathlib.Path({str(sentinel)!r}).write_text('alive'); time.sleep(30)")
        parent = ("import subprocess,sys,time; "
                  f"p=subprocess.Popen([sys.executable,'-c',{child!r}]); "
                  "print('child='+str(p.pid),flush=True); time.sleep(30)")
        with self.assertRaises(subprocess.TimeoutExpired) as ctx:
            run_logged([sys.executable, "-c", parent], self.work, 1, self.log)
        self.assertIn("child=", ctx.exception.output)
        record = self.record()
        self.assertTrue(record["timed_out"])
        self.assertTrue(record["tree_cleanup_confirmed"])
        self.assertLess(record["elapsed_seconds"], 20)
        # A separate bounded helper waits past the child's scheduled action.
        subprocess.run([sys.executable, "-c", "import time;time.sleep(4)"], timeout=8, check=True)
        self.assertFalse(sentinel.exists(), "owned child survived timeout cleanup")

    def test_spawn_failure_keeps_command_record(self):
        with self.assertRaises(OSError):
            run_logged([str(self.work / "missing-program")], self.work, 1, self.log)
        self.assertIn("error", self.record())
        self.assertIsNone(self.record()["returncode"])

    def test_interrupt_cleanup_failure_is_explicit(self):
        process = MagicMock()
        process.pid = 12345
        process.wait.side_effect = KeyboardInterrupt()
        process.poll.return_value = None
        with patch("scripts.kws_subprocess.subprocess.Popen", return_value=process), \
             patch("scripts.kws_subprocess._terminate_tree",
                   side_effect=ProcessTreeCleanupError("denied")) as cleanup:
            with self.assertRaises(ProcessTreeCleanupError):
                run_logged(["fake"], self.work, 1, self.log)
        cleanup.assert_called_once()
        record = self.record()
        self.assertTrue(record["interrupted"])
        self.assertFalse(record["tree_cleanup_confirmed"])
        self.assertEqual(record["cleanup_error"], "denied")

    def test_keyboard_interrupt_kills_owned_child_and_records_interrupt(self):
        sentinel = self.work/"interrupt_child_survived.txt"
        child = ("import time,pathlib; time.sleep(4); "
                 f"pathlib.Path({str(sentinel)!r}).write_text('alive'); time.sleep(4)")
        parent = ("import subprocess,sys,time; "
                  f"p=subprocess.Popen([sys.executable,'-c',{child!r}]); "
                  "print('child='+str(p.pid),flush=True); time.sleep(8)")
        command = [sys.executable, "-c", parent]
        original_wait = subprocess.Popen.wait
        injected = False

        def interrupted_wait(process, timeout=None):
            nonlocal injected
            if process.args == command and not injected:
                injected = True
                try:
                    original_wait(process, timeout=1)
                except subprocess.TimeoutExpired:
                    raise KeyboardInterrupt()
            return original_wait(process, timeout=timeout)

        with patch.object(subprocess.Popen, "wait", interrupted_wait):
            with self.assertRaises(KeyboardInterrupt):
                run_logged(command, self.work, 10, self.log)
        record = self.record()
        self.assertTrue(record["interrupted"])
        self.assertTrue(record["tree_cleanup_confirmed"])
        self.assertIsNotNone(record["returncode"])
        subprocess.run([sys.executable,"-c","import time;time.sleep(4)"], timeout=8, check=True)
        self.assertFalse(sentinel.exists(), "owned child survived interrupt cleanup")


if __name__ == "__main__":
    unittest.main()
