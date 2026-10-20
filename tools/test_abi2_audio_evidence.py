import hashlib
import unittest
from tools.abi2_audio_evidence import audio_evidence,self_evidence


class AudioEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.data=bytes([128,255,0,1,2,3,4,5,6,7,8,9])+bytes(4)
        self.samples=[dict(logits_sha256=hashlib.sha256(self.data[:12]).hexdigest(),
                           source_index=i,label=11,expected_prediction=11) for i in range(100)]
        self.log=(f"ABI2_AUDIO_SAMPLE index=0 split=0 bytes={self.data.hex()} start_to_checked_cycles=2000000 matched=1\n"
                  f"ABI2_AUDIO_SAMPLE index=1 split=1 bytes={self.data.hex()} start_to_checked_cycles=2000100 matched=2\n"
                  "ABI2_AUDIO_BATCH first=0 jobs=2 accepted=2 expected=2 actual=2 matched=2 R=1010 W=4 B=3 AR=65 AW=3 commits=1 publishes=1 macro=33334 pending=0\n"
                  "ABI2_BP_COMPLETION done=2\n")
    def parse(self,log=None): return audio_evidence(self.log if log is None else log,0,2,self.samples)
    def reject(self,old,new):
        with self.assertRaises(ValueError): self.parse(self.log.replace(old,new))
    def test_positive_signed_prediction(self): self.assertEqual(self.parse()["samples"][0]["prediction"],11)
    def test_classification_mismatch_not_rtl_failure(self):
        self.samples[0]["label"]=0
        self.assertFalse(self.parse()["samples"][0]["classification_correct"])
    def test_duplicate_sample(self):
        with self.assertRaises(ValueError): self.parse(self.log+self.log.splitlines()[0]+"\n")
    def test_missing_sample(self):
        with self.assertRaises(ValueError): self.parse(self.log.split("\n",1)[1])
    def test_unknown_output(self): self.reject("bytes=80","bytes=xx")
    def test_wrong_logits(self): self.reject("bytes=80","bytes=81")
    def test_padding(self): self.reject(self.data.hex(),(self.data[:-1]+b'\x01').hex())
    def test_order(self): self.reject("index=0","index=1")
    def test_layout(self): self.reject("split=1","split=0")
    def test_match_count(self): self.reject("cycles=2000100 matched=2","cycles=2000100 matched=1")
    def test_zero_latency(self): self.reject("cycles=2000000","cycles=0")
    def test_bound(self): self.reject("cycles=2000000","cycles=5000000")
    def test_dma_counts(self): self.reject("R=1010","R=1009")
    def test_pending(self): self.reject("pending=0","pending=1")
    def test_recommit(self): self.reject("commits=1","commits=2")
    def test_missing_done(self): self.reject("ABI2_BP_COMPLETION done=2\n","")
    def test_duplicate_done(self):
        with self.assertRaises(ValueError): self.parse(self.log+"ABI2_BP_COMPLETION done=2\n")
    def test_duplicate_summary(self):
        with self.assertRaises(ValueError): self.parse(self.log+self.log.splitlines()[2]+"\n")
    def test_negative_marker(self):
        text="ABI2_AUDIO_SELF jobs=2 matched=2 rejected=1 actual_first=1\n"
        self.assertTrue(self_evidence(text,2,"input"));self.assertFalse(self_evidence(text,2,None))
    def test_self_duplicate_marker(self):
        text="ABI2_AUDIO_SELF jobs=2 matched=2 rejected=0 actual_first=1\n"
        self.assertFalse(self_evidence(text+text,2,None))


if __name__=="__main__": unittest.main()
