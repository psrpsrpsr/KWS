#!/usr/bin/env python3
"""D10 wrong-ID hold plus existing D03/D09 full-job regressions."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import sys
import uuid
from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, run_stage, sha256_file, source_inventory, evaluate_uvm
from run_abi2_uvm_missing_last import evidence as missing_evidence
from run_abi2_uvm_dual_fault import evidence as dual_evidence
from run_abi2_uvm_w3 import job_evidence as full_evidence
from run_abi2_uvm_compute_abort import job_evidence as phase_evidence
sys.path.insert(0,str(ROOT))
from tools.abi2_uvm_fixture import authenticate, publish_assets


def evidence(log,case):
    if case=='missinglast': return missing_evidence(log,case)
    if case=='dualfault': return dual_evidence(log,case)
    markers = [
        "ABI2_D10_FAULT_WRONG R=17 rid=1 busy=1 START=SLVERR error=03 terminal=1",
        "ABI2_D10_FAULT_PRIORITY first=RRESP second=missing_RLAST error=03 address=first_beat busy=1",
        "ABI2_D10_FAULT_RESULT accepted=1 R=16 W=0 error=03 terminal=1 owner_retained=1",
        "ABI2_D10_FAULT_HOLD R=16 busy=1 START=SLVERR terminal=1",
        "ABI2_D10_FAULT_RELEASE R=18 busy=0 late=1 terminal=1",
        "ABI2_D10_FAULT_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=523 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",
    ]
    return case == "d10fault" and all(log.count(marker)==1 for marker in markers)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--case",action="append",choices=("missinglast","dualfault","d10fault",))
    p.add_argument("--seed",type=int,default=1)
    p.add_argument("--stage-timeout",type=int,default=1200)
    a=p.parse_args()
    if a.seed<0 or a.stage_timeout<=0: p.error("invalid seed/timeout")
    sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/f"abi2-uvm-d10-regression-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True)
    r={"passed":False,"scope":"D10 matching-RID recovery and D03/D09 regressions; each has one failed and one successful full job","started_utc":datetime.now(timezone.utc).isoformat(),"command":sys.argv,"stages":[],"runs":[],"sources":[],"installed_inputs":[]}
    def save(): (work/"report.json").write_text(json.dumps(r,indent=2)+"\n",encoding="utf-8")
    def stage(name,cmd):
        s,log=run_stage(cmd,work,name,a.stage_timeout); r["stages"].append(s); save()
        allowed=(0,1) if name=="version_xsim" else (0,)
        if s["timeout"] or s["exit_code"] not in allowed or SIM_ERROR_RE.search(log):
            print(log[-6000:]); raise RuntimeError(name)
        if name.startswith("version_") and "v2021.1" not in log: raise RuntimeError("wrong version")
        return s,log
    print(f"[INFO] retained build: {work}",flush=True)
    try:
        baseline=ROOT/"docs/verification/abi2_verification_baseline_d10.json"
        entries=json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"])!=e["sha256"] for e in entries): raise ValueError("D10 baseline mismatch")
        assets,metadata,fixture=authenticate(); r["fixture"]=fixture
        assetdir=work/"assets"; publish_assets(assetdir,assets,metadata)
        toolpaths={n:DEFAULT_BIN/f"{n}.bat" for n in ("xvlog","xelab","xsim")}
        for n,t in toolpaths.items(): stage("version_"+n,[str(t),"--version"])
        uvm=DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"
        lib=DEFAULT_BIN.parent/"data/xsim/system_verilog/uvm"
        inc=[ROOT,TB,TB/"pkg",TB/"agents/memory",TB/"tests/memory",uvm]
        fl=TB/"w3/d10_regression_files.f"
        sources=[ROOT/s for s in fl.read_text().splitlines() if s and not s.startswith("#")]
        host=[Path(m.__file__).resolve() for m in list(sys.modules.values()) if getattr(m,"__file__",None) and Path(m.__file__).suffix==".py" and Path(m.__file__).resolve().is_relative_to(ROOT)]
        r["sources"]=source_inventory(sources+[fl,baseline,Path(__file__),*host,*assetdir.glob("*.mem"),*[ROOT/e["path"] for e in entries],*[Path(e["path"]) for e in fixture["inputs"]]],inc)
        r["installed_inputs"]=source_inventory([f for f in [*toolpaths.values(),*uvm.glob("*"),*lib.glob("*"),DEFAULT_BIN.parent/"data/xsim/xsim.ini"] if f.is_file()],inc)
        captured={e["path"]:e["sha256"] for e in r["sources"]}
        for e in fixture["inputs"]: assert captured[e["path"]]==e["sha256"]
        for e in entries: assert captured[str((ROOT/e["path"]).resolve())]==e["sha256"]
        cmd=[str(toolpaths["xvlog"]),"--sv","--uvm_version","1.2","-L","uvm"]
        for d in inc: cmd += ["--include",str(d)]
        stage("compile",cmd+[str(s) for s in sources])
        stage("elaborate",[str(toolpaths["xelab"]),"abi2_uvm_d10_regression_top","--snapshot","d10_snapshot","--timescale","1ns/1ps","--uvm_version","1.2","-L","uvm","--mt","off"])
        for case in list(dict.fromkeys(a.case or ["d10fault","missinglast","dualfault"])):
            test={"missinglast":"abi2_uvm_missing_last_test","dualfault":"abi2_uvm_dual_fault_test","d10fault":"abi2_uvm_d10_fault_test"}[case]
            suite=case
            cmd=[str(toolpaths["xsim"]),"d10_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers","--sv_seed",str(a.seed)]
            for arg in (f"ABI2_FIXTURE_DIR={assetdir.as_posix()}",f"ABI2_W3_JOBS={1 if case=='late' else 2}",f"UVM_TESTNAME={test}",f"ABI2_ABORT_PHASE={case}"):
                cmd += ["--testplusarg",f'"{arg}"']
            s,log=run_stage(cmd,work,f"run_{a.seed}_{case}",a.stage_timeout)
            v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
            ok=v["passed"] and evidence(log,case)
            r["runs"].append({"case":case,"suite":suite,"seed":a.seed,"stage":s,"verdict":v,"passed":ok})
            print(f"[{'PASS' if ok else 'FAIL'}] {case}: {v}",flush=True)
            if not ok: print(log[-6000:],flush=True)
            save()
        r["changed_inputs"]=[e["path"] for e in r["sources"]+r["installed_inputs"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        r["passed"]=bool(r["runs"] and all(x["passed"] for x in r["runs"]) and not r["changed_inputs"])
    except Exception as exc:
        r["failure"]=f"{type(exc).__name__}: {exc}"; print(r["failure"],flush=True)
    finally:
        r["finished_utc"]=datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if r['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if r["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
