"""Lightweight abstract protocol tests; not FE RTL or numerical validation."""

import argparse
from collections import Counter
import hashlib
from itertools import permutations
import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.kws_fe_stream_commit import (CoreResult, Event, PcmLane, ReadBeat, Result,
                                        SampleResponse, Status, StreamCommitModel)

SCENARIOS = Counter()


def row(name):
    SCENARIOS[name] += 1


def fresh(core=True, epoch=7):
    model = StreamCommitModel()
    model.step(Event(start=True, epoch=epoch))
    if core:
        model.step(Event(core_offer=True))
        model.step(Event(core_start=True))
    return model


def open_read(model):
    model.step(Event(offer_ar=True))
    model.step(Event(accepted_ar=True))


def close_read(model):
    model.step(Event(r_beat=ReadBeat(last=True, expected_last=True)))


def core_error(epoch=7):
    return CoreResult(Status.ERROR, epoch)


def offer_final_pcm(model):
    # All preceding counts/order are caller-certified, not simulated here.
    model.step(Event(pcm_offer=PcmLane(15999, 0x4321)))


def verify_dma(model):
    offer_final_pcm(model)
    model.step(Event(pcm_accept=True, last_pcm_lane=True))


class CommitTests(unittest.TestCase):
    def rejected(self, model, event, reason=None):
        before = model.state
        with self.assertRaisesRegex(ValueError, reason or ".+"):
            model.step(event)
        self.assertEqual(model.state, before, "rejected group must be atomic")

    def test_service_fault_before_core_start_keeps_dma_alive(self):
        row("service_fault_before_core")
        m = fresh(core=False)
        m.step(Event(service_fault=True))
        self.assertTrue(m.state.service_fault)
        self.assertFalse(m.state.core_terminal_seen)
        self.assertFalse(m.done_valid)
        self.assertTrue(m.discard_pcm)
        self.assertFalse(m.ar_requires_ring_credit)
        self.assertTrue(m.dma_may_issue)
        self.assertFalse(m.core_abort)  # No offered/accepted core to drain.
        self.rejected(m, Event(core_offer=True), "cannot offer a new core command")
        self.rejected(m, Event(core_drained=True), "core already drained or never started")
        open_read(m)
        close_read(m)
        verify_dma(m)
        self.assertFalse(m.done_valid)
        m.step()
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))
        m.step(Event(report_ack=True))
        self.assertTrue(m.start_ready)
        m.step(Event(start=True, epoch=7))
        self.assertFalse(m.state.service_fault)
        self.assertFalse(m.discard_pcm)

    def test_service_fault_cannot_withdraw_offered_core_or_fake_terminal(self):
        for coincident_accept in (False, True):
            with self.subTest(coincident_accept=coincident_accept):
                row("service_fault_core_offer")
                m = fresh(core=False)
                self.rejected(m, Event(service_fault=True, core_offer=True),
                              "cannot offer a new core command")
                m.step(Event(core_offer=True))
                m.step(Event(service_fault=True, core_start=coincident_accept))
                self.assertTrue(m.core_abort)
                if not coincident_accept:
                    self.assertTrue(m.state.core_offered)
                    m.step(Event(core_start=True))
                self.rejected(m, Event(core_drained=True),
                              "core cleanup requires terminal observation")
                m.step(Event(sample_offer=0x7123))
                m.step(Event(make_drain_response=True))
                self.assertEqual(m.state.held_sample,
                                 SampleResponse(0x7123, 0, 0, False, True))
                m.step(Event(sample_ack=True))
                verify_dma(m)
                m.step()
                self.assertFalse(m.done_valid)
                self.rejected(m, Event(report_ack=True), "no existing result to ACK")
                self.assertTrue(m.busy)
                self.assertTrue(m.core_abort)
                m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
                self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))
                m.step(Event(report_ack=True))
                self.assertTrue(m.start_ready)
                self.assertEqual(m.state.reports, 1)

    def test_service_fault_preserved_across_core_terminal_status(self):
        for status in (Status.OK, Status.ABORTED, Status.ERROR, Status.BAD_CONFIG):
            for coincident in (False, True):
                with self.subTest(status=status, coincident=coincident):
                    row("service_fault_terminal")
                    m = fresh()
                    if not coincident:
                        m.step(Event(service_fault=True))
                    m.step(Event(service_fault=coincident,
                                 core_result=CoreResult(status, 7), core_drained=True))
                    self.assertEqual(m.state.tentative_core, Result(Status.ERROR, 0x30))
                    self.assertTrue(m.dma_may_issue)
                    verify_dma(m)
                    m.step()
                    self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))

    def test_service_verify_abort_order_and_repeated_sticky_diagnostic(self):
        expected = {
            ("S", "V", "A"): Status.ERROR,
            ("V", "S", "A"): Status.ERROR,
            ("V", "A", "S"): Status.ERROR,
            ("S", "A", "V"): Status.ABORTED,
            ("A", "S", "V"): Status.ABORTED,
            ("A", "V", "S"): Status.ABORTED,
        }
        events = {"S": Event(service_fault=True), "A": Event(abort=True),
                  "V": Event(pcm_accept=True, last_pcm_lane=True)}
        for order, status in expected.items():
            with self.subTest(order=order):
                row("service_verify_abort_order")
                m = fresh()
                offer_final_pcm(m)
                for action in order:
                    m.step(events[action])
                m.step(Event(service_fault=True))
                m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
                self.assertEqual(m.state.result,
                                 Result(status, 0x30 if status == Status.ERROR else 0))
                self.assertEqual(m.state.reports, 1)
                if status == Status.ABORTED:
                    self.assertIsNone(m.state.tentative_core)

    def test_last_pcm_plus_service_fault_and_abort_uses_pre_frontier(self):
        row("service_last_pcm_abort")
        m = fresh()
        offer_final_pcm(m)
        m.step(Event(pcm_accept=True, last_pcm_lane=True, service_fault=True, abort=True))
        self.assertFalse(m.state.dma_verified)
        self.assertIsNone(m.state.tentative_core)
        m.step(Event(core_result=core_error(), core_drained=True))
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_service_fault_plus_abort_after_verified_keeps_error(self):
        for core in (False, True):
            with self.subTest(core=core):
                row("service_verified_abort")
                m = fresh(core=core)
                verify_dma(m)
                m.step(Event(service_fault=True, abort=True))
                self.assertFalse(m.state.pre_frontier_cancel)
                self.assertEqual(m.state.tentative_core, Result(Status.ERROR, 0x30))
                if core:
                    self.assertFalse(m.done_valid)
                    m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
                self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))

    def test_dma_fault_wins_service_diagnostic_before_or_same_boundary(self):
        beats = [ReadBeat(1, True, True, 2, 0x8000),
                 ReadBeat(0, False, True, 2, 0x8008),
                 ReadBeat(0, True, True, 2, 0x8010)]
        for beat, detail in zip(beats, (0x11, 0x12, 0x13)):
            for coincident in (False, True):
                with self.subTest(beat=beat, coincident=coincident):
                    row("service_dma_fault_priority")
                    m = fresh()
                    if not coincident:
                        m.step(Event(service_fault=True))
                    open_read(m)
                    m.step(Event(r_beat=beat, service_fault=coincident))
                    expected = Result(Status.ERROR, detail, beat.address)
                    self.assertEqual(m.state.result, expected)
                    m.step(Event(report_ack=True))
                    self.assertTrue(m.busy)
                    self.assertTrue(m.core_abort)
                    if m.state.read_owned:
                        m.step(Event(r_beat=ReadBeat(1, True, False, 2, 0xdead)))
                        self.assertTrue(m.state.read_owned)
                        m.step(Event(r_beat=ReadBeat(0, True, False, 0)))
                    m.step(Event(service_fault=True, core_result=core_error(), core_drained=True))
                    self.assertEqual(m.state.result, expected)
                    self.assertEqual(m.state.reports, 1)
                    self.assertTrue(m.start_ready)

    def test_core_fault_classification_and_dma_continues(self):
        # Independent expected matrix: every row maps to core detail 0x30.
        cases = [
            ("status2", CoreResult(Status.ERROR, 7)),
            ("status3", CoreResult(Status.BAD_CONFIG, 7)),
            ("epoch", CoreResult(Status.OK, 8)),
            ("retired", CoreResult(Status.OK, 7, 504)),
            ("feature", CoreResult(Status.OK, 7, 505, False)),
            ("cancel_bad_epoch", CoreResult(Status.ABORTED, 8)),
        ]
        for name, terminal in cases:
            with self.subTest(name=name):
                row("core_fault_classification")
                m = fresh()
                m.step(Event(core_result=terminal))
                self.assertEqual(m.state.tentative_core, Result(Status.ERROR, 0x30))
                self.assertFalse(m.state.host_cancel)
                self.assertFalse(m.done_valid)
                self.assertTrue(m.discard_pcm)
                self.assertTrue(m.dma_may_issue)
                self.assertFalse(m.ar_requires_ring_credit)
                m.step(Event(core_drained=True))
                # More than one later AR remains legal: tentative != DMA stop.
                for _ in range(2):
                    open_read(m)
                    close_read(m)
                verify_dma(m)
                self.assertTrue(m.state.dma_verified)
                self.assertFalse(m.done_valid)
                m.step()
                self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))
                self.assertEqual(m.state.reports, 1)
                m.step(Event(report_ack=True))
                self.assertTrue(m.start_ready)

    def test_read_error_priority_matrix(self):
        cases = [
            (ReadBeat(1, True, False, 2, 0x1000), 0x11, True),
            (ReadBeat(1, False, True, 0, 0x1008), 0x11, True),
            (ReadBeat(0, True, False, 2, 0x1010), 0x12, False),
            (ReadBeat(0, False, True, 2, 0x1018), 0x12, True),
            (ReadBeat(0, True, True, 2, 0x1020), 0x13, False),
        ]
        for beat, detail, poison in cases:
            for abort in (False, True):
                with self.subTest(beat=beat, abort=abort):
                    row("read_error_priority")
                    m = fresh()
                    m.step(Event(core_result=core_error()))
                    open_read(m)
                    m.step(Event(r_beat=beat, abort=abort))
                    self.assertEqual(m.state.result, Result(Status.ERROR, detail, beat.address))
                    self.assertEqual(m.state.poisoned, poison)
                    self.assertEqual(m.state.read_owned, poison)
                    self.assertEqual(m.state.reports, 1)
                    self.assertFalse(m.dma_may_issue)

    def test_core_verify_abort_order_matrix(self):
        # V is the external final-lane certificate, C the core terminal.
        # Expectations are explicit, not derived using model priority code.
        expected = {
            ("C", "V", "A"): Status.ERROR,
            ("V", "C", "A"): Status.ERROR,
            ("V", "A", "C"): Status.ERROR,
            ("C", "A", "V"): Status.ABORTED,
            ("A", "C", "V"): Status.ABORTED,
            ("A", "V", "C"): Status.ABORTED,
        }
        events = {"C": Event(core_result=core_error()),
                  "V": Event(pcm_accept=True, last_pcm_lane=True), "A": Event(abort=True)}
        for order, status in expected.items():
            with self.subTest(order=order):
                row("core_verify_abort_order")
                m = fresh()
                offer_final_pcm(m)
                for name in order:
                    m.step(events[name])
                m.step(Event(core_drained=True))
                self.assertEqual(m.state.result,
                                 Result(status, 0x30 if status == Status.ERROR else 0))
                self.assertEqual(m.state.reports, 1)

    def test_last_lane_plus_abort_discards_prior_or_coincident_error(self):
        for coincident in (False, True):
            with self.subTest(coincident=coincident):
                row("last_lane_abort")
                m = fresh()
                offer_final_pcm(m)
                if not coincident:
                    m.step(Event(core_result=core_error()))
                m.step(Event(pcm_accept=True, last_pcm_lane=True, abort=True,
                             core_result=core_error() if coincident else None))
                self.assertFalse(m.state.dma_verified)
                self.assertIsNone(m.state.tentative_core)
                self.assertFalse(m.done_valid)
                m.step(Event(core_drained=True))
                self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_verified_core_fault_beats_same_boundary_abort(self):
        for prior_terminal in (False, True):
            with self.subTest(prior_terminal=prior_terminal):
                row("verified_error_abort")
                m = fresh()
                if prior_terminal:
                    m.step(Event(core_result=core_error()))
                verify_dma(m)
                m.step(Event(abort=True,
                             core_result=None if prior_terminal else core_error()))
                self.assertFalse(m.done_valid)
                self.assertEqual(m.state.tentative_core, Result(Status.ERROR, 0x30))
                self.assertFalse(m.state.pre_frontier_cancel)
                m.step(Event(core_drained=True))
                self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))

    def test_core_cancel_is_tentative_then_commits_after_verification(self):
        row("core_cancel")
        m = fresh()
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7)))
        self.assertTrue(m.dma_may_issue)
        self.assertTrue(m.discard_pcm)
        self.assertFalse(m.done_valid)
        m.step(Event(core_drained=True))
        verify_dma(m)
        self.assertFalse(m.done_valid)
        m.step()
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_success_only_handoffs_after_verification_and_cleanup(self):
        for verify_first in (False, True):
            with self.subTest(verify_first=verify_first):
                row("success_handoff_only")
                m = fresh()
                if verify_first:
                    verify_dma(m)
                m.step(Event(core_result=CoreResult(Status.OK, 7)))
                self.assertFalse(m.feature_handoff_ready)
                if not verify_first:
                    verify_dma(m)
                self.assertFalse(m.feature_handoff_ready)
                m.step(Event(core_drained=True))
                self.assertTrue(m.feature_handoff_ready)
                self.assertFalse(m.done_valid)
                self.assertIsNone(m.state.result)
                self.assertEqual(m.state.reports, 0)
                self.assertTrue(m.busy)  # 505 W and final B not modeled.
                self.rejected(m, Event(start=True))

    def test_abort_after_success_handoff_does_not_publish_success(self):
        row("success_then_abort")
        m = fresh()
        m.step(Event(core_result=CoreResult(Status.OK, 7), core_drained=True))
        verify_dma(m)
        self.assertTrue(m.feature_handoff_ready)
        m.step(Event(abort=True))
        self.assertFalse(m.feature_handoff_ready)
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_report_ack_own_last_core_cleanup_all_orders(self):
        actions = {
            "ack": Event(report_ack=True),
            "last": Event(r_beat=ReadBeat(0, True, False, 0)),
            "core": Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True),
        }
        for order in permutations(actions):
            # Insert foreign RLAST at each boundary at which R is still owned.
            # None is the unmodified order; other rows actually insert a beat
            # before the own tail, rather than counting skipped duplicates.
            for insertion in [None] + list(range(order.index("last") + 1)):
                with self.subTest(order=order, insertion=insertion):
                    row("three_cleanup_orders_with_foreign_tail")
                    m = fresh()
                    open_read(m)
                    m.step(Event(r_beat=ReadBeat(0, False, True, 0, 0x2000)))
                    original = Result(Status.ERROR, 0x12, 0x2000)
                    for i, action in enumerate(order):
                        if i == insertion and m.state.read_owned:
                            m.step(Event(r_beat=ReadBeat(1, True, True, 2, 0xdead)))
                            self.assertTrue(m.state.read_owned)
                            self.assertEqual(m.state.result, original)
                        m.step(actions[action])
                        self.assertEqual(m.busy, i != 2)
                        self.assertEqual(m.start_ready, i == 2)
                        self.assertEqual(m.state.result, original)
                        self.assertEqual(m.state.reports, 1)
                    self.assertFalse(m.state.poisoned)
                    self.assertFalse(m.state.read_owned)
                    self.assertFalse(m.state.core_owned)
                    self.assertTrue(m.state.result_acked)

    def test_poison_ack_tail_core_cleanup_same_boundary(self):
        row("three_cleanup_simultaneous")
        m = fresh()
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, False, True, 0, 0x2800)))
        m.step(Event(report_ack=True, core_result=CoreResult(Status.ABORTED, 7), core_drained=True,
                     r_beat=ReadBeat(0, True, False, 0)))
        self.assertTrue(m.start_ready)
        self.assertFalse(m.state.read_owned)
        self.assertFalse(m.state.poisoned)
        self.assertEqual(m.state.reports, 1)

    def test_missing_last_never_times_out_or_accepts_new_start(self):
        row("missing_last_no_watchdog")
        m = fresh()
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, False, True, 0, 0x3000)))
        m.step(Event(report_ack=True, core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        for i in range(50):
            m.step(Event(r_beat=ReadBeat(1, True, True, 2, i)))
            self.assertTrue(m.busy)
            self.assertTrue(m.state.poisoned)
            self.assertFalse(m.done_valid)
            self.assertEqual(m.state.reports, 1)
        self.rejected(m, Event(start=True, epoch=8))
        self.rejected(m, Event(offer_ar=True))
        m.step(Event(r_beat=ReadBeat(0, True, False, 2)))
        self.assertTrue(m.start_ready)
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x12, 0x3000))

    def test_poison_own_nonlast_does_not_close(self):
        row("poison_own_nonlast")
        m = fresh(core=False)
        open_read(m)
        m.step(Event(r_beat=ReadBeat(1, True, True, 0, 0x4000)))
        m.step(Event(r_beat=ReadBeat(0, False, True, 2, 0x4008)))
        self.assertTrue(m.state.read_owned)
        self.assertTrue(m.state.poisoned)
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x11, 0x4000))

    def test_abort_does_not_withdraw_offered_ar(self):
        row("offered_ar_abort")
        m = fresh(core=False)
        m.step(Event(offer_ar=True))
        m.step(Event(abort=True))
        self.assertTrue(m.state.ar_offered)
        self.assertFalse(m.done_valid)
        self.rejected(m, Event(start=True))
        m.step(Event(accepted_ar=True))
        self.assertTrue(m.state.read_owned)
        close_read(m)
        self.assertEqual(m.state.result, Result(Status.ABORTED))
        m.step(Event(report_ack=True))
        self.assertTrue(m.start_ready)

    def test_abort_and_ar_acceptance_same_boundary(self):
        row("accepted_ar_abort")
        m = fresh(core=False)
        m.step(Event(offer_ar=True))
        m.step(Event(accepted_ar=True, abort=True))
        self.assertTrue(m.state.read_owned)
        self.assertFalse(m.done_valid)
        close_read(m)
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_stalled_core_offer_abort_accept_then_sample_drain(self):
        row("stalled_core_offer_abort_sample_drain")
        m = fresh(core=False)
        m.step(Event(core_offer=True))
        for _ in range(3):
            m.step()
            self.assertTrue(m.state.core_offered)
        m.step(Event(abort=True))
        self.assertTrue(m.state.core_offered)
        self.assertTrue(m.core_abort)
        self.assertFalse(m.done_valid)
        self.rejected(m, Event(start=True))
        self.rejected(m, Event(core_drained=True))
        m.step(Event(core_start=True))
        self.assertFalse(m.state.core_offered)
        self.assertTrue(m.state.core_owned)
        self.assertTrue(m.core_abort)
        # Mirrors the existing command/IDLE -> ISSUE_SAMPLE behavior even
        # though cancel is already visible. It is an owed drain request.
        m.step(Event(sample_offer=0x1717))
        m.step(Event(make_drain_response=True))
        self.assertEqual(m.state.held_sample, SampleResponse(0x1717, 0, 0, False, True))
        m.step(Event(sample_ack=True))
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.assertEqual(m.state.result, Result(Status.ABORTED))
        m.step(Event(report_ack=True))
        self.assertTrue(m.start_ready)

    def test_core_offer_survives_dma_fault_and_independent_report_ack(self):
        row("core_offer_dma_fault")
        m = fresh(core=False)
        m.step(Event(core_offer=True))
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, True, True, 2, 0x5500)))
        m.step(Event(report_ack=True))
        self.assertTrue(m.busy)
        self.assertTrue(m.state.core_offered)
        self.assertTrue(m.core_abort)
        m.step(Event(core_start=True))
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.assertTrue(m.start_ready)
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x13, 0x5500))

    def test_core_acceptance_and_abort_same_boundary(self):
        row("core_acceptance_abort")
        m = fresh(core=False)
        m.step(Event(core_offer=True))
        m.step(Event(core_start=True, abort=True))
        self.assertTrue(m.state.core_owned)
        self.assertTrue(m.core_abort)
        self.assertFalse(m.done_valid)
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_read_fault_during_cancel_drain_overrides_cancel(self):
        row("read_fault_after_abort")
        m = fresh(core=False)
        open_read(m)
        m.step(Event(abort=True))
        m.step(Event(r_beat=ReadBeat(0, True, True, 2, 0x5000)))
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x13, 0x5000))

    def test_cancel_cleanup_cannot_skip_terminal_classification(self):
        expected = {False: Result(Status.ABORTED),
                    True: Result(Status.ERROR, 0x30)}
        for verified, terminal_result in expected.items():
            with self.subTest(verified=verified):
                row("cancel_requires_terminal")
                m = fresh()
                if verified:
                    verify_dma(m)
                m.step(Event(abort=True))
                self.rejected(m, Event(core_drained=True))
                self.assertTrue(m.state.core_owned)
                self.assertFalse(m.done_valid)
                m.step(Event(core_result=core_error(), core_drained=True))
                self.assertEqual(m.state.result, terminal_result)

    def test_pcm_offer_survives_abort_until_discard_accept(self):
        row("pcm_offer_abort_discard")
        m = fresh()
        lane = PcmLane(123, 0x9876)
        m.step(Event(pcm_offer=lane))
        m.step(Event(abort=True))
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        for _ in range(3):
            m.step()
            self.assertEqual(m.state.pcm_offered, lane)
            self.assertTrue(m.busy)
            self.assertFalse(m.done_valid)
        self.assertTrue(m.discard_pcm)
        self.assertFalse(m.ar_requires_ring_credit)
        self.rejected(m, Event(start=True))
        self.rejected(m, Event(pcm_offer=PcmLane(124, 0)))
        m.step(Event(pcm_accept=True))
        self.assertEqual(m.state.result, Result(Status.ABORTED))
        m.step(Event(report_ack=True))
        self.assertTrue(m.start_ready)

    def test_discard_does_not_require_ring_credit_or_stop_remaining_dma(self):
        row("discard_credit_bypass")
        m = fresh()
        self.assertTrue(m.ar_requires_ring_credit)
        m.step(Event(pcm_offer=PcmLane(321, 0xabcd)))
        m.step(Event(core_result=core_error(), core_drained=True))
        self.assertTrue(m.discard_pcm)
        self.assertFalse(m.ar_requires_ring_credit)
        self.assertFalse(m.dma_may_issue)  # The offered PCM lane is still owed.
        m.step(Event(pcm_accept=True))
        self.assertTrue(m.dma_may_issue)
        open_read(m)
        close_read(m)
        verify_dma(m)
        m.step()
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x30))

    def test_pcm_and_final_lane_handshake_guards(self):
        row("pcm_token_guards")
        m = fresh(core=False)
        self.rejected(m, Event(pcm_accept=True))
        self.rejected(m, Event(last_pcm_lane=True))
        self.rejected(m, Event(pcm_offer=PcmLane(0, 0), pcm_accept=True))
        self.rejected(m, Event(pcm_offer=PcmLane(16000, 0)))
        self.rejected(m, Event(pcm_offer=PcmLane(0, 65536)))
        m.step(Event(pcm_offer=PcmLane(15998, 0)))
        self.rejected(m, Event(pcm_offer=PcmLane(15999, 0)))
        self.rejected(m, Event(pcm_accept=True, last_pcm_lane=True))
        self.rejected(m, Event(offer_ar=True))
        m.step(Event(pcm_accept=True))
        self.assertFalse(m.state.dma_verified)
        offer_final_pcm(m)
        self.rejected(m, Event(last_pcm_lane=True))
        m.step(Event(pcm_accept=True, last_pcm_lane=True))
        self.assertTrue(m.state.dma_verified)

    def test_pending_pcm_lane_blocks_next_r_even_on_abort(self):
        row("pcm_before_next_read")
        m = fresh(core=False)
        open_read(m)
        m.step(Event(pcm_offer=PcmLane(12, 0x1122)))
        self.rejected(m, Event(r_beat=ReadBeat(last=True, expected_last=True)))
        m.step(Event(abort=True))
        self.rejected(m, Event(r_beat=ReadBeat(last=True, expected_last=True)))
        m.step(Event(pcm_accept=True))
        close_read(m)
        self.assertEqual(m.state.result, Result(Status.ABORTED))

    def test_unavailable_sample_abort_drains_without_synthetic_error(self):
        row("dummy_abort_cleanup")
        m = fresh()
        m.step(Event(sample_offer=0x12345678))
        m.step(Event(abort=True))
        self.assertTrue(m.core_abort)
        self.rejected(m, Event(core_drained=True))
        m.step(Event(make_drain_response=True))
        self.assertEqual(m.state.held_sample,
                         SampleResponse(0x12345678, 0, 0, False, True))
        self.rejected(m, Event(core_drained=True))
        m.step(Event(sample_ack=True))
        self.assertTrue(m.core_abort)
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.assertEqual(m.state.result, Result(Status.ABORTED))
        self.assertEqual(m.state.reports, 1)

    def test_unavailable_sample_dma_error_keeps_original_detail(self):
        row("dummy_dma_fault_cleanup")
        m = fresh()
        m.step(Event(sample_offer=42))
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, True, True, 2, 0x6000)))
        self.assertTrue(m.core_abort)
        m.step(Event(report_ack=True))
        self.assertTrue(m.busy)
        m.step(Event(make_drain_response=True))
        m.step(Event(sample_ack=True))
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.assertTrue(m.start_ready)
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x13, 0x6000))

    def test_real_held_response_is_not_replaced_by_close_or_dummy(self):
        for cause in ("abort", "read_fault", "service_fault"):
            for error in (False, True):
                with self.subTest(cause=cause, error=error):
                    row("held_real_response")
                    m = fresh()
                    m.step(Event(sample_offer=99))
                    response = SampleResponse(99, 0xabcd, 0x7654, error)
                    m.step(Event(real_sample_response=response))
                    if cause == "abort":
                        m.step(Event(abort=True))
                    elif cause == "service_fault":
                        m.step(Event(service_fault=True))
                    else:
                        open_read(m)
                        m.step(Event(r_beat=ReadBeat(0, True, True, 2, 0x7000)))
                    self.assertEqual(m.state.held_sample, response)
                    self.rejected(m, Event(make_drain_response=True))
                    for _ in range(3):
                        m.step()
                        self.assertEqual(m.state.held_sample, response)
                    m.step(Event(sample_ack=True))
                    self.assertIsNone(m.state.held_sample)

    def test_dummy_requires_visible_abort_and_registered_response(self):
        row("dummy_guards")
        m = fresh()
        m.step(Event(sample_offer=0))
        self.rejected(m, Event(make_drain_response=True))
        self.rejected(m, Event(abort=True, make_drain_response=True))
        m.step(Event(abort=True))
        self.rejected(m, Event(make_drain_response=True, sample_ack=True))
        m.step(Event(make_drain_response=True))
        self.rejected(m, Event(core_result=core_error()))

    def test_sample_offer_cannot_bypass_single_outstanding(self):
        row("sample_ownership_guards")
        m = fresh()
        self.rejected(m, Event(real_sample_response=SampleResponse(0, 1, 2)))
        self.rejected(m, Event(sample_ack=True))
        m.step(Event(sample_offer=0))
        self.rejected(m, Event(sample_offer=1))
        self.rejected(m, Event(core_drained=True))
        self.rejected(m, Event(real_sample_response=SampleResponse(0, 0, 0, drain=True)))
        m.step(Event(real_sample_response=SampleResponse(0, 1, 2)))
        self.rejected(m, Event(sample_offer=1))

    def test_final_lane_certificate_requires_closed_read_owner(self):
        for phase in ("offered", "read"):
            with self.subTest(phase=phase):
                row("final_lane_owner_guard")
                m = fresh(core=False)
                m.step(Event(offer_ar=True))
                if phase != "offered":
                    m.step(Event(accepted_ar=True))
                # The abstract caller supplies this lane: an invalid final
                # certificate must reach the ownership guard, not fail first
                # because pcm_accept or its offered lane is missing.
                offer_final_pcm(m)
                self.rejected(m, Event(pcm_accept=True, last_pcm_lane=True),
                              "final PCM certificate requires closed read ownership")

    def test_poison_cannot_create_a_final_pcm_certificate(self):
        row("poison_final_pcm_guard")
        m = fresh(core=False)
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, False, True)))
        self.rejected(m, Event(pcm_offer=PcmLane(15999, 0x1234)),
                      "cannot offer a new PCM lane after stop")

    def test_terminal_cannot_coincide_with_new_sample_offer(self):
        for status in (Status.OK, Status.ABORTED, Status.ERROR, Status.BAD_CONFIG):
            for abort in (False, True):
                for drain in (False, True):
                    with self.subTest(status=status, abort=abort, drain=drain):
                        row("terminal_sample_conflict")
                        m = fresh()
                        self.rejected(m, Event(core_result=CoreResult(status, 7),
                            sample_offer=123, abort=abort, core_drained=drain),
                            "core terminal cannot coincide with a new sample offer")
                        # The separately observed terminal and cleanup remain
                        # legal after the rejected atomic group.
                        m.step(Event(core_result=CoreResult(status, 7), core_drained=True))
                        self.assertFalse(m.state.core_owned)
                        self.assertIsNone(m.state.offered_sample)

    def test_conflicting_groups_are_rejected_atomically(self):
        events = [
            Event(r_beat=ReadBeat(last=True, expected_last=True), last_pcm_lane=True),
            Event(r_beat=ReadBeat(), offer_ar=True),
            Event(r_beat=ReadBeat(), accepted_ar=True),
            Event(last_pcm_lane=True, offer_ar=True),
            Event(last_pcm_lane=True, accepted_ar=True),
            Event(offer_ar=True, accepted_ar=True),
        ]
        for event in events:
            with self.subTest(event=event):
                row("conflicting_event_group")
                m = fresh(core=False)
                open_read(m)
                self.rejected(m, event)

    def test_ack_cannot_consume_new_or_already_acked_report(self):
        row("report_ack_guards")
        m = fresh()
        open_read(m)
        self.rejected(m, Event(r_beat=ReadBeat(0, False, True), report_ack=True))
        m.step(Event(r_beat=ReadBeat(0, False, True)))
        m.step(Event(report_ack=True))
        self.rejected(m, Event(report_ack=True))
        self.assertEqual(m.state.reports, 1)

    def test_fault_payload_is_sticky_through_later_core_and_abort(self):
        row("first_fault_sticky")
        m = fresh()
        open_read(m)
        m.step(Event(r_beat=ReadBeat(0, False, True, 0, 0x8000)))
        m.step(Event(core_result=core_error(), abort=True))
        m.step(Event(r_beat=ReadBeat(1, True, True, 2, 0xbeef)))
        self.assertEqual(m.state.result, Result(Status.ERROR, 0x12, 0x8000))
        self.assertEqual(m.state.reports, 1)

    def test_new_job_resets_metadata_only_after_full_retirement(self):
        row("new_generation")
        m = fresh()
        m.step(Event(abort=True))
        self.rejected(m, Event(start=True, epoch=9))
        m.step(Event(core_result=CoreResult(Status.ABORTED, 7), core_drained=True))
        self.rejected(m, Event(start=True, epoch=9))
        m.step(Event(report_ack=True))
        m.step(Event(start=True, epoch=9))
        self.assertEqual(m.state.epoch, 9)
        self.assertEqual(m.state.reports, 0)
        self.assertIsNone(m.state.result)
        self.assertIsNone(m.state.tentative_core)
        self.assertFalse(m.state.host_cancel)
        self.assertFalse(m.state.core_started)
        self.assertTrue(m.dma_may_issue)

    def test_other_ownership_and_value_guards(self):
        row("other_guards")
        m = StreamCommitModel()
        self.rejected(m, Event())
        self.rejected(m, Event(start=True, epoch=-1))
        self.rejected(m, Event(start=True, abort=True))
        m.step(Event(start=True, epoch=7))
        self.rejected(m, Event(accepted_ar=True))
        self.rejected(m, Event(r_beat=ReadBeat()))
        self.rejected(m, Event(core_drained=True))
        self.rejected(m, Event(core_result=core_error()))
        self.rejected(m, Event(core_start=True))
        self.rejected(m, Event(core_offer=True, core_start=True))
        m.step(Event(core_offer=True))
        m.step(Event(core_start=True))
        self.rejected(m, Event(core_start=True))
        self.rejected(m, Event(core_drained=True))
        self.rejected(m, Event(core_result=CoreResult(4, 7)))
        verify_dma(m)
        self.rejected(m, Event(last_pcm_lane=True))
        self.rejected(m, Event(offer_ar=True))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, help="optional generated JSON evidence report")
    args = parser.parse_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(CommitTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    files = [ROOT / "tools/kws_fe_stream_commit.py", Path(__file__).resolve()]
    report = {
        "schema": "kws-fe-stream-commit-model-v1",
        "passed": result.wasSuccessful(),
        "test_methods": result.testsRun,
        "scenario_rows": sum(SCENARIOS.values()),
        "scenarios": dict(sorted(SCENARIOS.items())),
        "failures": len(result.failures),
        "errors": len(result.errors),
        "python_version": sys.version.split()[0],
        "source_sha256": {str(path.relative_to(ROOT)).replace("\\", "/"):
                          hashlib.sha256(path.read_bytes()).hexdigest() for path in files},
        "scope": "Abstract transaction-level read-side commit, priority, ownership, and cleanup model.",
        "limitations": [
            "Not RTL simulation, timing evidence, or numerical/bit-exact evidence.",
            "Atomic event groups specify priority, not absolute-cycle equivalence.",
            "Final PCM event is a caller certificate for 4000 R / 16000 PCM and unpack order; counts are not modeled.",
            "A single PCM offer token protects an already displayed lane; it is not a four-lane word-unpack model.",
            "AR lengths, ring capacity, PCM arithmetic, SRAM/multiplier internals are not modeled.",
            "Discard-mode AR explicitly bypasses ring-credit gating; actual capacity is outside this model.",
            "service_fault is a supplied internal diagnostic; detection of invalid ring addresses/releases is not modeled.",
            "Caller must arm service_fault after the ring begin barrier; old sticky signal rejection around begin is not modeled.",
            "Core drain requires terminal observation and certifies external core cleanup, without bypassing tracked sample ownership.",
            "Success only permits feature handoff; 505 W / matching final OKAY B and external success are not modeled.",
        ],
    }
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print("FE_STREAM_COMMIT_MODEL " + json.dumps({
        "passed": report["passed"], "test_methods": report["test_methods"],
        "scenario_rows": report["scenario_rows"]}, sort_keys=True))
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
