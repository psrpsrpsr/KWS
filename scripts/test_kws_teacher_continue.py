import json
from pathlib import Path
import sys
import unittest
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from scripts.continue_kws_teacher import learning_rate,load_parent,check_reads
from tools.kws_clean_dataset import file_sha


class ContinuationTests(unittest.TestCase):
    def test_parent_pin_rejected(self):
        with self.assertRaisesRegex(ValueError,'hash mismatch'):
            load_parent(ROOT/'build/kws-teacher-fullpilot-20260925','bad')

    def test_smoke_parent_rejected(self):
        p=ROOT/'build/kws-clean-smoke-20260925-c'
        with self.assertRaises(ValueError): load_parent(p,file_sha(p/'report.json'))

    def test_clean_parent_accepted(self):
        p=ROOT/'build/kws-teacher-fullpilot-20260925'
        r,c=load_parent(p,'548aaddc45426ec4766230cd9232553e021f8484ead8a7533876844e0fc837a7')
        self.assertEqual(c['epoch'],2); self.assertEqual(r['audio_reads']['test'],0)

    def test_schedule(self):
        self.assertEqual(learning_rate(3),0.001); self.assertEqual(learning_rate(8),0.001)
        self.assertAlmostEqual(learning_rate(20),0.00001)
        rates=[learning_rate(e) for e in range(3,21)]
        self.assertTrue(all(a>=b for a,b in zip(rates,rates[1:])))
        for e in (2,21):
            with self.assertRaises(ValueError): learning_rate(e)

    def test_read_gate(self):
        rows=[dict(split=s,index=i,augment=s=='train') for s in ('train','valid','valid','valid','valid') for i in range(2)]
        check_reads(SimpleNamespace(reads=rows),2,2,1)
        rows[0]['split']='test'
        with self.assertRaises(ValueError): check_reads(SimpleNamespace(reads=rows),2,2,1)

    def test_rng_optimizer_restore_equivalence(self):
        import copy
        torch.manual_seed(123)
        model=torch.nn.Sequential(torch.nn.Linear(4,8),torch.nn.Dropout(0.2),torch.nn.Linear(8,2))
        opt=torch.optim.AdamW(model.parameters(),lr=0.001)
        x=torch.arange(12,dtype=torch.float32).reshape(3,4)/12; y=torch.tensor([0,1,0])
        def step(m,o):
            o.zero_grad(); loss=torch.nn.functional.cross_entropy(m(x),y); loss.backward(); o.step()
        step(model,opt)
        state=copy.deepcopy(model.state_dict()); optimizer=copy.deepcopy(opt.state_dict()); rng=torch.get_rng_state()
        step(model,opt)
        restored=torch.nn.Sequential(torch.nn.Linear(4,8),torch.nn.Dropout(0.2),torch.nn.Linear(8,2))
        ropt=torch.optim.AdamW(restored.parameters(),lr=0.001)
        restored.load_state_dict(state); ropt.load_state_dict(optimizer); torch.set_rng_state(rng)
        step(restored,ropt)
        for k,v in model.state_dict().items(): self.assertTrue(torch.equal(v,restored.state_dict()[k]))


if __name__=='__main__': unittest.main(verbosity=2)
