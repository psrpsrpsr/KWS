"""Synthetic holdout scorer and read-ledger tests; never opens test audio."""
from pathlib import Path
import sys
import unittest
import copy

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import numpy as np
from tools.kws_clean_dataset import LABELS
from tools.kws_teacher_evaluation import summarize,wilson,verify_read_phases


class EvaluationTests(unittest.TestCase):
    def setUp(self):
        self.rows=[]
        for label in range(12):
            for index in range(2):
                self.rows.append(dict(split='test',label=label,pcm_sha256=f'{label}-{index}',
                    kind='noise_crop' if label==0 else 'speech',speaker=f'speaker-{index}',source_sha256=f'source-{index}'))
        self.logits=np.zeros((24,12),dtype=np.float32)
        for i,r in enumerate(self.rows): self.logits[i,r['label']]=3

    def test_perfect_confusion_and_counts(self):
        m=summarize(self.rows,self.logits,LABELS)
        self.assertEqual(m['correct'],24); self.assertEqual(m['balanced_accuracy_percent'],100)
        self.assertEqual(m['speech_only']['samples'],22); self.assertEqual(m['keyword_only']['samples'],20)
        self.assertEqual(m['silence_noise_source_count'],2)
        self.assertEqual(m['speech_only']['speaker_cluster_bootstrap95_percent'],[100,100])

    def test_known_error(self):
        self.logits[4]=0; self.logits[4,3]=4
        m=summarize(self.rows,self.logits,LABELS)
        self.assertEqual(m['correct'],23)
        self.assertEqual(m['confusion_matrix'][2][3],1)
        self.assertEqual(m['per_class']['down']['recall_percent'],50)

    def test_tie_selects_lowest_index(self):
        self.logits[2]=0
        m=summarize(self.rows,self.logits,LABELS)
        self.assertEqual(m['confusion_matrix'][1][0],1)

    def test_nonfinite_rejected(self):
        self.logits[0,0]=np.nan
        with self.assertRaises(ValueError): summarize(self.rows,self.logits,LABELS)

    def test_non_test_rejected(self):
        self.rows[0]['split']='train'
        with self.assertRaises(ValueError): summarize(self.rows,self.logits,LABELS)

    def test_duplicate_pcm_rejected(self):
        self.rows[0]['pcm_sha256']=self.rows[1]['pcm_sha256']
        with self.assertRaises(ValueError): summarize(self.rows,self.logits,LABELS)

    def test_missing_class_rejected(self):
        with self.assertRaises(ValueError): summarize(self.rows[:-2],self.logits[:-2],LABELS)

    def test_wilson(self):
        low,high=wilson(50,100)
        self.assertAlmostEqual(low,40.383153,places=5); self.assertAlmostEqual(high,59.616847,places=5)
        self.assertEqual(wilson(100,100)[1],100)
        self.assertAlmostEqual(wilson(0,100)[0],0)
        with self.assertRaises(ValueError): wilson(1,0)

    def test_bootstrap_reproducible(self):
        self.logits[2,2]=5
        a=summarize(self.rows,self.logits,LABELS)
        self.assertEqual(a,summarize(self.rows,self.logits,LABELS))

    def ledger(self):
        rows=[dict(split=s,label=i,pcm_sha256=f'{s}-{i}') for s in ('train','valid') for i in range(2)]
        logs=[dict(split=s,index=i,label=i,pcm_sha256=f'{s}-{i}',augment=s=='train')
              for s in ('train','valid','valid','valid','valid') for i in range(2)]
        return rows,logs

    def test_ledger_positive(self):
        rows,logs=self.ledger(); self.assertEqual(verify_read_phases(logs,rows,1),{'train':2,'valid':8})

    def test_ledger_identity_and_omission(self):
        for mutate in ('identity','test','duplicate','omit','augment'):
            rows,logs=self.ledger()
            if mutate=='identity': logs[0]['pcm_sha256']='wrong'
            elif mutate=='test': logs[0]['split']='test'
            elif mutate=='duplicate': logs[1]=copy.deepcopy(logs[0])
            elif mutate=='omit': logs.pop()
            else: logs[-1]['augment']=True
            with self.subTest(mutate=mutate),self.assertRaises(ValueError): verify_read_phases(logs,rows,1)


if __name__=='__main__': unittest.main(verbosity=2)
