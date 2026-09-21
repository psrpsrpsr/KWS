#!/usr/bin/env python3
"""Static report fixtures for the conservative ABI2 timing analyzer; no EDA."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
from pathlib import Path
import shutil
import sys
import unittest
import uuid


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import analyze_abi2_sta as analyzer


class StaAnalysisTests(unittest.TestCase):
    def setUp(self):
        self.base = (ROOT / "tmp").resolve()
        self.base.mkdir(exist_ok=True)
        self.run_dir = self.base / f"abi2-sta-analysis-test-{uuid.uuid4().hex}"
        self.run_dir.mkdir()
        self.addCleanup(self.cleanup)
        sources = {
            "rtl/v1/abi2/files.f": b"rtl/v1/abi2/test.sv\n",
            "rtl/v1/abi2/test.sv": b"module test; endmodule\n",
            "scripts/check_abi2_sta.tcl": b"# Tcl fixture\n",
            "constraints/abi2_100mhz_ooc.xdc": b"# XDC fixture\n",
        }
        self.manifest = {"git": {"head": "abc", "dirty": True}, "files": []}
        for name, payload in sources.items():
            destination = self.run_dir / "snapshot" / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(payload)
            self.manifest["files"].append({"path": name, "bytes": len(payload),
                                           "sha256": hashlib.sha256(payload).hexdigest()})
        self.summary = {"execution_status": "completed", "period_ns": 10.0,
                        "part": "xc7a100tcsg324-1", "targets": [
                            {"alias": "nfu", "top": "abi2_nfu_engine", "execution_status": "completed"}]}
        self.report = self.run_dir / "reports/nfu"
        self.report.mkdir(parents=True)
        self.metrics = {
            "status": "completed", "top": "abi2_nfu_engine", "part": "xc7a100tcsg324-1",
            "period_ns": "10", "actual_clock_period_ns": "10.000",
            "wns_ns": "1.2", "tns_ns": "0", "whs_ns": "0.2", "ths_ns": "0",
            "register_wns_ns": "1.4", "blackbox_cells": "0", "latch_primitives": "0",
            "mcp_count": "0", "false_path_count": "0", "lut_primitives": "100",
            "ff_primitives": "50", "dsp_primitives": "4", "bram_primitives": "1",
        }
        self.checks = "\n".join(f"{index}. checking {key} (0)"
                                for index, key in enumerate(analyzer.COVERAGE_CHECKS, 1))
        self.flush()
        (self.report / "check_timing.rpt").write_text(self.checks)
        (self.report / "launcher.log").write_text("Tool run completed\n")

    def cleanup(self):
        target = self.run_dir.resolve()
        if target.parent != self.base or not target.name.startswith("abi2-sta-analysis-test-"):
            raise ValueError("unsafe test cleanup target")
        shutil.rmtree(target)

    def flush(self):
        (self.run_dir / "manifest.json").write_text(json.dumps(self.manifest))
        (self.run_dir / "summary.json").write_text(json.dumps(self.summary))
        (self.report / "metrics.tsv").write_text("\n".join(f"{key}\t{value}" for key, value in self.metrics.items()) + "\n")

    def target(self):
        return analyzer.analyze(self.run_dir)["targets"][0]

    def test_nonnegative_is_review_not_signoff(self):
        result = analyzer.analyze(self.run_dir)
        target = result["targets"][0]
        self.assertTrue(result["snapshot_integrity"]["valid"])
        self.assertTrue(target["coverage_valid"])
        self.assertEqual(target["timing_assessment"], "nonnegative_requires_coverage_review")
        self.assertFalse(result["signoff_claimed"])
        self.assertNotIn("PASS", json.dumps(result))

    def test_negative_slack_is_preserved(self):
        self.metrics["wns_ns"] = "-12.345"
        self.metrics["tns_ns"] = "-567.89"
        self.flush()
        target = self.target()
        self.assertEqual(target["slacks"]["wns_ns"], -12.345)
        self.assertEqual(target["timing_assessment"], "post_synth_timing_violated")
        self.assertTrue(target["coverage_valid"])

    def test_mapped_site_usage_is_separate_from_primitive_count(self):
        self.metrics["lut_primitives"] = "17239"
        self.flush()
        (self.report / "utilization.rpt").write_text(
            "| Slice LUTs* | 15561 | 0 | 0 | 63400 | 24.54 |\n"
            "| Slice Registers | 1193 | 0 | 0 | 126800 | 0.94 |\n"
            "| DSPs | 56 | 0 | 0 | 240 | 23.33 |\n"
            "| Block RAM Tile | 0.5 | 0 | 0 | 135 | 0.37 |\n")
        target = self.target()
        self.assertEqual(target["primitive_counts"]["lut_primitives"], 17239)
        self.assertEqual(target["mapped_site_utilization"]["slice_luts"], 15561)
        self.assertEqual(target["mapped_site_utilization"]["block_ram_tiles"], 0.5)

    def test_missing_check_is_unknown_not_valid(self):
        (self.report / "check_timing.rpt").write_text("checking no_clock (0)\n")
        target = self.target()
        self.assertIsNone(target["coverage_valid"])
        self.assertIsNone(target["coverage_checks"]["counts"]["no_input_delay"])

    def test_timing_summary_fills_missing_checks(self):
        (self.report / "check_timing.rpt").unlink()
        (self.report / "timing_summary.rpt").write_text("Timing summary\n" + self.checks)
        target = self.target()
        self.assertTrue(target["coverage_valid"])
        self.assertEqual(target["coverage_checks"]["sources"]["no_clock"], "timing_summary.rpt")

    def test_nonzero_coverage_check_invalidates(self):
        (self.report / "check_timing.rpt").write_text(self.checks.replace("no_clock (0)", "no_clock (7)"))
        target = self.target()
        self.assertFalse(target["coverage_valid"])
        self.assertEqual(target["coverage_checks"]["counts"]["no_clock"], 7)

    def test_critical_warnings_separate_environment_from_design(self):
        (self.report / "launcher.log").write_text("CRITICAL WARNING: [Common 17-741] local user configuration unavailable\n")
        target = self.target()
        self.assertTrue(target["coverage_valid"])
        self.assertEqual(target["critical_warnings"][0]["classification"], "environment")
        (self.report / "launcher.log").write_text("CRITICAL WARNING: [Timing 38-282] missing constraint\n")
        target = self.target()
        self.assertFalse(target["coverage_valid"])
        self.assertEqual(target["critical_warnings"][0]["classification"], "constraint_or_design")

    def test_clock_mismatch_invalidates(self):
        self.metrics["actual_clock_period_ns"] = "20"
        self.flush()
        target = self.target()
        self.assertFalse(target["clock_matches_requested"])
        self.assertFalse(target["coverage_valid"])

    def test_blackbox_and_latch_counts_cannot_claim_valid(self):
        for field in ("blackbox_cells", "latch_primitives"):
            with self.subTest(field=field):
                self.metrics[field] = "1"
                self.flush()
                self.assertFalse(self.target()["coverage_valid"])
                self.metrics[field] = "0"

    def test_missing_clock_blackbox_and_slack_remain_unknown(self):
        for field in ("actual_clock_period_ns", "blackbox_cells", "wns_ns"):
            self.metrics.pop(field)
        self.flush()
        target = self.target()
        self.assertIsNone(target["coverage_valid"])
        self.assertIsNone(target["clock_matches_requested"])
        self.assertEqual(target["timing_assessment"], "unknown_missing_timing_metrics")

    def test_snapshot_tamper_invalidates(self):
        (self.run_dir / "snapshot/rtl/v1/abi2/test.sv").write_text("altered")
        result = analyzer.analyze(self.run_dir)
        self.assertFalse(result["snapshot_integrity"]["valid"])
        self.assertFalse(result["targets"][0]["coverage_valid"])

    def test_manifest_omission_and_traversal_rejected(self):
        self.manifest["files"] = self.manifest["files"][:-1]
        self.manifest["files"].append({"path": "../outside", "sha256": "0" * 64, "bytes": 0})
        self.flush()
        result = analyzer.analyze(self.run_dir)
        self.assertFalse(result["snapshot_integrity"]["valid"])
        self.assertTrue(any("unsafe" in item for item in result["snapshot_integrity"]["problems"]))

    def test_running_reports_are_not_failed(self):
        self.summary["execution_status"] = "running"
        self.summary["targets"][0]["execution_status"] = "running"
        self.metrics = {"initial_status": "running"}
        self.flush()
        (self.report / "check_timing.rpt").unlink()
        result = analyzer.analyze(self.run_dir)
        target = result["targets"][0]
        self.assertEqual(result["execution_status"], "running")
        self.assertEqual(target["execution_status"], "running")
        self.assertEqual(target["timing_assessment"], "running")
        self.assertIsNone(target["coverage_valid"])

    def test_missing_report_after_exit_is_incomplete(self):
        (self.report / "launcher.log").unlink()
        result = analyzer.analyze(self.run_dir)
        self.assertEqual(result["execution_status"], "incomplete")
        self.assertEqual(result["targets"][0]["timing_assessment"], "incomplete")
        self.assertIsNone(result["targets"][0]["coverage_valid"])

    def test_explicit_tool_failure_is_reported(self):
        self.metrics["status"] = "failed"
        self.metrics["error"] = "synthesis stopped"
        self.summary["execution_status"] = "failed"
        self.summary["targets"][0]["execution_status"] = "failed"
        self.flush()
        result = analyzer.analyze(self.run_dir)
        self.assertEqual(result["execution_status"], "failed")
        self.assertEqual(result["targets"][0]["execution_status"], "failed")

    def test_main_writes_only_analysis_artifact(self):
        before = (self.run_dir / "manifest.json").read_bytes()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(analyzer.main(["--run-dir", str(self.run_dir)]), 0)
        self.assertTrue((self.run_dir / "analysis.json").is_file())
        self.assertEqual((self.run_dir / "manifest.json").read_bytes(), before)

    def test_resource_stop_is_not_an_rtl_failure_or_timing_result(self):
        self.summary["execution_status"] = "failed"
        self.summary["targets"][0]["execution_status"] = "failed"
        self.metrics = {"initial_status": "running"}
        self.flush()
        (self.report / "resource_stop.json").write_text(json.dumps({
            "disposition": "stopped_by_operator_to_limit_resource_contention",
            "sta_completed": False,
        }))
        result = analyzer.analyze(self.run_dir)
        self.assertEqual(result["execution_status"], "partial_stopped_for_resources")
        self.assertEqual(result["targets"][0]["execution_status"], "stopped_for_resources")
        self.assertEqual(result["targets"][0]["timing_assessment"], "stopped_for_resources")
        self.assertIsNone(result["targets"][0]["coverage_valid"])


if __name__ == "__main__":
    unittest.main()
