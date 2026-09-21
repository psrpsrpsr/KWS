"""Audit policy tests; no EDA and no synthetic test passes are created."""
import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import audit_abi2_uvm_runs as audit


class AuditTests(unittest.TestCase):
    def fixture(self):
        stage = {"stage": "run_seed_1", "exit_code": 0, "timeout": False, "log": "unused.log"}
        case = {"suite": "memory", "passed": True, "sources": [{"path": "unused"}],
                "stages": [{"stage": k, "exit_code": 0, "timeout": False, "log": k+".log"} for k in ("compile", "elaborate")],
                "runs": [{"seed": 1, "negative": False, "stage": stage, "harness_passed": True}]}
        report = {"passed": False, "installed_library": [{"path": "unused-library"}],
                  "finished_utc": "2026-09-12T15:00:00Z", "changed_inputs": []}
        log = "ABI2_UVM_RESULT suite=memory checks=20 observed=67 pending=0\nUVM_ERROR : 0\nUVM_FATAL : 0\n"
        return report, case, log

    def test_failed_parent_does_not_relabel_selected_good_suite(self):
        report, case, log = self.fixture()
        with patch.object(audit, "unchanged"), patch.object(Path, "read_text", return_value=log), \
             patch.object(audit, "sha256_file", return_value="abc"):
            result = audit.check_suite(report, case)
        self.assertTrue(result["passed"])
        self.assertFalse(report["passed"])

    def test_recorded_failure_cannot_be_selected(self):
        report, case, _ = self.fixture()
        case["passed"] = False
        with self.assertRaises(ValueError): audit.check_suite(report, case)

    def test_changed_inputs_rejected(self):
        report, case, _ = self.fixture()
        with patch.object(audit, "unchanged", side_effect=ValueError("changed source")):
            with self.assertRaises(ValueError): audit.check_suite(report, case)

    def test_missing_build_or_failed_log_rejected(self):
        report, case, log = self.fixture()
        for variant in ("build", "exit", "empty"):
            broken = copy.deepcopy(case)
            if variant == "build": broken["stages"].pop()
            if variant == "exit": broken["runs"][0]["stage"]["exit_code"] = 1
            badlog = "" if variant == "empty" else log
            with patch.object(audit, "unchanged"), patch.object(Path, "read_text", return_value=badlog):
                with self.assertRaises(ValueError): audit.check_suite(report, broken)

    def test_originally_changed_selected_input_rejected_even_if_restored(self):
        report, case, _ = self.fixture()
        for path in ("unused", "unused-library"):
            report["changed_inputs"] = [path]
            with patch.object(audit, "unchanged"):
                with self.assertRaises(ValueError): audit.check_suite(report, case)

    def test_unfinished_parent_not_selected(self):
        report, case, _ = self.fixture()
        report.pop("finished_utc")
        with self.assertRaises(ValueError): audit.check_suite(report, case)

    def test_build_log_error_not_ignored(self):
        report, case, _ = self.fixture()
        with patch.object(audit, "unchanged"), patch.object(Path, "read_text", return_value="ERROR: failed compile\n"):
            with self.assertRaises(ValueError): audit.check_suite(report, case)

    def test_unrelated_original_changed_input_does_not_invalidate_suite(self):
        report, case, log = self.fixture()
        report["changed_inputs"] = ["unrelated-source.sv"]
        with patch.object(audit, "unchanged"), patch.object(Path, "read_text", return_value=log), \
             patch.object(audit, "sha256_file", return_value="abc"):
            self.assertTrue(audit.check_suite(report, case)["passed"])

    def test_empty_suite_collection_not_pass(self):
        with patch.object(Path, "read_text", return_value='{"format":"abi2_uvm_run","suites":[]}'):
            result = audit.audit([Path("not-used.json")])
        self.assertFalse(result["passed"])
        self.assertEqual(len(result["missing_suites"]), 4)


if __name__ == "__main__": unittest.main()
