"""Regression cases for signed frame scoring, OOV bounds and masked output."""
import unittest

import numpy as np

from scripts.research.evaluate_kws_quiet_r3 import measure, paired, summarize


class FrameMetricsTest(unittest.TestCase):
    def test_sleep_and_rejects_precede_tied_wrong_keyword_then_correct(self):
        times = np.arange(200)/100
        mask = np.ones(200,bool)
        mask[76:103] = False
        scores = np.zeros((12,200),np.int8)
        scores[0] = 1
        scores[2,100] = 120  # Invalid while asleep; cannot be a detection.
        scores[1,103:106] = 8
        scores[[3,5],106] = 12
        scores[5,107] = 12
        row = dict(kind='keywords',id='mixed',a_label=1,b_label=5,
                   a_start_seconds=.1,a_end_seconds=.6,b_start_seconds=1.,b_end_seconds=1.5,
                   a_active_start_seconds=.2,a_active_end_seconds=.4,b_speaker='s1')
        data = dict(logits=scores,valid=mask)
        r = measure(row,times,data,mask)
        self.assertEqual(len(r['targets']),1)
        self.assertEqual(r['oov_body'][0]['valid_frames'],20)
        self.assertEqual(r['wake']['first'],'wrong')
        self.assertEqual(r['wake']['first_label'],3)
        self.assertTrue(r['wake']['first_tied'])
        self.assertEqual(r['wake']['raw_label'],1)
        self.assertEqual(r['wake']['strict_first'],'correct')
        self.assertEqual(r['wake']['correct_ms'],40.)
        self.assertEqual(r['historical_wake'],'none')
        self.assertEqual(summarize([r])['targets']['missed'],0)

    def test_no_output_counts_as_target_miss_without_affecting_oov_ratio(self):
        row = dict(kind='keywords',id='unwoken',a_label=2,b_label=5,
                   a_start_seconds=0.,a_end_seconds=.5,b_start_seconds=1.,b_end_seconds=1.5)
        times = np.arange(200)/100
        mask = np.zeros(200,bool)
        r = measure(row,times,dict(logits=np.zeros((12,200),np.int8),valid=mask),mask)
        m = summarize([r])
        self.assertEqual(m['targets']['missed'],2)
        self.assertEqual(m['targets']['b_no_active_in_clip'],1)
        self.assertEqual(m['wake']['cases'],0)
        self.assertEqual(m['oov_body']['valid_frames'],0)
        self.assertEqual(paired([r],[r])['target_hit'],dict(lost=0,gained=0))


if __name__ == '__main__':
    unittest.main()
