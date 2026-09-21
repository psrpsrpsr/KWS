"""Re-evaluate exception closure logs and current hashes; fail on any missing case."""
import argparse,json,re,sys
from pathlib import Path
from audit_abi2_d10 import check_report
from run_abi2_uvm import ROOT,sha256_file,evaluate_uvm,expected_rejection,SIM_ERROR_RE
from run_abi2_uvm_exception import CASES,evidence
from run_abi2_uvm_paramfault_selftest import CASES as PARAM_CASES,evidence as param_evidence
from run_abi2_uvm_matrix_selftest import CASES as MATRIX_CASES,evidence as matrix_evidence
from run_abi2_exception_units import CORE,AXI
from run_abi2_uvm_configreset import evidence as configreset_evidence

BASELINE=ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json"
def current_report(path):
    report,n=check_report(path)
    expected=sha256_file(BASELINE)
    assert any(Path(e["path"]).resolve()==BASELINE.resolve() and e["sha256"]==expected
               for e in report["sources"]),("not the recovery-final baseline",path)
    return report,n

def dma_matrix(report):
    rows=report["runs"]
    stages={s["stage"]:s for s in report["stages"]}
    if len(rows)==12:
        expected={(w,f,r) for w in (0,1,2) for f in (0,1) for r in (0,2)}
        actual={(x["window"],x["first_resp"],x["late_resp"]) for x in rows}
        for x in rows:
            w,f,r=x["window"],x["first_resp"],x["late_resp"]
            count=(108 if w==0 else 106)-(45 if f else 0)
            assert x["checks"]==count
            marker=f"D10_UNIT_PASS window={w} first={f} late_resp={r} checks={count} terminal=1"
            assert Path(stages[f"run_{w}_{f}_{r}"]["log"]).read_text(errors="replace").count(marker)==1
    elif len(rows)==10:
        expected={(m,f) for m in range(6) for f in (0,1) if not (m<2 and f)}
        actual={(x["mode"],x["first_resp"]) for x in rows}
        for x in rows:
            m,f=x["mode"],x["first_resp"]
            marker=f"D11_UNIT_PASS mode={m} first={f} checks={x['checks']} terminal=1"
            assert Path(stages[f"run_{m}_{f}"]["log"]).read_text(errors="replace").count(marker)==1
    elif len(rows)==36:
        expected={(s,r,w,f) for s in (0,1) for r in (0,2) for w in range(5) for f in (0,1) if w!=4 or r==0}
        actual={(x["split"],x["late_resp"],x["window"],x["first"]) for x in rows}
        for x in rows:
            s,r,w,f=x["split"],x["late_resp"],x["window"],x["first"]
            marker=f"D12_UNIT_PASS split={s} late_resp={r} window={w} first={f} checks={x['checks']} terminal=2"
            assert Path(stages[f"run_{s}_{r}_{w}_{f}"]["log"]).read_text(errors="replace").count(marker)==1
    else: raise AssertionError("unexpected DMA matrix")
    assert expected==actual and len(actual)==len(rows),"missing/duplicate DMA combinations"

def audit_uvm(path,seen):
    report,n=current_report(path);out=[]
    for row in report["runs"]:
        c=row["case"];assert c in CASES and c not in seen,("unknown/duplicate",c)
        s=row["stage"];log=Path(s["log"]).read_text(errors="replace")
        v=evaluate_uvm(log,s["exit_code"],row["suite"],s["timeout"])
        assert row["passed"] and v["passed"] and evidence(log,c),c
        assert row["suite"]==CASES[c][1],c
        seen.add(c);out.append(dict(case=c,counts=v["counts"],log_sha256=sha256_file(Path(s["log"]))))
    return dict(path=str(Path(path).resolve()),sha256=sha256_file(Path(path)),inputs=n,runs=out)
def selftest(path,kind):
    report,n=current_report(path);cases=PARAM_CASES if kind=="param" else MATRIX_CASES
    fn=param_evidence if kind=="param" else matrix_evidence
    assert len(report["runs"])==len(cases) and {r["case"] for r in report["runs"]}==set(cases)
    for row in report["runs"]:
        c=row["case"];s=row["stage"];log=Path(s["log"]).read_text(errors="replace")
        v=evaluate_uvm(log,s["exit_code"],row["suite"],s["timeout"])
        if kind=="param": checker="PARAM_ACTUAL" if c in ("detail","index","axi") else "PARAM_BIND"
        else: checker="READ_MATRIX" if c.startswith("read_") else "W2_JOB_BYTE" if c=="write_byte" else "WRITE_MATRIX" if c=="write_strobe" else "W3_JOB"
        assert (v["passed"] if c=="positive" else expected_rejection(log,v,checker,s["timeout"])) and fn(log,c)
    return dict(path=str(Path(path).resolve()),sha256=sha256_file(Path(path)),inputs=n,cases=len(cases))

