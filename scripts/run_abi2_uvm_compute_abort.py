#!/usr/bin/env python3
"""Run compute-phase soft abort followed by a real successful ABI2 job."""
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

NEGATIVES = {}


def job_evidence(log, jobs=2, phase="compute"):
    if phase == "read":
        drain = re.findall(r"ABI2_READ_ABORT accepted=1 input_beats=16 output_beats=0 abort_requests=1 terminal=1 drain_reads=(\d+)",log)
        return (jobs==2 and len(drain)==1 and 0<int(drain[0])<16 and
            log.count("ABI2_READ_ABORT_PHASE ar=1 partial_r=1 old_owner=1 START=SLVERR compute=0")==1 and
            log.count("ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=521 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1")==1)
    if phase != "compute": return False
    markers = (
        "ABI2_ABORT_PHASE input_beats=505 output_aw=0 busy=1 compute_nonzero=1",
        "ABI2_COMPUTE_ABORT accepted=1 input_beats=505 output_beats=0 abort_requests=1 terminal=1",
        "ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=1010 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",
    )
    return jobs == 2 and all(log.count(m) == 1 for m in markers)


def simulation_command(xsim, assets, seed, jobs, characterize=False, metadata_noop=False, phase="compute"):
    cmd = [str(xsim),"w3_snapshot","--R","--onerror","quit","--onfinish","quit",
            "--nosignalhandlers","--sv_seed",str(seed),"--testplusarg",
            f'"ABI2_FIXTURE_DIR={assets.as_posix()}"',"--testplusarg",f'"ABI2_W3_JOBS={jobs}"']
    if characterize:
        cmd += ["--testplusarg",'"UVM_TESTNAME=abi2_uvm_w3_portal_zero_strobe_test"']
    if metadata_noop:
        cmd += ["--testplusarg",'"UVM_TESTNAME=abi2_uvm_w3_metadata_noop_test"']
    cmd += ["--testplusarg",'"UVM_TESTNAME=abi2_uvm_compute_abort_test"']
    cmd += ["--testplusarg",f'"ABI2_ABORT_PHASE={phase}"']
    return cmd


def metadata_noop_evidence(log, jobs):
    marker = ("ABI2_D04_CHECKED zero_valid=6 nonzero_invalidates=90 zero_invalid=90 "
              "rejected_starts=90 no_republish_before_job=1")
    zeros = re.findall(r"addr=([0-9a-f]{3}) WSTRB=0 data_unchanged=1 STATUS=190", log)
    nonzeros = re.findall(r"addr=([0-9a-f]{3}) mask=([0-9a-f]) same_data=1 invalidated=1 "
                         r"empty_kept_invalid=1 START=SLVERR", log)
    return (log.count(marker)==jobs and zeros==[f"{0x808+4*i:03x}" for i in range(6)]*jobs
            and nonzeros==[(f"{0x808+4*i:03x}",f"{m:x}") for i in range(6) for m in range(1,16)]*jobs)


