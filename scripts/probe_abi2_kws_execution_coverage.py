#!/usr/bin/env python3
"""Small observer-only positive/negative probe; never produces DUT coverage evidence."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import uuid
from run_abi2_uvm import ROOT, TB, DEFAULT_BIN, run_stage, source_inventory, sha256_file
sys.path.insert(0, str(ROOT))
from tools.abi2_kws_execution_coverage import build_manifest, publish_manifest, parse


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stage-timeout",type=int,default=600)
    args=ap.parse_args()
    work=ROOT/"build"/f"abi2-kws-execution-probe-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True,exist_ok=False)
    report=dict(passed=False,scope="synthetic_observer_unit_only_never_DUT_coverage",stages=[],runs=[],
                started_utc=datetime.now(timezone.utc).isoformat())
    path=work/"report.json"
    def save(): path.write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")
    try:
        manifest=build_manifest()
        map_json,map_mem=publish_manifest(work/"map",manifest)
        files=[ROOT/"generated/abi2/kws_npu_abi2_pkg.sv",ROOT/"rtl/kws/compute/abi2_runtime_pkg.sv",
               TB/"execution/abi2_kws_execution_observer.sv",TB/"execution/abi2_kws_execution_probe.sv"]
        report["sources"]=source_inventory(files+[map_json,map_mem,Path(__file__),
            ROOT/"tools/abi2_kws_execution_coverage.py",*[Path(e["path"]) for e in manifest["sources"]]],[])
        cmds=[("compile",[str(DEFAULT_BIN/"xvlog.bat"),"--sv",*[str(p) for p in files]]),
              ("elaborate",[str(DEFAULT_BIN/"xelab.bat"),"abi2_kws_execution_probe","--snapshot","execution_probe_snapshot","--timescale","1ns/1ps","--mt","off"])]
        for label,cmd in cmds:
            record,log=run_stage(cmd,work,label,args.stage_timeout)
            report["stages"].append(record);save()
            if record["exit_code"]!=0 or record["timeout"]:
                raise ValueError(f"{label} failed: {log[-3000:]}")
        negatives={3:"retirement identity mismatch",4:"observed opcode/engine/flags/output count mismatches authenticated map",
                   5:"failed/wrong-count retirement",6:"retirement without a live accepted command",7:"failed/wrong-count retirement"}
        for mode in range(8):
            cmd=[str(DEFAULT_BIN/"xsim.bat"),"execution_probe_snapshot","--R","--onerror","quit","--onfinish","quit","--nosignalhandlers",
                 "--testplusarg",f'"ABI2_KWS_EXEC_MAP={map_mem.as_posix()}"',"--testplusarg",f'"PROBE_MODE={mode}"']
            record,log=run_stage(cmd,work,f"mode_{mode}",args.stage_timeout)
            row=dict(mode=mode,stage=record,passed=False,synthetic_only=True)
            if mode<3:
                row["observer_replay"]=parse(log,manifest,1)
                row["passed"]=(record["exit_code"]==0 and not record["timeout"] and
                    f"ABI2_EXEC_OBSERVER_PROBE_PASS mode={mode} synthetic_only=1" in log and
                    row["observer_replay"]["cancelled_jobs"]==int(mode!=0))
            else:
                row["expected_rejection"]=negatives[mode]
                row["passed"]=(not record["timeout"] and log.count("ABI2_KWS_EXEC_FAIL "+negatives[mode])==1 and
                    "PROBE negative mode was not rejected" not in log and "PROBE_PASS" not in log)
            report["runs"].append(row);save()
            if not row["passed"]: raise ValueError(f"probe mode {mode} failed")
        report["changed_sources"]=[e["path"] for e in report["sources"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        report["passed"]=len(report["runs"])==8 and all(r["passed"] for r in report["runs"]) and not report["changed_sources"]
    except Exception as exc:
        report["failure"]=f"{type(exc).__name__}: {exc}"
        print(report["failure"],flush=True)
    finally:
        report["finished_utc"]=datetime.now(timezone.utc).isoformat();save()
    print(str(path.resolve()),flush=True)
    return 0 if report["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
