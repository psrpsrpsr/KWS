"""Host evidence-gate tests, not DUT coverage."""
import sys
from pathlib import Path
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_d11_flush import evidence

class D11FlushEvidenceTests(unittest.TestCase):
    rows=[
        'ABI2_D11_FAULT_RESULT accepted=1 R=16 W=0 error=05 terminal=1 owner_retained=1',
        'ABI2_D11_FLUSH_HOLD R=16 busy=1 START=SLVERR terminal=1',
        'ABI2_D11_FLUSH_RELEASE R=16 busy=0 late=0 cancelled_read=1 terminal=1',
        'ABI2_D11_FLUSH_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=521 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1']
    def test_complete(self):
        self.assertTrue(evidence('\n'.join(self.rows),'d11flush'))
    def test_missing(self):
        for row in self.rows:
            self.assertFalse(evidence('\n'.join(x for x in self.rows if x!=row),'d11flush'))
    def test_duplicate(self):
        for row in self.rows:
            self.assertFalse(evidence('\n'.join(self.rows+[row]),'d11flush'))
    def test_wrong_semantics(self):
        log='\n'.join(self.rows)
        for old,new in [('late=0','late=1'),('cancelled_read=1','cancelled_read=0'),('START=SLVERR','START=OKAY'),('input_beats=521','input_beats=523'),('commits=1','commits=2'),('same_job_id=1','same_job_id=0')]:
            self.assertFalse(evidence(log.replace(old,new),'d11flush'))
        self.assertFalse(evidence(log,'missingflush'))

if __name__=='__main__': unittest.main()
