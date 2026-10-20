"""Independent schedule, source-binding and generated-ROM checks (unittest)."""
from __future__ import annotations

import copy
from contextlib import contextmanager
from pathlib import Path
import re
import unittest
import uuid

from tools.compile_kws_stream_schedule import compile_schedule, export_schedule
from tools.kws_stream_common import (DEFAULT_IMAGE, DEFAULT_MANIFEST, DEFAULT_LOWERING,
    ROOT, PROFILE, StreamError, canonical_bytes, read_json, seal_schedule)
from tools.kws_stream_fixture import _reference_modules
from tools.kws_stream_reference import PackedStream


@contextmanager
def _test_directory():
    # tempfile's mode-0700 mkdir can deny the Windows sandbox's secondary token.
    # A normal inherited-ACL directory works; retain it as a small audit artifact.
    path = ROOT/"build/kws_stream_v1/test_runs"/uuid.uuid4().hex
    path.mkdir(parents=True)
    yield path


class StreamScheduleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.schedule = compile_schedule()
        cls.image = DEFAULT_IMAGE.read_bytes()
        cls.manifest = DEFAULT_MANIFEST.read_bytes()

    def assert_export_rejected(self, path, value, message, *, reseal=True):
        changed = copy.deepcopy(self.schedule)
        target = changed
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = value
        if reseal:
            changed = seal_schedule(changed)
        with _test_directory() as temp:
            out = temp/"rejected"
            include = temp/"generated/schedule.svh"
            with self.assertRaisesRegex(StreamError, message):
                export_schedule(changed, out, generated_include=include)
            self.assertFalse(out.exists(), "reject must precede all artifact writes")
            self.assertFalse(include.exists(), "reject must not replace production ROM")

    def test_export_rejects_profile_digest_and_decision_policy_before_writing(self):
        for path, value, message in (
            (("format",), "other", "profile"),
            (("profile",), "recompute", "profile"),
            (("model", "decision_period"), 2, "decision_period"),
            (("model", "decision_period"), 0, "decision_period"),
            (("model", "decision_phase"), 1, "decision_phase"),
            (("model", "eos_policy"), "ZERO_INPUT_FLUSH", "topology"),
        ):
            with self.subTest(path=path, value=value):
                self.assert_export_rejected(path, value, message)
        self.assert_export_rejected(("model", "decision_lag"), 57, "digest mismatch", reseal=False)

    def test_export_rejects_unsupported_topology_and_packet_shapes(self):
        for path, value, message in (
            (("model", "window_frames"), 100, "topology"),
            (("model", "pool_channels"), 31, "topology"),
            (("model", "input_tensor_id"), 1, "topology"),
            (("model", "pool_src_tensor_id"), 66, "topology"),
            (("model", "pool_descriptor_id"), 66, "topology"),
            (("model", "fc_descriptor_id"), 67, "topology"),
            (("steps",), self.schedule["steps"][:-1], "topology"),
            (("tensors",), self.schedule["tensors"][:-1], "topology"),
            (("tensors", 0, "frequency"), 39, "packet shape"),
            (("tensors", 0, "channels"), 2, "packet shape"),
            (("tensors", 69, "frame_bytes"), 11, "packet shape"),
        ):
            with self.subTest(path=path):
                self.assert_export_rejected(path, value, message)

    def test_export_rejects_address_overflow_and_zero_ring(self):
        for path, value, message in (
            (("allocation", "banks"), 2, "allocation"),
            (("allocation", "entries_per_bank"), 0, "allocation"),
            (("allocation", "entries_per_bank"), 8193, "allocation"),
            (("allocation", "entries_per_bank"), 4894, "bounded arithmetic"),
            (("tensors", 69, "base_entry"), -1, "bounded arithmetic"),
            (("tensors", 69, "base_entry"), 8192, "bounded arithmetic"),
            (("tensors", 69, "depth"), 0, "bounded arithmetic"),
            (("tensors", 69, "frame_entries_per_bank"), 8192, "bounded arithmetic"),
        ):
            with self.subTest(path=path, value=value):
                self.assert_export_rejected(path, value, message)

    def test_export_rejects_age_beyond_single_wrap_and_invalid_tensor(self):
        for path, value in (
            (("steps", 0, "reads", 0, "ages"), [-1, 3, 2, 1, 0]),
            (("steps", 0, "reads", 0, "ages"), [5, 3, 2, 1, 0]),
            (("steps", 67, "reads", 0, "ages"), [0, 102]),
            (("steps", 0, "reads", 0, "tensor_id"), -1),
            (("steps", 0, "reads", 0, "tensor_id"), 70),
        ):
            with self.subTest(path=path, value=value):
                self.assert_export_rejected(path, value, "one-wrap span")

    def test_export_rejects_fixed_metadata_and_noninteger_values(self):
        for path, value in (
            (("version",), 2), (("version",), True),
            (("model", "decision_lag"), 57),
            (("model", "gap_sum_bits"), 16),
            (("model", "gap_ring_policy"), "READ_OLD_BEFORE_OVERWRITE"),
            (("model", "output_tensor_id"), 68),
            (("model", "first_decision_input_frame"), 157),
            (("model", "first_full_context_input_frame"), 215),
            (("model", "parameter_records"), 1699),
            (("model", "lut_bytes"), 3071),
            (("model", "decision_period"), True),
            (("model", "decision_period"), 1.0),
            (("allocation", "banks"), 4.0),
            (("tensors", 0, "depth"), 5.0),
            (("steps", 0, "descriptor_id"), False),
            (("steps", 0, "reads", 0, "ages"), [4.0, 3, 2, 1, 0]),
            (("source", "image_sha256"), "z"*64),
            (("source", "model_id"), True),
            (("source", "output_math_version"), 2),
        ):
            with self.subTest(path=path, value=value):
                self.assert_export_rejected(path, value, "RTL")

    def test_export_rejects_aliasing_ids_descriptor_and_rom_truncation(self):
        first_reads = self.schedule["steps"][0]["reads"]
        for path, value in (
            (("tensors", 1, "base_entry"), 0),
            (("tensors", 1, "tensor_id"), 2),
            (("tensors", 69, "frame_entries_per_bank"), 2),
            (("tensors", 1, "layout"), "NCHW"),
            (("tensors", 1, "buffer"), "ACT_DST"),
            (("steps", 0, "descriptor_id"), 1),
            (("steps", 0, "output_tensor_id"), 2),
            (("steps", 0, "raw_descriptor_hex"), "0"*32),
            (("steps", 0, "descriptor", "cout"), 0),
            (("steps", 0, "opcode"), "PWCONV"),
            (("steps", 0, "engine"), "NFU"),
            (("steps", 0, "mode"), "DECISION"),
            (("steps", 0, "lag"), 1),
            (("steps", 0, "reads"), []),
            (("steps", 0, "reads"), first_reads*4),
            (("steps", 0, "reads"), None),
            (("steps", 0, "reads", 0, "ages"), [4, 3, 2, 1, 0, 0]),
            (("steps", 0, "reads", 0, "ages"), [0, 0, 0, 0, 0]),
            (("steps", 0, "reads", 0, "tap_offsets"), [0, 0, 0, 0, 0]),
            (("steps", 0, "reads", 0, "branch_id"), 1),
            (("steps", 0, "reads", 0, "broadcast_frequency"), True),
            (("steps", 68, "reads", 0, "tensor_id"), 69),
        ):
            with self.subTest(path=path):
                self.assert_export_rejected(path, value, "RTL")

    def test_production_identity_and_reference_schedule(self):
        bc, _, fm = _reference_modules()
        from tools.kws_stream_common import DEFAULT_BUNDLE
        reference = fm.schedule(bc.load_bundle(DEFAULT_BUNDLE))
        for tensor in self.schedule["tensors"]:
            if not tensor["decision_level"]:
                self.assertEqual(tensor["lag"], reference["lag"][tensor["name"]])
                self.assertEqual(tensor["depth"], reference["depth"][tensor["name"]])
        self.assertEqual(self.schedule["source"]["canonical_bundle_sha256"],
            "196c0577b0aecaf5943b672b24e0b450bc4fe9ad78aaa70001b0bb7fe51b9f07")
        self.assertEqual(self.schedule["allocation"]["history_bytes_by_kind"],
                         dict(line=2480, delay=9040, window=3232))
        self.assertEqual(self.schedule["allocation"]["history_bytes"], 14752)

    def test_c4_allocation_and_pool_overwrite_contract(self):
        tensors = self.schedule["tensors"]
        previous_end = 0
        for tensor in tensors:
            self.assertEqual(tensor["base_entry"], previous_end)
            previous_end += tensor["depth"]*tensor["frame_entries_per_bank"]
        self.assertEqual(previous_end, 4895)
        self.assertEqual(len(tensors), 70)
        self.assertEqual(tensors[0]["depth"], 5)
        self.assertEqual(tensors[67]["depth"], 102)
        self.assertEqual([t["depth"] for t in tensors[68:]], [1, 1])
        self.assertEqual(self.schedule["steps"][0]["reads"][0]["ages"], [4,3,2,1,0])
        self.assertEqual(self.schedule["steps"][67]["reads"][0]["ages"], [0,101])
        self.assertEqual(self.schedule["steps"][67]["frame_descriptor"]["width"], 101)

    def test_fused_numeric_boundaries_and_residual_branch_order(self):
        steps, tensors = self.schedule["steps"], self.schedule["tensors"]
        self.assertEqual(sum(s["pre_lut_node"] is not None for s in steps), 12)
        for step in steps:
            if step["opcode"] == "RESADD":
                names = [tensors[r["tensor_id"]]["name"] for r in step["reads"]]
                self.assertTrue(names[0].endswith("pointwise"))
                self.assertTrue(names[1].endswith("spatial_ssn"))
                if len(names) == 3:
                    self.assertTrue(names[2].endswith("residual"))
                self.assertEqual([r["branch_id"] for r in step["reads"]], list(range(len(names))))

    def test_compilation_deterministic(self):
        self.assertEqual(canonical_bytes(self.schedule), canonical_bytes(compile_schedule()))

    def test_reject_forged_lowering_and_alternate_bundle(self):
        with _test_directory() as temp:
            path = Path(temp)/"ir.json"
            altered = read_json(DEFAULT_LOWERING)
            altered["descriptors"][0]["abi_shape_projection"]["cin"] += 1
            path.write_bytes(canonical_bytes(altered))
            with self.assertRaisesRegex(StreamError, "lowering IR differs"):
                compile_schedule(lowering_path=path)
        # The alternate recognition bundle is not the production model. Supplying
        # the old lowering must fail before creating any output.
        with self.assertRaises((StreamError, ValueError)):
            compile_schedule(bundle_dir=ROOT/"kws-stream-eval-20261013/bundle/frontend_alternate/network")

    def test_reject_tampered_schedule_and_image(self):
        changed = copy.deepcopy(self.schedule)
        changed["tensors"][0]["depth"] = 4
        with self.assertRaisesRegex(StreamError, "digest mismatch"):
            PackedStream(self.image, self.manifest, changed)
        changed = seal_schedule(changed)
        with self.assertRaisesRegex(StreamError, "allocation"):
            PackedStream(self.image, self.manifest, changed)
        bad_image = self.image[:-1]+bytes([self.image[-1] ^ 1])
        with self.assertRaisesRegex(StreamError, "image hash mismatch"):
            PackedStream(bad_image, self.manifest, self.schedule)

    def test_constant_rom_is_reproducible_without_readmem(self):
        with _test_directory() as temp:
            export_schedule(self.schedule, temp, generated_include=None)
            text = (Path(temp)/"kws_stream_schedule_rom.svh").read_text()
            self.assertNotIn("$readmem", text)
            self.assertIn("STREAM_TOTAL_ENTRIES = 4895", text)
            self.assertIn("STREAM_PARAMETER_RECORDS = 1700", text)
            self.assertIn("STREAM_LUT_BYTES = 3072", text)
            self.assertIn("function automatic integer stream_read_age", text)
            self.assertIn(self.schedule["source"]["image_sha256"], text)
            self.assertEqual(read_json(Path(temp)/"stream_schedule.json"), self.schedule)

    def test_fixed_rtl_profile_and_physical_pointer_widths(self):
        schedule = self.schedule
        model = schedule["model"]
        self.assertEqual(schedule["profile"], PROFILE)
        self.assertEqual((model["decision_period"], model["decision_phase"]), (1, 0))
        self.assertEqual((model["decision_lag"], model["window_frames"]), (58, 101))
        self.assertEqual((model["input_tensor_id"], model["pool_descriptor_id"],
                          model["fc_descriptor_id"]), (0, 67, 68))
        self.assertEqual(model["eos_policy"], "DROP_TAIL")
        self.assertEqual(model["gap_ring_policy"], "DEPTH_W_PLUS_ONE_WRITE_NEW_BEFORE_READ_OLD")
        self.assertEqual((model["pool_channels"], model["gap_sum_bits"]), (32, 32))
        tensors = schedule["tensors"]
        self.assertEqual((tensors[0]["channels"], tensors[0]["frequency"]), (1, 40))
        self.assertEqual([t["depth"] for t in tensors[68:]], [1, 1])
        for tensor in tensors:
            stride = tensor["frame_entries_per_bank"]
            span = tensor["depth"]*stride
            origin = tensor["base_entry"]
            self.assertTrue(0 < stride <= span < 1 << 13)
            self.assertTrue(0 <= origin < 1 << 13)
            self.assertLessEqual(origin+span, schedule["allocation"]["entries_per_bank"])
            self.assertLessEqual(origin+span, 1 << 13)
        self.assertEqual(max(t["depth"]*t["frame_entries_per_bank"] for t in tensors), 816)

    def test_physical_pointer_equals_slot_ring_for_every_slot_and_age(self):
        # Exercise every possible pointer and age, including startup reads whose
        # payload is masked and the GAP old-column delta equal to the full span.
        # The expected side uses modulo slots; the candidate uses subtraction
        # and one conditional span addition, exactly the new RTL arithmetic.
        checks = 0
        for tensor in self.schedule["tensors"]:
            depth, stride = tensor["depth"], tensor["frame_entries_per_bank"]
            origin, span = tensor["base_entry"], depth*stride
            for slot in range(depth):
                next_base = origin+slot*stride
                following, limit = next_base+stride, origin+span
                self.assertLess(following, 1 << 14)
                self.assertLess(limit, 1 << 14)
                advanced = origin if following >= limit else following
                self.assertEqual(advanced, origin+((slot+1) % depth)*stride)
                for age in range(depth):
                    delta = (age+1)*stride
                    self.assertTrue(0 < delta <= span < 1 << 13)
                    offset = next_base-origin-delta
                    self.assertTrue(-(1 << 14) <= offset < 1 << 14)
                    if offset < 0:
                        offset += span
                    self.assertTrue(0 <= offset < span)
                    address = origin+offset
                    self.assertLess(address, 1 << 13)
                    self.assertEqual(address, origin+((slot-1-age) % depth)*stride)
                    checks += 1
        self.assertGreater(checks, 10000)

    def test_generated_span_and_delta_rom_matches_every_schedule_read(self):
        with _test_directory() as temp:
            export_schedule(self.schedule, temp, generated_include=None)
            text = (Path(temp)/"kws_stream_schedule_rom.svh").read_text()
        def values(name):
            match = re.search(r"function automatic logic \[12:0\] "+name+
                              r"\(input integer index\);(.*?)endfunction", text, re.S)
            self.assertIsNotNone(match, name)
            rows = [(int(i), int(v)) for i, v in re.findall(
                r"\b(\d+): "+name+r" = 13'd(\d+);", match.group(1))]
            self.assertEqual([i for i, _ in rows], list(range(len(rows))))
            return [v for _, v in rows]
        tensors = self.schedule["tensors"]
        spans = values("stream_tensor_span")
        deltas = values("kws_stream_read_delta")
        self.assertEqual(spans, [t["depth"]*t["frame_entries_per_bank"] for t in tensors])
        self.assertEqual(len(deltas), 69*3*5)
        for step in self.schedule["steps"]:
            self.assertLessEqual(len(step["reads"]), 3)
            for branch in range(3):
                read = step["reads"][branch] if branch < len(step["reads"]) else None
                tid = read["tensor_id"] if read else 0
                ages = read["ages"] if read else []
                self.assertLessEqual(len(ages), 5)
                for tap in range(5):
                    index = (step["descriptor_id"]*3+branch)*5+tap
                    age = ages[tap] if tap < len(ages) else 0
                    self.assertEqual(deltas[index], (age+1)*tensors[tid]["frame_entries_per_bank"])
                    self.assertTrue(0 < deltas[index] <= spans[tid] < 1 << 13)
        pool = self.schedule["model"]["pool_src_tensor_id"]
        old_delta = (self.schedule["model"]["window_frames"]+1)*tensors[pool]["frame_entries_per_bank"]
        self.assertEqual(old_delta, spans[pool])
        # The semantic companion was not changed by this physical optimization.
        self.assertEqual(self.schedule["schedule_sha256"],
                         "09f5eed7dde67f8b2f9fb594d2fd7491662a4d7d908578745d44ea58b005ca27")


if __name__ == "__main__":
    unittest.main()
