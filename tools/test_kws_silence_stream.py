"""Numerical checks for the software-only silence-gating research executor."""
from pathlib import Path
import unittest

import numpy as np
import torch

from tools.kws_silence_stream import ROOT, SilenceStreamEvaluator
from tools.kws_stream_reference import PackedStream


class SilenceStreamTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        torch.set_num_threads(2)
        cls.engine = SilenceStreamEvaluator()

    def compare_packed(self, x, active, strategy, template=None):
        actual = self.engine.evaluate(x, active, strategy=strategy, template_feature=template)
        packed = PackedStream(self.engine.image_bytes, self.engine.manifest_bytes, self.engine.schedule)
        packed.start()
        expected = np.zeros_like(actual['logits'])
        valid = np.zeros_like(actual['valid'])
        previous_active = True
        for wall in range(x.shape[1]):
            enabled = strategy == 'baseline' or bool(active[wall])
            if not enabled:
                previous_active = False
                continue
            if not previous_active and strategy in ('reset', 'template'):
                packed.stop(); packed.start()
                if strategy == 'template':
                    for _ in range(self.engine.context+1):
                        packed.push(template)
            previous_active = True
            frame = packed.push(x[:, wall])
            if frame.decision_valid:
                expected[:, wall] = frame.logits
                valid[wall] = True
        packed.stop()
        np.testing.assert_array_equal(actual['valid'], valid)
        np.testing.assert_array_equal(actual['logits'], expected)
        self.assertEqual(actual['processed_frames'], x.shape[1] if strategy=='baseline' else int(active.sum()))
        return actual

    def test_real_frozen_fixture_matches_image(self):
        source = ROOT/'build/kws_v3/stream_r1/fixture/session0_input.bin'
        x = np.frombuffer(source.read_bytes(), np.int8).reshape(-1,40).T[:, :246].copy()
        self.assertEqual(x.shape, (40,246))
        actual = self.compare_packed(x, np.ones(246,bool), 'baseline')
        self.assertFalse(actual['valid'][:100].any())
        self.assertTrue(actual['valid'][100:].all())
        self.assertTrue(actual['startup'][215])
        self.assertFalse(actual['startup'][216])

    def test_zero_input_is_valid_numeric_case_not_assumed_silent_state(self):
        self.compare_packed(np.zeros((40,217),np.int8), np.ones(217,bool), 'baseline')

    def test_rail_input_freeze_and_template_recovery(self):
        rng=np.random.default_rng(1122)
        x=np.where(rng.integers(0,2,(40,237)),127,-128).astype(np.int8)
        active=np.ones(237,bool);active[105:130]=False
        self.compare_packed(x,active,'freeze')
        self.compare_packed(x,active,'template',np.full(40,-80,np.int8))

    def test_sleep_does_not_republish_a_cached_keyword(self):
        x=np.zeros((40,260),np.int8)
        active=np.ones(260,bool);active[140:170]=False
        result=self.engine.evaluate(x,active,strategy='freeze')
        self.assertFalse(result['valid'][140:170].any())
        self.assertFalse(result['logits'][:,140:170].any())
        self.assertEqual(result['nn_frame'][170],140)
        result=self.engine.evaluate(x,np.zeros(260,bool),strategy='freeze')
        self.assertFalse(result['valid'].any())

    def test_legal_reset_restarts_the_classifier_window(self):
        x=np.zeros((40,260),np.int8)
        active=np.ones(260,bool);active[140:170]=False
        result=self.compare_packed(x,active,'reset')
        self.assertFalse(result['valid'][170:].any())
        self.assertEqual(result['nn_frame'][170],0)


if __name__=='__main__':
    unittest.main()
