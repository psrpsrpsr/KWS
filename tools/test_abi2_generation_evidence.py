"""Reject first-load credit in two-job generation-transition evidence."""
import importlib
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))


class GenerationEvidenceTest(unittest.TestCase):
    def setUp(self):
        from run_abi2_uvm_exception import CASES
        original = CASES.copy()
        try:
            self.check = importlib.import_module('run_abi2_uvm_coverage').generation_transition_evidence
        finally:
            CASES.clear()
            CASES.update(original)

    def test_exactly_one_observed_transition_for_each_context_and_relation(self):
        for context, kind in enumerate(('none', 'hard', 'flush')):
            for relation in range(4):
                target = 107 + 4 * context + relation
                with self.subTest(kind=kind, relation=relation):
                    self.assertTrue(self.check(f'ABI2_FC_HIT id={target} count=1\n', kind, relation))

    def test_initial_load_plus_transition_must_not_count_twice(self):
        self.assertFalse(self.check('ABI2_FC_HIT id=110 count=2\n', 'none', 3))

    def test_initial_both_changed_credit_is_rejected_for_model_only_transition(self):
        self.assertFalse(self.check('ABI2_FC_HIT id=110 count=1\nABI2_FC_HIT id=109 count=1\n', 'none', 2))

    def test_missing_or_wrong_context_is_rejected(self):
        self.assertFalse(self.check('', 'hard', 2))
        self.assertFalse(self.check('ABI2_FC_HIT id=109 count=1\n', 'hard', 2))

    def test_duplicate_transition_record_is_rejected(self):
        self.assertFalse(self.check('ABI2_FC_HIT id=109 count=1\nABI2_FC_HIT id=109 count=1\n', 'none', 2))


if __name__ == '__main__':
    unittest.main()
