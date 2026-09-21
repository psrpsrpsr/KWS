#!/usr/bin/env python3
"""Fresh read-only audit of a completed four-scenario D07 regression."""
import json
from pathlib import Path
import sys
from run_abi2_uvm import sha256_file, SIM_ERROR_RE, evaluate_uvm
from run_abi2_uvm_d07 import evidence


def main():
    path=Path(sys.argv[1]).resolve(); r=json.loads(path.read_text())
    if not r["passed"] or r.get("changed_inputs"): raise ValueError("failed/changed report")
    entries=r["sources"]+r["installed_inputs"]
    if any(sha256_file(Path(e["path"]))!=e["sha256"] for e in entries): raise ValueError("current inputs differ")
    for stage in r["stages"]:
        log=Path(stage["log"]).read_text(errors="replace")
        allowed=(0,1) if stage["stage"]=="version_xsim" else (0,)
        if stage["timeout"] or stage["exit_code"] not in allowed or SIM_ERROR_RE.search(log): raise ValueError("bad build/tool stage")
        if stage["stage"].startswith("version_") and "v2021.1" not in log: raise ValueError("wrong version")
    if len(r["runs"])!=4 or {s["case"] for s in r["runs"]}!={"completion","read","compute","late"}: raise ValueError("incomplete scenario set")
    summary=[]
    for run in r["runs"]:
        stage=run["stage"]; log=Path(stage["log"]).read_text(errors="replace")
        verdict=evaluate_uvm(log,stage["exit_code"],run["suite"],stage["timeout"])
        if not run["passed"] or not verdict["passed"] or not evidence(log,run["case"]): raise ValueError("fresh scenario failure")
        summary.append({"case":run["case"],"counts":verdict["counts"],"uvm":verdict["uvm"]})
    print(json.dumps({"passed":True,"report":str(path),"unchanged_inputs":len(entries),"runs":summary},indent=2))


if __name__=="__main__": main()
