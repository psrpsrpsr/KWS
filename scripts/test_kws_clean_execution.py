"""Negative/small boundary tests for the new training and FE execution layer."""
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_training import TrainingData, balanced_indices, seed_all
from tools.kws_fe_executor import Command, execute, multiply32
from scripts.train_kws_clean import parser


class FakeDataset:
    def __init__(self): self.rows=[{'label':i//2,'pcm_sha256':str(i)} for i in range(24)]
    def __getitem__(self,i): return torch.full((1,16000),0.25),self.rows[i]['label']


class TrainingTests(unittest.TestCase):
    def setUp(self):
        self.data=TrainingData.__new__(TrainingData)
        self.data.train=FakeDataset(); self.data.valid=FakeDataset()
        self.data.reads=[]; self.data.noise=[torch.ones(16001),torch.ones(16001)*-0.5]

    def test_no_test_or_valid_augmentation(self):
        for split,aug in (('test',False),('valid',True),('bad',False)):
            with self.assertRaises(ValueError): self.data.batch(split,[0],augment=aug)
        self.assertFalse(self.data.reads)

    def test_validation_deterministic_no_rng_consumption(self):
        seed_all(240925); state=torch.get_rng_state().clone()
        a,la=self.data.batch('valid',[0,2]); b,lb=self.data.batch('valid',[0,2])
        self.assertTrue(torch.equal(a,b) and torch.equal(la,lb))
        self.assertTrue(torch.equal(state,torch.get_rng_state()))

    def test_train_augmentation_replay_and_pcm_grid(self):
        seed_all(4); a,labels=self.data.batch('train',[2,4,6],augment=True)
        seed_all(4); b,_=self.data.batch('train',[2,4,6],augment=True)
        self.assertTrue(torch.equal(a,b))
        self.assertTrue(torch.equal(a*32768,torch.round(a*32768)))
        self.assertGreaterEqual(float(a.min()),-1.0); self.assertLess(float(a.max()),1.0)
        self.assertEqual(labels.tolist(),[1,2,3])

    def test_silence_not_replaced(self):
        x=torch.arange(16000).float()[None,:]/32768
        self.assertTrue(torch.equal(self.data.augment(x,0),x))

    def test_balanced_smoke(self):
        ids=balanced_indices(self.data.train)
        self.assertEqual(ids,list(range(24)))
        with self.assertRaises(ValueError): balanced_indices(self.data.train,3)

    def test_legacy_weight_cli_options_rejected(self):
        for option in ('--resume','--checkpoint','--teacher','--test-root'):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                parser().parse_args(['--manifest','x','--manifest-sha256','0',option,'legacy.pth'])

    def test_bad_manifest_pin_fails_before_asset_read(self):
        with tempfile.TemporaryDirectory(dir=ROOT/'build') as td:
            p=Path(td)/'manifest.json'; p.write_text('{}',encoding='utf-8')
            with patch('tools.kws_clean_training.canonical_pcm',side_effect=AssertionError('asset read')):
                with self.assertRaises(ValueError): TrainingData(p,'bad')

    def test_duplicate_noise_owner_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT/'build') as td:
            p=Path(td)/'manifest.json'
            p.write_text(json.dumps({'noise_sources':[{'sha256':'same','path':'x','split':'train'}]*6}),encoding='utf-8')
            with patch('tools.kws_clean_training.ManifestDataset',return_value=FakeDataset()):
                with self.assertRaises(ValueError): TrainingData(p,'unused')


class ArithmeticTests(unittest.TestCase):
    def command(self,kind,args): return execute(Command((1,0,1,0,0),kind,args))[0]

    def test_complex_mac_round_once(self):
        self.assertEqual(self.command('butterfly',(0,0,1,1,16384,16384)),(0,1,0,-1))

    def test_twiddle_positive_one_is_not_identity(self):
        self.assertEqual(self.command('butterfly',(0,0,32768,0,32767,0)),(32767,0,-32767,0))

    def test_saturation(self):
        self.assertEqual(self.command('butterfly',((1 << 31)-1,0,(1 << 31)-1,0,32767,0))[0],(1 << 31)-1)
        self.assertEqual(self.command('requant',(-3,1,1)),(-2,))
        self.assertEqual(self.command('requant',(1000,1,0)),(127,))

    def test_limb_recombination(self):
        power=(1 << 40)+123
        self.assertEqual(self.command('mel',(power,32767,9)),(power*32767+9,))

    def test_overflow_rejected(self):
        for a,b,unsigned in ((1 << 31,1,False),(-1,1,True),(1 << 32,1,True)):
            with self.assertRaises(OverflowError): multiply32(a,b,unsigned)
        with self.assertRaises(OverflowError): self.command('power',(-(1 << 31),-(1 << 31)))
        with self.assertRaises(OverflowError): self.command('mel',((1 << 62),2,0))
        with self.assertRaises(ValueError): self.command('unknown',())


if __name__=='__main__': unittest.main(verbosity=2)
