"""D08 host gates, not RTL tests."""
from pathlib import Path
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_config_flush import evidence

class D08EvidenceTests(unittest.TestCase):
    def sample(self,case):
        gen=2 if case in ('post','visible') else 1
        pubs=2 if case=='metadata' else 1
        return '\n'.join([
            'jobs=1 accepted=1 expected=1 actual=1 matched=1 input_beats=505 output_beats=2 b=1 core_before_b=1 early_status_checks=1 start_stall_reads=185 macro_compute=16667 csr=28200',
            f'ABI2_D08_FLUSH case={case} BVALID={int(case=="visible")} BREADY=0',
            f'ABI2_D08_CONFIG case={case} generation={gen} commits={gen} publishes={pubs} pending=0',
            f'ABI2_D08_RECOVERY case={case} cancelled=1 flushes=1 accepted=1 matched=1 R=505 W=2 B=1'])
    def test_markers_unique_and_required(self):
        for case in ('pre','post','visible','metadata'):
            log=self.sample(case)
            self.assertTrue(evidence(log,case))
            for line in log.splitlines():
                self.assertFalse(evidence(log.replace(line,''),case))
                self.assertFalse(evidence(log+'\n'+line,case))
    def test_fail_closed(self):
        for case in ('pre','post','visible','metadata'):
            log=self.sample(case)
            for old,new in [('cancelled=1','cancelled=0'),('pending=0','pending=1'),
                            ('BREADY=0','BREADY=1'),('matched=1','matched=0'),('commits=','commits=9')]:
                self.assertFalse(evidence(log.replace(old,new),case))
            self.assertFalse(evidence(log,'unknown'))
    def test_metadata_guard_requires_public_status(self):
        from run_abi2_uvm_d08_metadata_guard import evidence as guard
        log=self.sample('metadata')
        before='ABI2_D08_METADATA_INVALID STATUS=100 legal_addresses=1'
        after='ABI2_D08_METADATA_REPUBLISHED STATUS=190'
        self.assertFalse(guard(log,'metadata'))
        self.assertTrue(guard(log+'\n'+before+'\n'+after,'metadata'))
        self.assertFalse(guard(log+'\n'+before,'metadata'))
        self.assertFalse(guard(log+'\n'+before+'\n'+after+'\n'+after,'metadata'))
    def test_dual_fault_characterization_evidence(self):
        from run_abi2_uvm_dual_fault import evidence as characterize
        rows=[
            'ABI2_DUAL_FAULT_PRIORITY first=RRESP second=missing_RLAST error=03 address=first_beat busy=1',
            'ABI2_DUAL_FAULT_RESULT accepted=1 R=16 W=0 error=03 terminal=1 owner_retained=1',
            'ABI2_DUAL_FAULT_HOLD R=16 busy=1 START=SLVERR terminal=1',
            'ABI2_DUAL_FAULT_RELEASE R=17 busy=0 late=1 terminal=1',
            'ABI2_DUAL_FAULT_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=522 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1']
        log='\n'.join(rows)
        self.assertTrue(characterize(log,'dualfault'))
        for row in rows:
            self.assertFalse(characterize(log.replace(row,''),'dualfault'))
            self.assertFalse(characterize(log+'\n'+row,'dualfault'))
        self.assertFalse(characterize(log.replace('error=03','error=05'),'dualfault'))

if __name__=='__main__': unittest.main()
