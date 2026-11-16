"""Experimental local full-manifest CPU/I2S runner; no local full-CPU PASS yet.

No network operation or cross compilation is performed. Authenticated C firmware
and matching PCM/model/golden inputs drive newly compiled RTL. One XSim version
is used throughout. The four-function fpnew rewrite affects only the isolated
analysis snapshot. Native-tool failures remain valid. The optional testbench
compatibility flags are diagnostic adaptations, not full-CPU-validated defaults.
2019.2 full-TB probes failed with O0 memory diagnostics and O2 tool crashes.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import time

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
from kws_subprocess import run_logged, tree_hashes
from fullsoc.fpnew_xsim_overlay import apply_overlay

ROOT = Path(__file__).resolve().parents[2]
EXCLUDED_DEFINES = {"CV32E40P_TRACE_EXECUTION", "TRACE_EXECUTION"}
MARKERS = ("FULLSOC_STREAM_CPU_PASS", "FULLSOC_IRQ_PASS", "FULLSOC_PER_GATE_PASS")


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def copy_tree(source, destination):
    shutil.copytree(source, destination, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))


def freeze_source(out):
    snapshot = out / "source"
    snapshot.mkdir()
    for relative in ("soc/pulp_npu_v2", "rtl/v1", "rtl/kws", "generated", "sw/fullsoc"):
        copy_tree(ROOT / relative, snapshot / relative)
    names = ("scripts/fullsoc/run_fullsoc_xsim.py", "scripts/fullsoc/build_testbench.py",
             "scripts/fullsoc/fpnew_xsim_overlay.py", "scripts/kws_subprocess.py",
             "tb/v1/models/abi2_cim_macro_model.sv", "tb/v1/soc/fullsoc/stream_monitors.svh",
             "tb/v1/soc/fullsoc/per_gate_monitors.svh", "sw/include/kws_stream_soc_v1.h")
    for relative in names:
        target = snapshot / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / relative, target)
    return snapshot


def prepare_inputs(out, snapshot, args, report):
    if not args.firmware_dir or not args.fixture:
        raise ValueError("Execution requires --firmware-dir and --fixture")
    firmware_origin, fixture_origin = args.firmware_dir.resolve(), args.fixture.resolve()
    firmware = out / "inputs/firmware"
    fixture = out / "inputs/fixture"
    firmware.parent.mkdir(exist_ok=True)
    for origin, frozen in ((firmware_origin, firmware), (fixture_origin, fixture)):
        if frozen.exists():
            if tree_hashes(origin) != tree_hashes(frozen):
                raise ValueError("Previously copied input differs from original: " + str(origin))
        else:
            copy_tree(origin, frozen)
    firmware_hashes, fixture_hashes = tree_hashes(firmware), tree_hashes(fixture)
    metadata = json.loads((firmware / "firmware.json").read_text(encoding="utf-8"))
    srec_hash = digest(firmware / "firmware.srec")
    if srec_hash != metadata["firmware_srec_sha256"]:
        raise ValueError("SREC hash differs from frozen firmware metadata")
    if args.expected_firmware_sha256 and srec_hash != args.expected_firmware_sha256:
        raise ValueError("SREC hash differs from explicitly expected firmware")
    source_checks = {}
    for relative, expected in metadata["firmware_source_sha256"].items():
        current = (snapshot / relative).read_bytes()
        actual = hashlib.sha256(current).hexdigest()
        record = {"declared_sha256": expected, "current_sha256": actual}
        if actual == expected:
            record["byte_identical"] = True
        else:
            original = firmware / "provenance" / Path(relative).name
            original_bytes = original.read_bytes()
            record["provenance_sha256"] = digest(original)
            record["LF_equivalent"] = original_bytes.replace(b"\r\n", b"\n") == current.replace(b"\r\n", b"\n")
            if record["provenance_sha256"] != expected or not record["LF_equivalent"]:
                raise ValueError("Firmware source identity mismatch: " + relative)
        source_checks[relative] = record
    launcher_differences = []
    for relative, expected in metadata["fixture_sha256"].items():
        relative = relative.replace("\\", "/")
        target = fixture / relative
        target.resolve().relative_to(fixture.resolve())
        actual = digest(target) if target.is_file() else None
        if actual != expected:
            # This historical LSF launcher is neither executed nor read by the
            # DUT/local runner. Numeric inputs and PCM still require exact bytes.
            if relative == "run.csh":
                launcher_differences.append({"path": relative, "expected": expected, "actual": actual,
                                             "missing": not target.is_file(), "used_by_local_run": False})
            else:
                raise ValueError("Firmware-bound fixture asset mismatch: " + relative)
    if not (fixture / "pcm_fixture/pcm.mem").is_file():
        raise ValueError("Fixture PCM source missing")
    config = {name: int(value) for name, value in re.findall(
        r"#define FIXTURE_(\w+) (\d+)u", (firmware / "fixture_config.h").read_text())}
    if config["POLLING"] or metadata["notification_mode"] != "IRQ16 and WFI":
        raise ValueError("This acceptance runner requires actual IRQ/WFI C firmware")
    samples = args.samples if args.samples is not None else metadata["samples"]
    sessions = args.sessions if args.sessions is not None else metadata["sessions"]
    if samples != config["SAMPLES"] or sessions != config["SESSIONS"]:
        raise ValueError("TB sample/session configuration differs from frozen firmware")
    if config["IRQ_BATCH"] != args.expected_irq_batch:
        raise ValueError("Frozen firmware IRQ batch differs from requested expectation")
    report.update(firmware_origin=str(firmware_origin), fixture_origin=str(fixture_origin),
                  firmware_sha256=firmware_hashes, fixture_sha256=fixture_hashes,
                  firmware_source_checks=source_checks, firmware_config=config,
                  historical_nonexecuted_launcher_differences=launcher_differences,
                  samples=samples, sessions=sessions,
                  source_of_golden="Frozen C SREC write table; all matching numeric fixture assets authenticated",
                  firmware_reuse="Previously compiled instructions drive newly compiled RTL; no historical simulation result reused")
    return firmware, fixture, samples, sessions + config["REJECT_FIRST"] + config["OVERFLOW_FIRST"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--firmware-dir", type=Path)
    parser.add_argument("--fixture", type=Path)
    parser.add_argument("--expected-firmware-sha256")
    parser.add_argument("--expected-irq-batch", type=int, default=10)
    parser.add_argument("--xsim-bin", type=Path, default=Path("E:/vivado/Vivado/2019.2/bin"))
    parser.add_argument("--elab-optimization", type=int, choices=(0, 1, 2), default=0)
    parser.add_argument("--tb-timeunit-compat", action="store_true",
                        help="Explicit analysis-only reorder of unchanged alternate-TB time declarations")
    parser.add_argument("--tdo-mirror-compat", action="store_true",
                        help="Explicit generated-TB blocking TDO mirror; small live-ref probe only, not full CPU validated")
    parser.add_argument("--samples", type=int)
    parser.add_argument("--sessions", type=int)
    parser.add_argument("--require-irq", action="store_true", help="IRQ is always required; retained for explicit invocation")
    parser.add_argument("--disable-per-gating", action="store_true")
    parser.add_argument("--per-i2s", action="store_true")
    parser.add_argument("--dynamic-clock", action="store_true")
    parser.add_argument("--quiesce-bypassed-fll", action="store_true")
    parser.add_argument("--exclude-unused-tbtools", action="store_true",
                        help="Exclude only unused DPI test drivers; never a CPU/FPU/design source")
    parser.add_argument("--compile-only", action="store_true", help="Prepare all SIM design groups while firmware is acquired")
    parser.add_argument("--resume", action="store_true", help="Use this output's immutable compiled design groups")
    parser.add_argument("--timeout", type=int, default=10800)
    args = parser.parse_args()
    out = args.out.resolve()
    if args.resume:
        report = json.loads((out / "report.json").read_text())
        complete_design = report.get("completed_groups") == report.get("manifest_group_count") == 75
        if not complete_design or report["xsim_bin"] != str(args.xsim_bin.resolve()) or report.get("functional_execution_attempted"):
            raise ValueError("Resume requires a completed same-version design compile with no functional attempt")
        if bool(args.exclude_unused_tbtools) != bool(report.get("excluded_unused_testbench_sources")):
            raise ValueError("Resume exclusion flags differ from compiled design")
        if bool(args.tb_timeunit_compat) != bool(report.get("testbench_syntax_overlay")):
            raise ValueError("Resume timeunit compatibility flag differs from compiled source")
        if (out / "bench").exists():
            raise ValueError("Resume would overwrite prior TB evidence; use a fresh output")
        if tree_hashes(out / "source") != report["source_sha256"]:
            raise ValueError("Prepared source snapshot changed")
        retained = out / ("report.before-resume-%d.json" % time.time_ns())
        shutil.copy2(out / "report.json", retained)
        report.setdefault("resume_provenance", []).append({
            "prior_report": retained.name, "prior_report_sha256": digest(retained),
            "source_snapshot_verified": True, "compiled_cpu_fpu_unchanged": True,
            "reason": "Continue immutable same-version design objects after pre-execution input validation failure"})
        report.pop("error", None)
        snapshot = out / "source"
    else:
        out.mkdir(parents=True, exist_ok=False)
        snapshot = freeze_source(out)
        report = {"status": "preparing", "passed": False, "functional_execution": False,
                  "xsim_bin": str(args.xsim_bin.resolve()), "commands": [],
                  "manifest": "soc/pulp_npu_v2/sim.json", "excluded_defines": sorted(EXCLUDED_DEFINES),
                  "scope": "Complete SIM manifest, real CPU/FPU, real I2S pads, behavioral Macro",
                  "elaboration_options": ["--O" + str(args.elab_optimization), "--debug", "all", "-dup_entity_as_module", "--mt", "2"],
                  "native_source_sha256": tree_hashes(snapshot)}
        try:
            report["fpnew_compat_overlay"] = apply_overlay(snapshot, Path("soc/pulp_npu_v2/rtl/fpnew/src/fpnew_pkg.sv"), out / "fpnew_overlay")
            if args.tb_timeunit_compat:
                # The unused alternate upstream TB places a time declaration after an
                # import. XSim requires it first; keep the exact 1ns/100ps values and all
                # source files rather than dropping that alternate testbench.
                alternate = snapshot / "soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_pulp.sv"
                original = alternate.read_bytes()
                old = b"  import srec_pkg::*;\n  timeunit 1ns;\n  timeprecision 100ps;"
                new = b"  timeunit 1ns;\n  timeprecision 100ps;\n  import srec_pkg::*;"
                if original.count(old) != 1:
                    raise ValueError("Unexpected alternate-TB time declaration layout")
                transformed = original.replace(old, new)
                syntax_evidence = out / "testbench_overlay"
                syntax_evidence.mkdir()
                (syntax_evidence / "tb_pulp.original.sv").write_bytes(original)
                (syntax_evidence / "tb_pulp.overlay.sv").write_bytes(transformed)
                alternate.write_bytes(transformed)
                report["testbench_syntax_overlay"] = {
                    "path": alternate.relative_to(snapshot).as_posix(),
                    "before_sha256": hashlib.sha256(original).hexdigest(),
                    "after_sha256": hashlib.sha256(transformed).hexdigest(),
                    "change": "Move unchanged timeunit 1ns/timeprecision 100ps before package import in unused alternate tb_pulp",
                    "production_rtl_modified": False, "actual_testbench": "Generated tb_kws_fullsoc_stream from tb_pulp_simple"}
            report["source_sha256"] = tree_hashes(snapshot)
        except Exception as exc:
            report.update(status="failed", passed=False, error="Snapshot preparation failed: " + str(exc),
                          source_sha256=tree_hashes(snapshot), functional_execution=False)
            (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
            print("REPORT", out / "report.json", "PASS", False, flush=True)
            return 1
    driver = out / ("execution-driver-%d.py" % time.time_ns())
    shutil.copy2(Path(__file__), driver)
    report["execution_driver"] = {"path": driver.name, "sha256": digest(driver)}
    report["explicit_testbench_compatibility"] = {"timeunit": args.tb_timeunit_compat, "tdo_mirror": args.tdo_mirror_compat}
    report["local_full_cpu_previously_validated"] = False
    report["elaboration_options"] = ["--O" + str(args.elab_optimization), "--debug", "all", "-dup_entity_as_module", "--mt", "2"]
    rp = out / "report.json"
    def save():
        rp.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    def run(command, name, timeout=300):
        log = out / (name + ".log")
        result = run_logged(command, out, timeout, log)
        report["commands"].append({"argv": [str(v) for v in command], "returncode": result.returncode,
                                    "log": log.name, "log_sha256": digest(log)})
        save()
        print(name, result.returncode, flush=True)
        if result.returncode or re.search(r"(?mi)^\s*(?:ERROR:|FATAL_ERROR:|Fatal:|FATAL:)", result.stdout):
            raise RuntimeError(name + " failed: " + result.stdout[-3000:])
        return result.stdout
    def tool(name):
        return str(args.xsim_bin / (name + ".bat"))
    def run_tool(name, options, label, timeout=300):
        # Windows batch SHIFT treats an unquoted '=' as an argument separator.
        # The simulator's own response parser receives exact defines/plusargs.
        options = [str(value).replace("\\", "/") for value in options]
        if any('"' in value or "\n" in value or "\r" in value for value in options):
            raise ValueError("Unsupported quoted/newline tool argument")
        response = out / (label + ".options")
        response.write_text("\n".join('"' + value + '"' for value in options) + "\n")
        report.setdefault("tool_options", {})[label] = {
            "tool": name, "argv": options, "response_file": response.name,
            "response_sha256": digest(response)}
        return run([tool(name), "-f", str(response)], label, timeout)
    class PreparationComplete(Exception):
        pass
    save()
    try:
        if not args.resume:
            groups = json.loads((snapshot / report["manifest"]).read_text())
            report["manifest_group_count"] = len(groups)
            base = snapshot / "soc/pulp_npu_v2"
            for index, group in enumerate(groups, 1):
                selected = group["files"]
                if args.exclude_unused_tbtools:
                    if any(name == "TARGET_RT_DPI" for name, value in group["defines"]):
                        raise ValueError("Cannot exclude DPI drivers when TARGET_RT_DPI is enabled")
                    excluded = [name for name in selected if name.startswith("rtl/tbtools/")]
                    report.setdefault("excluded_unused_testbench_sources", []).extend(excluded)
                    selected = [name for name in selected if name not in excluded]
                if not selected:
                    report.setdefault("empty_testbench_groups", []).append(index)
                    report["completed_groups"] = index
                    save()
                    continue
                files = [(base / name).resolve() for name in selected]
                if group["file_type"] == "vhdl":
                    command = [tool("xvhdl"), "--2008"] + [str(path) for path in files]
                else:
                    command = [tool("xvlog"), "--sv", "-d", "XSIM"]
                    for name, value in group["defines"]:
                        if name not in EXCLUDED_DEFINES:
                            command += ["-d", name if value is None else name + "=" + str(value)]
                    for directory in group["incdirs"]:
                        command += ["-i", str((base / directory).resolve())]
                    project = out / ("group-%02d.prj" % index)
                    project.write_text("".join('sv work "' + path.as_posix() + '"\n' for path in files))
                    report.setdefault("project_sha256", {})[project.name] = digest(project)
                    command += ["-prj", str(project)]
                run_tool("xvhdl" if group["file_type"] == "vhdl" else "xvlog",
                         command[1:], "group-%02d" % index)
                report["completed_groups"] = index
                save()
        report["status"] = "compiled_design"
        save()
        if args.compile_only:
            raise PreparationComplete()
        firmware, fixture, samples, sessions = prepare_inputs(out, snapshot, args, report)
        bench = out / "bench"
        command = [sys.executable, str(snapshot / "scripts/fullsoc/build_testbench.py"), "--out", str(bench),
                   "--samples", str(samples), "--sessions", str(sessions), "--require-irq"]
        for flag, enabled in (("--disable-per-gating", args.disable_per_gating), ("--per-i2s", args.per_i2s),
                              ("--dynamic-clock", args.dynamic_clock)):
            if enabled: command.append(flag)
        run(command, "build-testbench")
        tb = bench / "tb_kws_fullsoc_stream.sv"
        if "parameter USE_FPU = 1;" not in tb.read_text(encoding="utf-8"):
            raise ValueError("Generated CPU testbench no longer keeps its FPU enabled")
        if args.tdo_mirror_compat:
            original_tb = tb.read_bytes()
            tdo_assign = b"  assign s_jtag_tdo = w_pad_jtag_tdo;"
            if original_tb.count(tdo_assign) != 1:
                raise ValueError("Unexpected generated TB TDO mirror")
            mirror_tb = original_tb.replace(tdo_assign, b"  always @* s_jtag_tdo = w_pad_jtag_tdo;")
            (bench / "tb_kws_fullsoc_stream.native.txt").write_bytes(original_tb)
            tb.write_bytes(mirror_tb)
            report["tdo_testbench_overlay"] = {
                "before_sha256": hashlib.sha256(original_tb).hexdigest(),
                "after_sha256": hashlib.sha256(mirror_tb).hexdigest(),
                "change": "Single continuous TDO mirror becomes blocking combinational mirror; original live ref arguments retained",
                "evidence_scope": "Only the small live-ref probe passed; full CPU/JTAG execution not validated",
                "const_ref_not_used": True, "production_rtl_modified": False}
        report["bench_sha256"] = tree_hashes(bench)
        project = out / "fullsoc-tb.prj"
        project.write_text('sv work "' + (snapshot / "tb/v1/models/abi2_cim_macro_model.sv").as_posix() + '"\n' +
                           'sv work "' + tb.as_posix() + '"\n')
        report.setdefault("project_sha256", {})[project.name] = digest(project)
        run_tool("xvlog", ["--sv", "-d", "XSIM", "-i", str(snapshot), "-prj", str(project)], "compile-fullsoc-tb")
        run_tool("xelab", ["tb_kws_fullsoc_stream", "-s", "fullsoc_xsim", "--O" + str(args.elab_optimization), "--debug", "all",
             "--timescale", "1ns/1ps", "-dup_entity_as_module", "--mt", "2"], "elaborate-fullsoc", 1800)
        tcl = out / "run.tcl"
        lines = []
        if args.quiesce_bypassed_fll:
            lines += ["add_force /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_" + name + "/RET 1" for name in ("soc", "per")]
        lines += ["run all", "quit"]
        tcl.write_text("\n".join(lines) + "\n")
        report.update(status="running", functional_execution_attempted=True,
                      simulation_tcl_sha256=digest(tcl),
                      per_gating_enabled=not args.disable_per_gating and not args.per_i2s,
                      i2s_uses_sys=not args.per_i2s, dynamic_clock=args.dynamic_clock,
                      unused_fll_retention=args.quiesce_bypassed_fll,
                      simulation_forces=[line for line in lines if line.startswith("add_force")])
        save()
        text = run_tool("xsim", ["fullsoc_xsim", "-tclbatch", str(tcl),
                    "--testplusarg", "BOOTMODE=fastboot", "--testplusarg", "BINARY_SREC_PATH=" + (firmware / "firmware.srec").as_posix(),
                    "--testplusarg", "FIXTURE=" + fixture.as_posix()], "run-fullsoc", args.timeout)
        report["required_markers"] = {marker: marker in text for marker in MARKERS}
        if not all(report["required_markers"].values()) or re.search(r"(?mi)\b(?:fatal|error)\s*:", text):
            raise RuntimeError("Functional pass markers missing or runtime Error/Fatal present")
        report.update(status="passed", passed=True)
    except PreparationComplete:
        pass
    except Exception as exc:
        report.update(status="failed", passed=False, error=str(exc))
        print(str(exc), flush=True)
    finally:
        report["immutable_source_verified"] = tree_hashes(snapshot) == report["source_sha256"]
        report["tool_options_unchanged"] = all(digest(out / value["response_file"]) == value["response_sha256"]
                                                 for value in report.get("tool_options", {}).values())
        report["projects_unchanged"] = all(digest(out / name) == value for name, value in report.get("project_sha256", {}).items())
        if "simulation_tcl_sha256" in report:
            report["simulation_tcl_unchanged"] = digest(out / "run.tcl") == report["simulation_tcl_sha256"]
        if (out / "run-fullsoc.log").is_file():
            report["functional_execution"] = "CPU_STAGE" in (out / "run-fullsoc.log").read_text(errors="replace")
        report["production_sources_unchanged"] = all((ROOT / relative).is_file() and digest(ROOT / relative) == value
                                                    for relative, value in report["native_source_sha256"].items()
                                                    if relative != "scripts/fullsoc/run_fullsoc_xsim.py")
        report["execution_driver_unchanged"] = digest(Path(__file__)) == report["execution_driver"]["sha256"]
        for key, origin in (("firmware", args.firmware_dir), ("fixture", args.fixture)):
            if key + "_sha256" in report:
                report[key + "_snapshot_unchanged"] = tree_hashes(out / "inputs" / key) == report[key + "_sha256"]
                report[key + "_originals_unchanged"] = tree_hashes(origin.resolve()) == report[key + "_sha256"]
        if "bench_sha256" in report:
            report["bench_unchanged"] = tree_hashes(out / "bench") == report["bench_sha256"]
        immutable = [value for key, value in report.items() if key.endswith("_unchanged") or key == "immutable_source_verified"]
        if not all(immutable):
            report.update(status="failed", passed=False, error="Frozen inputs changed; preserve run and rerun")
        save()
        print("REPORT", rp, "PASS", report["passed"], flush=True)
    return 0 if report["passed"] or (args.compile_only and report["status"] == "compiled_design") else 1


if __name__ == "__main__":
    raise SystemExit(main())
