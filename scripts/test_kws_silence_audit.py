import copy
import hashlib
from pathlib import Path
import sys
import unittest
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
from scripts.audit_kws_silence_diversity import audit_events


class EventTests(unittest.TestCase):
    def setUp(self):
        self.rows=[dict(split='train',label=0,index=i,pcm_sha256='a'*64) for i in range(4)]
        self.manifest={'noise_sources':[{'split':'train','sha256':'train0'},
             {'split':'valid','sha256':'valid0'},{'split':'train','sha256':'train1'}]}
        self.events=[dict(index=i,input_pcm_sha256='a'*64,output_pcm_sha256='a'*64,mode=mode)
                     for i,mode in enumerate(('original','train_crop','procedural','zero'))]
        self.events[1].update(target_rms=0.01,train_noise_index=1,train_noise_sha256='train1',offset=10)
        self.events[2].update(target_rms=0.02,psd_exponent=1.0)
        self.events[3]['output_pcm_sha256']=hashlib.sha256(bytes(32000)).hexdigest()

    def test_valid(self):
        self.assertEqual(audit_events(self.events,self.rows,self.manifest),dict(original=1,train_crop=1,procedural=1,zero=1))

    def test_wrong_source_rejected(self):
        self.events[1]['train_noise_sha256']='valid0'
        with self.assertRaisesRegex(ValueError,'non-train'): audit_events(self.events,self.rows,self.manifest)

    def test_bad_identity_and_count(self):
        with self.assertRaises(ValueError): audit_events(self.events[:-1],self.rows,self.manifest)
        self.events[0]['index']=1
        with self.assertRaises(ValueError): audit_events(self.events,self.rows,self.manifest)

    def test_bad_parameters(self):
        for i,k,v in ((1,'target_rms',1),(1,'offset',-1),(2,'psd_exponent',3),(2,'output_pcm_sha256','bad'),(0,'mode','bad')):
            changed=copy.deepcopy(self.events); changed[i][k]=v
            with self.subTest(key=k),self.assertRaises(ValueError): audit_events(changed,self.rows,self.manifest)

    def test_identity_and_zero_modes(self):
        for i in (0,3):
            changed=copy.deepcopy(self.events); changed[i]['output_pcm_sha256']='f'*64
            with self.subTest(i=i),self.assertRaises(ValueError): audit_events(changed,self.rows,self.manifest)


if __name__=='__main__': unittest.main(verbosity=2)
