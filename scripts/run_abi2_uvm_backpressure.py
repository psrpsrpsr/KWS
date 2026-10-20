#!/usr/bin/env python3
"""Opt-in bounded legal AXI slave exploration; observed bins, not native coverage."""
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
from run_abi2_uvm import (ROOT, TB, DEFAULT_BIN, SIM_ERROR_RE, run_stage,
                          sha256_file, source_inventory, evaluate_uvm, expected_rejection)
sys.path.insert(0, str(ROOT))
from tools.abi2_uvm_fixture import authenticate, publish_assets
from run_abi2_uvm_resetmatrix import evidence as reset_evidence
from run_abi2_uvm_compute_abort import job_evidence as abort_evidence

RECOVERY_CASES=("flush_read","flush_w","flush_b","abort_read","abort_w")


def recovery_evidence(log, case, stats):
    action,phase=case.split("_")
    triggers=re.findall(r"^ABI2_BP_TRIGGER action=(\w+) phase=(\w+) delay=(\d+)$",log,re.M)
    if len(triggers)!=1 or triggers[0][:2]!=(action,phase) or not 2<=int(triggers[0][2])<=31: return False
    if action=="flush":
        ch={"read":1,"w":3,"b":4}[phase]
        return reset_evidence(log,case) and sum(row[3] for row in stats["channels"] if row[0]==ch)==1
    if phase=="read": return abort_evidence(log,2,"read")
    return log.count("ABI2_WRITE_ABORT_RECOVERY mode=w accepted=2 aborted=1 successful=1 matched=2 R=1010 W=4 B=3 publishes=1 commits=1")==1


def observed_evidence(log):
    channels = re.findall(r"^ABI2_BP_CHANNEL ch=(\d+) events=(\d+) max=(\d+) cancelled=(\d+)$", log, re.M)
    rows = [list(map(int, row)) for row in channels]
    if len(rows) != 5 or sorted(r[0] for r in rows) != list(range(5)):
        raise ValueError("missing/duplicate channel summary")
    hits = [list(map(int, row)) for row in re.findall(
        r"^ABI2_BP_HIT ch=(\d+) delay=(\d+) pos=(\d+) boundary=(\d+) count=(\d+)$", log, re.M)]
    keys = [tuple(r[:4]) for r in hits]
    if len(keys) != len(set(keys)) or any(c > 4 or d > 3 or p > 3 or b > 2 or n < 1 for c,d,p,b,n in hits):
        raise ValueError("invalid/duplicate hit bin")
    for c,events,maximum,cancelled in rows:
        if events<1 or maximum > 31 or sum(r[4] for r in hits if r[0] == c) != events:
            raise ValueError("observed hit conservation/bound")
        max_bin=0 if maximum==0 else 1 if maximum<=3 else 2 if maximum<=15 else 3
        if max(r[1] for r in hits if r[0]==c)!=max_bin: raise ValueError("maximum does not match hit bins")
    master=re.findall(r"^ABI2_BP_MASTER r_stall=(\d+) b_stall=(\d+)$",log,re.M)
    if len(master)>1: raise ValueError("duplicate master stall summary")
    return {"channels": rows, "hits": hits, "master_stalls":list(map(int,master[0])) if master else None}


