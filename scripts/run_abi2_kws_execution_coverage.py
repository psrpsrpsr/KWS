#!/usr/bin/env python3
"""Separate fixed69 DUT execution coverage. Default prepares; --execute runs one worker.

No existing source/filelist is edited. A new isolated multi-top snapshot adds a
read-only observer. The existing W3 independent numerical scoreboard must pass.
"""
from __future__ import annotations
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import uuid

from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, evaluate_uvm, run_stage, source_inventory, sha256_file
from run_abi2_uvm_w3 import job_evidence
sys.path.insert(0, str(ROOT))
from tools.abi2_uvm_fixture import authenticate, publish_assets
from tools.abi2_kws_execution_coverage import build_manifest, publish_manifest, parse, inventory


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--execute", action="store_true")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, choices=(1, 2), default=1)
    ap.add_argument("--stage-timeout", type=int, default=1800)
    ap.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    args = ap.parse_args()
    if not 0 < args.seed < 2**31 or args.stage_timeout <= 0:
        ap.error("positive bounded seed and timeout required")
    work = ROOT / "build" / f"abi2-kws-execution-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    report = dict(format="abi2_kws_execution_run", version=1, passed=False, prepared=False,
                  started_utc=datetime.now(timezone.utc).isoformat(), command=sys.argv,
                  scope="Separate 138 fixed69 execution bins; not ABI2 129 bins or complete numerical/network corner coverage",
                  seed=args.seed, jobs=args.jobs, workers=1, stages=[], sources=[], installed_inputs=[])
    report_path = work / "report.json"

    def save():
        report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def stage(label, command):
        record, log = run_stage(command, work, label, args.stage_timeout)
        report["stages"].append(record)
        save()
        allowed = (0, 1) if label == "version_xsim" else (0,)
        if record["exit_code"] not in allowed or record["timeout"] or SIM_ERROR_RE.search(log):
            raise ValueError(f"failed {label}: {record}")
        if label.startswith("version_") and "v2021.1" not in log:
            raise ValueError("only verified local XSim 2021.1 accepted")
        return record, log

    try:
        manifest = build_manifest()
        manifest_path, map_path = publish_manifest(work / "execution_map", manifest)
        assets, metadata, fixture = authenticate()
        asset_dir = work / "assets"
        publish_assets(asset_dir, assets, metadata)
        report.update(fixture=fixture, execution_manifest=inventory(manifest_path),
                      execution_check_map=inventory(map_path))
        baseline = ROOT / "docs/verification/abi2_verification_baseline_recovery_final.json"
        baseline_files = json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"]) != e["sha256"] for e in baseline_files):
            raise ValueError("frozen production baseline changed")
        filelist = TB / "w3/exception_files.f"
        source_files = [ROOT / line.strip() for line in filelist.read_text().splitlines()
                        if line.strip() and not line.strip().startswith("#")]
        source_files += [TB / "execution/abi2_kws_execution_observer.sv",
                         TB / "execution/abi2_kws_execution_coverage_top.sv"]
        tool_bin = args.xsim_bin.resolve()
        tool_paths = {tool: tool_bin / f"{tool}.bat" for tool in ("xvlog", "xelab", "xsim")}
        uvm = tool_bin.parent / "data/system_verilog/uvm_1.2"
        lib = tool_bin.parent / "data/xsim/system_verilog/uvm"
        includes = [ROOT, TB, TB / "pkg", TB / "agents/memory", TB / "tests/memory", uvm]
        host_files = [Path(m.__file__).resolve() for m in list(sys.modules.values())
                      if getattr(m, "__file__", None) and Path(m.__file__).suffix == ".py"
                      and Path(m.__file__).resolve().is_relative_to(ROOT)]
        report["sources"] = source_inventory(source_files + [filelist, baseline, Path(__file__),
            *host_files, manifest_path, map_path, *asset_dir.glob("*.mem"),
            *[Path(e["path"]) for e in manifest["sources"] + fixture["inputs"]],
            *[ROOT/e["path"] for e in baseline_files]], includes)
        report["installed_inputs"] = source_inventory([p for p in [*tool_paths.values(),
            *uvm.glob("*"), *lib.glob("*"), tool_bin.parent / "data/xsim/xsim.ini"] if p.is_file()], includes)
        compile_cmd = [str(tool_paths["xvlog"]), "--sv", "--uvm_version", "1.2", "-L", "uvm"]
        for directory in includes:
            compile_cmd += ["--include", str(directory)]
        compile_cmd += [str(p) for p in source_files]
        snapshot = "kws_execution_snapshot"
        elaborate_cmd = [str(tool_paths["xelab"]), "abi2_uvm_exception_top", "abi2_kws_execution_coverage_top",
                         "--snapshot", snapshot, "--timescale", "1ns/1ps", "--uvm_version", "1.2", "-L", "uvm", "--mt", "off"]
        covdir = work / "native_coverage"
        covdir.mkdir()
        simulate_cmd = [str(tool_paths["xsim"]), snapshot, "--R", "--onerror", "quit", "--onfinish", "quit",
                        "--nosignalhandlers", "--sv_seed", str(args.seed), "--cov_db_dir", covdir.as_posix(),
                        "--cov_db_name", "observed"]
        for arg in (f"ABI2_FIXTURE_DIR={asset_dir.as_posix()}", f"ABI2_W3_JOBS={args.jobs}",
                    "UVM_TESTNAME=abi2_uvm_w3_test", f"ABI2_KWS_EXEC_MAP={map_path.as_posix()}"):
            simulate_cmd += ["--testplusarg", f'"{arg}"']
        report["planned_commands"] = dict(compile=compile_cmd, elaborate=elaborate_cmd, simulate=simulate_cmd)
        report["prepared"] = True
        save()
        if args.execute:
            for name, path in tool_paths.items():
                stage("version_" + name, [str(path), "--version"])
            stage("compile", compile_cmd)
            stage("elaborate", elaborate_cmd)
            binaries = [p for p in (work / f"xsim.dir/{snapshot}").iterdir() if p.is_file() and
                        p.suffix in (".exe", ".dll", ".mem", ".rtti", ".reloc", ".svtype", ".type", ".xdbg", ".dbg")]
            if not binaries:
                raise ValueError("missing compiled snapshot")
            report["compiled_snapshot"] = source_inventory(binaries, [])
            record, log = stage("simulate", simulate_cmd)
            report["uvm_verdict"] = evaluate_uvm(log, record["exit_code"], "w3", record["timeout"])
            report["independent_scoreboard_evidence"] = job_evidence(log, args.jobs)
            report["execution_coverage"] = parse(log, manifest, args.jobs)
            report["raw_log"] = inventory(record["log"])
            db = covdir / "xsim.covdb/observed/xsim.covinfo"
            if not db.is_file() or db.stat().st_size == 0:
                raise ValueError("missing native functional coverage database")
            report["coverage_database"] = inventory(db)
            report["changed_inputs"] = [e["path"] for e in report["sources"] + report["installed_inputs"]
                                        if sha256_file(Path(e["path"])) != e["sha256"]]
            report["passed"] = (report["uvm_verdict"]["passed"] and report["independent_scoreboard_evidence"]
                                 and report["execution_coverage"]["hit"] == 138 and not report["changed_inputs"])
    except Exception as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        print("[FAIL] " + report["failure"], flush=True)
    finally:
        report["finished_utc"] = datetime.now(timezone.utc).isoformat()
        save()
    print(str(report_path.resolve()), flush=True)
    return 0 if (report["passed"] if args.execute else report["prepared"]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
