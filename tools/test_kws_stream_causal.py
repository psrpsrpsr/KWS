"""Temporal/profile tests; synthetic descriptors do not claim model accuracy."""
from __future__ import annotations

import copy
from pathlib import Path
import unittest
import uuid

from tools.compile_kws_stream_schedule import (
    _validate_rtl_schedule, export_schedule, temporal_support, abi)
from tools.kws_stream_common import (
    CAUSAL_PROFILE, DEFAULT_OUT, ROOT, StreamError, read_json, seal_schedule,
    sha256, write_json)
from scripts.run_kws_stream_rtl import validate_schedule_selection
from scripts.run_kws_stream_sta import collect, snapshot


def synthetic_causal_schedule():
    """Change only geometry to exercise the migrated compiler/validator.

    Image/bundle hashes deliberately still identify the old assets; this
    synthetic schedule must never be used to execute PackedStream or an RTL
    model. Actual causal assets receive separate authenticated E2E fixtures.
    """
    value = read_json(DEFAULT_OUT/"stream_schedule.json")
    value = copy.deepcopy(value)
    value["profile"] = CAUSAL_PROFILE
    value["source"]["abi_schema_sha256"] = abi.SCHEMA_SHA256
    tensors = value["tensors"]
    for tensor in tensors:
        tensor.update(lag=0, depth=1, state_kind="scratch")
    for step in value["steps"]:
        desc = step["descriptor"]
        step["lag"] = 0
        kw = abi.KERNEL_SIZE_BY_CODE[desc["kernel_w_code"]]
        conv = step["opcode"] in ("CONV2D", "PWCONV", "DWCONV", "FC")
        desc["causal_w"] = int(conv and kw > 1)
        if conv:
            d = 1 << desc["dilation_log2"]
            taps = [d*(j-kw+1) for j in range(kw)]
        else:
            taps = [0, -101] if step["opcode"] == "GAP_W" else [0]
        step["raw_descriptor_hex"] = abi.descriptor_text_hex(abi.pack_descriptor(desc))
        for read in step["reads"]:
            read["tap_offsets"] = taps[:]
            read["ages"] = [-i for i in taps]
            src = tensors[read["tensor_id"]]
            if max(read["ages"])+1 > src["depth"]:
                src["depth"] = max(read["ages"])+1
                src["state_kind"] = "window" if step["opcode"] == "GAP_W" else "line"
    offset = 0
    for tensor in tensors:
        tensor["base_entry"] = offset
        offset += tensor["depth"]*tensor["frame_entries_per_bank"]
        tensor.update(history_frames=tensor["depth"]-1,
            history_bytes=(tensor["depth"]-1)*tensor["frame_bytes"],
            allocated_bytes=4*tensor["depth"]*tensor["frame_entries_per_bank"])
    # Independent set expansion, rather than the compiler's interval helper.
    dependencies = [{0}]
    for step in value["steps"]:
        taps = [0] if step["opcode"] == "GAP_W" else step["reads"][0]["tap_offsets"]
        dependencies.append({x+t for r in step["reads"]
                             for x in dependencies[r["tensor_id"]] for t in taps})
    for tensor, dep in zip(tensors, dependencies):
        tensor.update(past_context_frames=-min(dep), future_context_frames=max(dep))
    value["model"].update(decision_lag=0, first_decision_input_frame=100,
        first_full_context_input_frame=216, past_context_frames=116, future_context_frames=0)
    value["allocation"].update(entries_per_bank=offset, total_physical_bytes=4*offset,
        history_bytes=sum(t["history_bytes"] for t in tensors),
        history_bytes_by_kind={k:sum(t["history_bytes"] for t in tensors if t["state_kind"] == k)
                               for k in ("line", "delay", "window")})
    return seal_schedule(value), dependencies


