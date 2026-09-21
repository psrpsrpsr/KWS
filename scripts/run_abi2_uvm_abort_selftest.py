#!/usr/bin/env python3
"""Compute-abort collector selftest; synthetic events, no DUT."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys
import uuid

from run_abi2_uvm import (ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, evaluate_uvm,
                         expected_rejection, run_stage, sha256_file, source_inventory)

NEGATIVES = {name: "COMPUTE_ABORT" for name in (
    "read_byte","duplicate_accept","early_irq","wrong_status",
    "unexpected_write","unsupported_reset","job_id")}
NEGATIVES["wrong_error"] = "W2_JOB_STATUS"
NEGATIVES.update({n:"COMPUTE_ABORT" for n in ("drain_read_byte","drain_wrong_last","drain_early_irq")})


def suite_sources(suite):
    filelist = TB/"w3/abort_selftest_files.f"
    sources = [ROOT/p for p in filelist.read_text().splitlines() if p and not p.startswith("#")]
    return filelist, sources, "abi2_uvm_abort_selftest_top"


def simulation_command(xsim, suite, seed, variant=None):
    cmd = [str(xsim),"w2_snapshot","--R","--onerror","quit","--onfinish","quit",
           "--nosignalhandlers","--sv_seed",str(seed)]
    if variant: cmd += ["--testplusarg",f'"ACTUAL_VARIANT={variant}"']
    return cmd


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=('abortself',), default='abortself')
    parser.add_argument("--seed", action="append", type=int)
    parser.add_argument("--negative", action="append", choices=tuple(NEGATIVES))
    parser.add_argument("--all-negatives", action="store_true")
    parser.add_argument("--csr-before-irq", action="store_true", help="positive callback-order regression")
    parser.add_argument("--read-burst", action="store_true", help="include read-drain positives in both callback orders")
    parser.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    parser.add_argument("--stage-timeout", type=int, default=300)
    args = parser.parse_args()
    seeds = list(dict.fromkeys(args.seed or [1]))
    if args.stage_timeout <= 0 or any(seed < 0 for seed in seeds):
        parser.error("positive timeout and nonnegative seeds required")
    negatives = list(NEGATIVES) if args.all_negatives else list(dict.fromkeys(args.negative or []))
    if args.suite == 'w2csr' and negatives:
        parser.error('component injection variants are not DUT CSR tests')
    work = ROOT / "build" / f"abi2-uvm-abort-selftest-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    report_path = work / "report.json"
    report = {"format": "abi2_uvm_w2_component_run", "version": 1,
              "scope": ('actual_DUT_basic_CSR_collector_integration_no_valid_job' if args.suite == 'w2csr'
                        else 'synthetic_actual_collector_selftest_no_DUT_no_numerical_oracle'),
              "suite": args.suite,
              "started_utc": datetime.now(timezone.utc).isoformat(), "uvm_target": "1.2",
              "command": sys.argv, "python": sys.version, "sources": [], "stages": [], "runs": [], "passed": False}

    def save():
        report_path.write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")

    print(f"[INFO] retained build: {work}", flush=True)
    try:
        tool_bin = args.xsim_bin.resolve()
        tools = {name: tool_bin / f"{name}.bat" for name in ("xvlog", "xelab", "xsim")}
        for name, path in tools.items():
            stage, log = run_stage([str(path), "--version"], work, f"version_{name}", 30)
            report["stages"].append(stage)
            if stage["timeout"] or stage["exit_code"] not in ((0,1) if name=="xsim" else (0,)) or "v2021.1" not in log or SIM_ERROR_RE.search(log):
                raise RuntimeError(f"not verified XSim 2021.1: {name}")
        uvm_dir = tool_bin.parent / "data/system_verilog/uvm_1.2"
        uvm_lib = tool_bin.parent / "data/xsim/system_verilog/uvm"
        includes = [ROOT, TB, TB / "pkg", TB/"agents/memory", TB/"tests/memory", uvm_dir]
        filelist, sources, top = suite_sources(args.suite)
        report["sources"] = source_inventory(sources + [filelist, Path(__file__),
            ROOT / "scripts/run_abi2_uvm.py"], includes)
        report["installed_inputs"] = source_inventory([p for p in
            [*tools.values(), *uvm_dir.glob("*"), *uvm_lib.glob("*"), tool_bin.parent / "data/xsim/xsim.ini"]
            if p.is_file()], includes)
        compile_cmd = [str(tools["xvlog"]), "--sv", "--uvm_version", "1.2", "-L", "uvm"]
        for directory in includes:
            compile_cmd += ["--include", str(directory)]
        compile_cmd += [str(path) for path in sources]
        for label, cmd in (("compile", compile_cmd), ("elaborate", [str(tools["xelab"]),
            top, "--snapshot", "w2_snapshot", "--timescale", "1ns/1ps",
            "--uvm_version", "1.2", "-L", "uvm", "--mt", "off"])):
            stage, log = run_stage(cmd, work, label, args.stage_timeout)
            report["stages"].append(stage); save()
            if stage["timeout"] or stage["exit_code"] != 0 or SIM_ERROR_RE.search(log):
                print(log[-6000:], flush=True)
                raise RuntimeError(f"{label} failed")
        positives=[(seed,None) for seed in seeds]
        if args.csr_before_irq: positives += [(seed,"csr_before_irq") for seed in seeds]
        if args.read_burst:
            positives += [(seed,v) for seed in seeds for v in ("read_burst","read_burst_csr_before_irq")]
        for seed, variant in positives+[(seeds[0], variant) for variant in negatives]:
            cmd = simulation_command(tools['xsim'], args.suite, seed, variant)
            stage, log = run_stage(cmd, work, f"run_{seed}_{variant or 'positive'}", args.stage_timeout)
            verdict = evaluate_uvm(log, stage["exit_code"], args.suite, stage["timeout"])
            accepted = (expected_rejection(log, verdict, NEGATIVES[variant], stage["timeout"])
                        if variant in NEGATIVES else verdict["passed"])
            report["runs"].append({"seed": seed, "negative": variant if variant in NEGATIVES else None,
                "scenario": variant or "irq_before_csr", "expected_checker": NEGATIVES.get(variant),
                "stage": stage, "verdict": verdict, "harness_passed": accepted})
            print(f"[{'PASS' if accepted else 'FAIL'}] seed={seed} variant={variant}: {verdict}", flush=True)
            if not accepted: print(log[-6000:], flush=True)
            save()
        report["changed_inputs"] = [entry["path"] for entry in report["sources"]+report["installed_inputs"]
                                    if sha256_file(Path(entry["path"])) != entry["sha256"]]
        report["passed"] = bool(report["runs"] and all(run["harness_passed"] for run in report["runs"])
                                and not report["changed_inputs"])
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        print(f"[FAIL] {report['failure']}", flush=True)
    finally:
        report["finished_utc"] = datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] report: {report_path}", flush=True)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
