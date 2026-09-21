"""Exception milestone host gates; not RTL/UVM execution coverage."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"scripts"))
from run_abi2_uvm_readmatrix import evidence as read
from run_abi2_uvm_writematrix import evidence as write
from run_abi2_uvm_lastmatrix import evidence as last
from run_abi2_uvm_resetmatrix import evidence as reset
from run_abi2_uvm_ar_abort import evidence as ar
from run_abi2_uvm_prefreset import evidence as prefreset
from run_abi2_uvm_configreset import evidence as configreset
from run_abi2_uvm_exception import CASES
from run_abi2_uvm import ROOT,sha256_file,evaluate_uvm

class ExceptionEvidenceTests(unittest.TestCase):
    def reject_missing_duplicate(self,fn,case,rows):
        log="\n".join(rows)
        self.assertTrue(fn(log,case))
        for row in rows:
            self.assertFalse(fn(log.replace(row,""),case),row)
            self.assertFalse(fn(log+"\n"+row,case),row)
    def test_read_cross(self):
        rows=[]
        for n in range(18):
            limit=(16,272,505)[n//6];start=(0,256,496)[n//6];pos=(n//2)%3
            beat=start+(0 if pos==0 else 7 if pos==1 else limit-start-1)
            rows.append(f"ABI2_READ_MATRIX_RESULT case={n} R={limit} fault_beat={beat} resp={2+n%2} W=0 error=03 terminal=1")
        rows.append("ABI2_READ_MATRIX_RECOVERY accepted=19 failed=18 successful=1 matched=19 input_beats=5263 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1")
        self.reject_missing_duplicate(read,"readmatrix",rows)
        self.assertFalse(read("\n".join(rows).replace("fault_beat=504","fault_beat=503"),"readmatrix"))
    def test_write_cross(self):
        for p in ("aligned","first","last"):
            for resp in (2,3):
                w=1 if p=="first" else 2;b=2 if p=="last" else 1;c=f"{p}_{resp}"
                rows=[f"ABI2_WRITE_MATRIX_FAULT placement={p} resp={resp} R=505 W={w} B={b} error=04",
                      f"ABI2_WRITE_MATRIX_RECOVERY placement={p} resp={resp} accepted=2 failed=1 successful=1 matched=2 R=1010 W={w+2} B={b+2} publishes=1 commits=1"]
                self.reject_missing_duplicate(write,c,rows)
    def test_last_cross(self):
        for kind in ("early","missing"):
            for p in ("first","middle","last"):
                e=kind=="early";start=dict(first=0,middle=256,last=496)[p];reserved=dict(first=16,middle=272,last=505)[p]
                limit=start+8 if e else reserved;r=limit+int(not e)
                rows=[f"ABI2_LAST_MATRIX_RESULT early={int(e)} R={limit} reserved={reserved} W=0 error=05 terminal=1 owner_retained={int(not e)}",
                      f"ABI2_LAST_MATRIX_RELEASE kind={kind} position={p} R={r} busy=0 terminal=1",
                      f"ABI2_LAST_MATRIX_RECOVERY kind={kind} position={p} accepted=2 failed=1 successful=1 matched=2 input_beats={r+505} output_beats=2 b=2 publishes=1 commits=1 same_job_id=1"]
                self.reject_missing_duplicate(last,kind+"_"+p,rows)
    def test_reset_cross(self):
        for kind in ("hard","flush"):
            for p in ("ar","read","compute","aw","w","b"):
                r=0 if p=="ar" else 1 if p=="read" else 505;w=2 if p=="b" else 0
                reads=0 if p=="ar" else 1 if p=="read" else 32;writes=int(p in ("w","b"));pub=2 if kind=="hard" else 1
                rows=[f"ABI2_RESET_MATRIX_CANCEL kind={kind} phase={p} cancelled=1 R={r} W={w} AR={reads} AW={writes} B=0 pending=0",
                      f"ABI2_RESET_MATRIX_RECOVERY kind={kind} phase={p} accepted=2 cancelled=1 successful=1 matched=1 publishes={pub} commits={pub} R={r+505} W={w+2} B=2 pending=0"]
                self.reject_missing_duplicate(reset,kind+"_"+p,rows)
                self.assertFalse(reset("\n".join(rows).replace("cancelled=1","cancelled=0"),kind+"_"+p))
    def test_ar_abort(self):
        rows=["ABI2_AR_ABORT_PHASE ARVALID=1 ARREADY=0 AR=0 R=0 START=SLVERR compute=0",
              "ABI2_READ_ABORT accepted=1 input_beats=16 output_beats=0 abort_requests=1 terminal=1 drain_reads=16",
              "ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=521 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1"]
        self.reject_missing_duplicate(ar,"ar_abort",rows)
    def test_registry(self):
        self.assertEqual(len(CASES),55)
        self.assertEqual(sum(v[0]=="prefreset" for v in CASES.values()),4)
        self.assertEqual(sum(v[0].startswith("reset_") for v in CASES.values()),12)
        self.assertEqual(sum(v[0]=="last" for v in CASES.values()),6)
        self.assertEqual(sum(v[0]=="write" for v in CASES.values()),6)
    def test_nonempty_gate(self):
        for suite in ("readmatrix","writematrix","resetmatrix","lastmatrix","arabort","prefreset"):
            for checks,observed,pending in ((0,1,0),(1,0,0),(1,1,1)):
                log=f"ABI2_UVM_RESULT suite={suite} checks={checks} observed={observed} pending={pending}\nUVM_ERROR : 0\nUVM_FATAL : 0"
                self.assertFalse(evaluate_uvm(log,0,suite)["passed"])
    def test_recovery_baseline(self):
        old=json.loads((ROOT/"docs/verification/abi2_verification_baseline_d12.json").read_text())
        new=json.loads((ROOT/"docs/verification/abi2_verification_baseline_recovery_final.json").read_text())
        a={e["path"]:e for e in old["files"]};b={e["path"]:e for e in new["files"]}
        self.assertEqual(set(a),set(b))
        self.assertEqual({p for p in a if a[p]!=b[p]}, {"rtl/v1/abi2/abi2_input_loader.sv","rtl/v1/abi2/abi2_kws_core.sv","rtl/v1/abi2/abi2_program_preflight.sv","rtl/v1/abi2/abi2_param_program_reader.sv","rtl/v1/abi2/abi2_cim_dense_engine.sv","rtl/v1/abi2/abi2_nfu_engine.sv","rtl/v1/abi2/abi2_shared_postop.sv","rtl/v1/abi2/abi2_execute_fabric.sv"})
        for p,e in b.items(): self.assertEqual(sha256_file(ROOT/p),e["sha256"])
    def test_prefreset_cross(self):
        for kind in ("hard","flush"):
            for phase in ("descriptor","parameter"):
                pub=2 if kind=="hard" else 1
                rows=[f"ABI2_PREFRESET_CANCEL kind={kind} phase={phase} cancelled=1 R=0 W=0 AR=0 AW=0 B=0 pending=0",
                      f"ABI2_PREFRESET_RECOVERY kind={kind} phase={phase} accepted=2 cancelled=1 successful=1 matched=1 publishes={pub} commits={pub} R=505 W=2 B=2 pending=0"]
                self.reject_missing_duplicate(prefreset,kind+"_"+phase,rows)
    def test_configreset_cross(self):
        # The full-job evidence gate is independently tested in its owner;
        # here isolate the additional cancellation/reload boundary markers.
        from unittest.mock import patch
        for case in ("pre","post","visible","metadata"):
            rows=[f"ABI2_CONFIG_RESET_ASSERT case={case} BVALID={int(case=='visible')} BREADY=0",
                  f"ABI2_CONFIG_RESET_EMPTY case={case} generation=0 model_valid=0 cancelled=1 accepted=0 pending=0",
                  f"ABI2_CONFIG_RESET_RELOAD case={case} generation=1 publishes=2 commits={3 if case=='visible' else 2} pending=0",
                  f"ABI2_CONFIG_RESET_RECOVERY case={case} cancelled=1 resets=1 accepted=1 matched=1 R=505 W=2 B=1"]
            with patch("run_abi2_uvm_configreset.full_evidence",return_value=True):
                self.reject_missing_duplicate(configreset,case,rows)
if __name__=="__main__":unittest.main()
