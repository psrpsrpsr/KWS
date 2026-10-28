#!/usr/bin/env python3
"""Focused CSR unit test plus preserved pre-fix failure (not UVM)."""
import json
from pathlib import Path
import re
import sys
from datetime import datetime
import uuid
from run_abi2_uvm import ROOT, DEFAULT_BIN, run_stage, sha256_file, SIM_ERROR_RE


def main():
    sys.stdout.reconfigure(errors="replace")
    root=ROOT/"build"/f"abi2-csr-d07-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    root.mkdir(parents=True)
    report={"passed":False,"runs":[]}
    common=[ROOT/"generated/abi2/kws_npu_abi2_pkg.sv",ROOT/"rtl/kws/compute/abi2_runtime_pkg.sv"]
    tb=ROOT/"tb/v1/abi2_axi/abi2_csr_abort_join_tb.sv"
    for name,csr in (("before",ROOT/"build/abi2-d07-prefixed-source/abi2_kws_csr.sv"),("fixed",ROOT/"rtl/kws/control/abi2_kws_csr.sv")):
        work=root/name; work.mkdir()
        files=common+[csr,tb,Path(__file__),ROOT/"scripts/run_abi2_uvm.py"]
        entry={"name":name,"sources":[{"path":str(p),"sha256":sha256_file(p)} for p in files],"stages":[],"passed":False}
        report["runs"].append(entry)
        commands=[("compile",[str(DEFAULT_BIN/"xvlog.bat"),"--sv",*[str(p) for p in common+[csr,tb]]]),
          ("elaborate",[str(DEFAULT_BIN/"xelab.bat"),"abi2_csr_abort_join_tb","-s","join_snapshot","--timescale","1ns/1ps"]),
          ("run",[str(DEFAULT_BIN/"xsim.bat"),"join_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers"])]
        for label,cmd in commands:
            s,log=run_stage(cmd,work,label,180); entry["stages"].append(s)
            if label!="run" and (s["exit_code"]!=0 or s["timeout"] or SIM_ERROR_RE.search(log)):
                print(log[-4000:]); break
            if label=="run":
                entry["passed"]=(s["exit_code"]==0 and not s["timeout"] and not SIM_ERROR_RE.search(log)
                    and len(re.findall(r"D07_JOIN_CASE case=\d PASS",log))==6
                    and len(re.findall(r"D07_JOIN_PASS cases=6 checks=\d+",log))==1)
                entry["prefixed_failure_observed"]=(name=="before" and not s["timeout"] and
                    "D07_JOIN terminal classification" in log and "D07_JOIN_CASE case=0 PASS" in log)
                print(log[-2500:],flush=True)
        entry["changed_inputs"]=[e["path"] for e in entry["sources"] if sha256_file(Path(e["path"]))!=e["sha256"]]
    report["passed"]=(report["runs"][1]["passed"] and report["runs"][0].get("prefixed_failure_observed",False)
        and all(not r["changed_inputs"] for r in report["runs"]))
    (root/"report.json").write_text(json.dumps(report,indent=2)+"\n")
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] {root/'report.json'}",flush=True)
    return 0 if report["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
