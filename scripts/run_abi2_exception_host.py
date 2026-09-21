"""Retain host evidence-gate/fixture tests; not simulation or coverage signoff."""
from datetime import datetime,timezone
import json,sys,uuid
from pathlib import Path
from run_abi2_uvm import ROOT,run_stage,sha256_file

def main():
    work=ROOT/"build"/f"abi2-exception-host-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True)
    # The tests import the scenario evidence modules and frozen oracle helper.
    sources=[*ROOT.glob("scripts/*abi2*.py"),*ROOT.glob("tools/*abi2*.py"),
             ROOT/"tools/kws_abi2_reference.py",ROOT/"generated/abi2/kws_npu_abi2.py",
             ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json",Path(__file__)]
    inventory=[dict(path=str(p.resolve()),sha256=sha256_file(p)) for p in sorted(set(sources))]
    names=["tools.test_abi2_exception_evidence","tools.test_abi2_exception_audit",
           "tools.test_abi2_uvm_fault_evidence","tools.test_abi2_uvm_fixture"]
    stage,log=run_stage([sys.executable,"-m","unittest",*names,"-v"],ROOT,"build/"+work.name+"/host",120)
    changed=[e["path"] for e in inventory if sha256_file(Path(e["path"]))!=e["sha256"]]
    ok=stage["exit_code"]==0 and not stage["timeout"] and "Ran 28 tests" in log and "\nOK" in log and not changed
    report=dict(passed=ok,scope="28 host tests; synthetic gate mutations and independent fixture checks, not RTL tests",
                finished_utc=datetime.now(timezone.utc).isoformat(),sources=inventory,changed_inputs=changed,stage=stage)
    (work/"report.json").write_text(json.dumps(report,indent=2)+"\n")
    print(("PASS " if ok else "FAIL ")+str(work/"report.json"));print(log[-2000:])
    return 0 if ok else 1
if __name__=="__main__":raise SystemExit(main())
