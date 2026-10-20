"""Campaign command/evidence parser tests; no simulator is launched."""
from argparse import Namespace
from pathlib import Path
import unittest
import uuid

from scripts.run_kws_causal_feature_validation import (
    ROOT, plan, run, audit_negative, authenticate_source_inputs)
from scripts.run_kws_stream_validation import audit_rtl_report
from tools.test_w8a8_bundle_reader import SyntheticBundle
from tools.kws_stream_common import sha256
from tools.lower_kws_w8a8 import canonical_json_bytes


class CausalFeatureCampaignTests(unittest.TestCase):
    def args(self):
        base = ROOT/"build/explicit-causal-test-assets"
        return Namespace(bundle=base/"bundle", image=base/"program/model_image.bin",
            manifest=base/"program/manifest.json", lowering=base/"lowering.json",
            model_fixture=base/"model_fixture", stream_dir=base/"stream",
            stage=["G3","G4"], seed=7, rtl_timeout=14400,step_timeout=30000,
            xsim_bin="unused", run_dir=ROOT/"build/kws_causal_v1/test_runs"/uuid.uuid4().hex,
            dry_run=True)

    def test_every_model_and_rtl_command_uses_explicit_paths(self):
        args = self.args()
        steps = plan(args)
        self.assertEqual(len(steps), 10)
        text = " ".join(" ".join(s["command"]) for s in steps)
        self.assertNotIn("build/w8a8_program", text)
        self.assertNotIn("build/kws_stream_v1", text)
        self.assertNotIn("kws_pcm_stream_tb", text)
        for step in steps:
            if step["stage"] == "G4":
                cmd = step["command"]
                self.assertEqual(cmd[cmd.index("--fixture")+1], str(args.stream_dir))
                self.assertEqual(cmd[cmd.index("--schedule-include")+1],
                                 str(args.stream_dir/"kws_stream_schedule_rom.svh"))
        self.assertEqual([s["expected_failure"] for s in steps if s["expected_failure"]],
                         ["COLUMN mismatch","PRE_LUT mismatch"])

    def test_dry_run_never_claims_acceptance(self):
        import json
        args = self.args()
        self.assertEqual(run(args), 0)
        report = json.loads((args.run_dir/"campaign.json").read_text())
        self.assertEqual(report["status"], "dry_run")
        self.assertEqual(report["acceptance"], "not_claimed")
        self.assertTrue(all(s["status"] == "dry_run" for s in report["steps"]))

    def test_negative_requires_specific_simulator_failure(self):
        folder = self.args().run_dir
        folder.mkdir(parents=True)
        report = dict(passed=False,source_hashes={"rtl/mock.sv":"0"*64})
        path = folder/"report.json"
        with self.assertRaises(ValueError):
            audit_negative(path, report, "PRE_LUT mismatch")
        log = folder/"03-xsim.log"
        log.write_text("Fatal: watchdog\n")
        with self.assertRaises(ValueError):
            audit_negative(path, report, "PRE_LUT mismatch")
        log.write_text("Fatal: PRE_LUT mismatch f=0 d=4\n")
        self.assertEqual(audit_negative(path,report,"PRE_LUT mismatch")["expected_failure"],
                         "PRE_LUT mismatch")
        self.assertEqual(audit_negative(path,report,"PRE_LUT mismatch")["process_audit"],
                         "legacy_report_without_process_records")

    def modern_negative(self):
        folder = self.args().run_dir
        folder.mkdir(parents=True)
        payload = b"Fatal: PRE_LUT mismatch f=0 d=4\n"
        (folder/"03-xsim.log").write_bytes(payload)
        report = dict(passed=False, status="failed", source_hashes={"rtl/mock.sv":"0"*64},
            processes=[dict(argv=[tool + ".bat"], timed_out=False, interrupted=False,
                            returncode=0, tree_cleanup_confirmed=None)
                       for tool in ("xvlog", "xelab", "xsim")])
        report["processes"][-1].update(log_sha256=sha256(payload), log_bytes=len(payload))
        return folder/"report.json", report

    def test_negative_rejects_timeout_interrupt_crash_even_after_expected_fatal(self):
        from copy import deepcopy
        path, original = self.modern_negative()
        self.assertEqual(audit_negative(path,original,"PRE_LUT mismatch")["process_audit"],
                         "completed_clean_processes")
        deliberate_fatal_exit = deepcopy(original)
        deliberate_fatal_exit["processes"][-1]["returncode"] = 1
        self.assertEqual(audit_negative(path,deliberate_fatal_exit,"PRE_LUT mismatch")["process_audit"],
                         "completed_clean_processes")
        for index, key, value in ((2, "timed_out", True), (2, "interrupted", True),
                                  (2, "returncode", None), (2, "returncode", -1073741819),
                                  (0, "returncode", 1), (1, "tree_cleanup_confirmed", False),
                                  (2, "error", "TimeoutExpired")):
            with self.subTest(process=index, field=key, value=value):
                report = deepcopy(original)
                report["processes"][index][key] = value
                with self.assertRaisesRegex(ValueError, "process"):
                    audit_negative(path,report,"PRE_LUT mismatch")

    def test_negative_rejects_missing_simulator_record_and_changed_log(self):
        from copy import deepcopy
        path, original = self.modern_negative()
        for processes in ([], original["processes"][:2], original["processes"] * 2):
            report = deepcopy(original)
            report["processes"] = processes
            with self.assertRaises(ValueError):
                audit_negative(path,report,"PRE_LUT mismatch")
        (path.parent/"03-xsim.log").write_bytes(b"Fatal: PRE_LUT mismatch altered\n")
        with self.assertRaisesRegex(ValueError, "log differs"):
            audit_negative(path,original,"PRE_LUT mismatch")

    def test_evidence_uses_new_decision_count_and_requires_pre_lut(self):
        folder = self.args().run_dir
        folder.mkdir(parents=True)
        report = dict(passed=True,source_hashes={"rtl/mock.sv":"0"*64},
            runs=[dict(top="kws_npu_stream_tb",compiled=True,executed=True)],fixture_hashes={})
        log = folder/"03-xsim.log"
        log.write_text("kws_npu_stream_tb PASS mode=0 checked=10 pre_lut_values=12 gap_int32=32 decisions=333 output_stalls=2 cycles=100\n")
        result = audit_rtl_report(folder/"report.json",report,
                                  expected_npu_decisions=333,require_pre_lut=True)
        self.assertEqual(result[0]["counters"]["decisions"], "333")
        with self.assertRaises(ValueError):
            audit_rtl_report(folder/"report.json",report)
        log.write_text(log.read_text().replace("pre_lut_values=12","pre_lut_values=0"))
        with self.assertRaises(ValueError):
            audit_rtl_report(folder/"report.json",report,
                             expected_npu_decisions=333,require_pre_lut=True)

    def source_inputs(self):
        import json
        args = self.args()
        root = args.run_dir
        args.bundle = root/"bundle"
        args.bundle.mkdir(parents=True)
        fixture = SyntheticBundle(args.bundle)
        args.lowering = root/"lowering.json"
        args.lowering.write_text('{"descriptors": []}\n', encoding="utf-8")
        args.model_fixture = root/"model_fixture"
        args.model_fixture.mkdir()
        model_fixture = {"sources": {
            "model_image": {"sha256": "1"*64},
            "image_manifest": {"sha256": "2"*64}}}
        raw = (json.dumps(model_fixture)+"\n").encode()
        (args.model_fixture/"fixture_manifest.json").write_bytes(raw)
        (args.model_fixture/"fixture_manifest.sha256").write_text(sha256(raw)+"\n")
        source = dict(canonical_bundle_sha256=fixture.manifest["bundle_sha256"],
            canonical_manifest_sha256=sha256((args.bundle/"manifest.json").read_bytes()),
            lowering_ir_sha256=sha256(canonical_json_bytes({"descriptors": []}, pretty=False)),
            image_sha256="1"*64, image_manifest_sha256="2"*64)
        return args, source, fixture

    def test_g4_declared_sources_are_bound_even_without_regeneration(self):
        args, source, _ = self.source_inputs()
        digest = authenticate_source_inputs(args, source)
        self.assertEqual(digest, sha256((args.model_fixture/"fixture_manifest.json").read_bytes()))

    def test_g4_rejects_wrong_explicit_bundle_even_with_same_payload(self):
        args, source, fixture = self.source_inputs()
        fixture.manifest["metadata"]["revision"] = "other-model"
        fixture.write_manifest()
        with self.assertRaisesRegex(ValueError, "explicit bundle"):
            authenticate_source_inputs(args, source)

    def test_g4_rejects_wrong_explicit_lowering(self):
        args, source, _ = self.source_inputs()
        args.lowering.write_text('{"descriptors": [1]}\n', encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "explicit lowering"):
            authenticate_source_inputs(args, source)

    def test_g4_rejects_wrong_explicit_model_fixture(self):
        import json
        args, source, _ = self.source_inputs()
        path = args.model_fixture/"fixture_manifest.json"
        value = json.loads(path.read_bytes())
        value["sources"]["model_image"]["sha256"] = "3"*64
        raw = json.dumps(value).encode()
        path.write_bytes(raw)
        (args.model_fixture/"fixture_manifest.sha256").write_text(sha256(raw)+"\n")
        with self.assertRaisesRegex(ValueError, "explicit model fixture"):
            authenticate_source_inputs(args, source)


if __name__ == "__main__":
    unittest.main()
