"""Opt-in 100-voice AXI/UVM batches on unchanged recovery-final RTL."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime,timezone
import json
from pathlib import Path
from queue import Queue,Empty
import sys
from threading import Event,Lock
import uuid
from run_abi2_uvm import ROOT,TB,DEFAULT_BIN,run_stage,source_inventory,sha256_file,evaluate_uvm,expected_rejection,SIM_ERROR_RE
from run_abi2_uvm_backpressure import observed_evidence
from audit_abi2_backpressure import validate_profile
from prepare_abi2_uvm_audio import FIXTURE_SHA
sys.path.insert(0,str(ROOT))
from tools.abi2_audio_evidence import audio_evidence,self_evidence

NEGATIVES={"input":"AUDIO_BIND","mutable":"AUDIO_BIND","metadata":"W2B_BIND","duplicate":"W2B_DUP","ambiguous":"AUDIO_AMBIG"}


def authenticated_assets(path):
    r=json.loads(path.read_text())
    if not r["passed"] or r["fixture_sha256"]!=FIXTURE_SHA or r["packed_reference_samples"]!=100 or r["source_binding"]["wav_to_a8_bit_exact_samples"]!=100:
        raise ValueError("missing reauthenticated corpus")
    for e in r["inputs"]+r["assets"]:
        if sha256_file(Path(e["path"]))!=e["sha256"]: raise ValueError("authenticated asset/source drift: "+e["path"])
    return r


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--assets-report",type=Path,required=True)
    p.add_argument("--kind",choices=("self","dut"),default="dut")
    p.add_argument("--first",type=int,default=0); p.add_argument("--count",type=int,default=100)
    p.add_argument("--batch-size",type=int,choices=range(1,5),default=4)
    p.add_argument("--workers",type=int,choices=range(1,5),default=3)
    p.add_argument("--profile",choices=("zero","mixed","long"),default="mixed")
    p.add_argument("--seed",type=int,default=20260922)
    p.add_argument("--stage-timeout",type=int,default=1800)
    a=p.parse_args()
    if a.first<0 or a.count<1 or a.first+a.count>100 or a.seed<0 or a.stage_timeout<=0: p.error("invalid range/seed/timeout")
    sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/f"abi2-uvm-audio-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"; work.mkdir()
    r=dict(passed=False,kind=a.kind,started_utc=datetime.now(timezone.utc).isoformat(),command=sys.argv,
           stages=[],runs=[],scope="real AXI DUT multi-voice; self runs are synthetic, not inference")
    lock=Lock(); stop=Event()
    def save(): (work/"report.json").write_text(json.dumps(r,indent=2)+"\n",encoding="utf-8")
    def stage(label,cmd,cwd):
        s,log=run_stage(cmd,cwd,label,a.stage_timeout)
        with lock: r["stages"].append(s); save()
        if s["timeout"] or s["exit_code"] not in ((0,1) if label=="version_xsim" else (0,)) or SIM_ERROR_RE.search(log):
            raise RuntimeError(label+": "+log[-6000:])
        if label.startswith("version_") and "v2021.1" not in log: raise RuntimeError("wrong simulator version")
    print(f"[INFO] retained build: {work}",flush=True)
    try:
        assets=authenticated_assets(a.assets_report.resolve()); assetdir=Path(assets["asset_dir"])
        r["asset_report"]=str(a.assets_report.resolve()); r["asset_report_sha256"]=sha256_file(a.assets_report)
        r["samples"]=assets["samples"]; r["uvm_version"]="1.2"
        baseline=ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json"
        entries=json.loads(baseline.read_text())["files"]
        if any(sha256_file(ROOT/e["path"])!=e["sha256"] for e in entries): raise ValueError("production baseline drift")
        toolpaths={n:DEFAULT_BIN/f"{n}.bat" for n in ("xvlog","xelab","xsim")}
        for name,t in toolpaths.items(): stage("version_"+name,[str(t),"--version"],work)
        uvm=DEFAULT_BIN.parent/"data/system_verilog/uvm_1.2"; lib=DEFAULT_BIN.parent/"data/xsim/system_verilog/uvm"
        inc=[ROOT,TB,TB/"pkg",TB/"agents/memory",TB/"tests/memory",uvm]
        fl=TB/"w3/files.f"; sources=[ROOT/s for s in fl.read_text().splitlines() if s and not s.startswith("#")]
        sources += [TB/"pkg/abi2_uvm_bp_pkg.sv",TB/"pkg/abi2_uvm_bp_w3_pkg.sv",TB/"pkg/abi2_uvm_audio_pkg.sv",
                    TB/"tb/abi2_uvm_memory_selftest_top.sv",TB/"tb/abi2_uvm_bp_top.sv",TB/"tb/abi2_uvm_audio_top.sv"]
        host=[Path(m.__file__).resolve() for m in list(sys.modules.values()) if getattr(m,"__file__",None)
              and Path(m.__file__).suffix==".py" and Path(m.__file__).is_file() and Path(m.__file__).resolve().is_relative_to(ROOT)]
        r["sources"]=source_inventory(sources+[fl,baseline,Path(__file__),a.assets_report,*host,
            *[Path(e["path"]) for e in assets["inputs"]+assets["assets"]],*[ROOT/e["path"] for e in entries]],inc)
        r["installed_inputs"]=source_inventory([f for f in [*toolpaths.values(),*uvm.glob("*"),*lib.glob("*"),DEFAULT_BIN.parent/"data/xsim/xsim.ini"] if f.is_file()],inc)
        captured={e["path"]:e["sha256"] for e in r["sources"]}
        for e in assets["inputs"]+assets["assets"]: assert captured[e["path"]]==e["sha256"]
        for e in entries: assert captured[str((ROOT/e["path"]).resolve())]==e["sha256"]
        cmd=[str(toolpaths["xvlog"]),"--sv","--uvm_version","1.2","-L","uvm"]
        for d in inc: cmd += ["--include",str(d)]
        cmd += [str(s) for s in sources]
        selected=([dict(first=a.first,count=2,negative=n) for n in [None,*NEGATIVES]] if a.kind=="self" else
                  [dict(first=i,count=min(a.batch_size,a.first+a.count-i),negative=None) for i in range(a.first,a.first+a.count,a.batch_size)])
        for c in selected: c.update(profile=a.profile,seed=a.seed+c["first"])
        r["selected"]=selected; r["workers"]=min(a.workers,len(selected)); queue=Queue()
        for i,c in enumerate(selected): queue.put((i,c))
        def worker(wid):
            cwd=work/f"worker_{wid}"; cwd.mkdir()
            try:
                stage(f"compile_{wid}",cmd,cwd)
                stage(f"elaborate_{wid}",[str(toolpaths["xelab"]),"abi2_uvm_audio_top","--snapshot","audio_snapshot",
                      "--timescale","1ns/1ps","--uvm_version","1.2","-L","uvm","--mt","off"],cwd)
                while not stop.is_set():
                    try: idx,c=queue.get_nowait()
                    except Empty: break
                    suite="audioself" if a.kind=="self" else "audio"
                    test="abi2_uvm_audio_selftest" if a.kind=="self" else "abi2_uvm_audio_test"
                    args=[f"UVM_TESTNAME={test}",f"ABI2_FIXTURE_DIR={assetdir.as_posix()}",
                          f"AUDIO_FIRST={c['first']}",f"AUDIO_COUNT={c['count']}",f"BP_PROFILE={c['profile']}",f"BP_SEED={c['seed']}","BP_MASK=31"]
                    if c["negative"]: args += ["AUDIO_NEGATIVE="+c["negative"]]
                    sim=[str(toolpaths["xsim"]),"audio_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers","--sv_seed",str(c["seed"])]
                    for arg in args: sim += ["--testplusarg",f'"{arg}"']
                    s,log=run_stage(sim,cwd,f"run_{idx}",a.stage_timeout)
                    v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"]); ev=None; stats=None; failure=None
                    try:
                        if a.kind=="self":
                            ok=self_evidence(log,c["count"],c["negative"]) and (expected_rejection(log,v,NEGATIVES[c["negative"]],s["timeout"]) if c["negative"] else v["passed"])
                        else:
                            ev=audio_evidence(log,c["first"],c["count"],assets["samples"])
                            stats=observed_evidence(log); validate_profile(stats,c["profile"],31)
                            ok=v["passed"] and stats["master_stalls"] is not None
                    except (ValueError,AssertionError) as exc: ok=False; failure=str(exc)
                    with lock:
                        r["runs"].append(dict(index=idx,**c,stage=s,verdict=v,evidence=ev,statistics=stats,failure=failure,passed=ok,
                                              log_sha256=sha256_file(Path(s["log"]))))
                        print(f"[{'PASS' if ok else 'FAIL'}] batch {idx}: {c}",flush=True)
                        if not ok: stop.set(); print(log[-6500:],flush=True)
                        save()
            except Exception as exc:
                stop.set()
                with lock: r.setdefault("failures",[]).append(repr(exc)); print(repr(exc),flush=True); save()
        with ThreadPoolExecutor(max_workers=r["workers"]) as pool: list(pool.map(worker,range(r["workers"])))
        r["changed_inputs"]=[e["path"] for e in r["sources"]+r["installed_inputs"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        r["passed"]=len(r["runs"])==len(selected) and all(x["passed"] for x in r["runs"]) and not r["changed_inputs"] and not r.get("failures")
    except Exception as exc: r["failure"]=repr(exc); print(repr(exc),flush=True)
    finally: r["finished_utc"]=datetime.now(timezone.utc).isoformat(); save()
    print(f"[{'PASS' if r['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if r["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
