"""Fair-comparison gate boundaries, state counts and event window checks."""
import unittest

import numpy as np

from scripts.research.kws_silence_experiment import gate as original_gate
from tools.kws_silence_fair import activity_counts, gate_mask, one_window, relative_threshold, summarize


class FairPolicyTests(unittest.TestCase):
    def test_hold0_sleeps_on_first_low_and_wakes_on_same_frame(self):
        scores=np.array([0.,0.,3.,2.5,1.,3.])
        result=gate_mask(scores,hold=0,on=3,off=2,warm=1)
        np.testing.assert_array_equal(result,[True,False,True,True,False,True])

    def test_positive_holds_exactly_match_r1(self):
        rng=np.random.default_rng(1116)
        scores=rng.uniform(-128,-100,1000)
        scores[350:650]=-128
        for hold in (20,50,100):
            np.testing.assert_array_equal(gate_mask(scores,hold=hold),
                original_gate(scores,-119.4,2.,hold))

    def test_hysteresis_band_restarts_low_count_and_cannot_wake(self):
        scores=np.array([3.,1.,2.5,1.,1.,2.5,3.])
        np.testing.assert_array_equal(gate_mask(scores,hold=2,on=3,off=2,warm=0),
            [True,True,True,True,False,False,True])

    def test_gate_uses_only_prefix(self):
        prefix=np.array([1.,3.,1.,1.,2.5,3.,1.])
        for hold in (0,20,50,100):
            a=gate_mask(np.r_[prefix,np.ones(30)*100],hold=hold,on=3,off=2,warm=0)
            b=gate_mask(np.r_[prefix,np.ones(30)*-100],hold=hold,on=3,off=2,warm=0)
            np.testing.assert_array_equal(a[:len(prefix)],b[:len(prefix)])

    def test_relative_background_rule_is_frozen_and_prefix_only(self):
        a=np.r_[np.full(217,-127.),np.full(100,100.)]
        b=np.r_[np.full(217,-127.),np.full(100,-128.)]
        self.assertEqual(relative_threshold(a),-119.4)
        self.assertEqual(relative_threshold(a),relative_threshold(b))
        a[:217]=-100.
        self.assertEqual(relative_threshold(a),-100.)

    def test_counts_keep_wake_restore_and_sleep_separate(self):
        active=np.array([True,True,False,False,True,False])
        result=dict(active=active,processed_frames=3,strategy='template',template_restores=1)
        counts=activity_counts(result)
        self.assertEqual(counts['wake_count'],1)
        self.assertEqual(counts['reset_count'],0)
        self.assertEqual(counts['template_restores'],1)
        self.assertEqual(counts['sleep_durations_frames'],[2,1])
        result['strategy']='reset';result['template_restores']=0
        self.assertEqual(activity_counts(result)['reset_count'],1)

    def test_a_window_excludes_b_start_when_truncated(self):
        times=np.array([0.,.1,.2,.3])
        result=dict(valid=np.ones(4,bool))
        event_list=[(.2,3)]
        a=one_window(result,times,event_list,0.,.1,.2,2,end_exclusive=True)
        b=one_window(result,times,event_list,.2,.3,1.7,3)
        self.assertEqual(a['wrong_keyword_events'],0)
        self.assertEqual(a['valid_frames'],2)
        self.assertTrue(b['detected'])

    def test_tail_first_detection_is_distinct_from_during_clip(self):
        times=np.arange(0.,2.,.01)
        result=dict(valid=np.ones(len(times),bool))
        tail=one_window(result,times,[(1.2,2)],0.,1.,1.5,2)
        during=one_window(result,times,[(.8,2),(1.3,2)],0.,1.,1.5,2)
        self.assertTrue(tail['first_correct_is_tail'])
        self.assertAlmostEqual(tail['first_correct_relative_to_clip_end_seconds'],.2)
        self.assertFalse(during['first_correct_is_tail'])


if __name__=='__main__':
    unittest.main()