class CausalStreamContractTests(unittest.TestCase):
    def test_independent_dependency_propagation_and_ring_ledger(self):
        schedule, dependencies = synthetic_causal_schedule()
        _validate_rtl_schedule(schedule)
        support = temporal_support(schedule)
        self.assertEqual(support, [(-min(d), max(d)) for d in dependencies])
        self.assertEqual(dependencies[67], set(range(-116, 1)))
        self.assertTrue(all(max(d) == 0 for d in dependencies))
        self.assertEqual(schedule["allocation"]["entries_per_bank"], 2635)
        self.assertEqual(schedule["allocation"]["total_physical_bytes"], 10540)
        self.assertEqual(schedule["allocation"]["history_bytes_by_kind"],
                         dict(line=2480, delay=0, window=3232))
        self.assertEqual(schedule["tensors"][67]["depth"], 102)
        for step in schedule["steps"]:
            if step["opcode"] == "RESADD":
                self.assertTrue(all(read["ages"] == [0] for read in step["reads"]))

    def test_causal_first_window_and_clean_window_are_distinct(self):
        schedule, _ = synthetic_causal_schedule()
        model = schedule["model"]
        for frames in (0, 1, 99, 100, 101, 102, 116, 117, 216, 217, 360):
            decisions = [n for n in range(frames)
                         if n >= model["first_decision_input_frame"]]
            self.assertEqual(len(decisions), max(0, frames-100))
        # At first clean n=216, the earliest projection q=116 has support [0,116].
        self.assertEqual(216-100-116, 0)
        for invalid in (100, 215, 217):
            changed = copy.deepcopy(schedule)
            changed["model"]["first_full_context_input_frame"] = invalid
            with self.assertRaisesRegex(StreamError, "RTL"):
                _validate_rtl_schedule(seal_schedule(changed))

    def test_reject_profile_tap_age_history_and_depth_mismatches(self):
        schedule, _ = synthetic_causal_schedule()
        mutations = (
            lambda s: s["model"].update(past_context_frames=0),
            lambda s: s["tensors"][67].update(past_context_frames=115),
            lambda s: s["steps"][0]["reads"][0].update(tap_offsets=[0,-1,-2,-3,-4]),
            lambda s: s["steps"][0]["reads"][0].update(ages=[-1,3,2,1,0]),
            lambda s: s["tensors"][0].update(depth=4),
            lambda s: s["steps"][0]["descriptor"].update(causal_w=0),
            lambda s: s["model"].update(decision_lag=58),
        )
        for mutate in mutations:
            changed = copy.deepcopy(schedule)
            mutate(changed)
            with self.subTest(mutate=mutate), self.assertRaises(StreamError):
                _validate_rtl_schedule(seal_schedule(changed))

    def test_export_preserves_legacy_rom_and_emits_explicit_context(self):
        schedule, _ = synthetic_causal_schedule()
        old = ROOT/"generated/stream/kws_stream_schedule.svh"
        before = sha256(old.read_bytes())
        out = ROOT/"build/kws_causal_v1/test_runs"/uuid.uuid4().hex
        export_schedule(schedule, out)
        text = (out/"kws_stream_schedule_rom.svh").read_text()
        self.assertIn("STREAM_LAG = 0;", text)
        self.assertIn("STREAM_PAST_CONTEXT_FRAMES = 116;", text)
        self.assertIn("STREAM_FIRST_DECISION_INPUT_FRAME = 100;", text)
        self.assertIn("STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME = 216;", text)
        self.assertEqual(sha256(old.read_bytes()), before)
        with self.assertRaisesRegex(StreamError, "--schedule-include"):
            validate_schedule_selection(out, None)
        result = validate_schedule_selection(out, out/"kws_stream_schedule_rom.svh")
        self.assertEqual(result["profile"], CAUSAL_PROFILE)
        with self.assertRaisesRegex(StreamError, "ROM differs"):
            validate_schedule_selection(out, old)
        changed = out/"tampered.svh"
        changed.write_text(text.replace("STREAM_PAST_CONTEXT_FRAMES = 116",
                                        "STREAM_PAST_CONTEXT_FRAMES = 0"), encoding="ascii")
        with self.assertRaisesRegex(StreamError, "regenerated"):
            validate_schedule_selection(out, changed)

    def test_model_fixture_mismatch_is_rejected_before_simulation(self):
        schedule, _ = synthetic_causal_schedule()
        out = ROOT/"build/kws_causal_v1/test_runs"/uuid.uuid4().hex
        export_schedule(schedule, out)
        write_json(out/"model/model_manifest.json",
                   dict(image_sha256="0"*64, image_manifest_sha256="0"*64))
        with self.assertRaisesRegex(StreamError, "banks differ"):
            validate_schedule_selection(out, out/"kws_stream_schedule_rom.svh")

    def test_sta_freezes_selected_rom_without_changing_source_profile(self):
        default = collect(ROOT, "rtl/kws/stream/files.f", "kws_npu_stream_top")
        self.assertIn("generated/stream/kws_stream_schedule.svh", default["payloads"])
        self.assertNotIn("generated/stream/kws_stream_selected_schedule.svh", default["payloads"])
        schedule, _ = synthetic_causal_schedule()
        out = ROOT/"build/kws_causal_v1/test_runs"/uuid.uuid4().hex
        export_schedule(schedule, out)
        selected = out/"kws_stream_schedule_rom.svh"
        target = {"npu": ("kws_npu_stream_top", "rtl/kws/stream/files.f")}
        manifest = snapshot(ROOT, out/"sta", target, selected)
        record = next(r for r in manifest["files"]
                      if r["path"] == "generated/stream/kws_stream_selected_schedule.svh")
        self.assertEqual(record["source_path"], selected.relative_to(ROOT).as_posix())
        frozen = Path(manifest["snapshot_root"])/record["path"]
        self.assertEqual(frozen.read_bytes(), selected.read_bytes())
        self.assertEqual(record["sha256"], sha256(selected.read_bytes()))


if __name__ == "__main__":
    unittest.main()
