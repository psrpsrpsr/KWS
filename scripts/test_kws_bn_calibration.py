from pathlib import Path
import sys
import unittest
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT))
import torch
from tools.kws_bn_calibration import recalibrate


class CalibrationTests(unittest.TestCase):
    def test_statistics_and_frozen_affine(self):
        model=torch.nn.BatchNorm2d(1); weight=model.weight.detach().clone()
        a=torch.arange(8,dtype=torch.float32).reshape(2,1,2,2); b=a+10
        report=recalibrate(model,[a,b])
        self.assertEqual(report['batches'],2)
        torch.testing.assert_close(model.running_mean,torch.tensor([8.5]))
        torch.testing.assert_close(model.running_var,torch.tensor([6.0]))
        self.assertTrue(torch.equal(model.weight,weight)); self.assertFalse(model.training)
        self.assertEqual(model.momentum,0.1)

    def test_dropout_off(self):
        model=torch.nn.Sequential(torch.nn.Dropout(1.0),torch.nn.BatchNorm2d(1))
        recalibrate(model,[torch.ones(2,1,2,2)*3])
        torch.testing.assert_close(model[1].running_mean,torch.tensor([3.0]))
        self.assertFalse(any(m.training for m in model.modules()))

    def test_no_bn_rejected(self):
        with self.assertRaises(ValueError): recalibrate(torch.nn.Identity(),[])

    def test_untracked_bn_rejected(self):
        with self.assertRaises(ValueError): recalibrate(torch.nn.BatchNorm2d(1,track_running_stats=False),[])

    def test_empty_rejected(self):
        m=torch.nn.BatchNorm2d(1)
        with self.assertRaises(ValueError): recalibrate(m,[])
        self.assertFalse(m.training); self.assertEqual(m.momentum,0.1)

    def test_nonfinite_rejected(self):
        with self.assertRaises(ValueError): recalibrate(torch.nn.BatchNorm2d(1),[torch.full((2,1,2,2),float('nan'))])


if __name__=='__main__': unittest.main(verbosity=2)
