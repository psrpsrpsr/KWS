"""Auditable current-source unit regression for exception and recovery closure."""
import argparse,json,re,sys,uuid
from pathlib import Path
from datetime import datetime,timezone
from run_abi2_uvm import ROOT,DEFAULT_BIN,run_stage,source_inventory,sha256_file,SIM_ERROR_RE
from run_abi2_rtl_regression import verify_w8a8_fixture, W8A8_FIXTURE_DIR

CORE=("abi2_desc_decode_tb","abi2_descriptor_store_tb","abi2_param_record_decode_tb",
      "abi2_param_program_reader_tb","abi2_program_preflight_tb","abi2_program_preflight_fixture_tb",
      "abi2_input_loader_tb","abi2_output_writer_tb","abi2_kws_job_controller_tb",
      "abi2_cim_dense_engine_tb","abi2_nfu_engine_tb","abi2_shared_postop_tb",
      "abi2_nfu_weight_cache_tb","abi2_nfu_agu_pipeline_tb","abi2_nfu_ssn_index_tb",
      "abi2_nfu_acc_commit_tb","abi2_postop_pipeline_tb","abi2_postop_resadd_tb",
      "abi2_postop_packet_check_tb","abi2_postop_rne_tb")
AXI=("abi2_axi_dma_tb","abi2_csr_abort_join_tb","abi2_kws_axi_top_smoke_tb")
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--baseline",default="docs/verification/abi2_verification_baseline_recovery_final.json")
    p.add_argument("--test",action="append",choices=CORE+AXI)
    a=p.parse_args(); sys.stdout.reconfigure(errors="replace")
    work=ROOT/"build"/("abi2-exception-units-"+datetime.now().strftime("%Y%m%d-%H%M%S")+"-"+uuid.uuid4().hex[:8])/"sim"; work.mkdir(parents=True)
    r=dict(passed=False,scope="unit RTL, no UVM end-to-end claim",started_utc=datetime.now(timezone.utc).isoformat(),stages=[],runs=[],sources=[],installed_inputs=[])
    def save(): (work/"report.json").write_text(json.dumps(r,indent=2)+"\n")
    def stage(name,cmd,timeout=600):
        s,log=run_stage(cmd,work,name,timeout);r["stages"].append(s);save()
        if s["timeout"] or s["exit_code"] not in ((0,1) if name=="version_xsim" else (0,)) or SIM_ERROR_RE.search(log): raise RuntimeError(name+": "+log[-4000:])
        if name.startswith("version_") and "v2021.1" not in log: raise RuntimeError("wrong tool version")
        return s,log
    print(work,flush=True)
    try:
        baseline=ROOT/a.baseline; entries=json.loads(baseline.read_text())["files"]
        assert all(sha256_file(ROOT/e["path"])==e["sha256"] for e in entries),"baseline mismatch"
        verify_w8a8_fixture()
        fl=ROOT/"rtl/v1/abi2_axi/files.f"
        sources=[ROOT/s for s in fl.read_text().splitlines() if s and not s.startswith("#")]
        selected=list(dict.fromkeys(a.test or CORE+AXI))
        benches=[ROOT/("tb/v1/unit" if t in CORE else "tb/v1/abi2_axi")/(t+".sv") for t in selected]
        tools={n:DEFAULT_BIN/(n+".bat") for n in ("xvlog","xelab","xsim")}
        r["sources"]=source_inventory(sources+benches+[fl,baseline,Path(__file__),ROOT/"scripts/run_abi2_uvm.py",ROOT/"scripts/run_abi2_rtl_regression.py",*W8A8_FIXTURE_DIR.glob("*.mem"),*[ROOT/e["path"] for e in entries]],[ROOT])
        r["installed_inputs"]=source_inventory(list(tools.values()),[])
        for n,t in tools.items(): stage("version_"+n,[str(t),"--version"])
        stage("compile",[str(tools["xvlog"]),"--sv","--include",str(ROOT),*[str(s) for s in sources],*[str(t) for t in benches]])
        for top in selected:
            stage("elaborate_"+top,[str(tools["xelab"]),top,"--snapshot",top,"--timescale","1ns/1ps","--mt","off"])
            s,log=stage("run_"+top,[str(tools["xsim"]),top,"--R","--onerror","quit","--onfinish","quit","--nosignalhandlers"])
            marker="D07_JOIN_PASS cases=6 checks=" if top=="abi2_csr_abort_join_tb" else top+" PASS"
            ok=log.count(marker)==1 and not re.search(r"(?im)^.*\b(?:FAIL|FATAL_ERROR)\b",log)
            r["runs"].append(dict(case=top,passed=ok,stage=s));save()
            print(("PASS " if ok else "FAIL ")+top,flush=True)
        r["changed_inputs"]=[e["path"] for e in r["sources"]+r["installed_inputs"] if sha256_file(Path(e["path"]))!=e["sha256"]]
        r["passed"]=len(r["runs"])==len(selected) and all(t["passed"] for t in r["runs"]) and not r["changed_inputs"]
    except Exception as e:
        r["failure"]=str(e);print(r["failure"],flush=True)
    r["finished_utc"]=datetime.now(timezone.utc).isoformat();save()
    print(("PASS " if r["passed"] else "FAIL ")+str(work/"report.json"),flush=True)
    return 0 if r["passed"] else 1
if __name__=="__main__": raise SystemExit(main())
