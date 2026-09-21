"""Host-only scenario-evidence tests, not SV or DUT proof."""
from pathlib import Path
import sys
import unittest

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"scripts"))
import run_abi2_uvm_compute_abort as runner
import run_abi2_uvm_busy_config as busy


class RecoveryRunnerTests(unittest.TestCase):
    MARKERS=(
        "ABI2_ABORT_PHASE input_beats=505 output_aw=0 busy=1 compute_nonzero=1",
        "ABI2_COMPUTE_ABORT accepted=1 input_beats=505 output_beats=0 abort_requests=1 terminal=1",
        "ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=1010 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",
    )

    def test_abort_requires_all_unique_markers(self):
        log="\n".join(self.MARKERS)
        self.assertTrue(runner.job_evidence(log,2))
        self.assertFalse(runner.job_evidence(log,1))
        for marker in self.MARKERS:
            self.assertFalse(runner.job_evidence(log.replace(marker,""),2))
            self.assertFalse(runner.job_evidence(log+"\n"+marker,2))

    def test_abort_wrong_result_rejected(self):
        log="\n".join(self.MARKERS)
        for old,new in (("aborted=1","aborted=0"),("matched=2","matched=1"),
                        ("terminal=1","terminal=2"),("output_aw=0","output_aw=1"),
                        ("same_job_id=1","same_job_id=0"),("commits=1","commits=2")):
            self.assertFalse(runner.job_evidence(log.replace(old,new),2))

    def test_scenarios_select_distinct_uvm_tests(self):
        for module,name in ((runner,"compute_abort"),(busy,"busy_config")):
            cmd=module.simulation_command(Path("xsim.bat"),Path("assets with spaces"),1,2)
            self.assertIn(f'"UVM_TESTNAME=abi2_uvm_{name}_test"',cmd)
            self.assertIn('"ABI2_W3_JOBS=2"',cmd)
            self.assertIn('"ABI2_FIXTURE_DIR=assets with spaces"',cmd)

    def test_read_drain_requires_exact_counts_and_witnesses(self):
        markers=(
            "ABI2_READ_ABORT_PHASE ar=1 partial_r=1 old_owner=1 START=SLVERR compute=0",
            "ABI2_READ_ABORT accepted=1 input_beats=16 output_beats=0 abort_requests=1 terminal=1 drain_reads=15",
            "ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=521 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",
        )
        log="\n".join(markers)
        self.assertTrue(runner.job_evidence(log,2,"read"))
        self.assertFalse(runner.job_evidence(log,2,"compute"))
        for marker in markers:
            self.assertFalse(runner.job_evidence(log.replace(marker,""),2,"read"))
            self.assertFalse(runner.job_evidence(log+marker,2,"read"))
        for old,new in (("drain_reads=15","drain_reads=0"),("drain_reads=15","drain_reads=16"),
                        ("input_beats=521","input_beats=1010"),("START=SLVERR","START=OKAY")):
            self.assertFalse(runner.job_evidence(log.replace(old,new),2,"read"))
        cmd=runner.simulation_command(Path("xsim.bat"),Path("assets"),1,2,phase="read")
        self.assertIn('"ABI2_ABORT_PHASE=read"',cmd)


if __name__=="__main__": unittest.main()
