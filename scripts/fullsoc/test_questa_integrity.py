"""Cache provenance and transcript acceptance regressions (Python >=3.6).

Run without Questa: python -m unittest discover -s scripts/fullsoc
                     -p test_questa_integrity.py -v
"""
import copy
import json
from pathlib import Path
import sys
import shutil
import uuid
import unittest


sys.path.insert(0, str(Path(__file__).resolve().parent))
from questa_integrity import (build_compile_identity, evaluate_run_log,
                              validate_reuse)


class CompileIdentityTests(unittest.TestCase):
    """The listed SV is unchanged in each dependency-only negative test."""

    def setUp(self):
        # Default-mode workspace directories also work under Windows sandbox
        # ACLs where Python's mode-0700 TemporaryDirectory is inaccessible.
        temporary_base = (Path(__file__).resolve().parents[2] / "build" / "questa_integrity_tests").resolve()
        temporary_base.mkdir(parents=True, exist_ok=True)
        temporary = temporary_base / uuid.uuid4().hex
        temporary.mkdir()
        def cleanup():
            if temporary.resolve().parent != temporary_base:
                raise ValueError("Temporary test directory escaped the workspace")
            shutil.rmtree(str(temporary))
        self.addCleanup(cleanup)
        self.root = temporary / "repo"
        self.soc = self.root / "soc" / "pulp_npu_v2"
        self.manifest = self.soc / "sim.json"
        self.uvm = temporary / "uvm-1.2"
        self.tool = {"vsim": "Questa Sim-64 2021.4_2p", "vlog": "2021.4_2p"}
        self.overlays = {"bus_waits": False}
        self.excluded_defines = ("TRACE_EXECUTION",)
        self.header = self.soc / "rtl" / "include_first" / "header.svh"
        self.rom = self.soc / "rtl" / "ROM.mem"
        self.kws_header = self.root / "rtl" / "kws" / "kws_constants.svh"
        self.generated_header = self.root / "generated" / "generated_constants.svh"
        self.write(self.soc / "rtl" / "top.sv", (
            '`include "header.svh"\n'
            '`include "kws_constants.svh"\n'
            '`include "generated_constants.svh"\n'
            'module top;\n'
            '  reg [7:0] rom [0:1];\n'
            '  initial $readmemh("rtl/ROM.mem", rom);\n'
            'endmodule\n'))
        self.write(self.header, "`define HEADER_VALUE 8'h01\n")
        self.write(self.soc / "rtl" / "include_second" / "header.svh",
                   "`define HEADER_VALUE 8'h02\n")
        self.write(self.rom, "00\n01\n")
        self.write(self.kws_header, "`define KWS_WORD_BITS 8\n")
        self.write(self.generated_header, "`define GENERATED_ABI 2\n")
        self.write(self.uvm / "uvm_pkg.sv", "package uvm_pkg; endpackage\n")
        self.groups = [{
            "file_type": "verilog",
            "defines": [["TARGET_RTL", None], ["FIXTURE_MODE", "1"],
                        ["TRACE_EXECUTION", None]],
            "incdirs": ["rtl/include_first", "rtl/include_second",
                        "../../rtl/kws", "../../generated"],
            "files": ["rtl/top.sv"],
        }]
        self.save_manifest()

    @staticmethod
    def write(path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def save_manifest(self):
        self.write(self.manifest, json.dumps(self.groups, indent=2) + "\n")

    def identity(self):
        return build_compile_identity(
            self.root, self.manifest, self.tool, self.uvm,
            excluded_defines=self.excluded_defines, overlays=self.overlays)

    def report(self, identity):
        # Match a report read back from disk, with no shared object references.
        return json.loads(json.dumps({
            "compile_identity": identity,
            "bus_waits": self.overlays["bus_waits"],
        }))

    def assert_invalidated(self, mutate):
        original = self.identity()
        previous = self.report(original)
        mutate()
        current = self.identity()
        self.assertNotEqual(original["fingerprint"], current["fingerprint"])
        with self.assertRaises(ValueError):
            validate_reuse(previous, current)

    def test_unchanged_compile_inputs_can_be_reused(self):
        original = self.identity()
        self.assertTrue(original["fingerprint"])
        self.assertEqual(original, self.identity())
        self.assertIsNone(validate_reuse(self.report(original), self.identity()))

    def test_changed_listed_rtl_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(
            self.soc / "rtl" / "top.sv", "module top; wire changed; endmodule\n"))

    def test_include_only_header_change_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(
            self.header, "`define HEADER_VALUE 8'h03\n"))

    def test_include_only_root_kws_header_change_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(
            self.kws_header, "`define KWS_WORD_BITS 16\n"))

    def test_include_only_generated_header_change_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(
            self.generated_header, "`define GENERATED_ABI 3\n"))

    def add_project_root_include(self):
        self.groups[0]["incdirs"].append("../..")
        self.save_manifest()
        header = self.root / "root_constants.svh"
        self.write(header, "`define ROOT_WORD_BITS 8\n")
        top = self.soc / "rtl" / "top.sv"
        self.write(top, '`include "root_constants.svh"\n' +
                   top.read_text(encoding="utf-8"))
        return header

    def test_project_root_incdir_does_not_capture_disposable_build_files(self):
        self.add_project_root_include()
        original = self.identity()
        previous = self.report(original)
        # The root incdir is needed for production includes, while build/
        # contains unrelated runs, generated testbenches and compile overlays.
        self.write(self.root / "build" / "run.log", "new compile output\n")
        self.write(self.root / "build" / "another_run" / "overlay.sv",
                   "module disposable_overlay; endmodule\n")
        self.write(self.root / "build" / "another_run" / "options.svh",
                   "`define DISPOSABLE_OPTION 1\n")
        current = self.identity()
        self.assertEqual(original, current)
        self.assertIsNone(validate_reuse(previous, current))

    def test_project_root_direct_header_change_rejects_reuse(self):
        header = self.add_project_root_include()
        self.assert_invalidated(lambda: self.write(
            header, "`define ROOT_WORD_BITS 16\n"))

    def test_frozen_production_copy_preserves_compile_identity(self):
        root_header = self.add_project_root_include()
        self.write(self.root / "rtl" / "v1" / "legacy_fixture.sv",
                   "module legacy_fixture; endmodule\n")
        macro = "tb/v1/models/abi2_cim_macro_model.sv"
        self.write(self.root / macro, "module abi2_cim_macro_model; endmodule\n")
        self.write(self.root / "build" / "old_run" / "generated.svh",
                   "`define UNRELATED_BUILD 1\n")
        original = self.identity()
        frozen = self.root.parent / "frozen"
        frozen.mkdir()
        # Mirror the runner's controlled freeze inputs, without copying build/.
        for relative in ("rtl/kws", "rtl/v1", "generated", "soc/pulp_npu_v2/rtl"):
            target = frozen / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(str(self.root / relative), str(target))
        for source in (self.manifest, self.root / macro, root_header):
            target = frozen / source.relative_to(self.root)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(str(source), str(target))
        current = build_compile_identity(
            frozen, frozen / self.manifest.relative_to(self.root),
            self.tool, self.uvm, excluded_defines=self.excluded_defines,
            overlays=self.overlays)
        self.assertEqual(original, current)
        self.assertIsNone(validate_reuse(self.report(original), current))

    def test_project_root_nested_literal_include_outside_frozen_inputs_is_rejected(self):
        self.add_project_root_include()
        self.write(self.root / "research" / "private.svh",
                   "`define RESEARCH_ONLY_OPTION 1\n")
        top = self.soc / "rtl" / "top.sv"
        self.write(top, '`include "research/private.svh"\n' +
                   top.read_text(encoding="utf-8"))
        # This header resolves in the live project via the root incdir, but is
        # absent from the frozen production trees and explicit manifest files.
        # Reject it before accepting a cache identity for the frozen compile.
        with self.assertRaises(ValueError):
            self.identity()

    def test_rom_change_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(self.rom, "00\nff\n"))

    def test_manifest_define_value_change_rejects_reuse(self):
        def mutate():
            self.groups[0]["defines"][1][1] = "2"
            self.save_manifest()
        self.assert_invalidated(mutate)

    def test_manifest_define_order_change_rejects_reuse(self):
        def mutate():
            self.groups[0]["defines"].reverse()
            self.save_manifest()
        self.assert_invalidated(mutate)

    def test_manifest_include_search_order_change_rejects_reuse(self):
        def mutate():
            # Both directories contain header.svh: lookup order is significant.
            dirs = self.groups[0]["incdirs"]
            dirs[0], dirs[1] = dirs[1], dirs[0]
            self.save_manifest()
        self.assert_invalidated(mutate)

    def test_manifest_file_type_change_rejects_reuse(self):
        def mutate():
            self.groups[0]["file_type"] = "vhdl"
            self.save_manifest()
        self.assert_invalidated(mutate)

    def test_tool_version_change_rejects_reuse(self):
        def mutate():
            self.tool["vlog"] = "2021.4_3"
        self.assert_invalidated(mutate)

    def test_uvm_content_change_rejects_reuse(self):
        self.assert_invalidated(lambda: self.write(
            self.uvm / "uvm_pkg.sv",
            "package uvm_pkg; parameter int REVISION = 2; endpackage\n"))

    def test_excluded_define_options_change_rejects_reuse(self):
        def mutate():
            self.excluded_defines = ()
        self.assert_invalidated(mutate)

    def test_overlay_value_change_rejects_reuse(self):
        def mutate():
            self.overlays["bus_waits"] = True
        self.assert_invalidated(mutate)

    def test_historical_report_without_compile_identity_is_rejected(self):
        with self.assertRaises(ValueError):
            validate_reuse({"source_sha256": {}, "bus_waits": False},
                           self.identity())

    def test_wait_overlay_report_cannot_be_reused_for_plain_run(self):
        current = self.identity()
        previous = self.report(current)
        # Even a coincidentally matching identity must not override this
        # explicit historical overlay state in the report.
        previous["bus_waits"] = True
        with self.assertRaises(ValueError):
            validate_reuse(previous, current)

    def test_reuse_validation_does_not_mutate_report_or_identity(self):
        current = self.identity()
        previous = self.report(current)
        saved_report, saved_identity = copy.deepcopy(previous), copy.deepcopy(current)
        validate_reuse(previous, current)
        self.assertEqual(saved_report, previous)
        self.assertEqual(saved_identity, current)


