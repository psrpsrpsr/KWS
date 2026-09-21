"""Host-side fail-closed verdict tests; these are not simulator test passes."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

PATH = Path(__file__).resolve().parents[1] / "scripts/run_abi2_uvm.py"
SPEC = importlib.util.spec_from_file_location("run_abi2_uvm", PATH)
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)


def good_log(suite="probe", checks=12, observed=12, pending=0):
    return (f"ABI2_UVM_RESULT suite={suite} checks={checks} observed={observed} pending={pending}\n"
            "UVM_ERROR : 0\nUVM_FATAL : 0\n")


class VerdictTests(unittest.TestCase):
    def test_clean_pass(self):
        self.assertTrue(runner.evaluate_uvm(good_log(), 0, "probe")["passed"])

    def test_fail_conditions(self):
        cases = [("", 0, False), (good_log(), 1, False), (good_log(), 0, True),
                 (good_log(checks=0), 0, False), (good_log(observed=0), 0, False),
                 (good_log(pending=1), 0, False), (good_log("wrong"), 0, False),
                 (good_log()+good_log(), 0, False),
                 (good_log().replace("UVM_ERROR : 0", "UVM_ERROR : 1"), 0, False),
                 (good_log()+"Fatal: tool failure\n", 0, False),
                 (good_log()+"UVM_ERROR @ 10: checker [X] hidden by summary\n", 0, False)]
        for log, code, timeout in cases:
            with self.subTest(log=log, code=code, timeout=timeout):
                self.assertFalse(runner.evaluate_uvm(log, code, "probe", timeout)["passed"])

    def test_expected_checker_rejection(self):
        log = ("UVM_ERROR file.sv(1) @ 10: uvm_test_top.sink [CHK_PROBE_DATA] mismatch\n"
               +good_log().replace("UVM_ERROR : 0", "UVM_ERROR : 1"))
        verdict=runner.evaluate_uvm(log, 0, "probe")
        self.assertFalse(verdict["passed"])
        self.assertTrue(runner.expected_rejection(log, verdict, "CHK_PROBE_DATA"))
        self.assertFalse(runner.expected_rejection(log, verdict, "WRONG_CHECKER"))
        self.assertFalse(runner.expected_rejection(log, verdict, "CHK_PROBE_DATA", True))
        for badlog, exit_code in ((log, 1), (log+good_log(), 0),
                                  (log.replace("checks=12", "checks=0"), 0),
                                  (log+"ERROR: engine communication failed\n",0)):
            self.assertFalse(runner.expected_rejection(badlog, runner.evaluate_uvm(badlog,exit_code,"probe"), "CHK_PROBE_DATA"))

    def test_extra_error_not_waived(self):
        log = ("UVM_ERROR @ 10: sink [CHK_PROBE_DATA] mismatch\n"
               "UVM_ERROR @ 11: sink [OTHER] unrelated\n"
               +good_log().replace("UVM_ERROR : 0", "UVM_ERROR : 2"))
        self.assertFalse(runner.expected_rejection(log, runner.evaluate_uvm(log,0,"probe"), "CHK_PROBE_DATA"))

    def test_include_inventory_and_fail_closed_missing(self):
        source=runner.TB / "probe/abi2_sva_probe.sv"
        entries=runner.source_inventory([source], [])
        self.assertEqual(len(entries),1)
        self.assertTrue(all(len(entry["sha256"])==64 for entry in entries))
        with patch.object(Path, "read_text", return_value='`include "absent.svh"\n'):
            with self.assertRaises(FileNotFoundError):
                runner.source_inventory([source], [])


if __name__ == "__main__":
    unittest.main()
