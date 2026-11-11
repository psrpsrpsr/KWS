"""Research gate causality, hysteresis, and valid-only event semantics."""
import unittest
import numpy as np
from scripts.research.kws_silence_experiment import gate, events, make_stream


class QuietPolicyTests(unittest.TestCase):
    def test_gate_is_causal_with_identical_prefix(self):
        prefix=np.array([0,0,5,5,0,0,0,4,0,0,0],float)
        a=gate(np.r_[prefix,np.full(100,-100.)],3,1,hold=3,warm=2)
        b=gate(np.r_[prefix,np.full(100,100.)],3,1,hold=3,warm=2)
        np.testing.assert_array_equal(a[:len(prefix)],b[:len(prefix)])

    def test_hysteresis_and_same_frame_wake(self):
        a=gate(np.array([0,0,0,3,2.5,1,1,3.]),3,1,hold=2,warm=1)
        np.testing.assert_array_equal(a,[True,True,False,True,True,True,False,True])

    def test_sleep_never_reissues_cached_keyword(self):
        logits=np.zeros((12,200),np.int8);logits[4]=20
        valid=np.zeros(200,bool);valid[:4]=True;valid[100:104]=True
        result=dict(logits=logits,valid=valid)
        observed=events(result,np.arange(200)*.01)
        self.assertEqual(observed,[(.02,4),(1.02,4)])

    def test_stream_uses_one_continuous_pcm_timeline(self):
        a=np.full(16000,123,np.int16);b=np.full(16000,-456,np.int16)
        x,m=make_stream(a,b,np.ones(500,np.int16),0,('check',1.,0.,1.,False,False))
        i,j=int(m['start_a']*16000),int(m['start_b']*16000)
        np.testing.assert_array_equal(x[i:i+16000],a)
        np.testing.assert_array_equal(x[j:j+16000],b)
        self.assertFalse(x[i+16000:j].any())


if __name__=='__main__':
    unittest.main()
