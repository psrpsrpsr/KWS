"""Fault injection for full-epoch evidence accounting, without real speech."""
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
from scripts.audit_kws_teacher_pilot import audit, audit_checkpoints
from tools.kws_clean_dataset import file_sha


class PilotAuditTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(dir=ROOT/'build'); self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        samples=[dict(split=s,label=k,pcm_sha256=f'{s}-{k}') for s in ('train','valid') for k in range(12)]
        manifest=self.root/'manifest.json'; manifest.write_text(json.dumps({'samples':samples}))
        conf=[[int(i==j) for j in range(12)] for i in range(12)]
        h={'train':{'examples':12,'steps':3,'batch_losses':[1.,2.,3.],'gradient_abs_max':1.},
           'valid':{'samples':12,'correct':12,'confusion':conf,'loss':0.1}}
        self.report={'passed':True,'mode':'train','model_qualified':False,
            'provenance':{'manifest_path':str(manifest),'manifest_sha256':file_sha(manifest),
                'source_sha256':{},'initialization':'random_from_scratch','parent_checkpoint_sha256':None,
                'legacy_weights_loaded':False,'augmentation':True,'epochs':2,'batch_size':5},
            'history':[dict(epoch=i+1,**copy.deepcopy(h)) for i in range(2)],
            'audio_reads':{'train':24,'valid':60,'test':0},'optimizer_steps':6,
            'checkpoint_replay_exact':True,'elapsed_seconds':1.,'migration_max_abs_error':0.}
        self.logs=[]
        for split in ('train','valid','train','valid','valid','valid','valid'):
            self.logs.extend(dict(split=split,index=k,label=k,pcm_sha256=f'{split}-{k}',augment=split=='train') for k in range(12))

    def save(self):
        p=self.root/'read_audit.json'; p.write_text(json.dumps(self.logs))
        self.report['artifacts_sha256']={'read_audit.json':file_sha(p)}
        (self.root/'report.json').write_text(json.dumps(self.report))

    def test_valid_accounting(self):
        self.save(); self.assertTrue(audit(self.root)['passed'])

    def test_duplicate_replaces_missing_sample(self):
        self.logs[1]=copy.deepcopy(self.logs[0]); self.save()
        with self.assertRaisesRegex(ValueError,'missing/duplicate'): audit(self.root)

    def test_unexpected_test_read(self):
        self.logs[0]['split']='test'; self.save()
        with self.assertRaisesRegex(ValueError,'test audio'): audit(self.root)

    def test_eval_augmentation(self):
        self.logs[12]['augment']=True; self.save()
        with self.assertRaisesRegex(ValueError,'augmentation'): audit(self.root)

    def test_wrong_confusion(self):
        self.report['history'][0]['valid']['confusion'][0][0]=2; self.save()
        with self.assertRaisesRegex(ValueError,'confusion'): audit(self.root)

    def test_missing_last_batch(self):
        self.report['history'][0]['train']['steps']=2; self.save()
        with self.assertRaisesRegex(ValueError,'epoch accounting'): audit(self.root)

    def test_missing_epoch(self):
        self.report['history'].pop(); self.save()
        with self.assertRaisesRegex(ValueError,'missing epoch'): audit(self.root)

    def test_artifact_drift(self):
        self.save(); (self.root/'read_audit.json').write_text('[]')
        with self.assertRaisesRegex(ValueError,'artifact drift'): audit(self.root)

    def checkpoints(self):
        import torch
        from tools.kws_clean_training import state_hash
        model=torch.nn.Linear(2,2)
        self.report['final_state_sha256']=state_hash(model)
        self.report['best_state_sha256']=state_hash(model)
        ckpt={'model_state_dict':model.state_dict(),'provenance':self.report['provenance'],
              'epoch':2,'optimizer_state_dict':{'state':{0:{'step':torch.tensor(6)}}}}
        torch.save(ckpt,self.root/'last.pth')
        torch.save({**ckpt,'epoch':1,'valid_metrics':self.report['history'][0]['valid']},self.root/'best.pth')
        return ckpt

    def test_checkpoint_positive(self):
        self.checkpoints()
        self.assertEqual(audit_checkpoints(self.root,self.report)['best_epoch'],1)

    def test_optimizer_step_forged(self):
        import torch
        ckpt=self.checkpoints(); ckpt['optimizer_state_dict']['state'][0]['step']=torch.tensor(5)
        torch.save(ckpt,self.root/'last.pth')
        with self.assertRaisesRegex(ValueError,'optimizer saved step'): audit_checkpoints(self.root,self.report)

    def test_tensor_state_forged(self):
        import torch
        ckpt=self.checkpoints(); ckpt['model_state_dict']['weight'].add_(1)
        torch.save(ckpt,self.root/'last.pth')
        with self.assertRaisesRegex(ValueError,'tensor state hash'): audit_checkpoints(self.root,self.report)

    def test_best_tie_rule_forged(self):
        import torch
        ckpt=self.checkpoints(); ckpt['valid_metrics']=self.report['history'][0]['valid']
        torch.save(ckpt,self.root/'best.pth')
        with self.assertRaisesRegex(ValueError,'best selection'): audit_checkpoints(self.root,self.report)


if __name__=='__main__': unittest.main(verbosity=2)
