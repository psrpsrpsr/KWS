"""Fail-closed observed timing evidence tests; no simulator required."""
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"scripts"))
from run_abi2_uvm_backpressure import observed_evidence, job_evidence, recovery_evidence
from audit_abi2_backpressure import mandatory_bins, validate_profile
from collections import Counter


class BackpressureEvidenceTest(unittest.TestCase):
    def log(self):
        return "\n".join(f"ABI2_BP_CHANNEL ch={c} events=1 max=31 cancelled=0\n"
                         f"ABI2_BP_HIT ch={c} delay=3 pos=0 boundary=0 count=1" for c in range(5))

    def test_positive(self):
        self.assertEqual(len(observed_evidence(self.log())["hits"]),5)

    def test_profile_mapping_independent(self):
        stats=observed_evidence(self.log())
        validate_profile(stats,"long",31)
        validate_profile(stats,"edge",31)
        with self.assertRaises(AssertionError): validate_profile(stats,"short",31)
        with self.assertRaises(AssertionError): validate_profile(stats,"long",1)

    def test_missing_channel(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("ABI2_BP_CHANNEL ch=4","lost ch=4"))

    def test_duplicate_channel(self):
        with self.assertRaises(ValueError): observed_evidence(self.log()+"\nABI2_BP_CHANNEL ch=0 events=1 max=31 cancelled=0")

    def test_missing_hit(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("ABI2_BP_HIT ch=4","lost ch=4"))

    def test_duplicate_hit(self):
        with self.assertRaises(ValueError): observed_evidence(self.log()+"\nABI2_BP_HIT ch=0 delay=3 pos=0 boundary=0 count=1")

    def test_over_bound(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("max=31","max=32"))

    def test_maximum_bin_mismatch(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("max=31","max=3"))

    def test_duplicate_master_summary(self):
        with self.assertRaises(ValueError): observed_evidence(self.log()+"\nABI2_BP_MASTER r_stall=0 b_stall=0\nABI2_BP_MASTER r_stall=0 b_stall=0")

    def test_recovery_requires_observed_wait_and_cancel(self):
        log=("ABI2_BP_TRIGGER action=flush phase=read delay=3\n"
             "ABI2_RESET_MATRIX_CANCEL kind=flush phase=read cancelled=1 R=1 W=0 AR=1 AW=0 B=0 pending=0\n"
             "ABI2_RESET_MATRIX_RECOVERY kind=flush phase=read accepted=2 cancelled=1 successful=1 matched=1 publishes=1 commits=1 R=506 W=2 B=2 pending=0")
        stats={"channels":[[1,506,31,1]]}
        self.assertTrue(recovery_evidence(log,"flush_read",stats))
        self.assertFalse(recovery_evidence(log.replace("delay=3","delay=0"),"flush_read",stats))
        self.assertFalse(recovery_evidence(log,"flush_read",{"channels":[[1,506,31,0]]}))

    def test_invalid_bin(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("pos=0","pos=4"))

    def test_zero_hits(self):
        with self.assertRaises(ValueError): observed_evidence(self.log().replace("count=1","count=0"))

    def test_vacuous_channels(self):
        with self.assertRaises(ValueError): observed_evidence("\n".join(f"ABI2_BP_CHANNEL ch={c} events=0 max=0 cancelled=0" for c in range(5)))

    def test_missing_done_witness(self):
        row="ABI2_BP_JOBS jobs=2 accepted=2 expected=2 actual=2 matched=2 R=1010 W=4 B=3 commits=1 macro=33334 pending=0"
        self.assertFalse(job_evidence(row))

    def test_mandatory_projection(self):
        hits=Counter({(c,d,pos,b):1 for c in range(5) for d in range(4)
                      for pos in (range(4) if c==1 else (0,1,3) if c==3 else (0,))
                      for b in ((0,1,2) if c in (0,1) else (1,2))})
        self.assertEqual(mandatory_bins(hits),[])
        hits=Counter({k:v for k,v in hits.items() if k[:3]!=(1,3,2)})
        self.assertIn("beat_delay:1:2:3",mandatory_bins(hits))

    def test_empty_coverage_not_closed(self):
        self.assertEqual(len(mandatory_bins(Counter())),60)

    def test_job_counts(self):
        row="ABI2_BP_JOBS jobs=2 accepted=2 expected=2 actual=2 matched=2 R=1010 W=4 B=3 commits=1 macro=33334 pending=0\nABI2_BP_COMPLETION done=2"
        self.assertTrue(job_evidence(row))
        for old,new in (("R=1010","R=1009"),("matched=2","matched=1"),("pending=0","pending=1"),("commits=1","commits=2")):
            self.assertFalse(job_evidence(row.replace(old,new)))
        self.assertFalse(job_evidence(row+"\n"+row))


if __name__=="__main__": unittest.main()
