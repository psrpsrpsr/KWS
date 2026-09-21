#!/usr/bin/env python3
"""Current-source exception regression: explicit case registry, isolated build, baseline and log gates."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from queue import Queue, Empty
from threading import Lock, Event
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


# Registry is executable traceability: case -> suite, test, stimulus, evidence.
from run_abi2_uvm_config_flush import evidence as config_evidence
from run_abi2_uvm_d07 import evidence as abort_evidence
from run_abi2_uvm_write_abort import evidence as write_abort_evidence
from run_abi2_uvm_commit_reject import evidence as commit_evidence
from run_abi2_uvm_d10 import evidence as d10_evidence
from run_abi2_uvm_d11_fault import evidence as d11_evidence
from run_abi2_uvm_d11_flush import evidence as d11_flush_evidence
from run_abi2_uvm_d12 import evidence as d12_evidence
from run_abi2_uvm_missing_last import evidence as missing_evidence
from run_abi2_uvm_missing_flush import evidence as missing_flush_evidence
from run_abi2_uvm_dual_fault import evidence as dual_evidence
from run_abi2_uvm_w3 import metadata_noop_evidence
from run_abi2_uvm_paramfault import evidence as param_evidence
from run_abi2_uvm_preflight import evidence as pref_evidence
from run_abi2_uvm_readmatrix import evidence as read_evidence
from run_abi2_uvm_writematrix import evidence as write_evidence
from run_abi2_uvm_resetmatrix import evidence as reset_evidence
from run_abi2_uvm_lastmatrix import evidence as last_evidence
from run_abi2_uvm_ar_abort import evidence as ar_evidence
from run_abi2_uvm_prefreset import evidence as prefreset_evidence
CASES={}
def register(key,group,suite,test,jobs,plus,checker):
    CASES[key]=(group,suite,test,jobs,plus,checker)
register("metadata","config","w3","abi2_uvm_w3_metadata_noop_test",1,[],lambda log:full_evidence(log,1) and metadata_noop_evidence(log,1))
register("address","config","w3","abi2_uvm_address_edge_test",1,[],lambda log:full_evidence(log,1) and log.count("ABI2_ADDRESS_EDGE_CHARACTERIZATION input_rejected=1 output_rejected=1 extra_dma=0")==1)
register("busy","config","busyconfig","abi2_uvm_busy_config_test",2,[],lambda log:full_evidence(log,2) and log.count("ABI2_BUSY_CONFIG rejected=29 staged_words=276 staging_metadata=4 active_generation=1")==1 and log.count("ABI2_IDLE_RECOMMIT generation=2 model_publishes=1 prior_matched=1")==1)
register("commitreject","config","commitreject","abi2_uvm_commit_reject_test",2,[],lambda log:commit_evidence(log,"commitreject"))
for c in ("pre","post","visible","metadata"):
    register("config_"+c,"config","d08","abi2_uvm_config_flush_test",1,["ABI2_D08_CASE="+c],lambda log,c=c:config_evidence(log,c))
for c in ("completion","read","compute","late"):
    test={"completion":"completion_abort","read":"compute_abort","compute":"compute_abort","late":"late_abort"}[c]
    register("abort_"+c,"abort","computeabort" if c in ("read","compute") else "w3","abi2_uvm_"+test+"_test",1 if c=="late" else 2,["ABI2_ABORT_PHASE="+c],lambda log,c=c:abort_evidence(log,c))
for c in ("aw","w","split"):
    register("abort_"+c,"abort","writeabort","abi2_uvm_write_abort_test",2,["ABI2_WRITE_ABORT="+c],lambda log,c=c:write_abort_evidence(log,c))
register("ar_abort","abort","arabort","abi2_uvm_ar_abort_test",2,[],lambda log:ar_evidence(log,"ar_abort"))
for c,test,fn in (("d10fault","d10_fault",d10_evidence),("d11fault","d11_fault",d11_evidence),("d11flush","d11_flush",d11_flush_evidence),
                   ("missinglast","missing_last",missing_evidence),("missingflush","missing_flush",missing_flush_evidence),("dualfault","dual_fault",dual_evidence)):
    register(c,"ownership",c,"abi2_uvm_"+test+"_test",2,[],lambda log,c=c,fn=fn:fn(log,c))
for c in ("late","flush"):
    register("d12_"+c,"ownership","d12"+c,"abi2_uvm_d12_fault_test",2,["RECOVERY="+c],lambda log,c=c:d12_evidence(log,c))
for c,fn in (("paramfault",param_evidence),("preflight",pref_evidence),("readmatrix",read_evidence)):
    register(c,"input",c,"abi2_uvm_"+c+"_test",1,[],lambda log,c=c,fn=fn:fn(log,c))
for pos in ("aligned","first","last"):
    for resp in (2,3):
        c=f"{pos}_{resp}"
        register("write_"+c,"write","writematrix","abi2_uvm_writematrix_test",2,[f"WRITE_PLACEMENT={pos}",f"WRITE_RESPONSE={resp}"],lambda log,c=c:write_evidence(log,c))
for kind in ("early","missing"):
    for pos in ("first","middle","last"):
        c=f"{kind}_{pos}"
        register("last_"+c,"last","lastmatrix","abi2_uvm_lastmatrix_test",2,["LAST_KIND="+kind,"LAST_POSITION="+pos],lambda log,c=c:last_evidence(log,c))
for kind in ("hard","flush"):
    for pos in ("ar","read","compute","aw","w","b"):
        c=f"{kind}_{pos}"
        register("reset_"+c,"reset_"+kind,"resetmatrix","abi2_uvm_resetmatrix_test",2,["RESET_KIND="+kind,"RESET_PHASE="+pos],lambda log,c=c:reset_evidence(log,c))
for kind in ("hard","flush"):
    for pos in ("descriptor","parameter"):
        c=f"{kind}_{pos}"
        register("prefreset_"+c,"prefreset","prefreset","abi2_uvm_prefreset_test",2,["RESET_KIND="+kind,"RESET_PHASE="+pos],lambda log,c=c:prefreset_evidence(log,c))
def evidence(log,case):
    return CASES[case][5](log)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--case",action="append",choices=tuple(CASES))
    p.add_argument("--group",action="append",choices=tuple(dict.fromkeys(v[0] for v in CASES.values())))
    p.add_argument("--baseline",default="docs/verification/abi2_verification_baseline_recovery_final.json")
    p.add_argument("--workers", type=int, choices=range(1,7), default=1)
    p.add_argument("--seed",type=int,default=1)
    p.add_argument("--stage-timeout",type=int,default=1200)
    a=p.parse_args()
    if a.seed<0 or a.stage_timeout<=0: p.error("invalid seed/timeout")
    sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/f"abi2-uvm-exception-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True)
    r={"passed":False,"scope":"Exception closure regression; selected groups/cases only; no random/audio signoff claim","started_utc":datetime.now(timezone.utc).isoformat(),"command":sys.argv,"stages":[],"runs":[],"sources":[],"installed_inputs":[]}
    report_lock = Lock()
    stopped = Event()
    def save(): (work/"report.json").write_text(json.dumps(r,indent=2)+"\n",encoding="utf-8")
    def stage(name,cmd,cwd=None):
        s,log=run_stage(cmd,cwd or work,name,a.stage_timeout)
        with report_lock:
            r["stages"].append(s); save()
        allowed=(0,1) if name=="version_xsim" else (0,)
        if s["timeout"] or s["exit_code"] not in allowed or SIM_ERROR_RE.search(log):
            print(log[-6000:]); raise RuntimeError(name)
        if name.startswith("version_") and "v2021.1" not in log: raise RuntimeError("wrong version")
        return s,log
    print(f"[INFO] retained build: {work}",flush=True)
    try:
        baseline=ROOT/a.baseline
        entries=json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"])!=e["sha256"] for e in entries): raise ValueError("selected baseline mismatch")
        assets,metadata,fixture=authenticate(); r["fixture"]=fixture
        assetdir=work/"assets"; publish_assets(assetdir,assets,metadata)
        toolpaths={n:DEFAULT_BIN/f"{n}.bat" for n in ("xvlog","xelab","xsim")}
        for n,t in toolpaths.items(): stage("version_"+n,[str(t),"--version"])
        uvm=DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"
        lib=DEFAULT_BIN.parent/"data/xsim/system_verilog/uvm"
        inc=[ROOT,TB,TB/"pkg",TB/"agents/memory",TB/"tests/memory",uvm]
        fl=TB/"w3/exception_files.f"
        sources=[ROOT/s for s in fl.read_text().splitlines() if s and not s.startswith("#")]
        host=[Path(m.__file__).resolve() for m in list(sys.modules.values()) if getattr(m,"__file__",None) and Path(m.__file__).suffix==".py" and Path(m.__file__).resolve().is_relative_to(ROOT)]
        r["sources"]=source_inventory(sources+[fl,baseline,Path(__file__),*host,*assetdir.glob("*.mem"),*[ROOT/e["path"] for e in entries],*[Path(e["path"]) for e in fixture["inputs"]]],inc)
        r["installed_inputs"]=source_inventory([f for f in [*toolpaths.values(),*uvm.glob("*"),*lib.glob("*"),DEFAULT_BIN.parent/"data/xsim/xsim.ini"] if f.is_file()],inc)
        captured={e["path"]:e["sha256"] for e in r["sources"]}
        for e in fixture["inputs"]: assert captured[e["path"]]==e["sha256"]
        for e in entries: assert captured[str((ROOT/e["path"]).resolve())]==e["sha256"]
        cmd=[str(toolpaths["xvlog"]),"--sv","--uvm_version","1.2","-L","uvm"]
        for d in inc: cmd += ["--include",str(d)]

        selected=list(dict.fromkeys(a.case or [k for k,v in CASES.items() if not a.group or v[0] in a.group]))
        r["selected_cases"]=selected
        r["workers"]=min(a.workers,len(selected))
        queue=Queue()
        for case in selected: queue.put(case)
        compile_cmd=cmd+[str(s) for s in sources]
        def worker(worker_id):
            cwd=work/f"worker_{worker_id}"
            cwd.mkdir()
            try:
                stage(f"compile_worker_{worker_id}",compile_cmd,cwd)
                stage(f"elaborate_worker_{worker_id}",[str(toolpaths["xelab"]),"abi2_uvm_exception_top","--snapshot","exception_snapshot","--timescale","1ns/1ps","--uvm_version","1.2","-L","uvm","--mt","off"],cwd)
                while not stopped.is_set():
                    try: case=queue.get_nowait()
                    except Empty: break
                    group,suite,test,jobs,plus,_=CASES[case]
                    simcmd=[str(toolpaths["xsim"]),"exception_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers","--sv_seed",str(a.seed)]
                    for arg in (f"ABI2_FIXTURE_DIR={assetdir.as_posix()}",f"ABI2_W3_JOBS={jobs}",f"UVM_TESTNAME={test}",*plus):
                        simcmd += ["--testplusarg",f'"{arg}"']
                    s,log=run_stage(simcmd,cwd,f"run_{a.seed}_{case}",a.stage_timeout)
                    v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
                    ok=v["passed"] and evidence(log,case)
                    with report_lock:
                        r["runs"].append({"case":case,"suite":suite,"seed":a.seed,"worker":worker_id,"stage":s,"verdict":v,"passed":ok})
                        print(f"[{'PASS' if ok else 'FAIL'}] {case}: {v}",flush=True)
                        if not ok:
                            stopped.set()
                            print(log[-6000:],flush=True)
                        save()
            except Exception as exc:
                stopped.set()
                with report_lock:
                    r.setdefault("worker_failures",[]).append(f"worker {worker_id}: {type(exc).__name__}: {exc}")
                    save()
        with ThreadPoolExecutor(max_workers=r["workers"]) as executor:
            list(executor.map(worker,range(r["workers"])))
        r["changed_inputs"]=[e["path"] for e in r["sources"]+r["installed_inputs"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        r["passed"]=bool(len(r["runs"])==len(selected) and all(x["passed"] for x in r["runs"]) and not r["changed_inputs"] and not r.get("worker_failures"))
    except Exception as exc:
        r["failure"]=f"{type(exc).__name__}: {exc}"; print(r["failure"],flush=True)
    finally:
        r["finished_utc"]=datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if r['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if r["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
