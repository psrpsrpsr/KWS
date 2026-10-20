"""Synthetic artifact audit tests; no real corpus or model inference."""
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import numpy as np
from tools.kws_clean_dataset import file_sha
from scripts.audit_kws_teacher_holdout import audit


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='kws-holdout-audit-')
        self.addCleanup(self.temp.cleanup)
        base=Path(self.temp.name); self.run=base/'train'; self.out=base/'test'
        self.run.mkdir(); self.out.mkdir()
        rows=[dict(split='test',label=i,pcm_sha256=f'pcm-{i}',source_sha256=f'src-{i}') for i in range(12)]
        manifest=base/'manifest.json'; self.write(manifest,{'samples':rows})
        self.write(self.run/'report.json',{'provenance':{'manifest_path':str(manifest)}})
        (self.run/'best.pth').write_bytes(b'synthetic checkpoint identity, not a model')
        logits=np.eye(12,dtype=np.float32)
        np.save(self.out/'logits.npy',logits,allow_pickle=False)
        self.pred=[dict(index=i,label=i,pcm_sha256=r['pcm_sha256'],source_sha256=r['source_sha256'],
                        prediction=i,logits=logits[i].tolist()) for i,r in enumerate(rows)]
        self.write(self.out/'predictions.json',self.pred)
        freeze={'training_report_sha256':file_sha(self.run/'report.json'),
                'checkpoint_sha256':file_sha(self.run/'best.pth'),'manifest_sha256':file_sha(manifest),
                'evaluator_sha256':file_sha(ROOT/'scripts/evaluate_kws_teacher_holdout.py'),
                'metric_source_sha256':file_sha(ROOT/'tools/kws_teacher_evaluation.py')}
        self.write(self.run/'holdout_evaluation_claim.json',{'output':str(self.out),**freeze})
        self.report={'passed':True,'model_state_unchanged':True,'no_test_augmentation':True,'freeze':freeze,
                     'artifacts_sha256':{},'metrics':{'samples':12,'correct':12,'accuracy_percent':100.0,
                                                    'confusion_matrix':np.eye(12,dtype=int).tolist()}}
        self.save_report()

    @staticmethod
    def write(path,value): path.write_text(json.dumps(value),encoding='utf-8')

    def save_report(self):
        self.report['artifacts_sha256']={n:file_sha(self.out/n) for n in ('logits.npy','predictions.json')}
        self.write(self.out/'report.json',self.report)

    def test_valid_recount(self):
        result=audit(self.out,self.run)
        self.assertTrue(result['passed']); self.assertEqual(result['correct'],12)
        self.assertFalse(result['test_inference_rerun'])

    def test_artifact_drift(self):
        self.pred[0]['label']=1; self.write(self.out/'predictions.json',self.pred)
        with self.assertRaisesRegex(ValueError,'artifact drift'): audit(self.out,self.run)

    def test_identity_mismatch_even_with_updated_artifact_hash(self):
        self.pred[0]['pcm_sha256']='other'; self.write(self.out/'predictions.json',self.pred); self.save_report()
        with self.assertRaisesRegex(ValueError,'identity'): audit(self.out,self.run)

    def test_prediction_mismatch(self):
        self.pred[0]['prediction']=1; self.write(self.out/'predictions.json',self.pred); self.save_report()
        with self.assertRaisesRegex(ValueError,'prediction mismatch'): audit(self.out,self.run)

    def test_logits_mismatch(self):
        self.pred[0]['logits'][0]=2; self.write(self.out/'predictions.json',self.pred); self.save_report()
        with self.assertRaisesRegex(ValueError,'JSON/binary'): audit(self.out,self.run)

    def test_bad_report_confusion(self):
        self.report['metrics']['confusion_matrix'][0][0]=0; self.save_report()
        with self.assertRaisesRegex(ValueError,'confusion recount'): audit(self.out,self.run)

    def test_changed_checkpoint(self):
        (self.run/'best.pth').write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError,'teacher identity'): audit(self.out,self.run)

    def test_changed_claim(self):
        claim=copy.deepcopy(self.report['freeze']); claim['output']=str(self.run)
        self.write(self.run/'holdout_evaluation_claim.json',claim)
        with self.assertRaisesRegex(ValueError,'claim mismatch'): audit(self.out,self.run)


if __name__=='__main__': unittest.main(verbosity=2)
