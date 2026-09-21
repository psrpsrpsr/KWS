"""Host scenario gates, not DUT execution."""
from pathlib import Path
import sys
import unittest
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"scripts"))
import abi2_write_abort_evidence as runner


class WriteAbortEvidenceTests(unittest.TestCase):
    def test_runner_uses_tested_predicate(self):
        import run_abi2_uvm_write_abort
        self.assertIs(run_abi2_uvm_write_abort.evidence,runner.evidence)
    def log(self,mode):
        n=3 if mode=="split" else 4
        return "\n".join((
            f"jobs=2 accepted=2 expected=2 actual=2 matched=2 input_beats=1010 output_beats={n} b=3 core_before_b=1 early_status_checks=2 start_stall_reads=370 macro_compute=33334 csr=28000",
            f"ABI2_WRITE_ABORT_HELD mode={mode} ABORT=OKAY START=SLVERR W=0 owner=1",
            f"ABI2_WRITE_ABORT_RECOVERY mode={mode} accepted=2 aborted=1 successful=1 matched=2 R=1010 W={n} B=3 publishes=1 commits=1"))
    def test_each_mode_nonempty_and_unique(self):
        for mode in ("aw","w","split"):
            log=self.log(mode); self.assertTrue(runner.evidence(log,mode))
            for row in log.splitlines():
                self.assertFalse(runner.evidence(log.replace(row,""),mode))
                self.assertFalse(runner.evidence(log+"\n"+row,mode))
    def test_mode_and_abort_accounting(self):
        for mode in ("aw","w","split"):
            log=self.log(mode)
            for x,y in (("aborted=1","aborted=0"),("owner=1","owner=0"),("START=SLVERR","START=OKAY"),
                ("W=0 owner=1","W=1 owner=1"),("b=3","b=2"),("input_beats=1010","input_beats=505")):
                self.assertFalse(runner.evidence(log.replace(x,y),mode))
            self.assertFalse(runner.evidence(log,"other"))


if __name__=="__main__": unittest.main()
