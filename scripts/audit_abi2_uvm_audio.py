"""Re-evaluate raw logs and source/assets for the 100-voice AXI/UVM milestone."""
import argparse
import json
from pathlib import Path
import re
from audit_abi2_exception import current_report
from run_abi2_uvm import sha256_file,evaluate_uvm,expected_rejection
from run_abi2_uvm_audio import authenticated_assets,NEGATIVES
from run_abi2_uvm_backpressure import observed_evidence
from audit_abi2_backpressure import validate_profile
from tools.abi2_audio_evidence import audio_evidence,self_evidence


def audit(path):
    r,n=current_report(path)
    assert sha256_file(Path(r["asset_report"]))==r["asset_report_sha256"]
    assets=authenticated_assets(Path(r["asset_report"]))
    assert r["samples"]==assets["samples"]
    assert sorted(x["index"] for x in r["runs"])==list(range(len(r["selected"])))
    seen_logs=set(); results=[]
    for row in sorted(r["runs"],key=lambda x:x["index"]):
        assert {k:row[k] for k in ("first","count","negative","profile","seed")}==r["selected"][row["index"]]
        s=row["stage"]; path_log=Path(s["log"]).resolve()
        assert path_log not in seen_logs; seen_logs.add(path_log)
        assert sha256_file(path_log)==row["log_sha256"],"raw log changed"
        log=path_log.read_text(errors="replace")
        suite="audioself" if r["kind"]=="self" else "audio"
        v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
        if r["kind"]=="self":
            assert self_evidence(log,row["count"],row["negative"])
            assert expected_rejection(log,v,NEGATIVES[row["negative"]],s["timeout"]) if row["negative"] else v["passed"]
        else:
            assert v["passed"]
            ev=audio_evidence(log,row["first"],row["count"],assets["samples"])
            assert ev==row["evidence"]
            stats=observed_evidence(log); assert stats==row["statistics"]
            validate_profile(stats,row["profile"],31)
            assert stats["master_stalls"] is not None
            assert re.findall(r"^ABI2_BP_CONFIG profile=(\w+) seed=(\d+) mask=(\d+) max=31$",log,re.M)==[(row["profile"],str(row["seed"]),"31")]
            assert [x[1] for x in stats["channels"]]==[ev["batch"][k] for k in ("AR","R","AW","W","B")]
            assert all(x[3]==0 for x in stats["channels"]),"cancellation in normal regression"
            results+=ev["samples"]
        assert row["passed"] and v==row["verdict"]
    return r,dict(path=str(Path(path).resolve()),sha256=sha256_file(Path(path)),inputs=n,runs=len(r["runs"]),samples=results)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--dut",required=True);p.add_argument("--self",dest="self_report",required=True)
    p.add_argument("--smoke",required=True);p.add_argument("--host",required=True);p.add_argument("--output",required=True)
    a=p.parse_args(); out=dict(passed=False,errors=[])
    try:
        dr,out["dut"]=audit(a.dut); sr,out["self"]=audit(a.self_report); mr,out["smoke"]=audit(a.smoke)
        assert dr["kind"]==mr["kind"]=="dut" and sr["kind"]=="self"
        assert [s["index"] for s in out["dut"]["samples"]]==list(range(100)),"not exactly 100 distinct fixture indices"
        assert len(sr["runs"])==6 and {x["negative"] for x in sr["runs"]}=={None,*NEGATIVES}
        assert out["smoke"]["samples"] and all(x["profile"]=="zero" for x in mr["runs"])
        assert all(x["profile"]=="mixed" for x in dr["runs"])
        host=json.loads(Path(a.host).read_text()); assert host["passed"]
        for e in host["sources"]: assert sha256_file(Path(e["path"]))==e["sha256"]
        s=host["stage"]; text=Path(s["log"]).read_text(errors="replace")
        assert s["exit_code"]==0 and not s["timeout"] and "Ran 65 tests" in text and "\nOK" in text
        assert sha256_file(Path(s["log"]))==host["log_sha256"]
        out["host"]=dict(path=a.host,cases=65,sha256=sha256_file(Path(a.host)))
        samples=out["dut"]["samples"]
        out.update(passed=True,completed_samples=len(samples),logits_bit_exact_bytes=12*len(samples),
                   padding_bytes_checked=4*len(samples),classification_correct=sum(s["classification_correct"] for s in samples),
                   classification_mismatches=[s["index"] for s in samples if not s["classification_correct"]],
                   ordinary_layout=sum(not s["split"] for s in samples),split_layout=sum(s["split"] for s in samples),
                   max_continuous_jobs=max(x["count"] for x in dr["runs"]),native_coverage="unavailable / not collected")
    except Exception as exc: out["errors"].append(repr(exc))
    out["audit_script_sha256"]=sha256_file(Path(__file__))
    Path(a.output).write_text(json.dumps(out,indent=2)+"\n",encoding="utf-8")
    print(json.dumps({k:v for k,v in out.items() if k not in ("dut","self","smoke")},indent=2))
    return 0 if out["passed"] else 1


if __name__=="__main__":raise SystemExit(main())
