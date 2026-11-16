"""Decision rules must not hide new failures behind gains or error cancellation."""
import unittest
from scripts.research.analyze_kws_silence_fair import quality_flags,parse_policy


class FairAnalysisTests(unittest.TestCase):
    def fixture(self):
        return dict(a=dict(baseline_detected_lost=0,wrong_keyword_events=2),
                    b=dict(baseline_detected_lost=0,wrong_keyword_events=3),
                    baseline_a_wrong=2,baseline_b_wrong=3,
                    positive_extra_a_wrong_events=0,positive_extra_b_wrong_events=0)

    def test_no_net_cancellation_of_added_miss(self):
        m=self.fixture();m['b']['baseline_detected_lost']=1
        m['b']['baseline_missed_gained']=10
        self.assertFalse(quality_flags(m)['aggregate_observed_pass'])

    def test_strict_casewise_rule_rejects_offsetting_wrong_events(self):
        m=self.fixture();m['positive_extra_a_wrong_events']=1
        r=quality_flags(m)
        self.assertTrue(r['aggregate_observed_pass'])
        self.assertFalse(r['strict_casewise_observed_pass'])

    def test_unchanged_outputs_pass_both_descriptive_rules(self):
        r=quality_flags(self.fixture())
        self.assertTrue(r['aggregate_observed_pass']);self.assertTrue(r['strict_casewise_observed_pass'])

    def test_multiword_branch_name_is_unambiguous(self):
        self.assertEqual(parse_policy('oracle_clip_hold20_template'),('oracle_clip',20,'template'))
        self.assertEqual(parse_policy('fe_relative_hold0_freeze'),('fe_relative',0,'freeze'))


if __name__=='__main__':unittest.main()
