"""PCM evidence gate unit tests; fabricated logs are not RTL execution evidence."""
from __future__ import annotations

import hashlib
import json
import re
import shutil
import unittest
import uuid

from scripts.run_kws_stream_validation import audit_rtl_report
from tools.kws_stream_common import DEFAULT_OUT, ROOT, read_json
from tools.test_kws_stream_causal import synthetic_causal_schedule


class PcmEvidenceAuditTests(unittest.TestCase):
    def setUp(self):
        self.work = ROOT / "build/kws_causal_fe_v1/audit_unit_tests" / uuid.uuid4().hex
        self.work.mkdir(parents=True)
        assert self.work.resolve().is_relative_to((ROOT / "build").resolve())
        self.addCleanup(shutil.rmtree, self.work)

    def case(self, *, causal=False, mode=3, timing=False):
        """Fixed independent legacy 2 s and causal 3 s counter vectors."""
        if causal:
            schedule = synthetic_causal_schedule()[0]
            full = dict(samples=48000, frames=299, decisions=199, column_count=20531,
                        column_bytes=1251012, gap_values=9568, feature_bytes=11960,
                        logit_bytes=2388)
            restart_columns, restart_gaps = (29232, 4176), (224, 32)
            minimum_cycles = 75000000
        else:
            schedule = read_json(DEFAULT_OUT / "stream_schedule.json")
            full = dict(samples=32000, frames=199, decisions=41, column_count=12122,
                        column_bytes=760276, gap_values=4512, feature_bytes=7960,
                        logit_bytes=492)
            restart_columns, restart_gaps = (6536, 0), (0, 0)
            minimum_cycles = 50000000
        report = dict(passed=True, source_hashes={"rtl/unit_test_only.sv": "0" * 64},
                      fixture_hashes={}, runs=[dict(top="kws_pcm_stream_tb", compiled=True, executed=True)],
                      schedule_selection=dict(profile=schedule["profile"],
                                              schedule_sha256=schedule["schedule_sha256"],
                                              image_sha256=schedule["source"]["image_sha256"]))
        self.write_frozen(report, "stream_schedule.json", json.dumps(schedule) + "\n")
        self.write_frozen(report, "pcm_fixture/counts.mem",
                          "".join(f"{value:08x}\n" for value in
                                  (full["samples"], full["frames"], full["frames"] * 5, full["decisions"])))
        self.write_frozen(report, "pcm_fixture/session0/column_counts.mem",
                          "".join(f"{full[key]:08x}\n" for key in
                                  ("column_count", "column_bytes", "frames", "decisions")))
        sessions = [full]
        if mode == 0:
            sessions += [
                dict(samples=1200, frames=7, decisions=0,
                     column_bytes=restart_columns[0], gap_values=restart_gaps[0]),
                dict(samples=257, frames=1, decisions=0,
                     column_bytes=restart_columns[1], gap_values=restart_gaps[1])]
        lines = ["PCM_SESSION " + " ".join(f"{key}={session[key]}" for key in
                 ("samples", "frames", "decisions", "column_bytes", "gap_values")) for session in sessions]
        if mode == 3:
            rt = dict(clock_hz=25000000, sample_hz=16000, interval_low=1562, interval_high=1563,
                      sample_deadline_miss=0, session_cycles=minimum_cycles,
                      max_sample_wait_cycles=3)
            rt.update({key: full[key] for key in ("samples", "frames", "decisions", "feature_bytes",
                                                 "column_bytes", "gap_values", "logit_bytes")})
            lines.append("PCM_REALTIME " + " ".join(f"{key}={value}" for key, value in rt.items()))
            if timing:
                measured = dict(startup_results=116 if causal else 41, full_context_results=83 if causal else 0,
                                first_pcm_to_valid_cycles=25500000 if causal else 40000000,
                                frontier_to_feature_cycles=20000, feature_to_valid_cycles=10000,
                                first_valid_to_handshake_cycles=2, first_packet_cycles=4,
                                min_logit_interval_cycles=249998, max_logit_interval_cycles=250002,
                                first_full_context_from_pcm_cycles=54000000 if causal else -1)
                lines.append("PCM_TIMING " + " ".join(f"{key}={value}" for key, value in measured.items()))
        totals = dict(mode=mode, column_bytes=sum(s["column_bytes"] for s in sessions),
                      gap_values=sum(s["gap_values"] for s in sessions),
                      decisions=sum(s["decisions"] for s in sessions),
                      discarded_beats=3 if mode == 0 else 0, pcm_stalls=1,
                      boundaries=7 if mode == 0 else 0, packet_abort=1 if mode == 0 else 0,
                      logit_abort=0, cycles=minimum_cycles + 100000)
        lines.append("kws_pcm_stream_tb PASS " + " ".join(f"{key}={value}" for key, value in totals.items()))
        self.log = self.work / "pcm-xsim.log"
        self.log.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return report

    def write_frozen(self, report, relative, text):
        target = self.work / "fixture" / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(text.encode("utf-8"))
        report["fixture_hashes"][relative] = hashlib.sha256(target.read_bytes()).hexdigest()

    def change_counter(self, prefix, key, value):
        lines = self.log.read_text(encoding="utf-8").splitlines()
        selected = [index for index, line in enumerate(lines) if line.startswith(prefix)]
        self.assertEqual(len(selected), 1)
        index = selected[0]
        lines[index], replacements = re.subn(r"\b" + key + r"=-?\d+\b", f"{key}={value}", lines[index])
        self.assertEqual(replacements, 1)
        self.log.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def audit(self, report):
        return audit_rtl_report(self.work / "report.json", report)[0]

    def test_legacy_two_seconds_and_causal_three_seconds(self):
        for causal in (False, True):
            for mode in (0, 3):
                with self.subTest(causal=causal, mode=mode):
                    evidence = self.audit(self.case(causal=causal, mode=mode))
                    expected = evidence["pcm_fixture_expectations"]["full"]
                    self.assertEqual((expected["samples"], expected["frames"], expected["decisions"]),
                                     (48000, 299, 199) if causal else (32000, 199, 41))
                    self.assertEqual(int(evidence["counters"]["gap_values"]),
                                     (9824 if mode == 0 else 9568) if causal else 4512)

    def test_every_frozen_input_requires_matching_hash(self):
        for relative in ("stream_schedule.json", "pcm_fixture/counts.mem",
                         "pcm_fixture/session0/column_counts.mem"):
            for mutation in ("file", "manifest"):
                with self.subTest(relative=relative, mutation=mutation):
                    report = self.case(causal=True)
                    target = self.work / "fixture" / relative
                    if mutation == "file":
                        target.write_bytes(target.read_bytes() + b"\n")
                    else:
                        report["fixture_hashes"][relative] = "f" * 64
                    with self.assertRaisesRegex(ValueError, "hash mismatch"):
                        self.audit(report)

    def test_rehashed_forged_counts_are_rejected(self):
        changes = (
            ("pcm_fixture/counts.mem", [48000, 298, 1490, 198]),
            ("pcm_fixture/counts.mem", [48000, 299, 1495, 41]),
            ("pcm_fixture/counts.mem", [48000, 299, 1494, 199]),
            ("pcm_fixture/session0/column_counts.mem", [20530, 1251012, 299, 199]),
            ("pcm_fixture/session0/column_counts.mem", [20531, 1251011, 299, 199]),
            ("pcm_fixture/session0/column_counts.mem", [20531, 1251012, 299, 198]),
        )
        for relative, values in changes:
            with self.subTest(relative=relative, values=values):
                report = self.case(causal=True)
                self.write_frozen(report, relative, "".join(f"{value:08x}\n" for value in values))
                with self.assertRaisesRegex(ValueError, "disagree with schedule"):
                    self.audit(report)

    def test_rehashed_schedule_and_wrong_selection_are_rejected(self):
        report = self.case(causal=True)
        target = self.work / "fixture/stream_schedule.json"
        schedule = json.loads(target.read_text())
        schedule["model"]["first_decision_input_frame"] = 158
        self.write_frozen(report, "stream_schedule.json", json.dumps(schedule))
        with self.assertRaisesRegex(ValueError, "digest mismatch"):
            self.audit(report)
        report = self.case(causal=True)
        report["schedule_selection"]["profile"] = "wrong"
        with self.assertRaisesRegex(ValueError, "selected RTL schedule"):
            self.audit(report)

    def test_less_comparison_cannot_pass(self):
        for mode in (0, 3):
            for key in ("column_bytes", "gap_values", "decisions"):
                with self.subTest(mode=mode, key=key):
                    report = self.case(causal=True, mode=mode)
                    self.change_counter("kws_pcm_stream_tb PASS ", key, 1)
                    with self.assertRaisesRegex(ValueError, "vacuous/unexpected"):
                        self.audit(report)
        for key in ("samples", "frames", "decisions", "feature_bytes", "column_bytes",
                    "gap_values", "logit_bytes", "session_cycles"):
            with self.subTest(realtime=key):
                report = self.case(causal=True)
                self.change_counter("PCM_REALTIME ", key, 1)
                with self.assertRaisesRegex(ValueError, "vacuous/unexpected"):
                    self.audit(report)

    def test_short_restart_comparison_and_session_presence(self):
        report = self.case(causal=True, mode=0)
        self.change_counter("PCM_SESSION samples=257 ", "gap_values", 0)
        with self.assertRaisesRegex(ValueError, "gap_values"):
            self.audit(report)
        report = self.case(causal=True, mode=0)
        self.log.write_text("\n".join(line for line in self.log.read_text().splitlines()
                                     if not line.startswith("PCM_SESSION samples=257 ")) + "\n")
        with self.assertRaisesRegex(ValueError, "session comparisons"):
            self.audit(report)

    def test_timing_preserved_and_counts_order_checked(self):
        for causal in (False, True):
            evidence = self.audit(self.case(causal=causal, timing=True))
            self.assertIsNotNone(evidence["pcm_timing_counters"])
            self.assertTrue(any(line.startswith("PCM_TIMING ") for line in evidence["session_summaries"]))
        for key, value in (("startup_results", 115), ("full_context_results", 82),
                           ("first_pcm_to_valid_cycles", 29999),
                           ("first_packet_cycles", -1), ("min_logit_interval_cycles", 250003),
                           ("first_full_context_from_pcm_cycles", 25500000)):
            with self.subTest(key=key):
                report = self.case(causal=True, timing=True)
                self.change_counter("PCM_TIMING ", key, value)
                with self.assertRaises(ValueError):
                    self.audit(report)


if __name__ == "__main__":
    unittest.main()
