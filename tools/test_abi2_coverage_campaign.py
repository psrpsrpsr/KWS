"""Host checks for campaign selection and snapshot authentication; no simulator."""
import copy
import sys
import shutil
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from extend_abi2_uvm_coverage import select_new_runs, validate_completed_plan, verified_workers, verify_hashes
from run_abi2_uvm import source_inventory


def campaign():
    return dict(selected_cases=["first", "second"],
                selected_runs=[dict(case="first", seed=1), dict(case="second", seed=1)],
                runs=[dict(case="second", seed=1), dict(case="first", seed=1)])


class CoverageCampaignTest(unittest.TestCase):
    def test_new_seed_keeps_existing_case_and_excludes_only_prior_pairs(self):
        selected = select_new_runs(campaign(), ["first", "third", "first"], [1, 2, 2])
        self.assertEqual(selected, [dict(case="third", seed=1), dict(case="first", seed=2),
                                    dict(case="third", seed=2)])

    def test_identical_selection_has_no_new_runs(self):
        self.assertEqual(select_new_runs(campaign(), ["first", "second"], [1]), [])

    def test_completion_is_order_independent(self):
        self.assertEqual(validate_completed_plan(campaign()), [("first", 1), ("second", 1)])

    def test_missing_planned_run_is_rejected(self):
        report = campaign()
        report["runs"].pop()
        with self.assertRaisesRegex(ValueError, "missing"):
            validate_completed_plan(report)

    def test_same_count_duplicate_run_cannot_replace_missing_run(self):
        report = campaign()
        report["runs"][1] = report["runs"][0].copy()
        with self.assertRaisesRegex(ValueError, "duplicate"):
            validate_completed_plan(report)

    def test_unexpected_seed_cannot_replace_planned_seed(self):
        report = campaign()
        report["runs"][0]["seed"] = 2
        with self.assertRaisesRegex(ValueError, "missing or unexpected"):
            validate_completed_plan(report)

    def test_duplicate_plan_is_rejected(self):
        report = campaign()
        report["selected_runs"].append(report["selected_runs"][0].copy())
        with self.assertRaisesRegex(ValueError, "duplicate planned"):
            validate_completed_plan(report)

    def test_selected_case_list_must_match_plan(self):
        report = campaign()
        report["selected_cases"].append("unplanned")
        with self.assertRaisesRegex(ValueError, "selected_cases"):
            validate_completed_plan(report)

    def test_legacy_one_run_per_case_is_supported_for_selection(self):
        report = campaign()
        del report["selected_runs"]
        self.assertEqual(select_new_runs(report, ["first"], [2]), [dict(case="first", seed=2)])

    def test_invalid_seed_is_rejected(self):
        for value in (-1, True, "2"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                select_new_runs(campaign(), ["first"], [value])


class SnapshotAuthenticationTest(unittest.TestCase):
    def setUp(self):
        temporary_root = Path(__file__).resolve().parents[1] / "build"
        temporary_root.mkdir(exist_ok=True)
        # Python 3.13's mode-0700 TemporaryDirectory ACL excludes this sandbox token.
        self.temp = temporary_root / ("coverage-campaign-test-" + uuid.uuid4().hex)
        self.temp.mkdir()
        def cleanup():
            resolved = self.temp.resolve()
            if resolved.parent != temporary_root.resolve():
                raise ValueError("test directory escaped its build root")
            shutil.rmtree(resolved)
        self.addCleanup(cleanup)
        self.worker = self.temp / "worker_0"
        self.snapshot = self.worker / "xsim.dir/exception_snapshot"
        self.snapshot.mkdir(parents=True)
        self.executable = self.snapshot / "xsimk.exe"
        self.executable.write_bytes(b"original compiled simulator")
        self.runtime = self.snapshot / "xsim.mem"
        self.runtime.write_bytes(b"compiled initial memory")
        self.record = dict(worker=0, cwd=str(self.worker), snapshot="exception_snapshot",
                           files=source_inventory([self.executable, self.runtime], []))
        self.report = dict(compiled_snapshots=[self.record], stages=[dict(
            stage="elaborate_worker_0", cwd=str(self.worker), exit_code=0, timeout=False)])

    def test_unchanged_snapshot_can_be_reused(self):
        self.assertEqual(verified_workers(self.report), [self.record])

    def test_modified_executable_rejects_reuse_even_with_same_size(self):
        self.executable.write_bytes(b"X" * self.executable.stat().st_size)
        with self.assertRaisesRegex(ValueError, "changed compiled snapshot"):
            verified_workers(self.report)

    def test_missing_original_snapshot_manifest_requires_rebuild(self):
        del self.report["compiled_snapshots"]
        with self.assertRaisesRegex(ValueError, "rebuild"):
            verified_workers(self.report)

    def test_added_runtime_file_is_not_silently_accepted(self):
        (self.snapshot / "unexpected.dll").write_bytes(b"other version")
        with self.assertRaisesRegex(ValueError, "file set"):
            verified_workers(self.report)

    def test_two_snapshots_for_same_worker_are_rejected(self):
        self.report["compiled_snapshots"].append(copy.deepcopy(self.record))
        with self.assertRaisesRegex(ValueError, "uniquely"):
            verified_workers(self.report)

    def test_snapshot_of_another_worker_is_rejected(self):
        self.record["worker"] = 1
        with self.assertRaisesRegex(ValueError, "uniquely"):
            verified_workers(self.report)

    def test_removed_source_is_rejected_before_reuse(self):
        entries = source_inventory([self.runtime], [])
        self.runtime.unlink()
        with self.assertRaisesRegex(ValueError, "changed source"):
            verify_hashes(entries, "source")


if __name__ == "__main__":
    unittest.main()
