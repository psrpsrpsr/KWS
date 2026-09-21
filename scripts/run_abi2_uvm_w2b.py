#!/usr/bin/env python3
"""Authenticate/recompute sample0 and test UVM fixture binding (no DUT E2E)."""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import json
import re
from pathlib import Path
import subprocess
import sys
import uuid

from run_abi2_uvm import (ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, evaluate_uvm,
                         expected_rejection, run_stage, sha256_file, source_inventory)
sys.path.insert(0, str(ROOT))
from tools.abi2_uvm_fixture import authenticate, publish_assets

NEGATIVES = {name: "W2B_BIND" for name in (
    "weight", "parameter", "lut", "descriptor", "input", "missing", "mutable",
    "metadata", "profile", "count", "publication", "address", "unknown",
    "alignment", "wrapping", "null_snapshot")}
NEGATIVES["duplicate"] = "W2B_DUP"


def binding_evidence(log, variant=None):
    """Require the planned scenarios, not merely a nonzero generic PASS marker."""
    matches = re.findall(r"synthetic_events=(\d+) requests=(\d+) accepted=(\d+) "
        r"emitted=(\d+) rejected=(\d+) matched=(\d+) actual_first=(\d+) "
        r"fixture=sample0 negative=([^\s]*)", log)
    if len(matches)!=1:
        return False
    *counts, reported_variant = matches[0]
    return ([int(v) for v in counts] == [83853,27951,2,2,int(variant is not None),2,1]
            and reported_variant == (variant or ""))


