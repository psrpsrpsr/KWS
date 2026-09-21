#!/usr/bin/env python3
"""D07 accepted-abort fix: one XSim snapshot, explicit baseline, four scenarios."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import sys
import uuid
from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, run_stage, sha256_file, source_inventory, evaluate_uvm
from run_abi2_uvm_w3 import job_evidence as full_evidence
from run_abi2_uvm_compute_abort import job_evidence as phase_evidence
sys.path.insert(0,str(ROOT))
from tools.abi2_uvm_fixture import authenticate, publish_assets


def evidence(log,case):
    if case in ("read","compute"): return phase_evidence(log,2,case)
    if case=="late":
        return full_evidence(log,1) and log.count("ABI2_LATE_ABORT_CHARACTERIZATION busy=1 core_done=1 b_outstanding=1 ABORT=SLVERR accepted_jobs=1")==1
    if case!="completion": return False
    before=re.findall(r"ABI2_ABORT_RACE_CSR cycle=(\d+) core_done_before=0",log)
    after=re.findall(r"ABI2_ABORT_RACE_AFTER cycle=(\d+) core_done_after=1 abort_pulse=1",log)
    pulse=re.findall(r"ABI2_ABORT_RACE_PULSE cycle=(\d+) core_done=1",log)
    return (full_evidence(log,2) and len(before)==len(after)==len(pulse)==1
        and int(before[0])==int(after[0])==int(pulse[0])-1
        and log.count("ABI2_COMPLETION_ABORT_COMMAND accepted=1 response=OKAY")==1
        and log.count("ABI2_COMPLETION_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 publishes=1 commits=1")==1)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--case",action="append",choices=("completion","read","compute","late"))
    p.add_argument("--seed",type=int,default=1)
    p.add_argument("--stage-timeout",type=int,default=1200)
    a=p.parse_args()
    if a.seed<0 or a.stage_timeout<=0: p.error("invalid seed/timeout")
    sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/f"abi2-uvm-d07-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True)
    r={"passed":False,"scope":"D07 accepted abort join fix; D06 preserved","started_utc":datetime.now(timezone.utc).isoformat(),"command":sys.argv,"stages":[],"runs":[],"sources":[],"installed_inputs":[]}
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
        baseline=ROOT/"docs/verification/abi2_verification_baseline_d07.json"
        entries=json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"])!=e["sha256"] for e in entries): raise ValueError("D07 baseline mismatch")
        assets,metadata,fixture=authenticate(); r["fixture"]=fixture
        assetdir=work/"assets"; publish_assets(assetdir,assets,metadata)
        toolpaths={n:DEFAULT_BIN/f"{n}.bat" for n in ("xvlog","xelab","xsim")}
        for n,t in toolpaths.items(): stage("version_"+n,[str(t),"--version"])
        uvm=DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"
        lib=DEFAULT_BIN.parent/"data/xsim/system_verilog/uvm"
        inc=[ROOT,TB,TB/"pkg",TB/"agents/memory",TB/"tests/memory",uvm]
        fl=TB/"w3/completion_abort_files.f"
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
        stage("elaborate",[str(toolpaths["xelab"]),"abi2_uvm_completion_abort_top","--snapshot","d07_snapshot","--timescale","1ns/1ps","--uvm_version","1.2","-L","uvm","--mt","off"])
        for case in list(dict.fromkeys(a.case or ["completion","read","compute","late"])):
            test={"completion":"abi2_uvm_completion_abort_test","read":"abi2_uvm_compute_abort_test","compute":"abi2_uvm_compute_abort_test","late":"abi2_uvm_late_abort_test"}[case]
            suite="computeabort" if case in ("read","compute") else "w3"
            cmd=[str(toolpaths["xsim"]),"d07_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers","--sv_seed",str(a.seed)]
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
