"""Lifecycle/evidence regressions with fake EDA commands; never launch EDA."""
from argparse import Namespace
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch
import uuid

from scripts import run_kws_causal_feature_validation as campaign
from scripts import run_kws_stream_rtl as stream
from scripts import run_kws_stream_sta as sta
from scripts.kws_subprocess import ProcessTreeCleanupError, tree_hashes
from tools.kws_stream_common import CAUSAL_PROFILE


ROOT = Path(__file__).resolve().parents[1]


class RunnerLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.work = ROOT / "build/runner-lifecycle-tests" / uuid.uuid4().hex
        self.work.mkdir(parents=True)

    def campaign_args(self):
        return Namespace(bundle=self.work/"bundle", image=self.work/"image",
            manifest=self.work/"manifest", lowering=self.work/"lowering",
            model_fixture=self.work/"model", stream_dir=self.work/"stream",
            stage=["G3"], seed=1, rtl_timeout=10, step_timeout=20,
            xsim_bin="unused", run_dir=self.work/"campaign", dry_run=False)

    def test_campaign_interrupt_and_cleanup_failure_stop_next_step(self):
        for error, expected, code in ((KeyboardInterrupt(), "interrupted", 130),
                (ProcessTreeCleanupError("owned tree not confirmed"), "failed", 1),
                (subprocess.TimeoutExpired("fake", 1), "failed", 1)):
            with self.subTest(error=type(error).__name__):
                args = self.campaign_args()
                args.run_dir = self.work / uuid.uuid4().hex
                with patch.object(campaign, "run_logged", side_effect=error) as execute:
                    self.assertEqual(campaign.run(args), code)
                self.assertEqual(execute.call_count, 1)
                report = json.loads((args.run_dir/"campaign.json").read_text())
                self.assertEqual(report["status"], expected)
                self.assertEqual(report["steps"][0]["status"], expected)
                self.assertEqual(report["acceptance"], "not_claimed")
                self.assertIn("finished_utc", report)
                self.assertEqual(tree_hashes(args.run_dir/"runner_sources"), report["runner_hashes"])

    def test_campaign_rejects_replaced_model_between_steps(self):
        args = self.campaign_args()
        args.stage = ["G4"]
        args.stream_dir.mkdir()
        model = args.stream_dir/"model.mem"
        model.write_text("original")
        initial = tree_hashes(args.stream_dir)
        child_report = self.work/"child-report.json"
        child_report.write_text(json.dumps(dict(schedule_selection={"model": "same"},
            fixture_hashes=initial, source_hashes={"rtl/mock.sv": "fixed"}, passed=True)))

        def execute(command, cwd, timeout, log):
            model.write_text("replaced")
            return subprocess.CompletedProcess(command, 0, "REPORT "+str(child_report)+"\n")

        with patch.object(campaign, "authenticate_assets", return_value=({"model": "same"},333)), \
             patch.object(campaign, "audit_rtl_report", return_value=[]), \
             patch.object(campaign, "run_logged", side_effect=execute) as run:
            self.assertEqual(campaign.run(args), 1)
        self.assertEqual(run.call_count, 1)
        result = json.loads((args.run_dir/"campaign.json").read_text())
        self.assertIn("changed across campaign", result["error"])
        self.assertEqual(result["fixture_hashes"], initial)
        self.assertEqual(result["acceptance"], "not_claimed")

    def sta_args(self):
        return Namespace(top=None, filelist=None, targets=["npu","frontend"],
            run_dir=self.work/"sta", schedule_include=None, fixture=None,
            vivado_bin=sys.executable, dry_run=False, part="xc7a100tcsg324-1",
            period_ns=10.0, timeout_seconds=10)

    def test_sta_interrupt_and_cleanup_failure_stop_next_target(self):
        for error, expected, code in ((KeyboardInterrupt(), "interrupted", 130),
                (ProcessTreeCleanupError("cleanup failed"), "failed", 1),
                (subprocess.TimeoutExpired("fake", 1), "failed", 1)):
            with self.subTest(error=type(error).__name__):
                args = self.sta_args()
                args.run_dir = self.work/uuid.uuid4().hex
                with patch.object(sta, "run_logged", side_effect=error) as execute:
                    self.assertEqual(sta.run(args), code)
                self.assertEqual(execute.call_count, 1)
                report = json.loads((args.run_dir/"summary.json").read_text())
                self.assertEqual(report["execution_status"], expected)
                self.assertEqual(report["targets"][0]["execution_status"], expected)
                self.assertEqual(report["timing_closure"], "not_claimed")
                self.assertIn("finished_utc", report)
                self.assertTrue((args.run_dir/"source/scripts/kws_subprocess.py").is_file())

    def test_sta_dry_run_freezes_without_acceptance(self):
        args = self.sta_args()
        args.dry_run = True
        with patch.object(sta, "run_logged") as execute:
            self.assertEqual(sta.run(args), 0)
        execute.assert_not_called()
        report = json.loads((args.run_dir/"summary.json").read_text())
        self.assertEqual(report["execution_status"], "dry_run")
        self.assertEqual(report["timing_closure"], "not_claimed")

    def stream_root(self):
        root = self.work/"repo"
        for name, data in {
            "scripts/run_kws_stream_rtl.py": "runner",
            "scripts/kws_subprocess.py": "helper",
            "scripts/run_kws_stream_validation.py": "auditor",
            "tb/mock.sv": "module mock; endmodule\n",
            "tb/files.f": "tb/mock.sv\n",
            "fixture/model.mem": "model"
        }.items():
            path = root/name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(data)
        return root

    def run_stream(self, execute, extra=()):
        root = self.stream_root()
        argv = ["runner", "--filelist", "tb/files.f", "--top", "mock",
                "--fixture", "fixture", "--xsim-bin", "unused", *extra]
        with patch.object(stream, "ROOT", root), patch.object(sys, "argv", argv), \
             patch.object(stream, "run_logged", side_effect=execute) as called:
            code = stream.main()
        report_path = next((root/"build").glob("*/report.json"))
        return code, json.loads(report_path.read_text()), called.call_count, report_path

    def test_stream_interrupt_saves_report(self):
        code, report, calls, _ = self.run_stream(KeyboardInterrupt())
        self.assertEqual((code,calls), (130,1))
        self.assertEqual(report["status"], "interrupted")
        self.assertFalse(report["passed"])
        self.assertIn("scripts/kws_subprocess.py", report["source_hashes"])

    def test_stream_include_directory_freezes_nested_headers(self):
        root = self.stream_root()
        (root/"vendor/include").mkdir(parents=True)
        (root/"tb/mock.sv").write_text('`include "outer.svh"\nmodule mock; endmodule\n')
        (root/"vendor/include/outer.svh").write_text('`include "inner.svh"\n')
        (root/"vendor/include/inner.svh").write_text('`define FROZEN 1\n')
        argv = ["runner", "--filelist", "tb/files.f", "--top", "mock",
                "--fixture", "fixture", "--xsim-bin", "unused",
                "--include-dir", "vendor/include"]
        commands = []
        def execute(command, cwd, timeout, log):
            commands.append(command)
            self.assertEqual((cwd/"source/vendor/include/inner.svh").read_text(), '`define FROZEN 1\n')
            return subprocess.CompletedProcess(command, 0, "mock PASS\n")
        with patch.object(stream, "ROOT", root), patch.object(sys, "argv", argv), \
             patch.object(stream, "run_logged", side_effect=execute):
            self.assertEqual(stream.main(), 0)
        report_path = next((root/"build").glob("*/report.json"))
        report = json.loads(report_path.read_text())
        self.assertIn("vendor/include/inner.svh", report["source_hashes"])
        self.assertIn(str(report_path.parent/"source/vendor/include"), commands[0])

    def test_stream_quiet_template_binding_and_snapshot(self):
        root = self.stream_root()
        template = root/"quiet.svh"
        manifest = root/"manifest.json"
        binding = dict(image_sha256="1"*64, image_manifest_sha256="2"*64,
                       canonical_bundle_sha256="3"*64, canonical_manifest_sha256="4"*64,
                       model_id=1, program_id=2, schedule_sha256="5"*64)
        (root/"fixture/stream_schedule.json").write_text(json.dumps(dict(
            profile=CAUSAL_PROFILE, source=binding, schedule_sha256=binding["schedule_sha256"],
            model=dict(first_full_context_input_frame=216, pool_channels=1),
            allocation=dict(entries_per_bank=2), tensors=[{}])))
        template.write_text(
            f"localparam logic [255:0] QUIET_TEMPLATE_IMAGE_SHA256 = 256'h{binding['image_sha256']};\n"
            f"localparam logic [255:0] QUIET_TEMPLATE_SCHEDULE_SHA256 = 256'h{binding['schedule_sha256']};\n"
            "localparam int QUIET_TEMPLATE_NEXT_FRAME = 217;\n"
            "localparam int QUIET_TEMPLATE_STATE_WORDS = 2;\n"
            "localparam int QUIET_TEMPLATE_GAP_WORDS = 1;\n"
            "localparam int QUIET_TEMPLATE_POINTERS = 1;\n")
        manifest.write_text(json.dumps(dict(status="PASS", binding=binding, next_frame=217,
            state_bytes=8, gap_bytes=4, next_pointer_words=1,
            files_sha256={"kws_quiet_template.svh":stream.sha(template)})))
        (root/"schedule.svh").write_text("mock schedule\n")
        schema = root/"spec/soc/kws_stream_soc_v1.json"
        schema.parent.mkdir(parents=True)
        schema.write_text(json.dumps({"model_profiles":{"vq01":{
            "MODEL_IMAGE_SHA256":binding["image_sha256"], "MODEL_SCHEDULE_SHA256":binding["schedule_sha256"]}}}))
        (root/"tb/mock.sv").write_text(
            f'`ifdef KWS_QUIET_TEMPLATE_SELECTED\n`include "{stream.QUIET_TEMPLATE_ROM}"\n`endif\n'
            'module mock; endmodule\n')
        argv = ["runner", "--filelist", "tb/files.f", "--top", "mock", "--fixture", "fixture",
                "--xsim-bin", "unused", "--compile-only", "--schedule-include", "schedule.svh",
                "--quiet-template-include", "quiet.svh"]
        with patch.object(stream, "ROOT", root), patch.object(sys, "argv", argv), \
             patch.object(stream, "validate_schedule_selection", return_value=binding), \
             patch.object(stream, "run_logged", return_value=subprocess.CompletedProcess([], 0, "")) as execute:
            self.assertEqual(stream.main(), 0)
        self.assertEqual(execute.call_count, 2)
        report_path = next((root/"build").glob("*/report.json"))
        report = json.loads(report_path.read_text())
        self.assertEqual(report["quiet_template_selection"]["image_sha256"], binding["image_sha256"])
        self.assertEqual(report["source_hashes"][stream.QUIET_TEMPLATE_ROM], stream.sha(template))
        self.assertEqual(report["source_hashes"][stream.QUIET_TEMPLATE_MANIFEST], stream.sha(manifest))
        self.assertIn("KWS_QUIET_TEMPLATE_SELECTED", report["commands"][0])
        self.assertIn("KWS_STREAM_PROFILE_VQ01", report["commands"][0])
        self.assertEqual(report["source_hashes"][schema.relative_to(root).as_posix()], stream.sha(schema))
        template.write_text("changed")
        with self.assertRaisesRegex(ValueError, "include digest"):
            stream.validate_quiet_template_selection(report_path.parent/"fixture", template, manifest)

    def test_stream_cleanup_failure_stops_before_elaboration(self):
        code, report, calls, _ = self.run_stream(ProcessTreeCleanupError("not cleaned"))
        self.assertEqual((code,calls), (1,1))
        self.assertEqual(report["status"], "failed")
        self.assertFalse(report["passed"])

    def test_stream_frozen_fixture_mutation_invalidates_pass(self):
        def execute(command, cwd, timeout, log):
            (cwd/"fixture/model.mem").write_text("changed")
            return subprocess.CompletedProcess(command, 0, "mock PASS\n")
        code, report, calls, _ = self.run_stream(execute)
        self.assertEqual((code,calls), (1,3))
        self.assertFalse(report["passed"])
        self.assertIn("frozen source/model/fixture changed", report["error"])

    def test_stream_compile_only_does_not_claim_execution_pass(self):
        code, report, calls, _ = self.run_stream(
            lambda command,*args: subprocess.CompletedProcess(command,0,""), ["--compile-only"])
        self.assertEqual((code,calls), (0,2))
        self.assertEqual(report["status"], "compiled")
        self.assertFalse(report["passed"])
        self.assertFalse(report["runs"][0]["executed"])

    def test_stream_success_retains_runner_and_fixture_identity(self):
        code, report, calls, path = self.run_stream(
            lambda command,*args: subprocess.CompletedProcess(command,0,"mock PASS\n"))
        self.assertEqual((code,calls), (0,3))
        self.assertTrue(report["passed"])
        self.assertEqual(report["source_hashes"], tree_hashes(path.parent/"source"))
        self.assertEqual(report["fixture_hashes"], tree_hashes(path.parent/"fixture"))

    def test_explicit_rom_is_frozen_even_when_bench_has_no_profile_include(self):
        root = self.stream_root()
        source = ROOT/"build/kws_causal_v1/stream"
        for name in ("stream_schedule.json", "kws_stream_schedule_rom.svh"):
            (root/"fixture"/name).write_bytes((source/name).read_bytes())
        argv = ["runner", "--filelist", "tb/files.f", "--top", "mock",
                "--fixture", "fixture", "--xsim-bin", "unused",
                "--schedule-include", "fixture/kws_stream_schedule_rom.svh"]
        with patch.object(stream, "ROOT", root), patch.object(sys, "argv", argv), \
             patch.object(stream, "run_logged", side_effect=lambda cmd,*args:
                          subprocess.CompletedProcess(cmd,0,"mock PASS\n")):
            self.assertEqual(stream.main(), 0)
        report_path = next((root/"build").glob("*/report.json"))
        report = json.loads(report_path.read_text())
        self.assertTrue(report["passed"])
        selected = report_path.parent/"source/generated/stream/kws_stream_selected_schedule.svh"
        self.assertEqual(selected.read_bytes(), (source/"kws_stream_schedule_rom.svh").read_bytes())


if __name__ == "__main__":
    unittest.main()
