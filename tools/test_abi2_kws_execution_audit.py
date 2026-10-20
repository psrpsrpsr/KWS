"""Provenance-gate negative tests; no simulator, DUT, or archived artifact edits."""
from __future__ import annotations

import copy
import json
from pathlib import Path
import shutil
import unittest
import uuid

from scripts import audit_abi2_kws_execution_coverage as auditor


class AuditProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.work = auditor.ROOT / "build" / ("kws-audit-unit-" + uuid.uuid4().hex)
        self.work.mkdir()

    def tearDown(self):
        target = self.work.resolve()
        build = (auditor.ROOT / "build").resolve()
        if target.parent != build or not target.name.startswith("kws-audit-unit-"):
            raise RuntimeError("unsafe unit-test cleanup path")
        shutil.rmtree(target)

    def artifact(self, name, payload=b"original"):
        path = self.work / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(payload)
        return auditor.inventory(path)

    def snapshot(self):
        prefix = "xsim.dir/" + auditor.SNAPSHOT + "/"
        return [self.artifact(prefix + "xsimk.exe"), self.artifact(prefix + "xsim.mem")]

    def stage_report(self):
        options = dict(seed=7, jobs=2, timeout=60, tool_bin=self.work / "tools")
        commands, _, _ = auditor.expected_commands(self.work, options, [self.work / "design.sv"])
        rows = []
        for name in auditor.STAGES:
            log = self.work / (name + ".log")
            log.write_text("xsim v2021.1\n" if name.startswith("version_") else "finished\n")
            rows.append(dict(stage=name, command=copy.deepcopy(commands[name]), cwd=str(self.work), log=str(log),
                             exit_code=1 if name == "version_xsim" else 0, timeout=False, timeout_seconds=60, elapsed_seconds=1))
        report = dict(seed=7, jobs=2, planned_commands={k: copy.deepcopy(commands[k]) for k in ("compile", "elaborate", "simulate")}, stages=rows)
        return report, options, commands

    def test_unmodified_inventory_passes(self):
        row = self.artifact("source.sv")
        self.assertEqual(len(auditor.verify_inventory([row], "source")), 1)

    def test_same_size_hash_change_rejected(self):
        row = self.artifact("source.sv", b"before")
        Path(row["path"]).write_bytes(b"after!")
        with self.assertRaisesRegex(ValueError, "size/hash changed"):
            auditor.verify_inventory([row], "source")

    def test_missing_artifact_rejected(self):
        row = self.artifact("source.sv")
        Path(row["path"]).unlink()
        with self.assertRaisesRegex(ValueError, "missing artifact"):
            auditor.verify_inventory([row], "source")

    def test_duplicate_inventory_rejected(self):
        row = self.artifact("source.sv")
        with self.assertRaisesRegex(ValueError, "duplicate artifact"):
            auditor.verify_inventory([row, row.copy()], "source")

    def test_relative_inventory_rejected(self):
        row = self.artifact("source.sv")
        row["path"] = "source.sv"
        with self.assertRaisesRegex(ValueError, "absolute"):
            auditor.verify_inventory([row], "source")

    def test_empty_inventory_rejected(self):
        with self.assertRaisesRegex(ValueError, "empty inventory"):
            auditor.verify_inventory([], "source")

    def test_empty_file_rejected(self):
        with self.assertRaisesRegex(ValueError, "malformed size/hash"):
            auditor.verify_inventory([self.artifact("source.sv", b"")], "source")

    def test_missing_required_source_membership_rejected(self):
        a, b = self.artifact("a.sv"), self.artifact("b.sv")
        with self.assertRaisesRegex(ValueError, "membership"):
            auditor.verify_exact_inventory([a], [a, b], "source")

    def test_exact_snapshot_passes(self):
        self.assertEqual(len(auditor.verify_snapshot(self.snapshot(), self.work)), 2)

    def test_uncaptured_snapshot_uppercase_dll_rejected(self):
        rows = self.snapshot()
        self.artifact("xsim.dir/" + auditor.SNAPSHOT + "/injected.DLL")
        with self.assertRaisesRegex(ValueError, "missing or extra"):
            auditor.verify_snapshot(rows, self.work)

    def test_changed_snapshot_rejected(self):
        rows = self.snapshot()
        Path(rows[0]["path"]).write_bytes(b"changed!")
        with self.assertRaisesRegex(ValueError, "size/hash changed"):
            auditor.verify_snapshot(rows, self.work)

    def test_omitted_snapshot_executable_rejected(self):
        rows = self.snapshot()
        with self.assertRaisesRegex(ValueError, "missing captured xsimk"):
            auditor.verify_snapshot(rows[1:], self.work)

    def test_snapshot_external_artifact_rejected(self):
        rows = self.snapshot() + [self.artifact("elsewhere/extra.dll")]
        with self.assertRaisesRegex(ValueError, "outside exact"):
            auditor.verify_snapshot(rows, self.work)

    def test_non_snapshot_extension_rejected(self):
        rows = self.snapshot() + [self.artifact("xsim.dir/" + auditor.SNAPSHOT + "/xsimkernel.log")]
        with self.assertRaisesRegex(ValueError, "extension allowlist"):
            auditor.verify_snapshot(rows, self.work)

    def test_prepare_only_rejected(self):
        with self.assertRaisesRegex(ValueError, "prepared-only"):
            auditor.runner_options(["scripts/run_abi2_kws_execution_coverage.py"])

    def test_duplicate_seed_rejected(self):
        with self.assertRaisesRegex(ValueError, "duplicate flag"):
            auditor.runner_options(["scripts/run_abi2_kws_execution_coverage.py", "--execute", "--seed", "1", "--seed", "7"])

    def test_unsupported_jobs_rejected(self):
        with self.assertRaisesRegex(ValueError, "invalid seed/jobs"):
            auditor.runner_options(["scripts/run_abi2_kws_execution_coverage.py", "--execute", "--jobs", "3"])

    def test_recorded_stage_plan_passes(self):
        report, options, commands = self.stage_report()
        self.assertEqual(len(auditor.verify_stages(report, self.work, options, commands)), 6)

    def test_wrong_report_seed_rejected(self):
        report, options, commands = self.stage_report()
        report["seed"] = 1
        with self.assertRaisesRegex(ValueError, "seed/jobs"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_missing_stage_rejected(self):
        report, options, commands = self.stage_report()
        report["stages"].pop(3)
        with self.assertRaisesRegex(ValueError, "missing, duplicate or reordered"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_actual_command_diverges_rejected(self):
        report, options, commands = self.stage_report()
        report["stages"][-1]["command"] += ["--sv_seed", "19"]
        with self.assertRaisesRegex(ValueError, "executed command differs"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_forged_plan_and_command_rejected(self):
        report, options, commands = self.stage_report()
        report["planned_commands"]["simulate"][-1] = '"ABI2_KWS_EXEC_MAP=another.mem"'
        report["stages"][-1]["command"] = report["planned_commands"]["simulate"].copy()
        with self.assertRaisesRegex(ValueError, "planned commands differ"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_wrong_version_rejected(self):
        report, options, commands = self.stage_report()
        (self.work / "version_xelab.log").write_text("xelab v2019.2\n")
        with self.assertRaisesRegex(ValueError, "tool version"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_error_despite_zero_exit_rejected(self):
        report, options, commands = self.stage_report()
        (self.work / "simulate.log").write_text("ERROR: failure\n")
        with self.assertRaisesRegex(ValueError, "tool error"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_timeout_rejected(self):
        report, options, commands = self.stage_report()
        report["stages"][-1]["timeout"] = True
        with self.assertRaisesRegex(ValueError, "process outcome"):
            auditor.verify_stages(report, self.work, options, commands)

    def test_output_cannot_overwrite_raw_report(self):
        path = self.work / "report.json"
        path.write_text("{}")
        with self.assertRaisesRegex(ValueError, "original report"):
            auditor.main([str(path), "--output", str(path)])
        self.assertEqual(path.read_text(), "{}")

    def test_output_cannot_overwrite_other_artifact(self):
        path = self.work / "manifest.json"
        path.write_text(json.dumps({"format": "original_manifest"}))
        before = path.read_bytes()
        with self.assertRaisesRegex(ValueError, "refusing to overwrite"):
            auditor.main([str(self.work / "report.json"), "--output", str(path)])
        self.assertEqual(path.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