def simulation_command(xsim, assets, seed, variant=None):
    if variant is not None and variant not in NEGATIVES:
        raise ValueError("unknown negative variant")
    cmd = [str(xsim), "w2b_snapshot", "--R", "--onerror", "quit", "--onfinish", "quit",
           "--nosignalhandlers", "--sv_seed", str(seed), "--testplusarg",
           f'"ABI2_FIXTURE_DIR={assets.as_posix()}"']
    if variant:
        cmd += ["--testplusarg", f'"ABI2_W2B_NEGATIVE={variant}"']
    return cmd


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", action="append", type=int)
    parser.add_argument("--all-negatives", action="store_true")
    parser.add_argument("--negative", action="append", choices=tuple(NEGATIVES))
    parser.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    parser.add_argument("--stage-timeout", type=int, default=600)
    args = parser.parse_args()
    seeds = list(dict.fromkeys(args.seed or [1]))
    if args.stage_timeout <= 0 or any(s < 0 for s in seeds):
        parser.error("positive timeout and nonnegative seed required")
    variants = list(NEGATIVES) if args.all_negatives else list(dict.fromkeys(args.negative or []))
    work = ROOT/"build"/f"abi2-uvm-w2b-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    report = {"format": "abi2_uvm_w2b_fixture_binding", "version": 1, "passed": False,
        "scope": "real_sample0_fixture_synthetic_observations_no_DUT_no_AXI_inference",
        "started_utc": datetime.now(timezone.utc).isoformat(), "command": sys.argv,
        "uvm_target": "1.2", "python": sys.version,
        "sources": [], "stages": [], "runs": []}
    def save():
        (work/"report.json").write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")
    print(f"[INFO] retained build: {work}", flush=True)
    try:
        # Preserve the 43-input plan baseline; do not silently move the RTL target.
        baseline_path = ROOT/"docs/verification/abi2_verification_baseline.json"
        baseline = json.loads(baseline_path.read_text())
        report["baseline_mismatches"] = [e["path"] for e in baseline["files"]
                                        if sha256_file(ROOT/e["path"]) != e["sha256"]]
        if report["baseline_mismatches"]:
            raise ValueError("planning baseline changed; review before accepting W2b evidence")
        assets, metadata, fixture_report = authenticate()
        report["fixture"] = fixture_report
        asset_dir = work/"assets"
        publish_assets(asset_dir, assets, metadata)
        tool_bin = args.xsim_bin.resolve()
        tool_paths = {n: tool_bin/f"{n}.bat" for n in ("xvlog", "xelab", "xsim")}
        for name, path in tool_paths.items():
            stage, log = run_stage([str(path), "--version"], work, f"version_{name}", 30)
            report["stages"].append(stage); save()
            if stage["timeout"] or stage["exit_code"] not in ((0,1) if name=="xsim" else (0,)) or "v2021.1" not in log or SIM_ERROR_RE.search(log):
                raise RuntimeError(f"unverified tool: {name}")
        uvm_dir = tool_bin.parent/"data/system_verilog/uvm_1.2"
        uvm_lib = tool_bin.parent/"data/xsim/system_verilog/uvm"
        includes = [ROOT, TB, TB/"pkg", uvm_dir]
        filelist = TB/"w2b/files.f"
        sources = [ROOT/s for s in filelist.read_text().splitlines() if s and not s.startswith("#")]
        # Include imported local host dependencies, not just the SV compilation list.
        host_inputs = [Path(m.__file__).resolve() for m in list(sys.modules.values())
                       if getattr(m, "__file__", None) and Path(m.__file__).suffix==".py"
                       and Path(m.__file__).resolve().is_relative_to(ROOT)]
        report["sources"] = source_inventory(sources+[filelist,Path(__file__),baseline_path,
            ROOT/"scripts/run_abi2_uvm.py",*host_inputs,*asset_dir.glob("*.mem"),
            *[ROOT/e["path"] for e in baseline["files"]],
            *[Path(e["path"]) for e in fixture_report["inputs"]]], includes)
        report["installed_inputs"] = source_inventory([p for p in [*tool_paths.values(),
            *uvm_dir.glob("*"),*uvm_lib.glob("*"),tool_bin.parent/"data/xsim/xsim.ini"] if p.is_file()], includes)
        captured = {e["path"]:e["sha256"] for e in report["sources"]}
        # Close the validation -> inventory gap as well as the run -> exit gap.
        for entry in fixture_report["inputs"]:
            if captured[entry["path"]] != entry["sha256"]:
                raise ValueError("fixture changed after authentication")
        for entry in baseline["files"]:
            if captured[str((ROOT/entry["path"]).resolve())] != entry["sha256"]:
                raise ValueError("baseline changed before compilation")
        cmd = [str(tool_paths["xvlog"]),"--sv","--uvm_version","1.2","-L","uvm"]
        for directory in includes: cmd += ["--include",str(directory)]
        cmd += [str(p) for p in sources]
        for label, command in (("compile",cmd),("elaborate",[str(tool_paths["xelab"]),
            "abi2_uvm_w2b_top","--snapshot","w2b_snapshot","--timescale","1ns/1ps",
            "--uvm_version","1.2","-L","uvm","--mt","off"])):
            stage, log = run_stage(command,work,label,args.stage_timeout)
            report["stages"].append(stage); save()
            if stage["timeout"] or stage["exit_code"]!=0 or SIM_ERROR_RE.search(log):
                print(log[-6000:],flush=True); raise RuntimeError(f"{label} failed")
        for seed,variant in [(s,None) for s in seeds]+[(seeds[0],v) for v in variants]:
            cmd = simulation_command(tool_paths["xsim"],asset_dir,seed,variant)
            stage,log = run_stage(cmd,work,f"run_{seed}_{variant or 'positive'}",args.stage_timeout)
            verdict = evaluate_uvm(log,stage["exit_code"],"w2b",stage["timeout"])
            ordinary_or_negative = (expected_rejection(log,verdict,NEGATIVES[variant],stage["timeout"])
                        if variant else verdict["passed"])
            scenario_passed = binding_evidence(log,variant)
            accepted = ordinary_or_negative and scenario_passed
            report["runs"].append({"seed":seed,"negative":variant,"expected_checker":NEGATIVES.get(variant),
                "stage":stage,"verdict":verdict,"scenario_passed":scenario_passed,"harness_passed":accepted})
            print(f"[{'PASS' if accepted else 'FAIL'}] {variant or 'positive'}: {verdict}",flush=True)
            if not accepted: print(log[-6000:],flush=True)
            save()
        report["changed_inputs"] = [e["path"] for e in report["sources"]+report["installed_inputs"]
                                    if sha256_file(Path(e["path"]))!=e["sha256"]]
        report["passed"] = bool(report["runs"] and all(r["harness_passed"] for r in report["runs"])
                                and not report["changed_inputs"])
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError) as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        print(f"[FAIL] {report['failure']}",flush=True)
    finally:
        report["finished_utc"] = datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if report["passed"] else 1


if __name__=="__main__":
    raise SystemExit(main())
