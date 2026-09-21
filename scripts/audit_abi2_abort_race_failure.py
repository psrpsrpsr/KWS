#!/usr/bin/env python3
"""Audit the exploratory failure; never promote a DUT failure to regression PASS."""
import json
from pathlib import Path
import re
import sys
from run_abi2_uvm import SIM_ERROR_RE, evaluate_uvm, sha256_file
from run_abi2_uvm_abort_race import job_evidence


def main():
    path=Path(sys.argv[1]).resolve()
    report=json.loads(path.read_text())
    assert report["passed"] is False and not report["changed_inputs"]
    entries=report["sources"]+report["installed_inputs"]
    assert all(sha256_file(Path(e["path"]))==e["sha256"] for e in entries)
    for stage in report["stages"]:
        log=Path(stage["log"]).read_text(errors="replace")
        allowed=(0,1) if stage["stage"]=="version_xsim" else (0,)
        assert not stage["timeout"] and stage["exit_code"] in allowed
        assert not SIM_ERROR_RE.search(log)
        if stage["stage"].startswith("version_"): assert "v2021.1" in log
    assert len(report["runs"])==1
    run=report["runs"][0]; stage=run["stage"]
    log=Path(stage["log"]).read_text(errors="replace")
    verdict=evaluate_uvm(log,stage["exit_code"],"w3",stage["timeout"])
    assert not stage["timeout"] and stage["exit_code"]==0
    assert not SIM_ERROR_RE.search(log)
    assert verdict["passed"] is False and verdict["uvm"]=={"error":3,"fatal":0}
    errors=re.findall(r"^UVM_ERROR[^\n]*\[[^\n]*",log,re.M)
    assert len(errors)==3
    assert sum("[ABORT_ACCEPTED_SUCCESS]" in e for e in errors)==1
    assert sum("[CHK-CSR-RESPONSE] addr=008 data=000001b1 expected=00000191" in e for e in errors)==2
    assert job_evidence(log,1) and verdict["counts"]["pending"]==0
    assert log.count("ABI2_ABORT_RACE_COMMAND expected_response=OKAY observed_by_csr_scoreboard=1")==1
    before=re.findall(r"ABI2_ABORT_RACE_CSR cycle=(\d+) core_done_before=0",log)
    after=re.findall(r"ABI2_ABORT_RACE_AFTER cycle=(\d+) core_done_after=1 abort_pulse=1",log)
    pulse=re.findall(r"ABI2_ABORT_RACE_PULSE cycle=(\d+) core_done=1",log)
    assert len(before)==len(after)==len(pulse)==1
    assert int(before[0])==int(after[0])==int(pulse[0])-1
    print(json.dumps({"evidence_verified":True,"regression_passed":False,
        "accepted_abort_success_observed":True,"report":str(path),
        "unchanged_inputs":len(entries),"csr_accept_cycle":int(before[0]),
        "core_sees_abort_cycle":int(pulse[0]),"uvm_errors":3,
        "exploratory_test_limit":"two STATUS mismatches are inherited success-template expectations, not two extra RTL bugs; clean cancellation regression remains required"},indent=2))


if __name__=="__main__": main()
