"""Retained 65 host checks: prior 45 gates plus 20 multi-audio evidence tests."""
from datetime import datetime,timezone
import json,sys,uuid
from pathlib import Path
from run_abi2_uvm import ROOT,run_stage,sha256_file


def main():
    work=ROOT/"build"/f"abi2-audio-host-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}";work.mkdir()
    paths=[*ROOT.glob("scripts/*abi2*.py"),*ROOT.glob("tools/*abi2*.py"),ROOT/"tools/kws_abi2_reference.py",
           ROOT/"generated/abi2/kws_npu_abi2.py",ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json"]
    inventory=[dict(path=str(p.resolve()),sha256=sha256_file(p)) for p in sorted(set(paths))]
    names=["tools.test_abi2_exception_evidence","tools.test_abi2_exception_audit","tools.test_abi2_uvm_fault_evidence",
           "tools.test_abi2_uvm_fixture","tools.test_abi2_backpressure_evidence","tools.test_abi2_audio_evidence"]
    s,log=run_stage([sys.executable,"-m","unittest",*names,"-v"],ROOT,"build/"+work.name+"/host",120)
    changed=[e["path"] for e in inventory if sha256_file(Path(e["path"]))!=e["sha256"]]
    ok=s["exit_code"]==0 and not s["timeout"] and "Ran 65 tests" in log and "\nOK" in log and not changed
    r=dict(passed=ok,sources=inventory,stage=s,changed_inputs=changed,log_sha256=sha256_file(Path(s["log"])),
           finished_utc=datetime.now(timezone.utc).isoformat(),command=sys.argv)
    (work/"report.json").write_text(json.dumps(r,indent=2)+"\n",encoding="utf-8")
    print(("PASS " if ok else "FAIL ")+str(work/"report.json"));print(log[-1800:])
    return 0 if ok else 1


if __name__=="__main__":raise SystemExit(main())
