"""Boundary checks for delayed integer readout."""
import unittest
import numpy as np
from scripts.research.readout_one_second import decode

class DelayedReadoutTest(unittest.TestCase):
    def events(self,scores,valid):
        return decode(scores,valid,np.arange(len(valid))/100,('delay',6,10))
    def test_hold_rearm_and_threshold(self):
        scores=np.zeros((85,12),np.int8);scores[:30,4]=6;scores[44:55,4]=6;scores[70:,4]=6
        self.assertEqual(self.events(scores,np.ones(85,bool)),[(9,4),(79,4)])
    def test_invalid_discards_pending(self):
        scores=np.zeros((22,12),np.int8);scores[:,7]=8
        valid=np.ones(22,bool);valid[8]=False
        self.assertEqual(self.events(scores,valid),[(18,7)])
    def test_all_classes_compete(self):
        scores=np.zeros((24,12),np.int8);scores[:,2]=6;scores[1:,1]=12
        self.assertEqual(self.events(scores,np.ones(24,bool)),[])
