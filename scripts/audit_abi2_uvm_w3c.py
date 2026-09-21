#!/usr/bin/env python3
"""Read-only fresh log/hash audit for collector, pair and address-edge reports."""
import json
from pathlib import Path
import sys
from run_abi2_uvm import SIM_ERROR_RE,evaluate_uvm,expected_rejection,sha256_file
from run_abi2_uvm_w3 import job_evidence


def main():
    summaries=[]
    if len(sys.argv)<2: raise ValueError("supply final report.json paths")
    for name in sys.argv[1:]:
        path=Path(name).resolve(); r=json.loads(path.read_text())
        if not r["passed"]: raise ValueError(f"failed report {name}")
        entries=r["sources"]+r["installed_inputs"]
        for e in entries:
            if sha256_file(Path(e["path"]))!=e["sha256"]: raise ValueError(f"changed input {e['path']}")
        for s in r["stages"]:
            log=Path(s["log"]).read_text(errors="replace")
            allowed=(0,1) if s["stage"]=="version_xsim" else (0,)
            if s["timeout"] or s["exit_code"] not in allowed or SIM_ERROR_RE.search(log):
                raise ValueError(f"bad stage {s['stage']}")
            if s["stage"].startswith("version_") and "v2021.1" not in log: raise ValueError("version")
        suite=r.get("suite","w3")
        for run in r["runs"]:
            s=run["stage"]; log=Path(s["log"]).read_text(errors="replace")
            v=evaluate_uvm(log,s["exit_code"],suite,s["timeout"])
            ok=expected_rejection(log,v,run["expected_checker"],s["timeout"]) if run["negative"] else v["passed"]
            if suite=="w3":
                ok=ok and job_evidence(log,r["jobs"])
                if "pair" in run and run["pair"]: raise ValueError("unknown pair report schema")
                if "pair_verdict" in run:
                    ok=ok and evaluate_uvm(log,s["exit_code"],"pair",s["timeout"])["passed"] and log.count(
                        "ABI2_PAIR_RESULT first=1 second=1 model_loads=1 publishes=1 commits=1 same_job_id=1")==1
                if "busy_verdict" in run:
                    ok=ok and evaluate_uvm(log,s["exit_code"],"busyconfig",s["timeout"])["passed"]
                    ok=ok and log.count("ABI2_BUSY_CONFIG rejected=29 staged_words=276 staging_metadata=4 active_generation=1")==1
                    ok=ok and log.count("ABI2_IDLE_RECOMMIT generation=2 model_publishes=1 prior_matched=1")==1
                if "late_abort_contract_approved" in r:
                    ok=ok and log.count("ABI2_LATE_ABORT_CHARACTERIZATION busy=1 core_done=1 b_outstanding=1 ABORT=SLVERR accepted_jobs=1")==1
                if "address_edge_contract_approved" in r:
                    if r["address_edge_contract_approved"]:
                        ok=ok and log.count("ABI2_D05_REFERENCE endpoint_rejects=2 legal_neighbors=2 wrapping_rejects=2 zero_unaligned_rejects=2")==1
                    ok=ok and log.count("ABI2_ADDRESS_EDGE_CHARACTERIZATION input_rejected=1 output_rejected=1 extra_dma=0")==1
                    for label in ("input=fffffffffffff038 bytes=4040", "output=fffffffffffffff0 bytes=16"):
                        ok=ok and log.count(label+" last=ffffffffffffffff START=SLVERR")==1
            if suite=="computeabort":
                from run_abi2_uvm_compute_abort import job_evidence as abort_evidence
                ok=ok and abort_evidence(log,r["jobs"],run.get("abort_phase","compute"))
            if not ok: raise ValueError(f"fresh run rejection {name}")
        summaries.append({"report":str(path),"runs":len(r["runs"]),"unchanged_inputs":len(entries)})
    print(json.dumps({"passed":True,"reports":summaries},indent=2))


if __name__=="__main__": main()
