import unittest

from scripts.research.evaluate_kws_quiet_r5 import OFF, ON, compare


class WakeTransitionsTest(unittest.TestCase):
    def test_same_net_has_distinct_repaired_and_lost_cases(self):
        def row(i,label,pred):
            first = 'none' if pred is None else 'correct' if pred==label else 'wrong'
            return dict(id=str(i),targets=[],oov_body=[],wake=dict(label=label,speaker=str(i),
                        first=first,first_label=pred,wake_frame=42,
                        correct_ms=20. if first=='correct' else None))
        old = [row(1,ON,OFF),row(2,OFF,OFF),row(3,ON,None),row(4,2,2)]
        new = [row(1,ON,ON),row(2,OFF,ON),row(3,ON,ON),row(4,2,None)]
        stats = compare(old,new)
        self.assertEqual(stats['wake']['all']['net'],0)
        self.assertEqual(stats['wake']['on_off']['net'],1)
        self.assertEqual(stats['wake']['on_off']['repaired_wrong'],1)
        self.assertEqual(stats['wake']['on_off']['repaired_none'],1)
        self.assertEqual(stats['wake']['other']['lost_none'],1)
        self.assertEqual(stats['direct_on_off'],dict(before=1,after=1,swap_to_correct=1,correct_to_swap=1))
        self.assertEqual(len(stats['flips']),4)
