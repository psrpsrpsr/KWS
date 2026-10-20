"""Current-source/raw-log audit and predeclared reachable observed-bin closure."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
from audit_abi2_exception import current_report, audit_uvm, configreset
from run_abi2_uvm_exception import CASES
from run_abi2_uvm import sha256_file, evaluate_uvm, expected_rejection
from run_abi2_uvm_backpressure import observed_evidence, job_evidence, recovery_evidence, RECOVERY_CASES


def validate_profile(stats, profile, mask):
    # Independent host definition: do not trust the shared SV policy helper to
    # validate its own profile-to-range mapping.
    ranges={"zero":(0,0),"short":(1,3),"medium":(4,15),"long":(16,31),"edge":(31,31),"mixed":(0,31)}
    def bucket(n): return 0 if n==0 else 1 if n<=3 else 2 if n<=15 else 3
    for c,events,maximum,cancelled in stats["channels"]:
        lo,hi=ranges[profile] if mask & (1<<c) else (0,0)
        assert lo<=maximum<=hi,("profile maximum",c,profile,maximum)
        allowed={bucket(n) for n in range(lo,hi+1)}
        assert all(d in allowed for ch,d,pos,b,count in stats["hits"] if ch==c),("profile hit bin",c,profile)


def mandatory_bins(hits):
    """Small explicit projections, not the unreachable full Cartesian product."""
    missing=[]
    for c in range(5):
        for d in range(4):
            if not any(k[0]==c and k[1]==d and n>0 for k,n in hits.items()): missing.append(f"channel_delay:{c}:{d}")
    for c,positions in ((1,range(4)),(3,(0,1,3))):
        for p in positions:
            for d in range(4):
                if not any(k[0]==c and k[1]==d and k[2]==p and n>0 for k,n in hits.items()): missing.append(f"beat_delay:{c}:{p}:{d}")
    for c in range(5):
        for b in ((0,1,2) if c in (0,1) else (1,2)):
            if not any(k[0]==c and k[3]==b and n>0 for k,n in hits.items()): missing.append(f"page_boundary:{c}:{b}")
    return missing


def audit_random(path):
    report,n=current_report(path)
    assert len(report["selected"])==len(report["runs"]),"partial selected set"
    assert sorted(x["index"] for x in report["runs"])==list(range(len(report["selected"]))),"duplicate run index"
    outputs=[]
    for row in report["runs"]:
        assert {k:row[k] for k in ("profile","seed","mask","negative","case")}==report["selected"][row["index"]]
        s=row["stage"]; log=Path(s["log"]).read_text(errors="replace")
        neg=row["negative"]; kind=report["kind"]
        suite="bpcheck" if neg and neg!="stability" else "bpself" if kind=="self" else "bp"
        if kind=="recovery": suite="resetmatrix" if row["case"].startswith("flush") else "computeabort" if row["case"]=="abort_read" else "writeabort"
        v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
        if neg in ("bound","lower","event","cancel_bound","stability"):
            checker="MEM_PROTOCOL" if neg=="stability" else "BP_EVENT" if neg=="event" else "BP_BOUND"
            assert expected_rejection(log,v,checker,s["timeout"])
            stats=None
        else:
            assert v["passed"] and (job_evidence(log) if kind=="dut" else True)
            stats=observed_evidence(log); assert stats==row["statistics"],"summary != raw log"
            if kind=="recovery": assert recovery_evidence(log,row["case"],stats)
        if not neg:
            assert stats["master_stalls"] is not None
            validate_profile(stats,row["profile"],row["mask"])
            configs=re.findall(r"^ABI2_BP_CONFIG profile=(\w+) seed=(\d+) mask=(\d+) max=31$",log,re.M)
            assert configs==[(row["profile"],str(row["seed"]),str(row["mask"]))],"configuration witness"
        assert row["passed"]
        outputs.append(dict(kind=kind,profile=row["profile"],seed=row["seed"],mask=row["mask"],negative=neg,case=row["case"],
                            statistics=stats,log=s["log"],log_sha256=sha256_file(Path(s["log"]))))
    return dict(path=str(Path(path).resolve()),sha256=sha256_file(Path(path)),inputs=n,runs=outputs)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--random",action="append",required=True)
    p.add_argument("--uvm",required=True)
    p.add_argument("--config-reset",required=True)
    p.add_argument("--host",required=True)
    p.add_argument("--output",required=True)
    a=p.parse_args(); out={"passed":False,"errors":[],"random":[]}
    try:
        for path in a.random: out["random"].append(audit_random(path))
        rows=[x for report in out["random"] for x in report["runs"]]
        assert len({str(Path(x["log"]).resolve()) for x in rows})==len(rows),"same raw run supplied more than once"
        dut=[x for x in rows if x["kind"]=="dut"]
        hits=Counter()
        for row in dut:
            for c,d,pos,b,count in row["statistics"]["hits"]: hits[c,d,pos,b]+=count
        out["missing_bins"]=mandatory_bins(hits)
        assert not out["missing_bins"],out["missing_bins"]
        profiles={(x["profile"],x["mask"]) for x in dut}
        assert {("zero",31),("short",31),("medium",31),("long",31),("edge",31),("mixed",31)}<=profiles
        assert all(any(x["mask"]==m and x["profile"]!="zero" for x in dut) for m in (1,2,4,8,16)),"single-channel campaigns"
        # Same per-channel seed must produce the same enabled-channel observed
        # delay/position histogram regardless of other channels' policy masks.
        all_long=next(x for x in dut if x["profile"]=="long" and x["mask"]==31 and x["seed"]==1)
        for c in range(5):
            single=next(x for x in dut if x["profile"]=="long" and x["mask"]==(1<<c) and x["seed"]==1)
            assert ([h for h in all_long["statistics"]["hits"] if h[0]==c] ==
                    [h for h in single["statistics"]["hits"] if h[0]==c]),("channel stream coupling",c)
        out["independent_channel_histograms"]=5
        replay=[x for x in dut if x["profile"]=="mixed" and x["mask"]==31 and x["seed"]==1]
        assert len(replay)>=2 and all(x["statistics"]==replay[0]["statistics"] for x in replay),"same-seed observed replay"
        out["same_seed_replay_runs"]=len(replay)
        self_rows=[x for x in rows if x["kind"]=="self"]
        assert {"positive","bound","lower","event","cancel_bound","stability"}<={x["negative"] for x in self_rows}
        assert {"zero","edge","mixed"}<={x["profile"] for x in self_rows if x["negative"] is None}
        out["observed_bins"]=[dict(channel=k[0],delay=k[1],position=k[2],boundary=k[3],count=v) for k,v in sorted(hits.items())]
        out["dut_runs"]=len(dut); out["dut_successful_jobs"]=2*len(dut)
        seen=set(); out["directed"]=audit_uvm(a.uvm,seen)
        assert seen==set(CASES),"missing directed cases"
        out["config_reset"]=configreset(a.config_reset)
        out["directed_cases"]=len(seen)+4
        recovery=[x for x in rows if x["kind"]=="recovery"]
        assert {x["case"] for x in recovery}==set(RECOVERY_CASES),"missing random recovery intersection"
        out["recovery_runs"]=len(recovery)
        host=json.loads(Path(a.host).read_text())
        assert host["passed"] and not host["changed_inputs"]
        assert all(sha256_file(Path(e["path"]))==e["sha256"] for e in host["sources"])
        hs=host["stage"]; hl=Path(hs["log"]).read_text(errors="replace")
        assert hs["exit_code"]==0 and not hs["timeout"] and "Ran 45 tests" in hl and "\nOK" in hl
        out["host"]=dict(path=a.host,cases=45,sha256=sha256_file(Path(a.host)),log_sha256=sha256_file(Path(hs["log"])))
        out["native_coverage"]="unavailable / not collected"
        out["passed"]=True
    except Exception as exc: out["errors"].append(str(exc))
    out["audit_script_sha256"]=sha256_file(Path(__file__))
    Path(a.output).write_text(json.dumps(out,indent=2)+"\n",encoding="utf-8")
    print(json.dumps(out,indent=2)); return 0 if out["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
