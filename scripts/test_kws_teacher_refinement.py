"""Synthetic checks for the fixed validation-only refinement experiment."""
from pathlib import Path
import sys
import unittest

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from scripts.refine_kws_teacher import rate,checkpoint_steps,verify_reads


class RefinementTests(unittest.TestCase):
    def test_schedule(self):
        rates=[rate(i) for i in range(1,13)]
        self.assertAlmostEqual(rates[0],0.0003); self.assertAlmostEqual(rates[-1],0.00001)
        self.assertTrue(all(a>b for a,b in zip(rates,rates[1:])))

    def test_schedule_bounds(self):
        for i in (0,13,True,1.5):
            with self.subTest(i=i),self.assertRaises(ValueError): rate(i)

    def test_optimizer_steps(self):
        c={'optimizer_state_dict':{'state':{0:{'step':torch.tensor(3105.)},1:{'step':torch.tensor(3105.)}}}}
        checkpoint_steps(c,3105)
        c['optimizer_state_dict']['state'][1]['step']=torch.tensor(3104.)
        with self.assertRaises(ValueError): checkpoint_steps(c,3105)
        with self.assertRaises(ValueError): checkpoint_steps({'optimizer_state_dict':{'state':{}}},3105)

    def fixture(self):
        rows=[dict(split=s,label=i,pcm_sha256=f'{s}-{i}') for s in ('train','valid') for i in range(2)]
        logs=[dict(split=s,index=i,label=i,pcm_sha256=f'{s}-{i}',augment=s=='train')
              for s in ('valid','train','valid','valid','valid','valid') for i in range(2)]
        return rows,logs

    def test_valid_ledger(self):
        rows,logs=self.fixture(); self.assertEqual(verify_reads(logs,rows,1),{'train':2,'valid':8})

    def test_bad_baseline(self):
        for key,value in (('split','test'),('index',1),('augment',True),('pcm_sha256','bad')):
            rows,logs=self.fixture(); logs[0][key]=value
            with self.subTest(key=key),self.assertRaises(ValueError): verify_reads(logs,rows,1)

    def test_missing_extra_and_test_reads(self):
        for mutation in ('missing','extra','test'):
            rows,logs=self.fixture()
            if mutation=='missing': logs.pop()
            elif mutation=='extra': logs.append(logs[-1])
            else: logs[2]['split']='test'
            with self.subTest(mutation=mutation),self.assertRaises(ValueError): verify_reads(logs,rows,1)


if __name__=='__main__': unittest.main(verbosity=2)
