from pathlib import Path
import sys
import unittest
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_clean_training import TrainingData
from tools.kws_silence_training import SilenceTrainingData,silence_waveform


class SilenceTests(unittest.TestCase):
    def setUp(self):
        torch.set_num_threads(2)
        self.x=torch.arange(16000).float().remainder(101).reshape(1,16000)/32768
        self.noise=[torch.sin(torch.arange(18000).float()/7),torch.cos(torch.arange(19000).float()/13)]

    def test_all_modes_finite_pcm(self):
        for mode in ('original','train_crop','procedural','zero'):
            y,e=silence_waveform(self.x,self.noise,torch.Generator().manual_seed(8),force_mode=mode)
            self.assertEqual(y.shape,self.x.shape); self.assertTrue(torch.isfinite(y).all())
            self.assertTrue(torch.equal(y*32768,(y*32768).round()))
            self.assertGreaterEqual(float(y.min()),-1); self.assertLess(float(y.max()),1)
            self.assertEqual(e['mode'],mode); self.assertEqual(len(e['output_pcm_sha256']),64)
            if mode=='original': self.assertTrue(torch.equal(y,self.x))
            if mode=='zero': self.assertEqual(float(y.abs().sum()),0)

    def test_rng_is_private_and_reproducible(self):
        global_before=torch.get_rng_state(); a=torch.Generator().manual_seed(42); b=torch.Generator().manual_seed(42)
        modes=set()
        for _ in range(100):
            ya,ea=silence_waveform(self.x,self.noise,a); yb,eb=silence_waveform(self.x,self.noise,b)
            self.assertTrue(torch.equal(ya,yb)); self.assertEqual(ea,eb); modes.add(ea['mode'])
        self.assertEqual(modes,{'original','train_crop','procedural','zero'})
        self.assertTrue(torch.equal(global_before,torch.get_rng_state()))

    def test_speech_augmentation_unchanged(self):
        old=TrainingData.__new__(TrainingData); new=SilenceTrainingData.__new__(SilenceTrainingData)
        old.noise=new.noise=self.noise
        for label in range(1,12):
            torch.manual_seed(label); a=old.augment(self.x,label); state=torch.get_rng_state()
            torch.manual_seed(label); b=new.augment(self.x,label)
            self.assertTrue(torch.equal(a,b)); self.assertTrue(torch.equal(state,torch.get_rng_state()))

    def test_reject_validation_augmentation(self):
        obj=SilenceTrainingData.__new__(SilenceTrainingData)
        obj.reads=[{'split':'valid','label':0,'augment':True}]
        with self.assertRaises(ValueError): obj.augment(self.x,0)

    def test_crop_only_supplied_noise(self):
        _,e=silence_waveform(self.x,self.noise,torch.Generator().manual_seed(2),force_mode='train_crop')
        self.assertIn(e['train_noise_index'],(0,1))
        self.assertLessEqual(e['offset']+16000,len(self.noise[e['train_noise_index']]))

    def test_invalid_inputs(self):
        for mode,noise in (('bad',self.noise),('train_crop',[])):
            with self.assertRaises(ValueError): silence_waveform(self.x,noise,torch.Generator(),force_mode=mode)
        with self.assertRaises(ValueError): silence_waveform(self.x[:,:100],self.noise,torch.Generator())


if __name__=='__main__': unittest.main(verbosity=2)
