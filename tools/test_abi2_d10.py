"""Host evidence guards; not simulation coverage."""
from pathlib import Path
import json
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_d10 import evidence


class D10EvidenceTests(unittest.TestCase):
    rows=[
        'ABI2_D10_FAULT_WRONG R=17 rid=1 busy=1 START=SLVERR error=03 terminal=1',
        'ABI2_D10_FAULT_PRIORITY first=RRESP second=missing_RLAST error=03 address=first_beat busy=1',
        'ABI2_D10_FAULT_RESULT accepted=1 R=16 W=0 error=03 terminal=1 owner_retained=1',
        'ABI2_D10_FAULT_HOLD R=16 busy=1 START=SLVERR terminal=1',
        'ABI2_D10_FAULT_RELEASE R=18 busy=0 late=1 terminal=1',
        'ABI2_D10_FAULT_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=523 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1']
    def test_complete(self):
        self.assertTrue(evidence('\n'.join(self.rows),'d10fault'))
    def test_missing_duplicate(self):
        log='\n'.join(self.rows)
        for row in self.rows:
            self.assertFalse(evidence(log.replace(row,''),'d10fault'))
            self.assertFalse(evidence(log+'\n'+row,'d10fault'))
    def test_wrong_semantics(self):
        log='\n'.join(self.rows)
        for a,b in [('rid=1','rid=0'),('START=SLVERR','START=OKAY'),('error=03','error=05'),('input_beats=523','input_beats=522')]:
            self.assertFalse(evidence(log.replace(a,b),'d10fault'))
        self.assertFalse(evidence(log,'unknown'))
    def test_baseline_delta(self):
        root=Path(__file__).resolve().parents[1]
        def files(name):
            return {e['path']:e for e in json.loads((root/'docs/verification'/name).read_text())['files']}
        old=files('abi2_verification_baseline_d07.json'); new=files('abi2_verification_baseline_d10.json')
        self.assertEqual(set(old),set(new))
        self.assertEqual([p for p in old if old[p]!=new[p]],['rtl/v1/abi2_axi/abi2_axi_dma.sv'])
        from run_abi2_uvm import sha256_file
        for p,e in new.items():
            # D10 is historical; D11's own gate binds the current DMA.
            if p=='rtl/v1/abi2_axi/abi2_axi_dma.sv': continue
            self.assertEqual(sha256_file(root/p),e['sha256'])


if __name__=='__main__': unittest.main()
