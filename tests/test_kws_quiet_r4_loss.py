import unittest

import numpy as np
import torch

from scripts.research.train_kws_quiet_r3 import Crop
from scripts.research.train_kws_quiet_r4 import first_word_loss


class RawSequence(torch.nn.Module):
    def __init__(self, values):
        super().__init__()
        self.values = torch.nn.Parameter(torch.as_tensor(values,dtype=torch.float64))

    def forward(self, inputs, *, restore):
        assert restore
        return self.values.unsqueeze(0).expand(len(inputs),-1,-1)


class FirstWordLossTest(unittest.TestCase):
    def score(self, scores, deadline):
        n = scores.shape[1]
        model = RawSequence(scores)
        crop = Crop(0,0,n,0,True)
        losses = first_word_loss(model,[crop],{'features':np.zeros((1,40,n),np.int8)},
                                 {crop:(4,deadline,n)})
        return model, losses

    def test_wrong_after_first_correct_does_not_change_prefix(self):
        scores = np.zeros((12,8))
        scores[0,:] = 12
        scores[4,3:5] = 24
        scores[6,5:] = 40
        _, (prefix,deadline) = self.score(scores,5)
        self.assertEqual(prefix.item(),0.)
        self.assertEqual(deadline.item(),0.)
        scores[6,2] = 14
        model, (prefix,_) = self.score(scores,5)
        prefix.backward()
        self.assertGreater(model.values.grad[6,2].item(),0.)
        self.assertLess(model.values.grad[0,2].item(),0.)
        self.assertEqual(model.values.grad[6,5].item(),0.)

    def test_late_correct_does_not_satisfy_an_earlier_deadline(self):
        scores = np.zeros((12,10))
        scores[0,:] = 15
        scores[4,8:] = 24
        model,(prefix,deadline) = self.score(scores,6)
        self.assertEqual(prefix.item(),0.)
        self.assertGreater(deadline.item(),0.)
        deadline.backward()
        self.assertLess(model.values.grad[4,:6].sum().item(),0.)
        self.assertEqual(model.values.grad[4,6:].sum().item(),0.)
