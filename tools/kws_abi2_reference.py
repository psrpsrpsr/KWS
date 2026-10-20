#!/usr/bin/env python3
"""Independent integer executor for a packed KWS NPU ABI-2 image.

The executor deliberately has only two model inputs: ``model_image.bin`` and
its hash-bound sidecar manifest.  Descriptors, weights, typed parameters and
LUTs are reconstructed from their physical bank sections after the generic
packer and generated ABI validator accept the image.  No lowering IR, graph
manifest, checkpoint, or canonical tensor bundle is consulted at runtime.
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import hashlib
import json
from pathlib import Path
import sys
from typing import Any, Mapping, Sequence

import numpy as np


ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

try:
    from tools import gen_npu_image_v2 as image_packer
except ModuleNotFoundError:  # pragma: no cover - direct execution from tools/
    import gen_npu_image_v2 as image_packer


abi = image_packer.abi

INT32_MIN = -(1 << 31)
INT32_MAX = (1 << 31) - 1
INT64_MIN = -(1 << 63)
INT64_MAX = (1 << 63) - 1


class ReferenceModelError(ValueError):
    """A validated image cannot be executed under the frozen integer contract."""


class NumericOverflowError(ReferenceModelError):
    """An architectural ACC32 or INT64 boundary was exceeded."""


@dataclass(frozen=True)
class TensorTrace:
    descriptor_index: int
    opcode: str
    shape: tuple[int, ...]
    elements: int
    sha256: str
    minimum: int
    maximum: int
    saturation_count: int

    def to_dict(self) -> dict[str, Any]:
        value = asdict(self)
        value["shape"] = list(self.shape)
        return value


@dataclass(frozen=True)
class CheckpointTrace:
    descriptor_index: int
    kind: str
    shape: tuple[int, ...]
    elements: int
    sha256: str
    minimum: int
    maximum: int
    saturation_count: int

    def to_dict(self) -> dict[str, Any]:
        value = asdict(self)
        value["shape"] = list(self.shape)
        return value


@dataclass(frozen=True)
class RunResult:
    output_nchw: np.ndarray
    descriptor_traces: tuple[TensorTrace, ...]
    pre_lut_checkpoints: tuple[CheckpointTrace, ...]
    descriptor_outputs: tuple[np.ndarray, ...] | None = None
    pre_lut_tensors: tuple[tuple[int, np.ndarray], ...] | None = None

    def trace_document(self) -> dict[str, Any]:
        return {
            "descriptor_traces": [item.to_dict() for item in self.descriptor_traces],
            "pre_lut_checkpoints": [
                item.to_dict() for item in self.pre_lut_checkpoints
            ],
            "output": _tensor_summary(self.output_nchw),
        }


@dataclass(frozen=True)
class PackedProgram:
    """Validated, physically decoded view of one model image."""

    descriptors: tuple[Mapping[str, Any], ...]
    parameter_programs: tuple[Mapping[str, Any], ...]
    logical_weights: bytes
    lut_backing: bytes
    manifest: Mapping[str, Any]
    model_metadata: Mapping[str, Any] | None
    model_id: int
    program_id: int

    @classmethod
    def from_bytes(cls, image_bytes: bytes, manifest_bytes: bytes) -> "PackedProgram":
        """Validate then decode an image without accepting any model side input."""

        if getattr(abi, "OUTPUT_MATH_VERSION", None) != 1:
            raise ReferenceModelError(
                "reference supports only frozen ABI OUTPUT_MATH_VERSION=1"
            )
        try:
            validated = image_packer.validate_image(
                image_bytes, manifest_bytes=manifest_bytes
            )
        except (image_packer.ImagePackerError, abi.AbiError) as exc:
            raise ReferenceModelError(f"packed image validation failed: {exc}") from exc

        image = bytes(image_bytes)
        manifest = validated["manifest"]
        reverse_sections = {code: name for name, code in abi.SECTION_TYPES.items()}
        section_payloads: dict[str, bytes] = {}
        for entry in validated["sections"]:
            name = reverse_sections[entry["section_type"]]
            start = entry["offset"]
            section_payloads[name] = image[start : start + entry["length"]]

        logical_weight_count = manifest["logical_used_bytes"]["weights"]
        weight_banks = [section_payloads[f"WEIGHT_BANK{bank}"] for bank in range(4)]
        logical_weights = bytearray(logical_weight_count)
        for address in range(logical_weight_count):
            row, bank, byte_select = abi.weight_physical_location(address)
            logical_weights[address] = weight_banks[bank][
                row * abi.SPAD_WORD_BYTES + byte_select
            ]

        lut_used = manifest["logical_used_bytes"]["lut"]
        lut_backing = section_payloads["LUT_BACKING"][:lut_used]
        metadata: Mapping[str, Any] | None = None
        if manifest.get("model_metadata_encoding") == "canonical-json":
            try:
                metadata = abi.validate_manifest_bytes(section_payloads["MODEL_METADATA"])
            except abi.AbiError as exc:  # generic packer should already reject this
                raise ReferenceModelError(f"MODEL_METADATA decode failed: {exc}") from exc
        descriptors = tuple(validated["descriptors"])
        programs = tuple(validated["parameter_programs"])
        if len(descriptors) != len(programs):
            raise ReferenceModelError("descriptor/parameter-program count mismatch")
        dense_opcodes = frozenset(("CONV2D", "PWCONV", "FC"))
        for index, descriptor in enumerate(descriptors):
            opcode = _enum_name(abi.OPCODES, descriptor["opcode"], "opcode")
            engine = _enum_name(abi.ENGINES, descriptor["engine"], "engine")
            expected_engine = "CIM" if opcode in dense_opcodes else "NFU"
            if opcode == "NOP" or engine != expected_engine:
                raise ReferenceModelError(
                    f"descriptor[{index}] {opcode}/{engine} violates the "
                    f"dense-CIM hybrid policy (expected {expected_engine})"
                )
            if opcode == "COPY" and any(
                bool(descriptor[name])
                for name in ("fuse_bias", "fuse_bn", "fuse_ssn", "fuse_relu", "fuse_silu")
            ):
                raise ReferenceModelError(
                    f"descriptor[{index}] COPY must be bit-exact with all fuse flags zero"
                )

        return cls(
            descriptors=descriptors,
            parameter_programs=programs,
            logical_weights=bytes(logical_weights),
            lut_backing=bytes(lut_backing),
            manifest=manifest,
            model_metadata=metadata,
            model_id=validated["header"]["model_id"],
            program_id=validated["header"]["program_id"],
        )

    @classmethod
    def from_files(
        cls, image_path: str | Path, manifest_path: str | Path
    ) -> "PackedProgram":
        return cls.from_bytes(
            Path(image_path).read_bytes(), Path(manifest_path).read_bytes()
        )

    def run(
        self,
        input_tensor: np.ndarray,
        *,
        layout: str = "NCHW",
        capture_tensors: bool = False,
    ) -> RunResult:
        return PackedReference(self).run(
            input_tensor, layout=layout, capture_tensors=capture_tensors
        )


def _enum_name(table: Mapping[str, int], code: int, what: str) -> str:
    matches = [name for name, value in table.items() if value == code]
    if len(matches) != 1:
        raise ReferenceModelError(f"unknown {what} code {code}")
    return matches[0]


def _normalize_input(tensor: np.ndarray, layout: str) -> np.ndarray:
    if not isinstance(tensor, np.ndarray):
        raise ReferenceModelError("input tensor must be a numpy.ndarray")
    if tensor.dtype != np.int8:
        raise ReferenceModelError(f"input tensor must be int8, got {tensor.dtype}")
    normalized_layout = str(layout).upper()
    if normalized_layout == "NCHW":
        if tensor.ndim != 4 or tensor.shape[0] != 1:
            raise ReferenceModelError("NCHW input must have shape [1,C,H,W]")
        result = tensor
    elif normalized_layout == "WHC":
        if tensor.ndim != 3:
            raise ReferenceModelError("WHC input must have shape [W,H,C]")
        result = tensor.transpose(2, 1, 0)[None, ...]
    else:
        raise ReferenceModelError("input layout must be NCHW or WHC")
    return np.ascontiguousarray(result, dtype=np.int8)


def nchw_to_whc(tensor: np.ndarray) -> np.ndarray:
    value = _normalize_input(tensor, "NCHW")
    return np.ascontiguousarray(value[0].transpose(2, 1, 0))


class _Scratchpad:
    """Byte-accurate C4-banked SPAD with logical ACT role swapping."""

    _PHYS_A = 0
    _PHYS_B = 1
    _PHYS_F1_P0 = 2
    _PHYS_F1_P1 = 3

    def __init__(self) -> None:
        self.src_role_is_b = False
        self._storage = {
            self._PHYS_A: np.zeros((4, abi.ACTIVATION_ENTRIES_PER_BANK), dtype=np.int8),
            self._PHYS_B: np.zeros((4, abi.ACTIVATION_ENTRIES_PER_BANK), dtype=np.int8),
            self._PHYS_F1_P0: np.zeros((4, abi.F1_ENTRIES_PER_BANK), dtype=np.int8),
            self._PHYS_F1_P1: np.zeros((4, abi.F1_ENTRIES_PER_BANK), dtype=np.int8),
        }

    def _physical(self, selector: int) -> int:
        if selector == abi.BUFFERS["ACT_SRC"]:
            return self._PHYS_B if self.src_role_is_b else self._PHYS_A
        if selector == abi.BUFFERS["ACT_DST"]:
            return self._PHYS_A if self.src_role_is_b else self._PHYS_B
        if selector == abi.BUFFERS["F1_P0"]:
            return self._PHYS_F1_P0
        if selector == abi.BUFFERS["F1_P1"]:
            return self._PHYS_F1_P1
        raise ReferenceModelError(f"illegal SPAD selector {selector}")

    def swap_roles(self) -> None:
        self.src_role_is_b = not self.src_role_is_b

    def write(self, selector: int, base: int, tensor: np.ndarray) -> None:
        value = _normalize_input(tensor, "NCHW")
        _, channels, height, width = value.shape
        physical = self._physical(selector)
        channel_groups = (channels + 3) // 4
        positions = width * height
        for channel in range(channels):
            bank, group = channel & 3, channel >> 2
            entries = base + np.arange(positions) * channel_groups + group
            if int(entries[-1]) >= abi.A8_BUFFER_CAPACITY[selector]:
                raise ReferenceModelError("SPAD write exceeds selected buffer")
            # SPAD position order is W-major then H; NCHW storage is H-major W.
            self._storage[physical][bank, entries] = value[0, channel].T.reshape(-1)

    def read(
        self, selector: int, base: int, *, channels: int, height: int, width: int
    ) -> np.ndarray:
        physical = self._physical(selector)
        result = np.empty((1, channels, height, width), dtype=np.int8)
        channel_groups = (channels + 3) // 4
        positions = width * height
        for channel in range(channels):
            bank, group = channel & 3, channel >> 2
            entries = base + np.arange(positions) * channel_groups + group
            if int(entries[-1]) >= abi.A8_BUFFER_CAPACITY[selector]:
                raise ReferenceModelError("SPAD read exceeds selected buffer")
            result[0, channel] = self._storage[physical][bank, entries].reshape(
                width, height
            ).T
        return result


def round_shift_rne(value: np.ndarray, shift: int) -> np.ndarray:
    """Exact signed RNE division by 2**shift, including negative ties."""

    if type(shift) is not int or not 0 <= shift <= 63:
        raise ReferenceModelError("requant shift must be an integer in 0..63")
    integer = np.asarray(value)
    if integer.dtype != np.int64:
        integer = integer.astype(np.int64)
    if shift == 0:
        return integer.copy()
    if shift == 63:
        half = 1 << 62
        return np.where(
            integer > half,
            np.int64(1),
            np.where(integer < -half, np.int64(-1), np.int64(0)),
        )
    divisor = np.int64(1 << shift)
    quotient = np.floor_divide(integer, divisor)
    remainder = integer - quotient * divisor
    doubled = remainder * np.int64(2)
    increment = (doubled > divisor) | (
        (doubled == divisor) & ((quotient & np.int64(1)) != 0)
    )
    return quotient + increment.astype(np.int64)


def _checked_int32(value: np.ndarray, label: str) -> np.ndarray:
    integer = np.asarray(value, dtype=np.int64)
    if integer.size:
        minimum, maximum = int(integer.min()), int(integer.max())
        if minimum < INT32_MIN or maximum > INT32_MAX:
            raise NumericOverflowError(
                f"{label} exceeds signed INT32: observed [{minimum},{maximum}]"
            )
    return integer


def _require_int64_range(minimum: int, maximum: int, label: str) -> None:
    if minimum < INT64_MIN or maximum > INT64_MAX:
        raise NumericOverflowError(
            f"{label} exceeds signed INT64: required [{minimum},{maximum}]"
        )


def _saturate_int8(value: np.ndarray) -> tuple[np.ndarray, int]:
    integer = np.asarray(value, dtype=np.int64)
    saturation_count = int(np.count_nonzero((integer < -128) | (integer > 127)))
    return np.clip(integer, -128, 127).astype(np.int8), saturation_count


def _tensor_digest(tensor: np.ndarray) -> str:
    value = np.ascontiguousarray(tensor, dtype=np.int8)
    return hashlib.sha256(value.tobytes(order="C")).hexdigest()


def _tensor_summary(tensor: np.ndarray) -> dict[str, Any]:
    value = np.asarray(tensor)
    return {
        "shape": list(value.shape),
        "elements": int(value.size),
        "sha256": _tensor_digest(value),
        "minimum": int(value.min()) if value.size else 0,
        "maximum": int(value.max()) if value.size else 0,
    }


def _trace(
    descriptor_index: int, opcode: str, tensor: np.ndarray, saturation_count: int
) -> TensorTrace:
    summary = _tensor_summary(tensor)
    return TensorTrace(
        descriptor_index=descriptor_index,
        opcode=opcode,
        shape=tuple(summary["shape"]),
        elements=summary["elements"],
        sha256=summary["sha256"],
        minimum=summary["minimum"],
        maximum=summary["maximum"],
        saturation_count=saturation_count,
    )


class PackedReference:
    """Sequential ABI-2 hybrid model with byte-accurate SPAD routing."""

    def __init__(self, program: PackedProgram):
        self.program = program

    def _kernel(self, descriptor: Mapping[str, Any]) -> tuple[int, int]:
        try:
            return (
                abi.KERNEL_SIZE_BY_CODE[descriptor["kernel_h_code"]],
                abi.KERNEL_SIZE_BY_CODE[descriptor["kernel_w_code"]],
            )
        except KeyError as exc:  # validation should have caught this
            raise ReferenceModelError("descriptor has unknown kernel code") from exc

    def _weights(
        self, descriptor: Mapping[str, Any], opcode: str
    ) -> np.ndarray:
        base, end, count = abi.descriptor_weight_span(descriptor)
        if end > len(self.program.logical_weights):
            raise ReferenceModelError("weight span exceeds logical used-prefix")
        raw = np.frombuffer(self.program.logical_weights[base:end], dtype=np.int8)
        if raw.size != count:
            raise ReferenceModelError("logical weight span is truncated")
        kh, kw = self._kernel(descriptor)
        cin, cout = descriptor["cin"], descriptor["cout"]
        if opcode == "DWCONV":
            return raw.reshape(kh, kw, cin).transpose(2, 0, 1).copy()
        return raw.reshape(cout, kh, kw, cin).transpose(0, 3, 1, 2).copy()

    def _convolution_accumulator(
        self,
        source: np.ndarray,
        descriptor: Mapping[str, Any],
        opcode: str,
        parameters: Mapping[str, Any],
    ) -> np.ndarray:
        weight = self._weights(descriptor, opcode).astype(np.int64)
        kh, kw = self._kernel(descriptor)
        dilation = 1 << descriptor["dilation_log2"]
        stride_h = 2 if descriptor["stride_h_2"] else 1
        stride_w = 2 if descriptor["stride_w_2"] else 1
        effective_h = dilation * (kh - 1) + 1
        effective_w = dilation * (kw - 1) + 1
        pad_mode = _enum_name(abi.PADS, descriptor["pad_mode"], "pad mode")
        pad_h = (effective_h - 1) // 2 if pad_mode == "SAME_ZERO" else 0
        pad_w = (
            (effective_w - 1) // 2
            if pad_mode in ("SAME_ZERO", "VALID_H_SAME_W")
            else 0
        )
        pad_left, pad_right = ((effective_w - 1, 0)
                              if descriptor.get("causal_w", False)
                              else (pad_w, pad_w))
        padded = np.pad(
            source.astype(np.int64),
            ((0, 0), (0, 0), (pad_h, pad_h), (pad_left, pad_right)),
            mode="constant",
        )
        windows = np.lib.stride_tricks.sliding_window_view(
            padded, (effective_h, effective_w), axis=(2, 3)
        )
        windows = windows[
            :,
            :,
            : descriptor["hout"] * stride_h : stride_h,
            : descriptor["width"] * stride_w : stride_w,
            ::dilation,
            ::dilation,
        ]
        if windows.shape != (
            1,
            descriptor["cin"],
            descriptor["hout"],
            descriptor["width"],
            kh,
            kw,
        ):
            raise ReferenceModelError("convolution windows disagree with descriptor")
        if opcode == "DWCONV":
            output = np.einsum(
                "ncyxkl,ckl->ncyx", windows, weight, dtype=np.int64, optimize=True
            )
        else:
            output = np.einsum(
                "ncyxkl,ockl->noyx", windows, weight, dtype=np.int64, optimize=True
            )

        if descriptor["fuse_bias"]:
            body = parameters["body"]
            bias = np.asarray(
                [record["bias"] for record in body[: descriptor["cout"]]],
                dtype=np.int64,
            )
            output += bias.reshape(1, -1, 1, 1)
        return _checked_int32(output, "convolution MAC+bias accumulator")

    def _regular_postop(
        self,
        accumulator: np.ndarray,
        descriptor: Mapping[str, Any],
        parameters: Mapping[str, Any],
    ) -> tuple[np.ndarray, int, np.ndarray | None]:
        body = parameters["body"]
        cout = descriptor["cout"]
        affine = body[:cout]
        result = np.empty_like(accumulator, dtype=np.int64)
        for channel, record in enumerate(affine):
            multiplier = record["multiplier"]
            if not 0 <= multiplier <= INT32_MAX:
                raise ReferenceModelError(
                    "regular AFFINE_OC multiplier must be nonnegative signed INT32"
                )
            channel_values = accumulator[:, channel]
            product_bounds = (
                int(channel_values.min()) * multiplier,
                int(channel_values.max()) * multiplier,
            )
            _require_int64_range(
                min(product_bounds), max(product_bounds), "AFFINE_OC numerator"
            )
            result[:, channel] = round_shift_rne(
                channel_values * np.int64(multiplier), record["shift"]
            )
        if descriptor["fuse_relu"]:
            result = np.maximum(result, np.int64(0))
        pre_lut, saturation_count = _saturate_int8(result)
        if not descriptor["fuse_silu"]:
            return pre_lut, saturation_count, None

        lut_meta = body[-1]
        base, length = lut_meta["lut_base_byte"], lut_meta["lut_bytes"]
        if base + length > len(self.program.lut_backing):
            raise ReferenceModelError("SiLU LUT exceeds logical LUT used-prefix")
        table = np.frombuffer(
            self.program.lut_backing[base : base + length], dtype=np.int8
        )
        if table.size != 256:
            raise ReferenceModelError("SiLU table must contain 256 signed bytes")
        indices = pre_lut.astype(np.int16) + 128
        return table[indices].astype(np.int8), saturation_count, pre_lut

    def _ssn_postop(
        self,
        accumulator: np.ndarray,
        descriptor: Mapping[str, Any],
        parameters: Mapping[str, Any],
    ) -> tuple[np.ndarray, int]:
        groups = abi.SSN_GROUP_COUNT
        height, channels = descriptor["hout"], descriptor["cout"]
        body = parameters["body"]
        result = np.empty_like(accumulator, dtype=np.int64)
        for group in range(groups):
            rows = [h for h in range(height) if abi.ssn_group_index(h, height) == group]
            if not rows:
                continue
            for channel in range(channels):
                record = body[group * channels + channel]
                source = accumulator[:, channel, rows, :]
                multiplier, offset = record["multiplier"], record["offset"]
                candidates = (
                    int(source.min()) * multiplier + offset,
                    int(source.max()) * multiplier + offset,
                )
                _require_int64_range(
                    min(candidates), max(candidates), "SSN numerator"
                )
                numerator = source * np.int64(multiplier) + np.int64(offset)
                result[:, channel, rows, :] = round_shift_rne(
                    numerator, record["shift"]
                )
        if descriptor["fuse_relu"]:
            result = np.maximum(result, np.int64(0))
        return _saturate_int8(result)

    @staticmethod
    def _scale_accumulator(
        accumulator: np.ndarray,
        record: Mapping[str, Any],
        *,
        label: str,
    ) -> np.ndarray:
        multiplier = record["multiplier"]
        if not 0 <= multiplier <= INT32_MAX:
            raise ReferenceModelError(
                f"{label} SCALE multiplier must be nonnegative signed INT32"
            )
        integer = np.asarray(accumulator, dtype=np.int64)
        product_bounds = (
            int(integer.min()) * multiplier,
            int(integer.max()) * multiplier,
        )
        _require_int64_range(
            min(product_bounds), max(product_bounds), f"{label} SCALE numerator"
        )
        return round_shift_rne(
            integer * np.int64(multiplier), record["shift"]
        )

    def _pool(
        self,
        source: np.ndarray,
        descriptor: Mapping[str, Any],
        parameters: Mapping[str, Any],
        opcode: str,
    ) -> tuple[np.ndarray, int]:
        record = parameters["body"][0]
        if opcode == "AVGPOOL_H":
            accumulator = source.astype(np.int64).sum(axis=2, keepdims=True)
        else:
            accumulator = source.astype(np.int64).sum(axis=3, keepdims=True)
        accumulator = _checked_int32(accumulator, f"{opcode} centered sum")
        # Frozen W8A8 PoolSpec semantics: M/2**S already contains 1/divisor.
        # The positive divisor field is audit provenance; it is not applied twice.
        result = self._scale_accumulator(accumulator, record, label=opcode)
        if descriptor["fuse_relu"]:
            result = np.maximum(result, np.int64(0))
        return _saturate_int8(result)

    def _resadd(
        self,
        spad: _Scratchpad,
        source: np.ndarray,
        descriptor: Mapping[str, Any],
        parameters: Mapping[str, Any],
    ) -> tuple[np.ndarray, int]:
        channels, height, width = (
            descriptor["cout"],
            descriptor["hout"],
            descriptor["width"],
        )
        auxiliary = spad.read(
            descriptor["aux_sel"],
            descriptor["src_base"],
            channels=channels,
            height=1,
            width=width,
        )
        auxiliary = np.broadcast_to(auxiliary, source.shape)
        # ABI branch order is graph order: pointwise F1, spatial full-H,
        # optional previous-block shortcut in the current logical ACT_SRC.
        branches: list[np.ndarray] = [auxiliary, source]
        if descriptor["has_shortcut"]:
            shortcut = spad.read(
                abi.BUFFERS["ACT_SRC"],
                descriptor["src_base"],
                channels=channels,
                height=height,
                width=width,
            )
            branches.append(shortcut)
        records = list(parameters["body"])
        if len(records) != len(branches):
            raise ReferenceModelError("RESADD branch/parameter count mismatch")
        for index, record in enumerate(records):
            if record["branch_id"] != index or record["divisor"] != 1:
                raise ReferenceModelError(
                    "RESADD SCALE records require ordered branch_id and divisor=1"
                )
            if not 0 <= record["multiplier"] <= INT32_MAX:
                raise ReferenceModelError("RESADD multiplier must be nonnegative INT32")

        common_shift = max(record["shift"] for record in records)
        numerator = np.zeros(source.shape, dtype=np.int64)
        running_min = running_max = 0
        for branch, record in zip(branches, records):
            left_shift = common_shift - record["shift"]
            multiplier = record["multiplier"]
            branch_min, branch_max = int(branch.min()), int(branch.max())
            scaled_min = branch_min * multiplier * (1 << left_shift)
            scaled_max = branch_max * multiplier * (1 << left_shift)
            running_min += min(scaled_min, scaled_max)
            running_max += max(scaled_min, scaled_max)
            _require_int64_range(running_min, running_max, "RESADD aligned numerator")
            term = branch.astype(np.int64) * np.int64(multiplier)
            if left_shift:
                term = np.left_shift(term, left_shift)
            numerator += term
        result = round_shift_rne(numerator, common_shift)
        if descriptor["fuse_relu"]:
            result = np.maximum(result, np.int64(0))
        return _saturate_int8(result)

    def run(
        self,
        input_tensor: np.ndarray,
        *,
        layout: str = "NCHW",
        capture_tensors: bool = False,
    ) -> RunResult:
        source_input = _normalize_input(input_tensor, layout)
        first = self.program.descriptors[0]
        expected_input_shape = (1, first["cin"], first["hin"], first["width"])
        if source_input.shape != expected_input_shape:
            raise ReferenceModelError(
                f"input shape {source_input.shape} != first descriptor {expected_input_shape}"
            )

        spad = _Scratchpad()
        spad.write(first["src_sel"], first["src_base"], source_input)
        traces: list[TensorTrace] = []
        checkpoints: list[CheckpointTrace] = []
        captured_outputs: list[np.ndarray] | None = [] if capture_tensors else None
        captured_pre_lut: list[tuple[int, np.ndarray]] | None = (
            [] if capture_tensors else None
        )
        final_output: np.ndarray | None = None

        for index, (descriptor, parameters) in enumerate(
            zip(self.program.descriptors, self.program.parameter_programs)
        ):
            opcode = _enum_name(abi.OPCODES, descriptor["opcode"], "opcode")
            source = spad.read(
                descriptor["src_sel"],
                descriptor["src_base"],
                channels=descriptor["cin"],
                height=descriptor["hin"],
                width=descriptor["width"],
            )
            pre_lut: np.ndarray | None = None
            if opcode in ("CONV2D", "PWCONV", "DWCONV", "FC"):
                accumulator = self._convolution_accumulator(
                    source, descriptor, opcode, parameters
                )
                if descriptor["fuse_ssn"]:
                    output, saturation_count = self._ssn_postop(
                        accumulator, descriptor, parameters
                    )
                else:
                    output, saturation_count, pre_lut = self._regular_postop(
                        accumulator, descriptor, parameters
                    )
            elif opcode in ("AVGPOOL_H", "GAP_W"):
                output, saturation_count = self._pool(
                    source, descriptor, parameters, opcode
                )
            elif opcode == "RESADD":
                output, saturation_count = self._resadd(
                    spad, source, descriptor, parameters
                )
            elif opcode == "COPY":
                # OUTPUT_MATH_VERSION=1 defines COPY as bit-exact A8.  The ABI
                # image gate rejects arithmetic fuse flags on COPY.
                output = source.copy()
                saturation_count = 0
            else:  # PackedProgram rejected NOP and non-NFU operations.
                raise ReferenceModelError(f"unsupported opcode {opcode}")

            spad.write(descriptor["dst_sel"], descriptor["dst_base"], output)
            traces.append(_trace(index, opcode, output, saturation_count))
            if captured_outputs is not None:
                captured_outputs.append(output.copy())
            if pre_lut is not None:
                summary = _tensor_summary(pre_lut)
                checkpoints.append(
                    CheckpointTrace(
                        descriptor_index=index,
                        kind="PRE_LUT_INT8",
                        shape=tuple(summary["shape"]),
                        elements=summary["elements"],
                        sha256=summary["sha256"],
                        minimum=summary["minimum"],
                        maximum=summary["maximum"],
                        saturation_count=saturation_count,
                    )
                )
                if captured_pre_lut is not None:
                    captured_pre_lut.append((index, pre_lut.copy()))
            final_output = output.copy()
            if descriptor["swap_on_done"]:
                spad.swap_roles()

        if final_output is None:
            raise ReferenceModelError("empty descriptor program")
        return RunResult(
            output_nchw=final_output,
            descriptor_traces=tuple(traces),
            pre_lut_checkpoints=tuple(checkpoints),
            descriptor_outputs=(
                tuple(captured_outputs) if captured_outputs is not None else None
            ),
            pre_lut_tensors=(
                tuple(captured_pre_lut) if captured_pre_lut is not None else None
            ),
        )


def first_tensor_mismatch(
    actual: np.ndarray, expected: np.ndarray
) -> dict[str, Any] | None:
    """Return the first row-major mismatch, or ``None`` for an exact match."""

    if not isinstance(actual, np.ndarray) or not isinstance(expected, np.ndarray):
        return {"kind": "type", "actual": type(actual).__name__, "expected": type(expected).__name__}
    if actual.shape != expected.shape:
        return {"kind": "shape", "actual": list(actual.shape), "expected": list(expected.shape)}
    if actual.dtype != expected.dtype:
        return {"kind": "dtype", "actual": str(actual.dtype), "expected": str(expected.dtype)}
    mismatch = np.flatnonzero(actual.reshape(-1) != expected.reshape(-1))
    if not mismatch.size:
        return None
    flat_index = int(mismatch[0])
    coordinate = tuple(int(value) for value in np.unravel_index(flat_index, actual.shape))
    return {
        "kind": "value",
        "flat_index": flat_index,
        "coordinate": list(coordinate),
        "actual": int(actual[coordinate]),
        "expected": int(expected[coordinate]),
    }


def first_trace_mismatch(
    actual: Sequence[TensorTrace | Mapping[str, Any]],
    expected: Sequence[TensorTrace | Mapping[str, Any]],
) -> dict[str, Any] | None:
    """Compare trace records in order and report the first differing field."""

    if len(actual) != len(expected):
        return {"kind": "length", "actual": len(actual), "expected": len(expected)}
    fields = (
        "descriptor_index",
        "opcode",
        "shape",
        "elements",
        "sha256",
        "minimum",
        "maximum",
        "saturation_count",
    )
    for index, (actual_item, expected_item) in enumerate(zip(actual, expected)):
        left = actual_item.to_dict() if isinstance(actual_item, TensorTrace) else dict(actual_item)
        right = expected_item.to_dict() if isinstance(expected_item, TensorTrace) else dict(expected_item)
        for field in fields:
            if left.get(field) != right.get(field):
                return {
                    "kind": "trace",
                    "trace_index": index,
                    "descriptor_index": left.get("descriptor_index"),
                    "field": field,
                    "actual": left.get(field),
                    "expected": right.get(field),
                }
    return None


def _parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--input-npy", type=Path, required=True)
    parser.add_argument("--input-layout", choices=("NCHW", "WHC"), default="NCHW")
    parser.add_argument("--output-npy", type=Path)
    parser.add_argument("--trace-json", type=Path)
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parse_args(argv)
    try:
        program = PackedProgram.from_files(args.image, args.manifest)
        input_tensor = np.load(args.input_npy, allow_pickle=False)
        result = program.run(input_tensor, layout=args.input_layout)
        if args.output_npy is not None:
            np.save(args.output_npy, result.output_nchw, allow_pickle=False)
        if args.trace_json is not None:
            args.trace_json.write_text(
                json.dumps(result.trace_document(), indent=2, sort_keys=True) + "\n",
                encoding="utf-8",
                newline="\n",
            )
    except (OSError, ValueError, ReferenceModelError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    print(
        json.dumps(
            {
                "descriptors": len(result.descriptor_traces),
                "model_id": program.model_id,
                "output": _tensor_summary(result.output_nchw),
                "pre_lut_checkpoints": len(result.pre_lut_checkpoints),
                "program_id": program.program_id,
            },
            sort_keys=True,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
