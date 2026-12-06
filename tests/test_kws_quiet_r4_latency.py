import unittest

from scripts.research.evaluate_kws_quiet_r4 import latency


class WakeLatencyTest(unittest.TestCase):
    def test_miss_is_in_deadline_denominator_and_excluded_from_paired_latency(self):
        def rows(values):
            return [dict(id=str(i), wake=dict(correct_ms=t)) for i,t in enumerate(values)]
        measured = latency(rows([200.,400.,None,300.]),rows([300.,None,450.,200.]))
        self.assertEqual(measured['wakes'],4)
        self.assertEqual(measured['correct_by_ms'],{'300':2,'500':3})
        self.assertEqual(measured['shared_hits'],2)
        self.assertEqual(measured['median_paired_change_ms'],0.)
        self.assertEqual((measured['faster'], measured['slower']),(1,1))