class RunLogTests(unittest.TestCase):
    PASS_LINES = (
        "# Bypass Test Passed",
        "# Tap ID Test PASSED",
        "# FULLSOC_STREAM_CPU_PASS results=24",
        "# FULLSOC_PER_GATE_PASS",
        "# FULLSOC_IRQ_PASS count=3",
    )

    def accepted_log(self):
        return "\n".join(self.PASS_LINES) + "\n"

    def dpi_binding_warning(self, function="debug_tick"):
        return (
            "# ** Warning: (vsim-3770) Failed to find user specified function '" +
            function + "' in DPI C/C++ source files.\n"
            "#    Time: 0 ps  Iteration: 0  Region: /riscv_pkg_sv_unit File: "
            "/project/build/run/source/soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_lib/SimDTM.sv\n"
        )

    def test_exact_unused_dpi_bindings_are_recorded_and_allowed(self):
        warnings = self.dpi_binding_warning("debug_tick") + self.dpi_binding_warning("jtag_tick")
        result = evaluate_run_log(self.accepted_log() + warnings)
        self.assertTrue(result["passed"], result)
        self.assertFalse(result["errors"], result)
        allowed = result["allowlisted_warnings"]
        self.assertEqual([entry["function"] for entry in allowed], ["debug_tick", "jtag_tick"])
        self.assertEqual(len(allowed), 2)
        for entry in allowed:
            self.assertEqual(entry["diagnostic"], "vsim-3770")
            self.assertIn("Failed to find user specified function", entry["warning"])
            self.assertIn("/riscv_pkg_sv_unit", entry["context"])
            self.assertTrue(entry["source_file"].endswith("/tb_lib/SimDTM.sv"))

    def test_nearby_dpi_function_names_are_never_allowed(self):
        for function in ("debug_tick_extra", "jtag_tick2", "other_tick", "DEBUG_TICK"):
            with self.subTest(function=function):
                result = self.assert_rejected(self.accepted_log() + self.dpi_binding_warning(function))
                self.assertFalse(result["allowlisted_warnings"], result)

    def test_dpi_severity_number_time_scope_and_file_must_match_exactly(self):
        warning = self.dpi_binding_warning()
        for before, after in (
                ("Warning:", "Error:"), ("Warning:", "Fatal:"),
                ("vsim-3770", "vsim-3771"), ("Time: 0 ps", "Time: 1 ps"),
                ("Iteration: 0", "Iteration: 1"),
                ("Region: /riscv_pkg_sv_unit", "Region: /tb_kws_fullsoc_stream/i_sim_dtm"),
                ("tb_lib/SimDTM.sv", "tb_lib/SimJTAG.sv"),
                ("tb_lib/SimDTM.sv", "tb_lib/SimDTM2.sv"),
                ("/soc/pulp_npu_v2/rtl/", "/unrelated/"),
                ("source files.\n", "source files. EXTRA DIAGNOSTIC\n"),
                ("SimDTM.sv\n", "SimDTM.sv Tap ID Test FAILED\n")):
            with self.subTest(after=after):
                result = self.assert_rejected(self.accepted_log() + warning.replace(before, after))
                self.assertFalse(result["allowlisted_warnings"], result)

    def test_unmatched_or_separated_dpi_warning_context_is_rejected(self):
        lines = self.dpi_binding_warning().splitlines()
        for diagnostic in (lines[0] + "\n", lines[0] + "\n\n" + lines[1] + "\n"):
            with self.subTest(diagnostic=diagnostic):
                result = self.assert_rejected(self.accepted_log() + diagnostic)
                self.assertFalse(result["allowlisted_warnings"], result)

    def test_known_unused_dpi_warnings_do_not_hide_real_failures(self):
        warning = self.dpi_binding_warning("debug_tick") + self.dpi_binding_warning("jtag_tick")
        for failure in ("# Tap ID Test FAILED\n", "# Bypass Test Failed\n",
                        "# ** Error: real bus failure\n", "# ** Fatal: real CPU failure\n",
                        "# unrelated DPI binding FAILED\n"):
            with self.subTest(failure=failure):
                result = self.assert_rejected(self.accepted_log() + warning + failure)
                self.assertEqual(len(result["allowlisted_warnings"]), 2)

    def test_unused_dpi_warning_allowlist_does_not_replace_any_pass_marker(self):
        result = self.assert_rejected(self.dpi_binding_warning())
        self.assertEqual(len(result["allowlisted_warnings"]), 1)

    def assert_rejected(self, text, **options):
        result = evaluate_run_log(text, **options)
        self.assertFalse(result["passed"], text)
        self.assertTrue(result["errors"], result)
        self.assertIn("markers", result)
        self.assertIn("jtag", result)
        return result

    def test_complete_functional_and_jtag_passes_are_accepted(self):
        result = evaluate_run_log(self.accepted_log())
        self.assertTrue(result["passed"], result)
        self.assertFalse(result["errors"], result)
        self.assertIn("markers", result)
        self.assertIn("jtag", result)
        # The legacy task's misleading generic "Tap ID" label compares against
        # DMI_JTAG_IDCODE=0x50001db3, not PULP_JTAG_IDCODE=0x5fffedb3.
        self.assertTrue(result["jtag"]["dtm_id_passed"], result)
        self.assertNotIn("pulp_id_passed", result["jtag"])
        self.assertIn("RISC-V DTM ID (0x50001db3)", result["jtag_scope"])
        self.assertIn("PULP TAP ID (0x5fffedb3) requires", result["jtag_scope"])

    def test_each_required_functional_or_jtag_pass_must_be_present(self):
        for line in self.PASS_LINES:
            with self.subTest(missing=line):
                self.assert_rejected(self.accepted_log().replace(line + "\n", ""))

    def test_irq_marker_is_optional_only_when_requested(self):
        text = self.accepted_log().replace(self.PASS_LINES[-1] + "\n", "")
        result = evaluate_run_log(text, require_irq=False)
        self.assertTrue(result["passed"], result)
        self.assertFalse(result["errors"], result)

    def test_three_functional_passes_do_not_hide_display_only_jtag_failure(self):
        # These are $display diagnostics; the simulator may still return zero.
        for diagnostic in ("# Tap ID Test FAILED", "# Bypass Test Failed"):
            with self.subTest(diagnostic=diagnostic):
                text = "\n".join(self.PASS_LINES[2:]) + "\n" + diagnostic + "\n"
                self.assert_rejected(text)

    def test_jtag_failure_overrides_success_even_when_printed_later(self):
        for diagnostic in ("# Tap ID Test FAILED", "# Bypass Test Failed"):
            with self.subTest(diagnostic=diagnostic):
                self.assert_rejected(diagnostic + "\n" + self.accepted_log())
                self.assert_rejected(self.accepted_log() + diagnostic + "\n")

    def test_simulator_error_or_fatal_overrides_all_passes(self):
        for diagnostic in ("# ** Error: assertion failed",
                           "# ** Fatal: simulation stopped",
                           "# **Error: assertion failed",
                           "# **Fatal: simulation stopped"):
            with self.subTest(diagnostic=diagnostic):
                self.assert_rejected(self.accepted_log() + diagnostic + "\n")

    def test_empty_or_incomplete_transcript_is_rejected(self):
        for text in ("", "# Simulation completed\n", "# FULLSOC_STREAM_CPU_PASS\n"):
            with self.subTest(text=text):
                self.assert_rejected(text)

    def test_required_wait_overlay_needs_observed_positive_waits(self):
        for wait_line in ("", "# FULLSOC_AXI_WAIT_CYCLES 0\n",
                          "# FULLSOC_AXI_WAIT_CYCLES -1\n"):
            with self.subTest(wait_line=wait_line):
                self.assert_rejected(self.accepted_log() + wait_line,
                                     require_bus_waits=True)

    def test_positive_wait_cycles_with_all_passes_are_accepted(self):
        result = evaluate_run_log(
            self.accepted_log() + "# FULLSOC_AXI_WAIT_CYCLES 327\n",
            require_bus_waits=True)
        self.assertTrue(result["passed"], result)
        self.assertFalse(result["errors"], result)

    def test_wait_evidence_does_not_substitute_for_functional_pass(self):
        self.assert_rejected("# FULLSOC_AXI_WAIT_CYCLES 327\n",
                             require_bus_waits=True)


if __name__ == "__main__":
    unittest.main()
