"""Host evidence guards; not simulation coverage."""
from pathlib import Path
import json
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_d11_fault import evidence


class D11EvidenceTests(unittest.TestCase):
    rows=[
        'ABI2_D11_FAULT_WRONG R=17 rid=1 busy=1 START=SLVERR error=05 terminal=1',
        'ABI2_D11_FAULT_PRIORITY first=RID second=wrong_late_RID error=05 address=beat15 busy=1',
        'ABI2_D11_FAULT_RESULT accepted=1 R=16 W=0 error=05 terminal=1 owner_retained=1',
        'ABI2_D11_FAULT_HOLD R=16 busy=1 START=SLVERR terminal=1',
        'ABI2_D11_FAULT_RELEASE R=18 busy=0 late=1 terminal=1',
        'ABI2_D11_FAULT_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=523 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1']
    def test_complete(self):
        self.assertTrue(evidence('\n'.join(self.rows),'d11fault'))
    def test_missing_duplicate(self):
        log='\n'.join(self.rows)
        for row in self.rows:
            self.assertFalse(evidence(log.replace(row,''),'d11fault'))
            self.assertFalse(evidence(log+'\n'+row,'d11fault'))
    def test_wrong_semantics(self):
        log='\n'.join(self.rows)
        for a,b in [('rid=1','rid=0'),('START=SLVERR','START=OKAY'),('error=05','error=03'),('input_beats=523','input_beats=522')]:
            self.assertFalse(evidence(log.replace(a,b),'d11fault'))
        self.assertFalse(evidence(log,'unknown'))
    def test_baseline_delta(self):
        root=Path(__file__).resolve().parents[1]
        def files(name):
            return {e['path']:e for e in json.loads((root/'docs/verification'/name).read_text())['files']}
        old=files('abi2_verification_baseline_d10.json'); new=files('abi2_verification_baseline_d11.json')
        self.assertEqual(set(old),set(new))
        self.assertEqual([p for p in old if old[p]!=new[p]],['rtl/v1/abi2_axi/abi2_axi_dma.sv'])
        from run_abi2_uvm import sha256_file
        for p,e in new.items():
            # Historical D11 DMA is superseded by the D12 current-source gate.
            if p=='rtl/v1/abi2_axi/abi2_axi_dma.sv': continue
            self.assertEqual(sha256_file(root/p),e['sha256'])


if __name__=='__main__': unittest.main()
