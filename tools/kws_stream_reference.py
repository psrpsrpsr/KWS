#!/usr/bin/env python3
"""Packed-image stream executor with physical C4 rings and explicit sessions.

Runtime model inputs are the unchanged ABI-2 image/sidecar and the authenticated
stream companion only. No canonical graph, parameter tensor or golden value is
read by PackedStream. Convolution gathers one logical frame from tap ages;
operator post-processing uses the existing packed-image numeric implementation.
This is a numerical/commit oracle, not a cycle or ready/valid timing model.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import sys
from typing import Any

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import kws_abi2_reference as packed_ref
from tools.kws_stream_common import (DEFAULT_IMAGE, DEFAULT_MANIFEST, DEFAULT_OUT,
    StreamError, authenticate_schedule, read_json, require)


@dataclass
class FrameResult:
    epoch: int
    input_frame: int
    projection_frame: int
    decision_valid: bool
    window_start: int | None
    window_end: int | None
    startup_context: bool
    logits: np.ndarray | None
    projection: np.ndarray | None
    gap_sum: np.ndarray | None
    columns: dict[int, np.ndarray] = field(default_factory=dict)
    pre_lut: dict[int, np.ndarray] = field(default_factory=dict)

    def metadata(self):
        return dict(epoch=self.epoch, input_frame=self.input_frame,
            projection_frame=self.projection_frame, decision_valid=self.decision_valid,
            window_start=self.window_start, window_end=self.window_end,
            startup_context=self.startup_context, committed=True)


class PackedStream:
    """One frame at a time. STOP drops the pending look-ahead tail.

    start/stop/abort are explicit. A failed push invalidates the whole session;
    this models the first hardware profile's no-rollback contract. Physical SRAM
    intentionally survives start, while validity metadata and GAP sums reset.
    """

    def __init__(self, image: bytes, manifest: bytes, schedule: dict, *, allow_software_only: bool = False):
        authenticate_schedule(schedule, image, manifest)
        self.program = packed_ref.PackedProgram.from_bytes(image, manifest)
        self.numeric = packed_ref.PackedReference(self.program)
        # Detached, authenticated data avoids caller mutation during a session.
        import copy
        self.schedule = copy.deepcopy(schedule)
        self.model = self.schedule["model"]
        self.tensors = self.schedule["tensors"]
        self.steps = self.schedule["steps"]
        self._validate(allow_software_only=allow_software_only)
        self.storage = np.zeros((4, self.schedule["allocation"]["entries_per_bank"]), np.int8)
        self.tags = [np.full(t["depth"], -1, np.int64) for t in self.tensors]
        self.latest = [-1] * len(self.tensors)
        self.sum = np.zeros(self.model["pool_channels"], np.int64)
        self.active = False
        self.epoch = -1
        self.n = 0
        self.decisions = 0
        self._weights = {s["descriptor_id"]: self.numeric._weights(s["descriptor"], s["opcode"]).astype(np.int64)
            for s in self.steps if s["opcode"] in ("CONV2D", "PWCONV", "DWCONV", "FC")}

    @classmethod
    def from_files(cls, image_path=DEFAULT_IMAGE, manifest_path=DEFAULT_MANIFEST,
                   schedule_path=DEFAULT_OUT / "stream_schedule.json"):
        return cls(Path(image_path).read_bytes(), Path(manifest_path).read_bytes(), read_json(schedule_path))

    def _validate(self, *, allow_software_only):
        require(len(self.steps) == len(self.program.descriptors) == 69, "invalid step count")
        require(len(self.tensors) == 70, "invalid tensor count")
        require(self.model["input_tensor_id"] == 0 and self.model["pool_descriptor_id"] == 67
                and self.model["fc_descriptor_id"] == 68, "unsupported stream topology")
        require(self.model["gap_sum_bits"] == 32, "stream v1 uses ACC32 GAP state")
        require(type(self.model["decision_period"]) is int and self.model["decision_period"] > 0,
                "invalid decision period")
        require(0 <= self.model["decision_phase"] < self.model["decision_period"], "invalid decision phase")
        source = self.program.model_metadata["source"]
        for key in ("canonical_bundle_sha256", "canonical_manifest_sha256", "lowering_ir_sha256"):
            require(self.schedule["source"][key] == source[key], f"schedule source mismatch: {key}")
        next_entry = 0
        for index, tensor in enumerate(self.tensors):
            require(tensor["tensor_id"] == index, "tensor IDs must be dense")
            c, f = tensor["channels"], tensor["frequency"]
            require(type(c) is int and type(f) is int and c > 0 and f > 0, "bad tensor shape")
            require(type(tensor["depth"]) is int and tensor["depth"] > 0, "bad ring depth")
            require(tensor["base_entry"] == next_entry, "noncanonical/overlapping ring allocation")
            require(tensor["frame_entries_per_bank"] == f * ((c+3)//4), "bad C4 stride")
            require(tensor["layout"] == "WHC_C4" and tensor["buffer"] == "ACT_SRC", "bad ring layout")
            next_entry += tensor["depth"] * tensor["frame_entries_per_bank"]
        require(next_entry == self.schedule["allocation"]["entries_per_bank"] <= 8192,
                "ring allocation exceeds SRAM")
        for index, (step, actual) in enumerate(zip(self.steps, self.program.descriptors)):
            expected_descriptor = dict(actual)
            scheduled_descriptor = dict(step["descriptor"])
            expected_descriptor.setdefault("causal_w", 0)
            scheduled_descriptor.setdefault("causal_w", 0)
            require(step["descriptor_id"] == index and scheduled_descriptor == expected_descriptor,
                    "step descriptor differs from production image")
            require(step["raw_descriptor_hex"] == packed_ref.abi.descriptor_text_hex(
                    packed_ref.abi.pack_descriptor(dict(actual))), "raw descriptor mismatch")
            require(step["output_tensor_id"] == index+1, "bad output tensor mapping")
            dst = self.tensors[index+1]
            require(dst["lag"] == step["lag"], "output lag mismatch")
            require(dst["channels"] == actual["cout"] and dst["frequency"] == actual["hout"],
                    "output shape mismatch")
            expected_reads = 2 + actual["has_shortcut"] if step["opcode"] == "RESADD" else 1
            require(len(step["reads"]) == expected_reads, "bad read branch count")
            for branch, read in enumerate(step["reads"]):
                require(read["branch_id"] == branch and 0 <= read["tensor_id"] < index+1,
                        "read is not a preceding tensor")
                src = self.tensors[read["tensor_id"]]
                require(len(read["ages"]) == len(read["tap_offsets"]) > 0, "bad tap count")
                for age, tap in zip(read["ages"], read["tap_offsets"]):
                    require(type(age) is int and 0 <= age < src["depth"], "read outside ring")
                    require(age == step["lag"] - src["lag"] - tap, "inconsistent tap age")
        pool_src = self.tensors[self.model["pool_src_tensor_id"]]
        require(pool_src["depth"] == self.model["window_frames"]+1, "GAP ring must include newest plus W")
        require(pool_src["lag"] == self.model["decision_lag"], "decision lag mismatch")
        # Validate lag and past support separately. A zero-lookahead graph can
        # still depend on many pre-session frames at the start of a session.
        from tools.compile_kws_stream_schedule import _validate_rtl_schedule
        # The numerical oracle also supports decision thinning; the fixed RTL
        # contract is otherwise shared, so validate an equivalent period-1 view.
        from tools.kws_stream_common import seal_schedule
        import copy
        checked = copy.deepcopy(self.schedule)
        checked["model"].update(decision_period=1, decision_phase=0)
        _validate_rtl_schedule(seal_schedule(checked), allow_software_only=allow_software_only)

    def start(self, epoch: int | None = None):
        require(not self.active, "cannot START an active session")
        epoch = self.epoch+1 if epoch is None else epoch
        require(type(epoch) is int and epoch >= 0 and epoch != self.epoch, "START requires a new epoch")
        self.epoch = epoch
        self.n = self.decisions = 0
        self.latest[:] = [-1]*len(self.tensors)
        for tags in self.tags:
            tags.fill(-1)
        self.sum.fill(0)
        self.active = True

    def stop(self):
        require(self.active, "STOP requires an active session")
        self.active = False
        return dict(status="STOPPED", epoch=self.epoch, committed_frames=self.n,
                    decisions=self.decisions, eos_policy="DROP_TAIL")

    def abort(self):
        require(self.active, "ABORT requires an active session")
        self.active = False
        return dict(status="ABORTED", epoch=self.epoch, committed_frames=self.n,
                    decisions=self.decisions, resume_allowed=False)

    def _put(self, tid: int, q: int, value: np.ndarray):
        tensor = self.tensors[tid]
        c, f = tensor["channels"], tensor["frequency"]
        require(q >= 0 and value.shape == (c, f) and value.dtype == np.int8, "bad column write")
        slot = q % tensor["depth"]
        base = tensor["base_entry"] + slot*tensor["frame_entries_per_bank"]
        groups = (c+3)//4
        for channel in range(c):
            entries = base + np.arange(f)*groups + channel//4
            self.storage[channel%4, entries] = value[channel]
        self.tags[tid][slot] = q
        self.latest[tid] = q

    def read_age(self, tid: int, age: int) -> np.ndarray:
        tensor = self.tensors[tid]
        require(0 <= age < tensor["depth"], "read outside ring")
        q = self.n-tensor["lag"]-age
        c, f = tensor["channels"], tensor["frequency"]
        if q < 0:
            return np.zeros((c, f), np.int8)
        slot = q % tensor["depth"]
        require(self.tags[tid][slot] == q, f"stale/unwritten ring tensor={tid} q={q} at input={self.n}")
        require(q <= self.latest[tid], "read before producer")
        base = tensor["base_entry"] + slot*tensor["frame_entries_per_bank"]
        groups = (c+3)//4
        value = np.empty((c, f), np.int8)
        for channel in range(c):
            value[channel] = self.storage[channel%4, base+np.arange(f)*groups+channel//4]
        return value

    def _conv(self, step, supplied: np.ndarray | None = None):
        index = step["descriptor_id"]
        desc = step["descriptor"]
        params = self.program.parameter_programs[index]
        read = step["reads"][0]
        columns = ([supplied] if supplied is not None else
                   [self.read_age(read["tensor_id"], age) for age in read["ages"]])
        x = np.stack(columns, axis=2).astype(np.int64)
        kh, kw = self.numeric._kernel(desc)
        require(x.shape == (desc["cin"], desc["hin"], kw), "gather shape mismatch")
        dilation = 1 << desc["dilation_log2"]
        stride = 2 if desc["stride_h_2"] else 1
        pad_mode = packed_ref._enum_name(packed_ref.abi.PADS, desc["pad_mode"], "pad")
        pad = dilation*(kh-1)//2 if pad_mode == "SAME_ZERO" else 0
        gather = np.zeros((desc["cin"], desc["hout"], kh, kw), np.int64)
        for ki in range(kh):
            rows = np.arange(desc["hout"])*stride+ki*dilation-pad
            valid = (rows >= 0) & (rows < desc["hin"])
            gather[:, valid, ki, :] = x[:, rows[valid], :]
        if step["opcode"] == "DWCONV":
            acc = np.einsum("chkl,ckl->ch", gather, self._weights[index], dtype=np.int64)
        else:
            acc = np.einsum("chkl,ockl->oh", gather, self._weights[index], dtype=np.int64)
        if desc["fuse_bias"]:
            acc += np.array([r["bias"] for r in params["body"][:desc["cout"]]], np.int64)[:, None]
        acc = packed_ref._checked_int32(acc[None, :, :, None], "stream convolution")
        if desc["fuse_ssn"]:
            value, _ = self.numeric._ssn_postop(acc, desc, params)
            pre = None
        else:
            value, _, pre = self.numeric._regular_postop(acc, desc, params)
        return value[0, :, :, 0], None if pre is None else pre[0, :, :, 0]

    def _resadd(self, step):
        params = self.program.parameter_programs[step["descriptor_id"]]["body"]
        shift = max(p["shift"] for p in params)
        desc = step["descriptor"]
        numerator = np.zeros((desc["cout"], desc["hout"]), np.int64)
        low = high = 0
        for branch, (read, record) in enumerate(zip(step["reads"], params)):
            require(record["branch_id"] == branch and record["divisor"] == 1, "bad RESADD SCALE")
            value = self.read_age(read["tensor_id"], read["ages"][0]).astype(np.int64)
            factor = int(record["multiplier"]) << (shift-record["shift"])
            low += int(value.min())*factor
            high += int(value.max())*factor
            packed_ref._require_int64_range(low, high, "stream RESADD numerator")
            numerator += value*np.int64(factor)
        value = packed_ref.round_shift_rne(numerator, shift)
        if desc["fuse_relu"]:
            value = np.maximum(value, 0)
        return packed_ref._saturate_int8(value)[0]

    def push(self, column: np.ndarray, *, capture=False, frame_id: int | None = None) -> FrameResult:
        require(self.active, "FRAME requires an active session")
        if frame_id is not None:
            require(type(frame_id) is int and frame_id == self.n, "non-contiguous frame ID")
        value = np.asarray(column)
        require(value.dtype == np.int8 and value.shape in ((40,), (1, 40)), "input must be int8[40]")
        try:
            return self._push(value.reshape(1, 40), capture)
        except Exception:
            # Internal failures may have overwritten history. No fake rollback.
            self.active = False
            raise

    def _push(self, column, capture):
        n = self.n
        self._put(self.model["input_tensor_id"], n, column)
        columns, pre_lut = {}, {}
        for step in self.steps[:self.model["pool_descriptor_id"]]:
            q = n-step["lag"]
            if q < 0:
                continue
            opcode = step["opcode"]
            pre = None
            if opcode in ("CONV2D", "PWCONV", "DWCONV"):
                result, pre = self._conv(step)
            elif opcode == "AVGPOOL_H":
                read = step["reads"][0]
                source = self.read_age(read["tensor_id"], read["ages"][0])[None, :, :, None]
                result, _ = self.numeric._pool(source, step["descriptor"],
                    self.program.parameter_programs[step["descriptor_id"]], opcode)
                result = result[0, :, :, 0]
            elif opcode == "RESADD":
                result = self._resadd(step)
            else:
                raise StreamError(f"unsupported frame opcode {opcode}")
            self._put(step["output_tensor_id"], q, result)
            if capture:
                columns[step["descriptor_id"]] = result.copy()
                if pre is not None:
                    pre_lut[step["descriptor_id"]] = pre.copy()

        q = n-self.model["decision_lag"]
        logits = projection = gap_sum = None
        if q >= 0:
            src = self.model["pool_src_tensor_id"]
            projection = self.read_age(src, 0).reshape(-1)
            old = self.read_age(src, self.model["window_frames"]).reshape(-1)
            self.sum += projection.astype(np.int64)-old.astype(np.int64)
            packed_ref._checked_int32(self.sum, "stream GAP sum")
            gap_sum = self.sum.copy()
        decision = (q >= self.model["window_frames"]-1 and
                    (q-(self.model["window_frames"]-1)) % self.model["decision_period"] ==
                    self.model["decision_phase"])
        # GAP is a state update on every projection, including the partial
        # startup window. Its quantized scratch column is also written every
        # time; only the classifier waits for a complete window.
        if q >= 0:
            step = self.steps[self.model["pool_descriptor_id"]]
            record = self.program.parameter_programs[step["descriptor_id"]]["body"][0]
            pooled = self.numeric._scale_accumulator(self.sum[:, None], record, label="stream GAP")
            if step["descriptor"]["fuse_relu"]:
                pooled = np.maximum(pooled, 0)
            pooled = packed_ref._saturate_int8(pooled)[0]
            self._put(step["output_tensor_id"], q, pooled)
            if capture:
                columns[step["descriptor_id"]] = pooled.copy()
        if decision:
            fc = self.steps[self.model["fc_descriptor_id"]]
            logits_column, _ = self._conv(fc, pooled)
            self._put(fc["output_tensor_id"], q, logits_column)
            logits = logits_column.reshape(-1).copy()
            if capture:
                columns[fc["descriptor_id"]] = logits_column.copy()
            self.decisions += 1
        # Atomic *external* commit. No observer sees earlier partial columns.
        self.n += 1
        return FrameResult(self.epoch, n, q, decision,
            q-self.model["window_frames"]+1 if decision else None, q if decision else None,
            n < self.model["first_full_context_input_frame"], logits, projection, gap_sum,
            columns, pre_lut)


def execute_stream(machine: PackedStream, features: np.ndarray, *, epoch=None, capture=False):
    require(features.dtype == np.int8 and features.ndim == 2 and features.shape[0] == 40,
            "features must be int8[40,T]")
    machine.start(epoch)
    results = [machine.push(features[:, n], frame_id=n, capture=capture)
               for n in range(features.shape[1])]
    terminal = machine.stop()
    return results, terminal
