#!/usr/bin/env python3
"""Run W2 component contract tests, not an AXI/DUT numerical E2E regression.

Keeps the verified W1 runner/sources unchanged. Includes that runner in every
input inventory because its fail-closed execution and verdict helpers are used.
"""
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

NEGATIVES = {
    "byte": "W2_JOB_BYTE", "padding": "W2_JOB_BYTE", "unknown": "W2_JOB_BYTE",
    "address": "W2_JOB_ADDR", "counts": "W2_JOB_COUNTS", "extra_beat": "W2_JOB_COUNTS",
    "size": "W2_JOB_SIZE", "status": "W2_JOB_STATUS", "early_b": "W2_COMP_AFTER_B",
    "duplicate": "W2_JOB_DUP", "stale": "W2_EPOCH", "recovery": "W2_RECOVERY_KIND",
    "unknown_status": "W2_JOB_STATUS", "unknown_address": "W2_JOB_ADDR",
    "identity_x": "W2_JOB_ID", "empty_success": "W2_EXPECTED_SHAPE",
}


def suite_sources(suite):
    filelist = TB / ('csr/files.f' if suite == 'w2csr' else 'w2/files.f')
    sources = [ROOT / line.strip() for line in filelist.read_text().splitlines()
               if line.strip() and not line.startswith('#')]
    if suite == 'w2csr':
        sources += [TB / 'pkg/abi2_uvm_w2_pkg.sv', TB / 'pkg/abi2_uvm_w2_csr_pkg.sv',
                    TB / 'tb/abi2_uvm_w2_csr_top.sv']
    top = 'abi2_uvm_w2_csr_top' if suite == 'w2csr' else 'abi2_uvm_w2_selftest_top'
    return filelist, sources, top


def simulation_command(xsim, suite, seed, variant=None):
    cmd = [str(xsim), 'w2_snapshot', '--R', '--onerror', 'quit', '--onfinish', 'quit',
           '--nosignalhandlers', '--sv_seed', str(seed)]
    # Vivado's Windows batch loader reparses '='. Keep the whole plusarg quoted,
    # as in the existing real-audio runner, not just subprocess list escaping.
    if variant:
        if suite != 'w2' or variant not in NEGATIVES:
            raise ValueError('invalid component negative variant')
        cmd += ['--testplusarg', f'"ABI2_W2_NEGATIVE={variant}"']
    if suite == 'w2csr':
        cmd += ['--testplusarg', '"UVM_TESTNAME=abi2_uvm_w2_csr_test"']
    return cmd


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=('w2', 'w2csr'), default='w2')
    parser.add_argument("--seed", action="append", type=int)
    parser.add_argument("--negative", action="append", choices=tuple(NEGATIVES))
    parser.add_argument("--all-negatives", action="store_true")
    parser.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    parser.add_argument("--stage-timeout", type=int, default=300)
    args = parser.parse_args()
    seeds = list(dict.fromkeys(args.seed or [1]))
    if args.stage_timeout <= 0 or any(seed < 0 for seed in seeds):
        parser.error("positive timeout and nonnegative seeds required")
    negatives = list(NEGATIVES) if args.all_negatives else list(dict.fromkeys(args.negative or []))
    if args.suite == 'w2csr' and negatives:
        parser.error('component injection variants are not DUT CSR tests')
    work = ROOT / "build" / f"abi2-uvm-w2-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    report_path = work / "report.json"
    report = {"format": "abi2_uvm_w2_component_run", "version": 1,
              "scope": ('actual_DUT_basic_CSR_collector_integration_no_valid_job' if args.suite == 'w2csr'
                        else 'synthetic_observation_component_selftest_no_DUT_no_numerical_oracle'),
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
        includes = [ROOT, TB, TB / "pkg", uvm_dir]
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
        for seed, variant in [(seed, None) for seed in seeds]+[(seeds[0], variant) for variant in negatives]:
            cmd = simulation_command(tools['xsim'], args.suite, seed, variant)
            stage, log = run_stage(cmd, work, f"run_{seed}_{variant or 'positive'}", args.stage_timeout)
            verdict = evaluate_uvm(log, stage["exit_code"], args.suite, stage["timeout"])
            accepted = (expected_rejection(log, verdict, NEGATIVES[variant], stage["timeout"])
                        if variant else verdict["passed"])
            report["runs"].append({"seed": seed, "negative": variant, "expected_checker": NEGATIVES.get(variant),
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