def configreset(path):
    report,n=current_report(path)
    assert len(report["runs"])==4 and {x["case"] for x in report["runs"]}=={"pre","post","visible","metadata"}
    rows=[]
    for row in report["runs"]:
        s=row["stage"];log=Path(s["log"]).read_text(errors="replace")
        verdict=evaluate_uvm(log,s["exit_code"],"configreset",s["timeout"])
        assert row["passed"] and verdict["passed"] and configreset_evidence(log,row["case"])
        rows.append(dict(case=row["case"],counts=verdict["counts"],log_sha256=sha256_file(Path(s["log"]))))
    return dict(path=str(Path(path).resolve()),sha256=sha256_file(Path(path)),inputs=n,runs=rows)
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--uvm",action="append",required=True)
    for k in ("units","param-self","matrix-self","config-reset","output"):p.add_argument("--"+k,required=True)
    p.add_argument("--dma",action="append",required=True)
    a=p.parse_args();out=dict(passed=False,uvm=[],errors=[])
    try:
        seen=set()
        for path in a.uvm:out["uvm"].append(audit_uvm(path,seen))
        assert seen==set(CASES),("missing cases",sorted(set(CASES)-seen))
        out["param_self"]=selftest(a.param_self,"param");out["matrix_self"]=selftest(a.matrix_self,"matrix")
        out["config_reset"]=configreset(a.config_reset)
        report,n=current_report(a.units)
        assert {r["case"] for r in report["runs"]}==set(CORE+AXI) and len(report["runs"])==len(CORE+AXI)
        for row in report["runs"]:
            s=row["stage"];log=Path(s["log"]).read_text(errors="replace")
            marker="D07_JOIN_PASS cases=6 checks=" if row["case"]=="abi2_csr_abort_join_tb" else row["case"]+" PASS"
            assert row["passed"] and log.count(marker)==1 and not SIM_ERROR_RE.search(log)
            if row["case"]=="abi2_input_loader_tb":
                assert log.count("ABI2_INPUT_HARD_FLUSH_PASS boundaries=12 no_last=1 no_completion=1")==1
            if row["case"]=="abi2_program_preflight_tb":
                assert log.count("ABI2_PREFLIGHT_HARD_CANCEL_PASS cases=5")==1
            for top,label in (("abi2_cim_dense_engine_tb","CIM"),("abi2_nfu_engine_tb","NFU"),("abi2_shared_postop_tb","POSTOP")):
                if row["case"]==top:
                    assert log.count(f"ABI2_{label}_HARD_CANCEL_PASS cases=4 recovery=4")==1
        out["units"]=dict(path=a.units,sha256=sha256_file(Path(a.units)),cases=len(report["runs"]),inputs=n)
        counts=[];out["dma"]=[]
        for path in a.dma:
            report,n=current_report(path);counts.append(len(report["runs"]));dma_matrix(report)
            for row in report["runs"]:assert row["passed"] and row["checks"]>0
            # Each invocation retains raw simulation stages as well as rows.
            logs=[Path(s["log"]).read_text(errors="replace") for s in report["stages"] if s["stage"].startswith("run_")]
            assert len(logs)==len(report["runs"]) and all(re.search(r"D(?:10|11|12)_UNIT_PASS .*checks=[1-9]",log) for log in logs)
            out["dma"].append(dict(path=path,sha256=sha256_file(Path(path)),cases=len(report["runs"]),checks=sum(x["checks"] for x in report["runs"]),inputs=n))
        assert sorted(counts)==[10,12,36],counts
        out["dma_cases"]=sum(counts);out["dut_uvm_cases"]=len(seen)+4;out["passed"]=True
    except Exception as exc:out["errors"].append(f"{type(exc).__name__}: {exc}")
    out["baseline"]=dict(path=str(BASELINE),sha256=sha256_file(BASELINE))
    out["audit_script"]=dict(path=str(Path(__file__).resolve()),sha256=sha256_file(Path(__file__)))
    Path(a.output).write_text(json.dumps(out,indent=2)+"\n");print(json.dumps(out,indent=2))
    return 0 if out["passed"] else 1
if __name__=="__main__":raise SystemExit(main())
