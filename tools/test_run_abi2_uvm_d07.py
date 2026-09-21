"""Host evidence gate tests; not RTL verification."""
import json
from pathlib import Path
import sys
import unittest
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"scripts"))
import run_abi2_uvm_d07 as runner


class D07EvidenceTests(unittest.TestCase):
    rows=(
        "jobs=2 accepted=2 expected=2 actual=2 matched=2 input_beats=1010 output_beats=4 b=3 core_before_b=2 early_status_checks=2 start_stall_reads=370 macro_compute=33334 csr=28000",
        "ABI2_ABORT_RACE_CSR cycle=100 core_done_before=0",
        "ABI2_ABORT_RACE_AFTER cycle=100 core_done_after=1 abort_pulse=1",
        "ABI2_ABORT_RACE_PULSE cycle=101 core_done=1",
        "ABI2_COMPLETION_ABORT_COMMAND accepted=1 response=OKAY",
        "ABI2_COMPLETION_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 publishes=1 commits=1",
    )
    def test_nonempty_unique_witnesses(self):
        log="\n".join(self.rows)
        self.assertTrue(runner.evidence(log,"completion"))
        for row in self.rows:
            self.assertFalse(runner.evidence(log.replace(row,""),"completion"))
            self.assertFalse(runner.evidence(log+"\n"+row,"completion"))
    def test_edge_and_accounting(self):
        log="\n".join(self.rows)
        for before,after in (("cycle=101","cycle=102"),("core_done_before=0","core_done_before=1"),
            ("abort_pulse=1","abort_pulse=0"),("aborted=1","aborted=0"),
            ("commits=1","commits=2"),("input_beats=1010","input_beats=505"),
            ("response=OKAY","response=SLVERR")):
            self.assertFalse(runner.evidence(log.replace(before,after),"completion"))
        self.assertFalse(runner.evidence(log,"unknown"))
    def test_baseline_changes_only_csr(self):
        a=json.loads((ROOT/"docs/verification/abi2_verification_baseline_d04.json").read_text())
        b=json.loads((ROOT/"docs/verification/abi2_verification_baseline_d07.json").read_text())
        a={e["path"]:e for e in a["files"]}; b={e["path"]:e for e in b["files"]}
        self.assertEqual(a.keys(),b.keys())
        self.assertEqual([p for p in a if a[p]!=b[p]],["rtl/v1/abi2_axi/abi2_kws_csr.sv"])
        # D10 separately checks the sole new DMA delta and all current files.
        for p,e in b.items():
            if p!="rtl/v1/abi2_axi/abi2_axi_dma.sv":
                self.assertEqual(runner.sha256_file(ROOT/p),e["sha256"])


if __name__=="__main__": unittest.main()
