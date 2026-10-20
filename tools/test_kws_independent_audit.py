import unittest
from pathlib import Path
import numpy as np
from kws_independent_audit import *

class AuditTests(unittest.TestCase):
    def test_pcm_padding(self):
        x=np.arange(100,dtype='<i2'); self.assertEqual(len(canonical(x)),16000)
        self.assertTrue(np.array_equal(canonical(x)[:100],x))
    def test_speaker(self):
        self.assertEqual(speaker(Path('abc012_nohash_3.wav')),'abc012')
        self.assertIsNone(speaker(Path('noise.wav')))
    def test_overlap(self):
        r={'source_sha256':'a','decoded_sha256':'b','pcm_sha256':'c','speaker':'d'}
        self.assertEqual(len(exact_reasons(r,{'a'},{'b'},{'c'},{'d'})),4)
        self.assertEqual(exact_reasons(r,set(),set(),set(),set()),[])
    def test_gain_shift(self):
        rng=np.random.default_rng(1); x=np.zeros(16000,dtype=np.int16)
        x[2000:14000]=rng.integers(-10000,10000,12000,dtype=np.int16)
        y=np.roll(x,300)//2
        self.assertGreater(shifted_correlation(x,y)[0],0.995)
        self.assertLess(shifted_correlation(x,rng.integers(-10000,10000,16000,dtype=np.int16))[0],0.1)
    def test_labels(self):
        self.assertEqual(list(LABELS.values()),list(range(12)))
        self.assertEqual(LABELS.get('cat',1),1)
    def test_historical_float_wav(self):
        import io
        import soundfile as sf
        buf=io.BytesIO(); sf.write(buf,np.array([0,0.5,-0.5],dtype=np.float32),16000,format='WAV',subtype='FLOAT')
        x,kind=reference_decode(buf.getvalue())
        self.assertEqual(kind,'FLOAT'); self.assertEqual(x.tolist(),[0,16384,-16384])
    def test_reference_pcm_and_float_same_waveform(self):
        import io
        import soundfile as sf
        x=np.array([-32768,-33,0,7,32767],dtype='<i2'); a=io.BytesIO(); b=io.BytesIO()
        sf.write(a,x,16000,format='WAV',subtype='PCM_16')
        sf.write(b,x.astype(np.float64)/32768,16000,format='WAV',subtype='FLOAT')
        self.assertEqual(digest(reference_decode(a.getvalue())[0]),digest(reference_decode(b.getvalue())[0]))
    def test_invalid_reference_rate(self):
        import io
        import soundfile as sf
        b=io.BytesIO(); sf.write(b,np.zeros(100,dtype=np.int16),8000,format='WAV',subtype='PCM_16')
        with self.assertRaises(ValueError): reference_decode(b.getvalue())

if __name__=='__main__': unittest.main()