def job_evidence(log, jobs=2):
    rows = re.findall(r"^ABI2_BP_JOBS jobs=(\d+) accepted=(\d+) expected=(\d+) actual=(\d+) matched=(\d+) "
                      r"R=(\d+) W=(\d+) B=(\d+) commits=(\d+) macro=(\d+) pending=(\d+)$", log, re.M)
    return (len(rows) == 1 and list(map(int, rows[0])) == [jobs]*5 + [505*jobs,2*jobs,1 if jobs==1 else 3,1,16667*jobs,0]
            and re.findall(r"^ABI2_BP_COMPLETION done=(\d+)$",log,re.M)==[str(jobs)])


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kind",choices=("self","dut","recovery"),default="self")
    p.add_argument("--recovery-case",action="append",choices=RECOVERY_CASES)
    p.add_argument("--profile",action="append",choices=("zero","short","medium","long","edge","mixed"))
    p.add_argument("--seed",action="append",type=int)
    p.add_argument("--mask",action="append",type=int)
    p.add_argument("--workers",type=int,choices=range(1,5),default=1)
    p.add_argument("--stage-timeout",type=int,default=1200)
    a=p.parse_args()
    seeds=list(dict.fromkeys(a.seed or [1])); masks=list(dict.fromkeys(a.mask or [31]))
    profiles=list(dict.fromkeys(a.profile or (["zero","edge","mixed"] if a.kind=="self" else ["long"] if a.kind=="recovery" else ["mixed"])))
    if any(s<0 for s in seeds) or any(m<0 or m>31 for m in masks) or a.stage_timeout<=0: p.error("invalid bounds")
    sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/f"abi2-uvm-bp-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True)
    r={"passed":False,"scope":"bounded legal AXI; observed custom hits only; no native coverage or 100-audio claim",
       "started_utc":datetime.now(timezone.utc).isoformat(),"command":sys.argv,"stages":[],"runs":[]}
    lock=Lock(); stop=Event()
    def save(): (work/"report.json").write_text(json.dumps(r,indent=2)+"\n",encoding="utf-8")
    def stage(name,cmd,cwd):
        s,log=run_stage(cmd,cwd,name,a.stage_timeout)
        with lock: r["stages"].append(s); save()
        if s["timeout"] or s["exit_code"] not in ((0,1) if name=="version_xsim" else (0,)) or SIM_ERROR_RE.search(log):
            raise RuntimeError(name+": "+log[-6000:])
        if name.startswith("version_") and "v2021.1" not in log: raise RuntimeError("wrong tool version")
        return s,log
    print(f"[INFO] retained build: {work}",flush=True)
    try:
        baseline=ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json"
        entries=json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"])!=e["sha256"] for e in entries): raise ValueError("RTL baseline mismatch")
        assets,metadata,fixture=authenticate(); r["fixture"]=fixture
        assetdir=work/"assets"; publish_assets(assetdir,assets,metadata)
        toolpaths={n:DEFAULT_BIN/f"{n}.bat" for n in ("xvlog","xelab","xsim")}
        for n,t in toolpaths.items(): stage("version_"+n,[str(t),"--version"],work)
        uvm=DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"; lib=DEFAULT_BIN.parent/"data/xsim/system_verilog/uvm"
        inc=[ROOT,TB,TB/"pkg",TB/"agents/memory",TB/"tests/memory",uvm]
        fl=TB/"w3/files.f"
        sources=[ROOT/s for s in fl.read_text().splitlines() if s and not s.startswith("#")]
        sources += [TB/"pkg/abi2_uvm_bp_pkg.sv",TB/"pkg/abi2_uvm_bp_w3_pkg.sv",
                    TB/"pkg/abi2_uvm_resetmatrix_pkg.sv",TB/"pkg/abi2_uvm_compute_abort_pkg.sv",
                    TB/"pkg/abi2_uvm_write_abort_pkg.sv",TB/"pkg/abi2_uvm_bp_recovery_pkg.sv",
                    TB/"tb/abi2_uvm_memory_selftest_top.sv",TB/"tb/abi2_uvm_bp_top.sv",TB/"tb/abi2_uvm_bp_recovery_top.sv"]
        host=[Path(m.__file__).resolve() for m in list(sys.modules.values()) if getattr(m,"__file__",None)
              and Path(m.__file__).suffix==".py" and Path(m.__file__).resolve().is_relative_to(ROOT)]
        r["sources"]=source_inventory(sources+[fl,baseline,Path(__file__),*host,*assetdir.glob("*.mem"),
            *[ROOT/e["path"] for e in entries],*[Path(e["path"]) for e in fixture["inputs"]]],inc)
        r["installed_inputs"]=source_inventory([f for f in [*toolpaths.values(),*uvm.glob("*"),*lib.glob("*"),
            DEFAULT_BIN.parent/"data/xsim/xsim.ini"] if f.is_file()],inc)
        captured={e["path"]:e["sha256"] for e in r["sources"]}
        for e in fixture["inputs"]: assert captured[e["path"]]==e["sha256"]
        for e in entries: assert captured[str((ROOT/e["path"]).resolve())]==e["sha256"]
        cmd=[str(toolpaths["xvlog"]),"--sv","--uvm_version","1.2","-L","uvm"]
        for d in inc: cmd += ["--include",str(d)]
        cmd += [str(s) for s in sources]
        cases=list(dict.fromkeys(a.recovery_case or RECOVERY_CASES)) if a.kind=="recovery" else [None]
        selected=[{"profile":profile,"seed":seed,"mask":mask,"negative":None,"case":case}
                  for profile in profiles for seed in seeds for mask in masks for case in cases]
        if a.kind=="self":
            selected += [{"profile":"edge","seed":seeds[0],"mask":31,"negative":n,"case":None}
                         for n in ("positive","bound","lower","event","cancel_bound","stability")]
        r["kind"]=a.kind; r["selected"]=selected; queue=Queue()
        for i,c in enumerate(selected): queue.put((i,c))
        r["workers"]=min(a.workers,len(selected))
        def worker(wid):
            cwd=work/f"worker_{wid}"; cwd.mkdir()
            try:
                stage(f"compile_{wid}",cmd,cwd)
                top={"self":"abi2_uvm_bp_selftest_top","dut":"abi2_uvm_bp_top","recovery":"abi2_uvm_bp_recovery_top"}[a.kind]
                stage(f"elaborate_{wid}",[str(toolpaths["xelab"]),top,"--snapshot","bp_snapshot","--timescale","1ns/1ps",
                    "--uvm_version","1.2","-L","uvm","--mt","off"],cwd)
                while not stop.is_set():
                    try: idx,c=queue.get_nowait()
                    except Empty: break
                    negative=c["negative"]
                    suite="bpcheck" if negative and negative!="stability" else "bpself" if a.kind=="self" else "bp"
                    test="abi2_uvm_bp_checker_selftest" if negative and negative!="stability" else "abi2_uvm_bp_selftest" if a.kind=="self" else "abi2_uvm_bp_test"
                    if a.kind=="recovery":
                        suite="resetmatrix" if c["case"].startswith("flush") else "computeabort" if c["case"]=="abort_read" else "writeabort"
                        test="abi2_uvm_bp_flush_test" if suite=="resetmatrix" else "abi2_uvm_bp_read_abort_test" if suite=="computeabort" else "abi2_uvm_bp_write_abort_test"
                    args=[f"UVM_TESTNAME={test}",f"ABI2_FIXTURE_DIR={assetdir.as_posix()}","ABI2_W3_JOBS=2",
                          f"BP_PROFILE={c['profile']}",f"BP_SEED={c['seed']}",f"BP_MASK={c['mask']}"]
                    if negative: args += ["BP_NEGATIVE="+negative]
                    if a.kind=="recovery":
                        args += ["RESET_KIND=flush","RESET_PHASE="+c["case"].split("_")[1],"ABI2_ABORT_PHASE=read","ABI2_WRITE_ABORT=w"]
                    sim=[str(toolpaths["xsim"]),"bp_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers","--sv_seed",str(c["seed"])]
                    for arg in args: sim += ["--testplusarg",f'"{arg}"']
                    s,log=run_stage(sim,cwd,f"run_{idx}",a.stage_timeout)
                    v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
                    stats=None; failure=None
                    if negative in ("bound","lower","event","cancel_bound","stability"):
                        checker="MEM_PROTOCOL" if negative=="stability" else "BP_EVENT" if negative=="event" else "BP_BOUND"
                        ok=expected_rejection(log,v,checker,s["timeout"])
                    else:
                        try:
                            stats=observed_evidence(log)
                            ok=v["passed"] and (job_evidence(log) if a.kind=="dut" else recovery_evidence(log,c["case"],stats) if a.kind=="recovery" else True)
                            if not negative: ok=ok and stats["master_stalls"] is not None
                        except ValueError as exc: ok=False; failure=str(exc)
                    with lock:
                        r["runs"].append({"index":idx,**c,"stage":s,"verdict":v,"statistics":stats,"failure":failure,"passed":ok})
                        print(f"[{'PASS' if ok else 'FAIL'}] {idx} {c}",flush=True)
                        if not ok: stop.set(); print(log[-6500:],flush=True)
                        save()
            except Exception as exc:
                stop.set()
                with lock: r.setdefault("failures",[]).append(str(exc)); print(str(exc),flush=True); save()
        with ThreadPoolExecutor(max_workers=r["workers"]) as pool: list(pool.map(worker,range(r["workers"])))
        r["changed_inputs"]=[e["path"] for e in r["sources"]+r["installed_inputs"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        r["passed"]=bool(len(r["runs"])==len(selected) and all(x["passed"] for x in r["runs"]) and not r["changed_inputs"] and not r.get("failures"))
    except Exception as exc: r["failure"]=str(exc); print(str(exc),flush=True)
    finally: r["finished_utc"]=datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if r['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if r["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
