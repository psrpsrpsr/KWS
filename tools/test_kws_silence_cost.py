"""Meaningful invariants for symbolic traffic and portable snapshot semantics."""
from __future__ import annotations

import json
from pathlib import Path
import unittest

import numpy as np

from tools.kws_silence_cost import (ROOT, DEFAULT_SCHEDULE, annotate_counts, annotate_policy_counts, frame_ledger,
    ledger, restore_oracle_snapshot, save_oracle_snapshot)
from tools.kws_stream_reference import PackedStream


class SilenceCostTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.static = ledger()
        cls.schedule = json.loads(DEFAULT_SCHEDULE.read_text(encoding="utf-8"))

    def test_macro_counts_match_existing_v3_acceptance_contract(self):
        macro = self.static["macro"]
        self.assertEqual((macro["cim_operators"], macro["program_count"], macro["compute_count"]),
                         (19, 1072, 271))
        self.assertEqual(macro["macro_program_payload_bytes"], 8576)
        self.assertNotEqual(macro["unique_dense_weight_bytes"], 8576)

    def test_startup_traffic_excludes_missing_history_and_fc(self):
        first = frame_ledger(self.schedule, n=0)
        full = frame_ledger(self.schedule, n=216)
        self.assertLess(first["a8_column_demand_read_bytes"], full["a8_column_demand_read_bytes"])
        self.assertEqual(first["a8_tensor_write_bytes"] + 12, full["a8_tensor_write_bytes"])
        self.assertEqual(full["a8_tensor_write_bytes"], sum(t["frame_bytes"] for t in self.schedule["tensors"]))
        self.assertEqual(full["a8_column_demand_read_bytes"], self.static["steady_frame"]["a8_column_demand_read_bytes"])

    def test_no_activity_means_no_saved_nn_traffic_and_copy_separate(self):
        result = annotate_counts(dict(total_frames=100, processed_frames=100,
            wake_count=2, template_restores=2), self.static)
        self.assertEqual(result["saved_nn_update_frames"], 0)
        self.assertEqual(result["steady_frame_proxy_avoided"]["macro_program_count"], 0)
        self.assertEqual(result["template_copy_payload"]["source_read_bytes"], 2 * (9676 + 128))
        self.assertEqual(self.static["snapshot"]["reset"]["required_state_sram_clear_bytes"], 0)
        with self.assertRaises(ValueError):
            annotate_counts(dict(total_frames=1, processed_frames=2), self.static)

    def test_snapshot_roundtrip_preserves_next_integer_frame_and_identity(self):
        image_dir = ROOT / "build/kws_v3/compile_r2/image"
        image, manifest = (image_dir / "model_image.bin").read_bytes(), (image_dir / "manifest.json").read_bytes()
        make = lambda: PackedStream(image, manifest, self.schedule)
        baseline = make()
        baseline.start()
        baseline.push(np.arange(40, dtype=np.int8))
        # Retain this small artifact in the disposable experiment output. Windows
        # sandbox ACLs on tempfile.mkdtemp directories can reject child writes.
        path = ROOT / "build/silence_gate_fair_r2_20261116/cost/test_snapshot.npz"
        path.parent.mkdir(parents=True, exist_ok=True)
        info = save_oracle_snapshot(baseline, path)
        self.assertEqual(info["data_bytes_excluding_identity_container"],
                         self.static["snapshot"]["oracle_snapshot_data_bytes"])
        loaded = make()
        restore_oracle_snapshot(loaded, path)
        x = np.arange(40, dtype=np.int8)[::-1].copy()
        expected, actual = baseline.push(x, capture=True), loaded.push(x, capture=True)
        self.assertEqual(expected.metadata(), actual.metadata())
        for tid, value in expected.columns.items():
            np.testing.assert_array_equal(value, actual.columns[tid])
        np.testing.assert_array_equal(baseline.sum, loaded.sum)
        loaded.schedule["schedule_sha256"] = "bad"
        with self.assertRaises(ValueError):
            restore_oracle_snapshot(loaded, path)

    def test_freeze_compressed_time_matches_one_cold_start_despite_wall_gaps(self):
        counts = dict(total_frames=400, processed_frames=220, wake_count=1, template_restores=0,
                      active_run_starts=[0, 300], active_run_ends=[120, 400])
        result = annotate_policy_counts(counts, "freeze", self.static)
        expected_write = sum(frame_ledger(self.schedule, n=n)["a8_tensor_write_bytes"] for n in range(220))
        expected_read = sum(frame_ledger(self.schedule, n=n)["a8_column_demand_read_bytes"] for n in range(220))
        actual = result["startup_aware_logical"]["policy"]
        self.assertEqual(actual["activation_tensor_write_bytes"], expected_write)
        self.assertEqual(actual["activation_column_demand_read_bytes"], expected_read)
        self.assertEqual(actual["macro_program_count"], 220 * 1072 - 100 * 48)
        self.assertEqual(result["cold_start_count"], 1)

    def test_repeated_reset_deducts_fc_and_startup_reads_each_run(self):
        counts = dict(total_frames=400, processed_frames=300, wake_count=1, reset_count=1,
            template_restores=0, active_run_starts=[0, 250], active_run_ends=[150, 400])
        frozen = annotate_policy_counts(counts, "freeze", self.static)["startup_aware_logical"]["policy"]
        reset = annotate_policy_counts(counts, "reset", self.static)["startup_aware_logical"]["policy"]
        self.assertEqual(frozen["macro_program_count"] - reset["macro_program_count"], 100 * 48)
        self.assertEqual(frozen["macro_compute_count"] - reset["macro_compute_count"], 100 * 3)
        self.assertEqual(frozen["macro_program_payload_bytes"] - reset["macro_program_payload_bytes"], 100 * 384)
        self.assertGreater(frozen["activation_column_demand_read_bytes"], reset["activation_column_demand_read_bytes"])

    def test_template_runs_from_snapshot_without_217_runtime_updates(self):
        counts = dict(total_frames=200, processed_frames=150, wake_count=1,
            template_restores=1, active_run_starts=[0, 60], active_run_ends=[10, 200])
        actual = annotate_policy_counts(counts, "template", self.static)
        frozen_counts = dict(counts, template_restores=0)
        frozen = annotate_policy_counts(frozen_counts, "freeze", self.static)
        self.assertEqual(actual["startup_aware_logical"]["policy"]["macro_program_count"], 150 * 1072 - 10 * 48)
        self.assertEqual(actual["startup_aware_logical"]["policy"]["macro_program_count"] -
                         frozen["startup_aware_logical"]["policy"]["macro_program_count"], 90 * 48)
        self.assertEqual(actual["template_copy_payload"]["source_read_bytes"], 9804)
        self.assertEqual(actual["counts"]["processed_frames"], 150)
        with self.assertRaises(ValueError):
            annotate_policy_counts(dict(counts, template_restores=0), "template", self.static)

    def test_startup_tensor_read_write_matches_instrumented_packed_stream(self):
        image_dir = ROOT / "build/kws_v3/compile_r2/image"
        machine = PackedStream((image_dir / "model_image.bin").read_bytes(),
                               (image_dir / "manifest.json").read_bytes(), self.schedule)
        machine.start()
        observed = dict(read=0, write=0)
        read_age, put = machine.read_age, machine._put

        def read(tid, age):
            tensor = machine.tensors[tid]
            if machine.n - tensor["lag"] - age >= 0:
                observed["read"] += tensor["frame_bytes"]
            return read_age(tid, age)

        def write(tid, q, value):
            observed["write"] += value.size
            return put(tid, q, value)

        machine.read_age, machine._put = read, write
        for n in range(3):
            observed.update(read=0, write=0)
            record = machine.push(np.arange(40, dtype=np.int8), capture=True)
            expected = frame_ledger(self.schedule, n=n)
            self.assertEqual(observed["read"], expected["a8_column_demand_read_bytes"])
            self.assertEqual(observed["write"], expected["a8_tensor_write_bytes"])
            self.assertEqual(len(record.columns) + 1, len(expected["operators"]) + 1)


if __name__ == "__main__":
    (ROOT / "build/silence_gate_fair_r2_20261116/cost").mkdir(parents=True, exist_ok=True)
    unittest.main()
