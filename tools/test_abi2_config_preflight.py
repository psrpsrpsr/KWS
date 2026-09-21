"""Nonempty evidence gates for rejected COMMIT and preflight recovery."""
import sys
from pathlib import Path
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_commit_reject import evidence as commit_evidence
from run_abi2_uvm_preflight import evidence as preflight_evidence

class ConfigPreflightEvidence(unittest.TestCase):
    def commit_log(self):
        cases=[('count_zero',2),('count_short',2),('count_long',2),('program_zero',1),
               ('model_mismatch',5),('profile_mismatch',6),('missing_byte_0',3),
               ('missing_byte_1',3),('missing_byte_2',3),('early_last',4),('missing_last',4)]
        return '\n'.join([f'ABI2_COMMIT_REJECT case={n} detail={d} active_generation=1 AR=0 AW=0' for n,d in cases]+[
            'ABI2_COMMIT_PRESERVED rejected=11 active_generation=1 publishes=1',
            'ABI2_COMMIT_REPAIRED active_generation=2 prior_matched=1 publishes=1',
            'jobs=2 accepted=2 expected=2 actual=2 matched=2 input_beats=1010 output_beats=4 b=3 core_before_b=2 early_status_checks=2 start_stall_reads=1 macro_compute=33334 csr=29195'])
    def preflight_log(self):
        return '\n'.join([f'ABI2_PREFLIGHT_FAILURE index={i} accepted=1 error=02 detail=03 AR=0 AW=0 terminal=1' for i in (0,34,68)]+[
            'ABI2_PREFLIGHT_RECOVERY accepted=4 failed=3 successful=1 matched=4 R=505 W=2 B=2 publishes=1 commits=5 same_job_id=1'])
    def test_positive(self):
        self.assertTrue(commit_evidence(self.commit_log(),'commitreject'))
        self.assertTrue(preflight_evidence(self.preflight_log(),'preflight'))
    def test_missing_duplicate(self):
        for fn,log,case in [(commit_evidence,self.commit_log(),'commitreject'),(preflight_evidence,self.preflight_log(),'preflight')]:
            for line in log.splitlines():
                self.assertFalse(fn(log.replace(line,''),case))
                self.assertFalse(fn(log+'\n'+line,case))
    def test_wrong_counts(self):
        self.assertFalse(commit_evidence(self.commit_log().replace('matched=2','matched=1'),'commitreject'))
        self.assertFalse(preflight_evidence(self.preflight_log().replace('AR=0','AR=1'),'preflight'))
        self.assertFalse(preflight_evidence(self.preflight_log().replace('index=34','index=35'),'preflight'))
        self.assertFalse(preflight_evidence(self.preflight_log(),'unknown'))

if __name__=='__main__': unittest.main()
