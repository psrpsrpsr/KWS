"""Packed stream execution, boundaries and sessions, checked against full graph."""
from __future__ import annotations

import copy
import unittest
import numpy as np

from tools.compile_kws_stream_schedule import compile_schedule
from tools.kws_stream_common import DEFAULT_IMAGE, DEFAULT_MANIFEST, StreamError, seal_schedule
from tools.kws_stream_fixture import golden_features, compare_continuous
from tools.kws_stream_reference import PackedStream, execute_stream


class PackedStreamTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.schedule = compile_schedule()
        cls.image, cls.manifest = DEFAULT_IMAGE.read_bytes(), DEFAULT_MANIFEST.read_bytes()
        cls.features, _ = golden_features(frames=217)
        cls.machine = PackedStream(cls.image, cls.manifest, cls.schedule)
        cls.results, cls.terminal = execute_stream(cls.machine, cls.features, capture=True)

    def make_machine(self, schedule=None):
        return PackedStream(self.image, self.manifest, schedule or self.schedule)

    def test_all_columns_prelut_gap_and_logits_match_continuous_graph(self):
        report = compare_continuous(self.schedule, self.features, self.results)
        self.assertEqual(report["status"], "PASS")
        self.assertEqual(report["differences"], 0)
        self.assertEqual(report["decisions"], 59)
        self.assertGreater(report["pre_lut_values"], 10000)

    def test_first_output_and_startup_boundaries(self):
        self.assertFalse(any(r.decision_valid for r in self.results[:158]))
        first = self.results[158]
        self.assertEqual((first.window_start, first.window_end), (0,100))
        self.assertEqual(self.results[57].projection_frame, -1)
        self.assertIsNone(self.results[57].projection)
        self.assertIsNotNone(self.results[58].projection)
        self.assertNotIn(67, self.results[57].columns)
        self.assertIn(67, self.results[58].columns)
        self.assertNotIn(68, self.results[58].columns)
        self.assertEqual(sum(67 in r.columns for r in self.results), 159)
        self.assertTrue(self.results[215].startup_context)
        self.assertFalse(self.results[216].startup_context)
        self.assertEqual(self.terminal["decisions"], 59)

    def test_drop_tail_does_not_invent_future_frames(self):
        self.assertEqual(self.terminal["committed_frames"], 217)
        self.assertFalse(self.machine.active)
        self.assertEqual(self.results[-1].window_end, 158)
        with self.assertRaisesRegex(StreamError, "active session"):
            self.machine.push(np.zeros(40, np.int8))

    def test_decimation_only_skips_classifier_not_gap_updates(self):
        schedule = copy.deepcopy(self.schedule)
        schedule["model"]["decision_period"] = 5
        schedule = seal_schedule(schedule)
        machine = self.make_machine(schedule)
        results, _ = execute_stream(machine, self.features[:, :164], capture=True)
        self.assertEqual([r.input_frame for r in results if r.decision_valid], [158,163])
        for actual, every_hop in zip(results, self.results):
            if actual.gap_sum is not None:
                np.testing.assert_array_equal(actual.gap_sum, every_hop.gap_sum)
                np.testing.assert_array_equal(actual.columns[67], every_hop.columns[67])
            if actual.logits is not None:
                np.testing.assert_array_equal(actual.logits, every_hop.logits)

    def test_abort_requires_new_session_and_reinitializes_state_without_sram_clear(self):
        machine = self.make_machine()
        machine.storage.fill(-77)
        machine.start(9)
        with self.assertRaisesRegex(StreamError, "active session"):
            machine.start(10)
        for frame in range(12):
            machine.push(np.full(40, 127, np.int8))
        snapshot = machine.storage.copy()
        self.assertEqual(machine.abort()["status"], "ABORTED")
        with self.assertRaisesRegex(StreamError, "active session"):
            machine.push(self.features[:,0])
        machine.start(10)
        np.testing.assert_array_equal(machine.storage, snapshot)
        self.assertEqual(machine.n, 0)
        self.assertFalse(machine.sum.any())
        for n in range(159):
            result = machine.push(self.features[:,n], frame_id=n)
        np.testing.assert_array_equal(result.logits, self.results[158].logits)

    def test_external_input_rejection_does_not_advance_or_poison_session(self):
        machine = self.make_machine()
        machine.start()
        with self.assertRaisesRegex(StreamError, "frame ID"):
            machine.push(np.zeros(40,np.int8), frame_id=1)
        with self.assertRaisesRegex(StreamError, "int8"):
            machine.push(np.zeros(40,np.int16))
        self.assertEqual(machine.n, 0)
        self.assertTrue(machine.active)
        machine.push(np.zeros(40,np.int8), frame_id=0)
        self.assertEqual(machine.n, 1)

    def test_internal_failure_invalidates_session_without_fake_rollback(self):
        machine = self.make_machine()
        machine.start()
        original = machine._put
        def fail_after_write(tid,q,value):
            original(tid,q,value)
            raise StreamError("injected write fault")
        machine._put = fail_after_write
        with self.assertRaisesRegex(StreamError, "injected"):
            machine.push(np.full(40,3,np.int8))
        self.assertEqual(machine.n, 0)
        self.assertFalse(machine.active)


if __name__ == "__main__":
    unittest.main()
