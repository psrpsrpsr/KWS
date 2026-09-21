"""Host failure-gate tests; not substitutes for RTL execution."""
from pathlib import Path
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_missing_last import evidence as missing
from run_abi2_uvm_read_error import evidence as read
from run_abi2_uvm_missing_flush import evidence as flush

class FaultEvidenceTests(unittest.TestCase):
    def test_exact_markers(self):
        first='ABI2_MISSING_LAST_RESULT accepted=1 R=16 W=0 error=05 terminal=1 owner_retained=1'
        hold='ABI2_MISSING_LAST_HOLD R=16 busy=1 START=SLVERR terminal=1'
        recovery='accepted=2 failed=1 successful=1 matched=2 input_beats={beats} output_beats=2 b=2 publishes=1 commits=1 same_job_id=1'
        cases=[(missing,'missinglast',[first,hold,
            'ABI2_MISSING_LAST_RELEASE R=17 busy=0 late=1 terminal=1',
            'ABI2_MISSING_LAST_RECOVERY '+recovery.format(beats=522)]),
            (read,'readerror',[first.replace('MISSING_LAST','READ_ERROR').replace('error=05','error=03').replace('retained=1','retained=0'),
            'ABI2_READ_ERROR_DRAIN R=16 busy=0 faults=1 terminal=1',
            'ABI2_READ_ERROR_RECOVERY '+recovery.format(beats=521)]),
            (flush,'missingflush',[first,hold,
            'ABI2_MISSING_FLUSH_RELEASE R=16 busy=0 late=0 cancelled_read=1 terminal=1',
            'ABI2_MISSING_FLUSH_RECOVERY '+recovery.format(beats=521)])]
        for predicate,case,rows in cases:
            log='\n'.join(rows)
            self.assertTrue(predicate(log,case))
            self.assertFalse(predicate(log,'wrong'))
            for row in rows:
                self.assertFalse(predicate(log.replace(row,''),case))
                self.assertFalse(predicate(log+'\n'+row,case))
            self.assertFalse(predicate(log.replace('matched=2','matched=1'),case))

if __name__=='__main__': unittest.main()
