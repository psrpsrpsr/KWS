"""Deployment forward parity and effective training updates."""
from __future__ import annotations

import unittest

import numpy as np
import torch

from scripts.research.kws_silence_fe import extract
from tools.kws_quiet_finetune_model import QuietFineTuneModel
from tools.kws_silence_stream import SilenceStreamEvaluator


class QuietFineTuneModelTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        torch.set_num_threads(2)
        cls.oracle = SilenceStreamEvaluator()
        cls.quiet = extract(np.zeros(1600, np.int16))['features'][:, 0]

    def test_unchanged_model_matches_all_69_deployed_boundaries(self):
        model = QuietFineTuneModel()
        rng = np.random.default_rng(217)
        data = rng.integers(-128, 128, size=(2, 40, 250), dtype=np.int8)
        data[0, :, :model.prefill_frames] = self.quiet[:, None]
        with torch.no_grad():
            logits, values = model(torch.from_numpy(data), capture=True)
            pool_codes = model.classifier_input(torch.from_numpy(data))
            np.testing.assert_array_equal(pool_codes.numpy(), values['classifier_pool'][:, :, 0, :].numpy())
            np.testing.assert_array_equal(model.classify(pool_codes.to(torch.int8)).numpy(), logits.numpy())
        for batch, features in enumerate(data):
            expected_logits, expected_values = self.oracle.sequence(features, capture=True)
            np.testing.assert_array_equal(logits[batch].numpy(), expected_logits)
            self.assertEqual(len(expected_values), 69)
            for name, expected in expected_values.items():
                np.testing.assert_array_equal(values[name][batch:batch+1].numpy(), expected, err_msg=name)
        for node, actual in model.tensor_overrides().items():
            np.testing.assert_array_equal(actual, self.oracle.arrays[node])

    def test_effective_quantized_bias_change_is_trainable_and_exported(self):
        model = QuietFineTuneModel(train_nodes=('logits',))
        baseline = model.tensor_overrides()
        features = torch.from_numpy(np.broadcast_to(self.quiet[None, :, None], (1, 40, 221)).copy())
        optimizer = torch.optim.SGD(model.parameters(), lr=0.75)
        # Suppressing one competing class should move its post-RNE code.
        with torch.no_grad():
            logits = model(features)
            eligible = torch.nonzero((logits[0, :, -1] > -124) & (logits[0, :, -1] < 124)).flatten()
            self.assertGreater(len(eligible), 0)
            cls = int(eligible[0])
        target = model(features)[0, cls, -1]
        target.backward()
        self.assertTrue(all(p.grad is not None and torch.isfinite(p.grad).all() for p in model.parameters()))
        optimizer.step()
        overrides = model.tensor_overrides()
        key = 'graph.nodes.68.spec.bias'
        self.assertEqual(overrides[key].dtype, np.dtype('<i4'))
        self.assertLess(int(overrides[key][cls]), int(baseline[key][cls]))
        self.assertLess(model(features)[0, cls, -1].item(), target.item())

    def test_learned_quiet_prefix_is_bounded_exact_and_differentiable(self):
        model = QuietFineTuneModel(quiet_feature=self.quiet, learn_quiet=True)
        rng = np.random.default_rng(217)
        live = rng.integers(-128, 128, size=(1, 40, 27), dtype=np.int8)
        with torch.no_grad():
            model.quiet_delta[:3] = torch.tensor([32.5, -9.0, 1.5], dtype=torch.float64)
        quiet = model.quiet_template_codes()
        self.assertEqual(quiet.dtype, np.dtype(np.int8))
        np.testing.assert_array_equal(quiet[:3], [-95, -128, -126])
        prefix = np.broadcast_to(quiet[:, None], (40, model.prefill_frames))
        expected, _ = self.oracle.sequence(np.concatenate((prefix, live[0]), axis=1))
        logits = model(torch.from_numpy(live), restore=True)
        self.assertEqual(logits.shape, (1, 12, live.shape[-1]))
        np.testing.assert_array_equal(logits[0].detach().numpy(), expected[:, -live.shape[-1]:])
        logits.square().mean().backward()
        self.assertTrue(torch.isfinite(model.quiet_delta.grad).all())
        self.assertGreater(torch.count_nonzero(model.quiet_delta.grad).item(), 0)
        for param in model.layers[-3].parameters():
            self.assertTrue(torch.isfinite(param.grad).all())
            self.assertGreater(torch.count_nonzero(param.grad).item(), 0)


if __name__ == '__main__':
    unittest.main()
