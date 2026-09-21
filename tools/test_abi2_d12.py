"""D12 host evidence gates and current baseline; not simulation coverage."""
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from run_abi2_uvm_d12 import evidence
from run_abi2_uvm import ROOT,sha256_file

class D12EvidenceTests(unittest.TestCase):
    def rows(self,case):
        return [
            'ABI2_D12_FAULT_RESULT accepted=1 R=505 W=2 error=05 terminal=1 owner_retained=1',
            'ABI2_D12_HOLD B=1 busy=1 START=SLVERR terminal=1',
            'ABI2_D12_REPEAT B=2 busy=1 START=SLVERR detail=24 terminal=1',
            f'ABI2_D12_RELEASE mode={case} B={3 if case=="late" else 2} owner=0 cancelled_write={int(case=="flush")}',
            f'ABI2_D12_RECOVERY mode={case} accepted=2 failed=1 successful=1 matched=2 R=1010 W=4 B={5 if case=="late" else 4} publishes=1 commits=1 same_job_id=1']
    def test_complete(self):
        for case in ('late','flush'): self.assertTrue(evidence('\n'.join(self.rows(case)),case))
    def test_missing_duplicate(self):
        for case in ('late','flush'):
            rows=self.rows(case); log='\n'.join(rows)
            for row in rows:
                self.assertFalse(evidence(log.replace(row,''),case))
                self.assertFalse(evidence(log+'\n'+row,case))
    def test_wrong_semantics(self):
        for case in ('late','flush'):
            log='\n'.join(self.rows(case))
            for a,b in [('detail=24','detail=25'),('W=4','W=2'),('START=SLVERR','START=OKAY'),('owner_retained=1','owner_retained=0')]:
                self.assertFalse(evidence(log.replace(a,b),case))
        self.assertFalse(evidence('\n'.join(self.rows('late')),'unknown'))
    def test_baseline_delta(self):
        def files(n): return {e['path']:e for e in json.loads((ROOT/f'docs/verification/abi2_verification_baseline_{n}.json').read_text())['files']}
        old,new=files('d11'),files('d12')
        self.assertEqual(set(old),set(new))
        self.assertEqual([p for p in old if old[p]!=new[p]],['rtl/v1/abi2_axi/abi2_axi_dma.sv'])
        for p,e in new.items(): self.assertEqual(sha256_file(ROOT/p),e['sha256'])

if __name__=='__main__': unittest.main()