def portal_evidence(log):
    pattern = ("ABI2_W3_PORTAL_CHARACTERIZATION metadata_cases=6 extra_accepted=0 "
               "extra_dma_reads=0 extra_dma_writes=0 model_republished=1")
    rows = re.findall(r"addr=([0-9a-f]{3}) WSTRB=0 data_unchanged=1 STATUS_before=190 "
                      r"STATUS_after=100 START_response=SLVERR",log)
    return log.count(pattern)==1 and rows==[f"{0x808+4*i:03x}" for i in range(6)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", action="append", type=int)
    parser.add_argument("--phase", action="append", choices=("compute","read"), help="run selected phases from one snapshot")
    parser.add_argument("--jobs", type=int, choices=(2,), default=2)
    parser.add_argument("--baseline", type=Path,
                        default=ROOT/"docs/verification/abi2_verification_baseline_d04.json",
                        help="explicit reviewed baseline; historical default is preserved")
    parser.add_argument("--verify-metadata-noop", action="store_true",
                        help="D04 approved zero-strobe contract plus real inference")
    parser.add_argument("--characterize-portal-zero-strobe", action="store_true",
                        help="after real job checks, characterize unapproved metadata side effect")
    parser.add_argument("--xsim-bin", type=Path, default=DEFAULT_BIN)
    parser.add_argument("--stage-timeout", type=int, default=600)
    args = parser.parse_args()
    if args.jobs!=2 or args.verify_metadata_noop or args.characterize_portal_zero_strobe:
        parser.error("compute abort requires jobs=2 without other variants")
    if hasattr(sys.stdout,"reconfigure"): sys.stdout.reconfigure(errors="replace")
    if args.verify_metadata_noop and args.characterize_portal_zero_strobe:
        parser.error("pre-fix characterization and approved D04 regression are mutually exclusive")
    seeds = list(dict.fromkeys(args.seed or [1]))
    phases = list(dict.fromkeys(args.phase or ["compute"]))
    if args.stage_timeout <= 0 or any(s < 0 for s in seeds):
        parser.error("positive timeout and nonnegative seed required")
    variants = []
    work = ROOT/"build"/f"abi2-uvm-compute-abort-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    report = {"format": "abi2_uvm_compute_abort", "suite": "computeabort", "version": 1, "passed": False,
        "scope": "phase_scoped_soft_abort_then_actual_success_same_job_id", "abort_phases": phases,
        "started_utc": datetime.now(timezone.utc).isoformat(), "command": sys.argv,
        "uvm_target": "1.2", "python": sys.version, "jobs": args.jobs,
        "characterize_portal_zero_strobe": args.characterize_portal_zero_strobe,
        "portal_contract_approved": args.verify_metadata_noop,
        "verify_metadata_noop": args.verify_metadata_noop,
        "sources": [], "stages": [], "runs": []}
    def save():
        (work/"report.json").write_text(json.dumps(report, indent=2)+"\n", encoding="utf-8")
    print(f"[INFO] retained build: {work}", flush=True)
    try:
        # Preserve the 43-input plan baseline; do not silently move the RTL target.
        baseline_path = args.baseline.resolve()
        baseline = json.loads(baseline_path.read_text())
        report["baseline_mismatches"] = [e["path"] for e in baseline["files"]
                                        if sha256_file(ROOT/e["path"]) != e["sha256"]]
        if report["baseline_mismatches"]:
            raise ValueError("planning baseline changed; review before accepting W3 evidence")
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
        includes = [ROOT, TB, TB/"pkg", TB/"agents/memory", TB/"tests/memory", uvm_dir]
        filelist = TB/"w3/compute_abort_files.f"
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
            "abi2_uvm_compute_abort_top","--snapshot","w3_snapshot","--timescale","1ns/1ps",
            "--uvm_version","1.2","-L","uvm","--mt","off"])):
            stage, log = run_stage(command,work,label,args.stage_timeout)
            report["stages"].append(stage); save()
            if stage["timeout"] or stage["exit_code"]!=0 or SIM_ERROR_RE.search(log):
                print(log[-6000:],flush=True); raise RuntimeError(f"{label} failed")
        for seed,phase_name in [(s,p) for s in seeds for p in phases]:
            variant = None
            cmd = simulation_command(tool_paths["xsim"],asset_dir,seed,args.jobs,args.characterize_portal_zero_strobe,args.verify_metadata_noop,phase_name)
            stage,log = run_stage(cmd,work,f"run_{seed}_{phase_name}",args.stage_timeout)
            verdict = evaluate_uvm(log,stage["exit_code"],"computeabort",stage["timeout"])
            ordinary_or_negative = (expected_rejection(log,verdict,NEGATIVES[variant],stage["timeout"])
                        if variant else verdict["passed"])
            scenario_passed = job_evidence(log,args.jobs,phase_name)

            if args.verify_metadata_noop:
                scenario_passed = scenario_passed and metadata_noop_evidence(log,args.jobs)
            characterization_verdict = None
            if args.characterize_portal_zero_strobe:
                characterization_verdict = evaluate_uvm(log,stage["exit_code"],"w3portal",stage["timeout"])
                scenario_passed = scenario_passed and characterization_verdict["passed"] and portal_evidence(log)
            accepted = ordinary_or_negative and scenario_passed
            report["runs"].append({"seed":seed,"abort_phase":phase_name,"negative":variant,"expected_checker":NEGATIVES.get(variant),
                "stage":stage,"verdict":verdict,"characterization_verdict":characterization_verdict,
                "scenario_passed":scenario_passed,"harness_passed":accepted})
            print(f"[{'PASS' if accepted else 'FAIL'}] {variant or 'positive'}: {verdict}",flush=True)
            if not accepted: print(log[-6000:],flush=True)
            save()
        report["changed_inputs"] = [e["path"] for e in report["sources"]+report["installed_inputs"]
                                    if sha256_file(Path(e["path"]))!=e["sha256"]]
        report["passed"] = bool(report["runs"] and all(r["harness_passed"] for r in report["runs"])
                                and not report["changed_inputs"])
        if args.characterize_portal_zero_strobe:
            report["open_contract_issue"] = "metadata WSTRB=0 clears MODEL_VALID; characterization is not ABI approval"
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError) as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        print(f"[FAIL] {report['failure']}",flush=True)
    finally:
        report["finished_utc"] = datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if report["passed"] else 1


if __name__=="__main__":
    raise SystemExit(main())
