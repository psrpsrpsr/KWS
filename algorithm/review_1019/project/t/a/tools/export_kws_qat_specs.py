#!/usr/bin/env python3
"""Export the frozen BCResNet QAT checkpoint into KWS-NPU JSON specs.

This is deliberately a *model-source* exporter, not the SRAM image packer.
It reads the original PyTorch checkpoint, verifies the frozen source hashes,
converts tensors into the NPU architectural layouts, allocates Weight and
Parameter SRAM addresses, emits descriptors, and evaluates an independent
integer reference model.  ``tools/gen_npu_image.py`` remains responsible for
turning these JSON specifications into banked ``.mem`` images.

The exported programs are:

* classifier_w101_e2e.json
* transition_block2_w101_e2e.json
* transition_block4_w101_e2e.json
* transition_block8_w101_e2e.json
* kws_nfu69.json

All programs use the NFU.  The classifier's depthwise 5x5 operation uses the
ABI-v1.2 extension ``VALID_H_SAME_W`` (pad encoding 2), because the PyTorch
layer has no height padding and two columns of width padding.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path
import sys
from typing import Any, Iterable

import numpy as np

try:
    import torch
except ImportError as exc:  # pragma: no cover - depends on the export host
    raise SystemExit("export_kws_qat_specs.py requires PyTorch") from exc


DEFAULT_CHECKPOINT = Path(
    os.environ.get(
        "NPU_QAT_CHECKPOINT",
        "external/qat_1205_true_quant_8bit.pth",
    )
)
DEFAULT_OUTPUT_DIR = Path("model/v1/specs")

FROZEN_CHECKPOINT_SHA256 = (
    "94dd8853ee2777a854955bff11407e1b689513378853e457df0ae6a80f5cbff2"
)
FROZEN_ARCH_SHA256 = (
    "b57405aa64f4e43b36067735af47d1742d89c3915c8bccf478a51e93f626b1db"
)
FROZEN_SSN_SHA256 = (
    "2d970e7ffcce7de20609b89e8192e873dca6c2023d04df56ea88f34fc284c833"
)
FROZEN_REFERENCE_SHA256 = (
    "65b2d2745a3925b463d5c7e8ee5788b53a6cee31e1eb1661415da75803f5288a"
)
FROZEN_SOURCE_ASSET_COMMIT = "875ccaf6a0355b0e448dff3578fc5ffc18f1a384"
SOURCE_REPOSITORY = "https://github.com/psrpsrpsr/KWS.git"

ACT_SCALE = 4096
BN_SHIFT = 16
ACT_MIN = -(1 << 23)
ACT_MAX = (1 << 23) - 1
ACC_MIN = -(1 << 39)
ACC_MAX = (1 << 39) - 1
WEIGHT_BYTES = 8192
PARAM_RECORDS = 2048
DESC_DEPTH = 96
WIDTH = 101

OPCODES = {
    "NOP": 0x00,
    "CONV2D": 0x01,
    "PWCONV": 0x02,
    "DWCONV": 0x03,
    "AVGPOOL_H": 0x04,
    "GAP_W": 0x05,
    "RESADD": 0x06,
    "FC": 0x07,
    "COPY": 0x08,
}
ENGINES = {"CTRL": 0, "NFU": 1, "CIM": 2}
BUFFERS = {"ACT_SRC": 0, "ACT_DST": 1, "F1_P0": 2, "F1_P1": 3}
PADS = {"VALID": 0, "SAME_ZERO": 1, "VALID_H_SAME_W": 2}
KERNEL_CODES = {1: 0, 3: 1, 5: 2}


class ExportError(ValueError):
    """The frozen source or an exported workload violates the NPU contract."""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ExportError(message)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def signed_range(value: int, bits: int, where: str) -> int:
    low = -(1 << (bits - 1))
    high = (1 << (bits - 1)) - 1
    require(low <= value <= high, f"{where}: {value} does not fit signed {bits}-bit")
    return value


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


@dataclass(frozen=True)
class Block:
    global_index: int
    stage: int
    stage_block: int
    cin: int
    cout: int
    transition: bool
    stride_h: int
    dilation: int
    hin: int
    hout: int


BLOCKS = (
    Block(0, 0, 0, 16, 8, True, 1, 1, 20, 20),
    Block(1, 0, 1, 8, 8, False, 1, 1, 20, 20),
    Block(2, 1, 0, 8, 12, True, 2, 2, 20, 10),
    Block(3, 1, 1, 12, 12, False, 1, 2, 10, 10),
    Block(4, 2, 0, 12, 16, True, 2, 4, 10, 5),
    Block(5, 2, 1, 16, 16, False, 1, 4, 5, 5),
    Block(6, 2, 2, 16, 16, False, 1, 4, 5, 5),
    Block(7, 2, 3, 16, 16, False, 1, 4, 5, 5),
    Block(8, 3, 0, 16, 20, True, 1, 8, 5, 5),
    Block(9, 3, 1, 20, 20, False, 1, 8, 5, 5),
    Block(10, 3, 2, 20, 20, False, 1, 8, 5, 5),
    Block(11, 3, 3, 20, 20, False, 1, 8, 5, 5),
)
TRANSITION_BLOCKS = {block.global_index: block for block in BLOCKS if block.transition}

MODEL_IDS = {
    "classifier": (0x434C0001, 0x434C1001),
    "transition_2": (0x54520002, 0x54521002),
    "transition_4": (0x54520004, 0x54521004),
    "transition_8": (0x54520008, 0x54521008),
    "full": (0x4B575369, 0x4B571069),
}

INPUT_FORMULA = {
    "w_mul": 257,
    "h_mul": 97,
    "c_mul": 53,
    "offset": 211,
    "modulus": 4093,
    "subtract": 2046,
}


class WeightAllocator:
    def __init__(self) -> None:
        self.cursor = 0
        self.images: list[dict[str, Any]] = []
        self.by_name: dict[str, dict[str, Any]] = {}

    def add(self, name: str, values: Iterable[int], alignment: int) -> int:
        require(name not in self.by_name, f"duplicate weight image {name}")
        data = [signed_range(int(value), 8, name) for value in values]
        base = align_up(self.cursor, alignment)
        end = base + len(data)
        require(end <= WEIGHT_BYTES, f"{name}: Weight SRAM overflow at byte {end}")
        image = {
            "name": name,
            "layout": "explicit_bytes",
            "base": base,
            "values": data,
        }
        self.images.append(image)
        self.by_name[name] = image
        self.cursor = end
        return base


class ParameterAllocator:
    def __init__(self) -> None:
        self.cursor = 0
        self.images: list[dict[str, Any]] = []
        self.by_name: dict[str, dict[str, Any]] = {}

    def add(self, name: str, records: Iterable[dict[str, Any]]) -> int:
        require(name not in self.by_name, f"duplicate parameter image {name}")
        values = [dict(record) for record in records]
        require(values, f"{name}: parameter image is empty")
        base = self.cursor
        end = base + len(values)
        require(end <= PARAM_RECORDS, f"{name}: Parameter SRAM overflow at record {end}")
        image = {"name": name, "base": base, "records": values}
        self.images.append(image)
        self.by_name[name] = image
        self.cursor = end
        return base


def record(mult: int, shift: int, add: int = 0) -> dict[str, Any]:
    signed_range(int(mult), 16, "post_mult")
    require(0 <= int(shift) <= 40, f"post_shift {shift} is outside 0..40")
    signed_range(int(add), 24, "post_add")
    return {
        "post_mult": int(mult),
        "post_shift": int(shift),
        "post_round": "ARSHIFT",
        "post_add": int(add),
    }


def identity_records(count: int, shift: int = 0) -> list[dict[str, Any]]:
    return [record(1, shift) for _ in range(count)]


class CheckpointModel:
    def __init__(self, checkpoint: Path, source_root: Path) -> None:
        self.checkpoint = checkpoint.resolve()
        self.source_root = source_root.resolve()
        require(self.checkpoint.is_file(), f"checkpoint not found: {self.checkpoint}")
        checkpoint_sha = sha256_file(self.checkpoint)
        require(
            checkpoint_sha == FROZEN_CHECKPOINT_SHA256,
            "checkpoint SHA-256 mismatch: "
            f"got {checkpoint_sha}, expected {FROZEN_CHECKPOINT_SHA256}",
        )

        architecture = self.source_root / "model" / "bcresnet.py"
        ssn_source = self.source_root / "model" / "subspectralnorm.py"
        reference = self.source_root / "scripts" / "integer_inference.py"
        require(architecture.is_file(), f"architecture source not found: {architecture}")
        require(ssn_source.is_file(), f"SSN source not found: {ssn_source}")
        require(reference.is_file(), f"integer reference not found: {reference}")
        require(
            sha256_file(architecture) == FROZEN_ARCH_SHA256,
            "bcresnet.py SHA-256 does not match the frozen model source",
        )
        require(
            sha256_file(ssn_source) == FROZEN_SSN_SHA256,
            "subspectralnorm.py SHA-256 does not match the frozen model source",
        )
        require(
            sha256_file(reference) == FROZEN_REFERENCE_SHA256,
            "integer_inference.py SHA-256 does not match the frozen reference",
        )

        try:
            checkpoint_obj = torch.load(
                self.checkpoint, map_location="cpu", weights_only=False
            )
        except Exception as exc:  # pragma: no cover - PyTorch error text varies
            raise ExportError(f"cannot load checkpoint {self.checkpoint}: {exc}") from exc
        require(isinstance(checkpoint_obj, dict), "checkpoint root must be a dictionary")
        require(
            set(checkpoint_obj) == {
                "quantized_state_dict",
                "quantization_info",
                "bits",
                "model_config",
            },
            f"unexpected checkpoint fields: {sorted(checkpoint_obj)}",
        )
        require(checkpoint_obj["bits"] == 8, "checkpoint is not an 8-bit QAT image")
        require(
            checkpoint_obj["model_config"] == {"tau": 1, "ver": 1},
            f"unexpected model_config {checkpoint_obj['model_config']!r}",
        )
        self.qsd: dict[str, torch.Tensor] = checkpoint_obj["quantized_state_dict"]
        self.qi: dict[str, dict[str, Any]] = checkpoint_obj["quantization_info"]
        require(len(self.qsd) == 195, f"expected 195 state tensors, got {len(self.qsd)}")
        require(len(self.qi) == 165, f"expected 165 quantization records, got {len(self.qi)}")

        self.source_lock = {
            "repository": SOURCE_REPOSITORY,
            "asset_commit": FROZEN_SOURCE_ASSET_COMMIT,
            "checkpoint": {
                "file": self.checkpoint.name,
                "bytes": self.checkpoint.stat().st_size,
                "sha256": checkpoint_sha,
                "bits": 8,
                "model_config": {"tau": 1, "ver": 1},
                "state_tensor_count": len(self.qsd),
                "quantization_record_count": len(self.qi),
            },
            "architecture": {
                "file": "model/bcresnet.py",
                "sha256": FROZEN_ARCH_SHA256,
            },
            "subspectral_norm": {
                "file": "model/subspectralnorm.py",
                "sha256": FROZEN_SSN_SHA256,
            },
            "integer_reference": {
                "file": "scripts/integer_inference.py",
                "sha256": FROZEN_REFERENCE_SHA256,
            },
            "quantization": {
                "activation_scale": ACT_SCALE,
                "bn_shift": BN_SHIFT,
                "activation_bits": 24,
                "accumulator_bits": 40,
                "weight_bits": 8,
                "round_mode": "ARSHIFT",
                "silu_lut_address": "clamp((A24 >>> 16) + 128, 0, 255)",
            },
        }
        self._validate_topology()

    def scale(self, name: str) -> float:
        require(name in self.qi, f"missing quantization info {name}")
        scale = float(self.qi[name]["scale"])
        require(math.isfinite(scale) and scale > 0, f"invalid scale for {name}: {scale}")
        return scale

    def tensor(self, name: str, shape: tuple[int, ...]) -> np.ndarray:
        require(name in self.qsd, f"missing state tensor {name}")
        tensor = self.qsd[name]
        require(tuple(tensor.shape) == shape, f"{name}: {tuple(tensor.shape)} != {shape}")
        return tensor.detach().cpu().numpy().astype(np.int64)

    def weight(self, name: str, shape: tuple[int, ...]) -> np.ndarray:
        values = self.tensor(name, shape)
        require(
            int(values.min()) >= -128 and int(values.max()) <= 127,
            f"{name}: weight is not INT8",
        )
        scale = self.scale(name)
        shift = math.log2(scale)
        require(shift.is_integer(), f"{name}: non-power-of-two scale {scale}")
        return values

    def weight_shift(self, name: str) -> int:
        shift = math.log2(self.scale(name))
        require(shift.is_integer(), f"{name}: non-power-of-two scale")
        return int(shift)

    def fused_bn(self, prefix: str, channels: int, weight_name: str) -> list[dict[str, Any]]:
        gamma_name = f"{prefix}.weight"
        beta_name = f"{prefix}.bias"
        mean_name = f"{prefix}.running_mean"
        var_name = f"{prefix}.running_var"
        gamma = self.tensor(gamma_name, (channels,)).astype(np.float64) / self.scale(gamma_name)
        beta = self.tensor(beta_name, (channels,)).astype(np.float64) / self.scale(beta_name)
        mean = self.tensor(mean_name, (channels,)).astype(np.float64) / self.scale(mean_name)
        variance = self.tensor(var_name, (channels,)).astype(np.float64) / self.scale(var_name)
        require(np.all(variance >= 0), f"{prefix}: negative running variance")
        fused_scale = gamma / np.sqrt(variance + 1.0e-5)
        fused_bias = beta - fused_scale * mean
        multipliers = np.rint(
            fused_scale / self.scale(weight_name) * (1 << BN_SHIFT)
        ).astype(np.int64)
        addends = np.rint(fused_bias * ACT_SCALE).astype(np.int64)
        records = []
        for channel in range(channels):
            records.append(record(int(multipliers[channel]), BN_SHIFT, int(addends[channel])))
        return records

    def fc_bias(self) -> np.ndarray:
        name = "classifier.5.bias"
        raw = self.tensor(name, (12,)).astype(np.float64)
        return np.rint(raw / self.scale(name) * ACT_SCALE).astype(np.int64)

    def _validate_topology(self) -> None:
        self.weight("cnn_head.0.weight", (16, 1, 5, 5))
        for block in BLOCKS:
            prefix = f"BCBlocks.{block.stage}.{block.stage_block}"
            dw_index = 1 if block.transition else 0
            if block.transition:
                self.weight(f"{prefix}.f2.0.block.0.weight", (block.cout, block.cin, 1, 1))
            self.weight(f"{prefix}.f2.{dw_index}.block.0.weight", (block.cout, 1, 3, 1))
            self.weight(f"{prefix}.f1.0.block.0.weight", (block.cout, 1, 1, 3))
            self.weight(f"{prefix}.f1.1.weight", (block.cout, block.cout, 1, 1))
        self.weight("classifier.0.weight", (20, 1, 5, 5))
        self.weight("classifier.1.weight", (32, 20, 1, 1))
        self.weight("classifier.5.weight", (12, 32, 1, 1))


def dense_conv_bytes(weight: np.ndarray) -> list[int]:
    """Convert [Cout,Cin,Kh,Kw] to NPU [oc][tap][ic]."""
    return weight.transpose(0, 2, 3, 1).reshape(-1).astype(int).tolist()


def dense_1x1_bytes(weight: np.ndarray) -> list[int]:
    """Convert [Cout,Cin,1,1] to NPU [oc][ic]."""
    return weight[:, :, 0, 0].reshape(-1).astype(int).tolist()


def depthwise_bytes(weight: np.ndarray) -> list[int]:
    """Convert [C,1,Kh,Kw] to NPU tap-major [tap][channel]."""
    return weight[:, 0, :, :].transpose(1, 2, 0).reshape(-1).astype(int).tolist()


@dataclass
class ModelMemory:
    weights: WeightAllocator
    params: ParameterAllocator
    weight_base: dict[str, int]
    param_base: dict[str, int]


def build_model_memory(model: CheckpointModel) -> ModelMemory:
    weights = WeightAllocator()
    params = ParameterAllocator()
    wb: dict[str, int] = {}
    pb: dict[str, int] = {}

    header_weight = "cnn_head.0.weight"
    wb["header"] = weights.add(
        "header_conv5x5",
        dense_conv_bytes(model.weight(header_weight, (16, 1, 5, 5))),
        16,
    )
    pb["header"] = params.add(
        "header_bn", model.fused_bn("cnn_head.1", 16, header_weight)
    )

    for block in BLOCKS:
        index = block.global_index
        prefix = f"BCBlocks.{block.stage}.{block.stage_block}"
        dw_index = 1 if block.transition else 0
        if block.transition:
            name = f"{prefix}.f2.0.block.0.weight"
            wb[f"b{index}_transition"] = weights.add(
                f"b{index}_transition_pw",
                dense_1x1_bytes(model.weight(name, (block.cout, block.cin, 1, 1))),
                16,
            )
            pb[f"b{index}_transition"] = params.add(
                f"b{index}_transition_bn",
                model.fused_bn(f"{prefix}.f2.0.block.1", block.cout, name),
            )

        dw_name = f"{prefix}.f2.{dw_index}.block.0.weight"
        wb[f"b{index}_dw_h"] = weights.add(
            f"b{index}_dw_h",
            depthwise_bytes(model.weight(dw_name, (block.cout, 1, 3, 1))),
            4,
        )
        ssn_prefix = f"{prefix}.f2.{dw_index}.block.1.ssnorm"
        pb[f"b{index}_dw_h"] = params.add(
            f"b{index}_ssn",
            model.fused_bn(ssn_prefix, block.cout * 5, dw_name),
        )
        pb[f"b{index}_pool"] = params.add(
            f"b{index}_pool_div{block.hout}",
            [record(round((1 << 16) / block.hout), 16)],
        )

        dw_w_name = f"{prefix}.f1.0.block.0.weight"
        wb[f"b{index}_dw_w"] = weights.add(
            f"b{index}_dw_w",
            depthwise_bytes(model.weight(dw_w_name, (block.cout, 1, 1, 3))),
            4,
        )
        pb[f"b{index}_dw_w"] = params.add(
            f"b{index}_dw_w_bn",
            model.fused_bn(f"{prefix}.f1.0.block.1", block.cout, dw_w_name),
        )

        pw_name = f"{prefix}.f1.1.weight"
        wb[f"b{index}_pw"] = weights.add(
            f"b{index}_pw_f1",
            dense_1x1_bytes(model.weight(pw_name, (block.cout, block.cout, 1, 1))),
            16,
        )
        pb[f"b{index}_pw"] = params.add(
            f"b{index}_pw_shift",
            identity_records(block.cout, model.weight_shift(pw_name)),
        )
        pb[f"b{index}_res"] = params.add(
            f"b{index}_res_identity", identity_records(block.cout)
        )

    cls_dw_name = "classifier.0.weight"
    wb["classifier_dw"] = weights.add(
        "classifier_dw5x5",
        depthwise_bytes(model.weight(cls_dw_name, (20, 1, 5, 5))),
        4,
    )
    pb["classifier_dw"] = params.add(
        "classifier_dw5x5_shift",
        identity_records(20, model.weight_shift(cls_dw_name)),
    )

    cls_pw_name = "classifier.1.weight"
    wb["classifier_pw"] = weights.add(
        "classifier_pw20x32",
        dense_1x1_bytes(model.weight(cls_pw_name, (32, 20, 1, 1))),
        16,
    )
    pb["classifier_pw"] = params.add(
        "classifier_pw_bn",
        model.fused_bn("classifier.2", 32, cls_pw_name),
    )
    pb["classifier_gap"] = params.add(
        "classifier_gap_div101", [record(round((1 << 16) / WIDTH), 16)]
    )

    cls_fc_name = "classifier.5.weight"
    wb["classifier_fc"] = weights.add(
        "classifier_fc32x12",
        dense_1x1_bytes(model.weight(cls_fc_name, (12, 32, 1, 1))),
        16,
    )
    fc_shift = model.weight_shift(cls_fc_name)
    pb["classifier_fc"] = params.add(
        "classifier_fc_bias",
        [record(1, fc_shift, int(value)) for value in model.fc_bias()],
    )

    require(weights.cursor == 6864, f"weight allocation changed: {weights.cursor} != 6864")
    require(params.cursor == 1621, f"parameter allocation changed: {params.cursor} != 1621")
    return ModelMemory(weights, params, wb, pb)


def descriptor(name: str, opcode: str, **values: Any) -> dict[str, Any]:
    item: dict[str, Any] = {
        "name": name,
        "opcode": opcode,
        "engine": "NFU",
        "kernel_h": 1,
        "kernel_w": 1,
        "pad": "VALID",
        "stride_h": 1,
        "stride_w": 1,
        "cin": 1,
        "cout": 1,
        "hin": 1,
        "hout": 1,
        "width": WIDTH,
        "src_base": 0,
        "dst_base": 0,
        "src": "ACT_SRC",
        "dst": "ACT_DST",
        "aux": "ACT_SRC",
        "weight_base": 0,
        "param_base": 0,
    }
    item.update(values)
    return item


def transition_descriptors(block: Block, memory: ModelMemory) -> list[dict[str, Any]]:
    require(block.transition, f"block {block.global_index} is not a transition")
    i = block.global_index
    dilation_log2 = int(math.log2(block.dilation))
    return [
        descriptor(
            f"b{i}_transition_pw_bn_relu",
            "PWCONV",
            phase_barrier=True,
            swap_on_done=True,
            fuse_bn=True,
            fuse_relu=True,
            cin=block.cin,
            cout=block.cout,
            hin=block.hin,
            hout=block.hin,
            src="ACT_SRC",
            dst="ACT_DST",
            weight_base=memory.weight_base[f"b{i}_transition"],
            param_base=memory.param_base[f"b{i}_transition"],
        ),
        descriptor(
            f"b{i}_transition_dw_h_ssn",
            "DWCONV",
            phase_barrier=True,
            fuse_ssn=True,
            kernel_h=3,
            kernel_w=1,
            pad="SAME_ZERO",
            stride_h=block.stride_h,
            cin=block.cout,
            cout=block.cout,
            hin=block.hin,
            hout=block.hout,
            src="ACT_SRC",
            dst="ACT_DST",
            weight_base=memory.weight_base[f"b{i}_dw_h"],
            param_base=memory.param_base[f"b{i}_dw_h"],
        ),
        descriptor(
            f"b{i}_transition_avgpool_h",
            "AVGPOOL_H",
            cin=block.cout,
            cout=block.cout,
            hin=block.hout,
            hout=1,
            src="ACT_DST",
            dst="F1_P0",
            param_base=memory.param_base[f"b{i}_pool"],
        ),
        descriptor(
            f"b{i}_transition_dw_w_bn_silu",
            "DWCONV",
            fuse_bn=True,
            fuse_silu=True,
            dilation_log2=dilation_log2,
            kernel_h=1,
            kernel_w=3,
            pad="SAME_ZERO",
            cin=block.cout,
            cout=block.cout,
            hin=1,
            hout=1,
            src="F1_P0",
            dst="F1_P1",
            weight_base=memory.weight_base[f"b{i}_dw_w"],
            param_base=memory.param_base[f"b{i}_dw_w"],
        ),
        descriptor(
            f"b{i}_transition_pw_f1",
            "PWCONV",
            phase_barrier=True,
            cin=block.cout,
            cout=block.cout,
            hin=1,
            hout=1,
            src="F1_P1",
            dst="F1_P0",
            weight_base=memory.weight_base[f"b{i}_pw"],
            param_base=memory.param_base[f"b{i}_pw"],
        ),
        descriptor(
            f"b{i}_transition_resadd_relu",
            "RESADD",
            phase_barrier=True,
            swap_on_done=True,
            fuse_relu=True,
            cin=block.cout,
            cout=block.cout,
            hin=block.hout,
            hout=block.hout,
            src="ACT_DST",
            dst="ACT_DST",
            aux="F1_P0",
            param_base=memory.param_base[f"b{i}_res"],
        ),
    ]


def normal_descriptors(block: Block, memory: ModelMemory) -> list[dict[str, Any]]:
    require(not block.transition, f"block {block.global_index} is not normal")
    i = block.global_index
    dilation_log2 = int(math.log2(block.dilation))
    return [
        descriptor(
            f"b{i}_normal_dw_h_ssn",
            "DWCONV",
            phase_barrier=True,
            fuse_ssn=True,
            kernel_h=3,
            kernel_w=1,
            pad="SAME_ZERO",
            cin=block.cout,
            cout=block.cout,
            hin=block.hin,
            hout=block.hout,
            src="ACT_SRC",
            dst="ACT_DST",
            weight_base=memory.weight_base[f"b{i}_dw_h"],
            param_base=memory.param_base[f"b{i}_dw_h"],
        ),
        descriptor(
            f"b{i}_normal_avgpool_h",
            "AVGPOOL_H",
            cin=block.cout,
            cout=block.cout,
            hin=block.hout,
            hout=1,
            src="ACT_DST",
            dst="F1_P0",
            param_base=memory.param_base[f"b{i}_pool"],
        ),
        descriptor(
            f"b{i}_normal_dw_w_bn_silu",
            "DWCONV",
            fuse_bn=True,
            fuse_silu=True,
            dilation_log2=dilation_log2,
            kernel_h=1,
            kernel_w=3,
            pad="SAME_ZERO",
            cin=block.cout,
            cout=block.cout,
            hin=1,
            hout=1,
            src="F1_P0",
            dst="F1_P1",
            weight_base=memory.weight_base[f"b{i}_dw_w"],
            param_base=memory.param_base[f"b{i}_dw_w"],
        ),
        descriptor(
            f"b{i}_normal_pw_f1",
            "PWCONV",
            phase_barrier=True,
            cin=block.cout,
            cout=block.cout,
            hin=1,
            hout=1,
            src="F1_P1",
            dst="F1_P0",
            weight_base=memory.weight_base[f"b{i}_pw"],
            param_base=memory.param_base[f"b{i}_pw"],
        ),
        descriptor(
            f"b{i}_normal_resadd_relu",
            "RESADD",
            phase_barrier=True,
            swap_on_done=True,
            has_shortcut=True,
            fuse_relu=True,
            cin=block.cout,
            cout=block.cout,
            hin=block.hout,
            hout=block.hout,
            src="ACT_DST",
            dst="ACT_DST",
            aux="F1_P0",
            param_base=memory.param_base[f"b{i}_res"],
        ),
    ]


def classifier_descriptors(memory: ModelMemory) -> list[dict[str, Any]]:
    return [
        descriptor(
            "classifier_dw5x5_shift",
            "DWCONV",
            phase_barrier=True,
            swap_on_done=True,
            kernel_h=5,
            kernel_w=5,
            pad="VALID_H_SAME_W",
            cin=20,
            cout=20,
            hin=5,
            hout=1,
            src="ACT_SRC",
            dst="ACT_DST",
            weight_base=memory.weight_base["classifier_dw"],
            param_base=memory.param_base["classifier_dw"],
        ),
        descriptor(
            "classifier_pw_bn_relu",
            "PWCONV",
            phase_barrier=True,
            swap_on_done=True,
            fuse_bn=True,
            fuse_relu=True,
            cin=20,
            cout=32,
            hin=1,
            hout=1,
            src="ACT_SRC",
            dst="ACT_DST",
            weight_base=memory.weight_base["classifier_pw"],
            param_base=memory.param_base["classifier_pw"],
        ),
        descriptor(
            "classifier_gap_w",
            "GAP_W",
            cin=32,
            cout=32,
            hin=1,
            hout=1,
            src="ACT_SRC",
            dst="F1_P0",
            param_base=memory.param_base["classifier_gap"],
        ),
        descriptor(
            "classifier_fc_bias",
            "FC",
            phase_barrier=True,
            swap_on_done=True,
            fuse_bias=True,
            cin=32,
            cout=12,
            hin=1,
            hout=1,
            width=1,
            src="F1_P0",
            dst="ACT_DST",
            weight_base=memory.weight_base["classifier_fc"],
            param_base=memory.param_base["classifier_fc"],
        ),
    ]


def header_descriptor(memory: ModelMemory) -> dict[str, Any]:
    return descriptor(
        "header_conv5x5_bn_relu",
        "CONV2D",
        phase_barrier=True,
        swap_on_done=True,
        fuse_bn=True,
        fuse_relu=True,
        kernel_h=5,
        kernel_w=5,
        pad="SAME_ZERO",
        stride_h=2,
        cin=1,
        cout=16,
        hin=40,
        hout=20,
        src="ACT_SRC",
        dst="ACT_DST",
        weight_base=memory.weight_base["header"],
        param_base=memory.param_base["header"],
    )


def encode_descriptor(item: dict[str, Any]) -> str:
    try:
        opcode = OPCODES[item["opcode"]]
        engine = ENGINES[item["engine"]]
        pad = PADS[item["pad"]]
        src = BUFFERS[item["src"]]
        dst = BUFFERS[item["dst"]]
        aux = BUFFERS[item["aux"]]
        kh = KERNEL_CODES[int(item["kernel_h"])]
        kw = KERNEL_CODES[int(item["kernel_w"])]
    except (KeyError, ValueError) as exc:
        raise ExportError(f"cannot encode descriptor {item.get('name')}: {exc}") from exc
    dilation = int(item.get("dilation_log2", 0))
    w0 = opcode | (engine << 5)
    for bit, key in (
        (7, "last"),
        (8, "phase_barrier"),
        (9, "swap_on_done"),
        (10, "has_shortcut"),
        (11, "fuse_bias"),
        (12, "fuse_bn"),
        (13, "fuse_ssn"),
        (14, "fuse_relu"),
        (15, "fuse_silu"),
    ):
        w0 |= int(bool(item.get(key, False))) << bit
    w0 |= dilation << 16
    w0 |= pad << 18
    w0 |= int(item.get("stride_h", 1) == 2) << 20
    w0 |= int(item.get("stride_w", 1) == 2) << 21
    w0 |= kh << 22
    w0 |= kw << 24
    w1 = (
        int(item["cin"])
        | (int(item["cout"]) << 6)
        | (int(item["hin"]) << 12)
        | (int(item["hout"]) << 18)
        | (int(item["width"]) << 24)
    )
    w2 = (
        int(item["src_base"])
        | (int(item["dst_base"]) << 13)
        | (src << 26)
        | (dst << 28)
        | (aux << 30)
    )
    w3 = int(item["weight_base"]) | (int(item["param_base"]) << 13)
    require(w0 < (1 << 32) and w1 < (1 << 32), f"{item['name']}: word overflow")
    require(w2 < (1 << 32) and w3 < (1 << 32), f"{item['name']}: word overflow")
    return f"{w3:08x}_{w2:08x}_{w1:08x}_{w0:08x}"


def freeze_descriptors(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    require(1 <= len(items) <= DESC_DEPTH, f"descriptor count {len(items)} is invalid")
    frozen = [dict(item) for item in items]
    for index, item in enumerate(frozen):
        if index == len(frozen) - 1:
            item["last"] = True
        else:
            item.pop("last", None)
        item["expected_raw"] = encode_descriptor(item)
    return frozen


def sigmoid_lut() -> list[int]:
    values = []
    for index in range(256):
        x = (index - 128) / 32.0
        value = int(round((1.0 / (1.0 + math.exp(-x))) * 256.0))
        values.append(max(0, min(255, value)))
    return values


def input_tensor(shape: tuple[int, int, int]) -> np.ndarray:
    width, height, channels = shape
    w = np.arange(width, dtype=np.int64)[:, None, None]
    h = np.arange(height, dtype=np.int64)[None, :, None]
    c = np.arange(channels, dtype=np.int64)[None, None, :]
    formula = INPUT_FORMULA
    return (
        (w * formula["w_mul"] + h * formula["h_mul"] +
         c * formula["c_mul"] + formula["offset"]) % formula["modulus"]
    ) - formula["subtract"]


def sat40(values: np.ndarray) -> np.ndarray:
    return np.clip(values, ACC_MIN, ACC_MAX).astype(np.int64)


def sat24(values: np.ndarray) -> np.ndarray:
    return np.clip(values, ACT_MIN, ACT_MAX).astype(np.int64)


def image_record_map(images: list[dict[str, Any]]) -> dict[int, dict[str, Any]]:
    result: dict[int, dict[str, Any]] = {}
    for image in images:
        base = int(image["base"])
        for offset, value in enumerate(image["records"]):
            require(base + offset not in result, "overlapping parameter images")
            result[base + offset] = value
    return result


def image_weight_map(images: list[dict[str, Any]]) -> dict[int, int]:
    result: dict[int, int] = {}
    for image in images:
        base = int(image["base"])
        for offset, value in enumerate(image["values"]):
            require(base + offset not in result, "overlapping weight images")
            result[base + offset] = int(value)
    return result


def tensor_digest(values: np.ndarray) -> str:
    flat = values.reshape(-1)
    payload = "".join(f"{int(value) & 0xffffff:06x}\n" for value in flat).encode("ascii")
    return sha256_bytes(payload)


def postop(
    acc: np.ndarray,
    desc: dict[str, Any],
    params: dict[int, dict[str, Any]],
    lut: np.ndarray,
) -> np.ndarray:
    height = int(desc["hout"])
    channels = int(desc["cout"])
    if desc["opcode"] in ("AVGPOOL_H", "GAP_W"):
        indices = np.full((height, channels), int(desc["param_base"]), dtype=np.int64)
    elif desc.get("fuse_ssn", False):
        groups = np.minimum((np.arange(height, dtype=np.int64) * 5) // height, 4)
        indices = int(desc["param_base"]) + np.arange(channels)[None, :] * 5 + groups[:, None]
    else:
        indices = int(desc["param_base"]) + np.arange(channels)[None, :]
        indices = np.repeat(indices, height, axis=0)

    mult = np.empty((height, channels), dtype=np.int64)
    shift = np.empty((height, channels), dtype=np.int64)
    add = np.empty((height, channels), dtype=np.int64)
    for h in range(height):
        for channel in range(channels):
            raw = params[int(indices[h, channel])]
            mult[h, channel] = int(raw["post_mult"])
            shift[h, channel] = int(raw["post_shift"])
            add[h, channel] = int(raw.get("post_add", 0))

    affine = acc * mult[None, :, :]
    # NumPy right_shift on signed int64 is an arithmetic shift.
    affine = np.right_shift(affine, shift[None, :, :])
    if desc.get("fuse_bias") or desc.get("fuse_bn") or desc.get("fuse_ssn"):
        affine = affine + add[None, :, :]
    if desc.get("fuse_silu"):
        address = np.clip(np.right_shift(affine, 16) + 128, 0, 255)
        affine = np.right_shift(affine * lut[address], 8)
    if desc.get("fuse_relu"):
        affine = np.maximum(affine, 0)
    return sat24(affine)


def pad_amounts(desc: dict[str, Any]) -> tuple[int, int]:
    dilation = 1 << int(desc.get("dilation_log2", 0))
    pad_h = dilation * (int(desc["kernel_h"]) - 1) // 2
    pad_w = dilation * (int(desc["kernel_w"]) - 1) // 2
    if desc["pad"] == "VALID":
        return 0, 0
    if desc["pad"] == "VALID_H_SAME_W":
        return 0, pad_w
    return pad_h, pad_w


def convolution(
    source: np.ndarray,
    desc: dict[str, Any],
    weights: dict[int, int],
    depthwise: bool,
) -> np.ndarray:
    width, _, _ = source.shape
    kh = int(desc["kernel_h"])
    kw = int(desc["kernel_w"])
    cin = int(desc["cin"])
    cout = int(desc["cout"])
    hout = int(desc["hout"])
    stride_h = int(desc.get("stride_h", 1))
    dilation = 1 << int(desc.get("dilation_log2", 0))
    pad_h, pad_w = pad_amounts(desc)
    padded = np.pad(source, ((pad_w, pad_w), (pad_h, pad_h), (0, 0)))
    acc = np.zeros((width, hout, cout), dtype=np.int64)
    base = int(desc["weight_base"])
    if depthwise:
        weight = np.array(
            [weights[base + tap * cin + channel] for tap in range(kh * kw)
             for channel in range(cin)],
            dtype=np.int64,
        ).reshape(kh, kw, cin)
    else:
        weight = np.array(
            [weights[base + oc * kh * kw * cin + tap * cin + ic]
             for oc in range(cout) for tap in range(kh * kw) for ic in range(cin)],
            dtype=np.int64,
        ).reshape(cout, kh, kw, cin)
    for tap_h in range(kh):
        h_start = tap_h * dilation
        h_stop = h_start + hout * stride_h
        for tap_w in range(kw):
            w_start = tap_w * dilation
            view = padded[w_start:w_start + width, h_start:h_stop:stride_h, :]
            require(view.shape == (width, hout, cin), f"{desc['name']}: bad convolution slice {view.shape}")
            if depthwise:
                acc += view * weight[tap_h, tap_w, :][None, None, :]
            else:
                acc += np.einsum(
                    "whc,oc->who", view, weight[:, tap_h, tap_w, :], optimize=True
                )
    return sat40(acc)


def execute_reference(
    descriptors: list[dict[str, Any]],
    weight_images: list[dict[str, Any]],
    parameter_images: list[dict[str, Any]],
    shape: tuple[int, int, int],
    lut_values: list[int],
) -> dict[str, Any]:
    weights = image_weight_map(weight_images)
    params = image_record_map(parameter_images)
    lut = np.array(lut_values, dtype=np.int64)
    buffers: dict[str, np.ndarray] = {"ACT_SRC": input_tensor(shape)}
    traces = []
    final: np.ndarray | None = None

    for index, desc in enumerate(descriptors):
        require(desc["src"] in buffers, f"{desc['name']}: source tensor is missing")
        source = buffers[desc["src"]]
        expected_shape = (int(desc["width"]), int(desc["hin"]), int(desc["cin"]))
        require(source.shape == expected_shape, f"{desc['name']}: {source.shape} != {expected_shape}")
        opcode = desc["opcode"]
        if opcode == "CONV2D":
            acc = convolution(source, desc, weights, False)
        elif opcode == "DWCONV":
            acc = convolution(source, desc, weights, True)
        elif opcode == "PWCONV":
            cin = int(desc["cin"])
            cout = int(desc["cout"])
            base = int(desc["weight_base"])
            weight = np.array(
                [weights[base + oc * cin + ic] for oc in range(cout) for ic in range(cin)],
                dtype=np.int64,
            ).reshape(cout, cin)
            acc = sat40(np.einsum("whc,oc->who", source, weight, optimize=True))
        elif opcode == "AVGPOOL_H":
            acc = sat40(np.sum(source, axis=1, keepdims=True, dtype=np.int64))
        elif opcode == "GAP_W":
            acc = sat40(np.sum(source, axis=0, keepdims=True, dtype=np.int64))
        elif opcode == "FC":
            cin = int(desc["cin"])
            cout = int(desc["cout"])
            base = int(desc["weight_base"])
            weight = np.array(
                [weights[base + oc * cin + ic] for oc in range(cout) for ic in range(cin)],
                dtype=np.int64,
            ).reshape(cout, cin)
            acc = sat40(np.einsum("whc,oc->who", source, weight, optimize=True))
        elif opcode == "RESADD":
            require(desc["aux"] in buffers, f"{desc['name']}: auxiliary tensor is missing")
            auxiliary = buffers[desc["aux"]]
            require(
                auxiliary.shape == (int(desc["width"]), 1, int(desc["cout"])),
                f"{desc['name']}: auxiliary shape {auxiliary.shape} is invalid",
            )
            acc = source + auxiliary
            if desc.get("has_shortcut"):
                shortcut = buffers["ACT_SRC"]
                require(shortcut.shape == source.shape, f"{desc['name']}: shortcut mismatch")
                acc = acc + shortcut
            acc = sat40(acc)
        else:
            raise ExportError(f"reference does not support opcode {opcode}")

        output = postop(acc, desc, params, lut)
        buffers[desc["dst"]] = output
        final = output
        flat = output.reshape(-1)
        traces.append(
            {
                "index": index,
                "name": desc["name"],
                "elements": int(flat.size),
                "sha256_a24_hex_lines": tensor_digest(output),
                "checksum": int(np.sum(flat, dtype=np.int64)),
                "nonzero": int(np.count_nonzero(flat)),
                "min": int(flat.min()),
                "max": int(flat.max()),
            }
        )
        if desc.get("swap_on_done"):
            require("ACT_DST" in buffers, f"{desc['name']}: swap without ACT_DST")
            old_source = buffers.get("ACT_SRC")
            buffers["ACT_SRC"] = buffers["ACT_DST"]
            if old_source is None:
                buffers.pop("ACT_DST", None)
            else:
                buffers["ACT_DST"] = old_source

    require(final is not None, "empty reference program")
    require(descriptors[-1].get("swap_on_done", False), "final descriptor must publish ACT_SRC")
    require(buffers["ACT_SRC"] is final, "final result is not logical ACT_SRC")
    flat = final.reshape(-1)
    require(flat.size >= 12, "final tensor has fewer than 12 DMA values")
    return {
        "dma_output": [int(value) for value in flat[:12]],
        "final_checksum": int(np.sum(flat, dtype=np.int64)),
        "final_nonzero": int(np.count_nonzero(flat)),
        "final_min": int(flat.min()),
        "final_max": int(flat.max()),
        "final_sha256_a24_hex_lines": tensor_digest(final),
        "descriptor_traces": traces,
    }


def select_images(images: list[dict[str, Any]], names: set[str]) -> list[dict[str, Any]]:
    selected = [image for image in images if image["name"] in names]
    require({image["name"] for image in selected} == names, f"missing images {names}")
    return selected


def image_names_for_blocks(blocks: Iterable[Block]) -> tuple[set[str], set[str]]:
    weight_names: set[str] = set()
    param_names: set[str] = set()
    for block in blocks:
        index = block.global_index
        if block.transition:
            weight_names.add(f"b{index}_transition_pw")
            param_names.add(f"b{index}_transition_bn")
        weight_names.update({f"b{index}_dw_h", f"b{index}_dw_w", f"b{index}_pw_f1"})
        param_names.update(
            {
                f"b{index}_ssn",
                f"b{index}_pool_div{block.hout}",
                f"b{index}_dw_w_bn",
                f"b{index}_pw_shift",
                f"b{index}_res_identity",
            }
        )
    return weight_names, param_names


def make_spec(
    *,
    name: str,
    model_id: int,
    program_id: int,
    program: dict[str, Any],
    descriptors: list[dict[str, Any]],
    weight_images: list[dict[str, Any]],
    parameter_images: list[dict[str, Any]],
    input_shape: tuple[int, int, int],
    source_lock: dict[str, Any],
    lut_values: list[int],
) -> dict[str, Any]:
    frozen = freeze_descriptors(descriptors)
    expected = execute_reference(
        frozen, weight_images, parameter_images, input_shape, lut_values
    )
    program_meta = {
        "kind": program.pop("kind"),
        "program_id": f"0x{program_id:08x}",
        **program,
    }
    return {
        "schema_version": 1,
        "model": {"name": name, "id": f"0x{model_id:08x}", "profile": 1},
        "source_lock": source_lock,
        "program": program_meta,
        "descriptors": frozen,
        "weight_images": weight_images,
        "parameter_images": parameter_images,
        "lut": {"kind": "explicit", "values": lut_values},
        "golden": {
            "input_shape": {
                "width": input_shape[0],
                "height": input_shape[1],
                "channels": input_shape[2],
            },
            "input_formula": dict(INPUT_FORMULA),
            "expected": expected,
        },
    }


def build_specs(model: CheckpointModel, memory: ModelMemory) -> dict[str, dict[str, Any]]:
    lut_values = sigmoid_lut()
    specs: dict[str, dict[str, Any]] = {}

    classifier_weight_names = {
        "classifier_dw5x5",
        "classifier_pw20x32",
        "classifier_fc32x12",
    }
    classifier_param_names = {
        "classifier_dw5x5_shift",
        "classifier_pw_bn",
        "classifier_gap_div101",
        "classifier_fc_bias",
    }
    model_id, program_id = MODEL_IDS["classifier"]
    specs["classifier_w101_e2e.json"] = make_spec(
        name="classifier_w101_e2e",
        model_id=model_id,
        program_id=program_id,
        program={
            "kind": "classifier_w101",
            "dma_input_elements": WIDTH * 5 * 20,
            "input_spad_rows": WIDTH * 5 * ((20 + 3) // 4),
            "classifier_output_elements": 12,
            "final_output_elements": 12,
            "largest_spad_rows": WIDTH * 5 * ((20 + 3) // 4),
            "model_weight_bytes_high_water": memory.weights.cursor,
            "model_parameter_records_high_water": memory.params.cursor,
            "input_loading": "fixture AXI DMA at elaborated W/H/C; production input is descriptor 64 output",
        },
        descriptors=classifier_descriptors(memory),
        weight_images=select_images(memory.weights.images, classifier_weight_names),
        parameter_images=select_images(memory.params.images, classifier_param_names),
        input_shape=(WIDTH, 5, 20),
        source_lock=model.source_lock,
        lut_values=lut_values,
    )

    for index in (2, 4, 8):
        block = TRANSITION_BLOCKS[index]
        weight_names, param_names = image_names_for_blocks((block,))
        model_id, program_id = MODEL_IDS[f"transition_{index}"]
        specs[f"transition_block{index}_w101_e2e.json"] = make_spec(
            name=f"transition_block{index}_w101_e2e",
            model_id=model_id,
            program_id=program_id,
            program={
                "kind": "transition_w101",
                "block_index": index,
                "input_elements": WIDTH * block.hin * block.cin,
                "final_output_elements": WIDTH * block.hout * block.cout,
                "largest_spad_rows": WIDTH * block.hin * ((max(block.cin, block.cout) + 3) // 4),
                "model_weight_bytes_high_water": memory.weights.cursor,
                "model_parameter_records_high_water": memory.params.cursor,
                "input_loading": "fixture AXI DMA at elaborated W/H/C; production input is previous block output",
            },
            descriptors=transition_descriptors(block, memory),
            weight_images=select_images(memory.weights.images, weight_names),
            parameter_images=select_images(memory.params.images, param_names),
            input_shape=(WIDTH, block.hin, block.cin),
            source_lock=model.source_lock,
            lut_values=lut_values,
        )

    full_descriptors = [header_descriptor(memory)]
    for block in BLOCKS:
        if block.transition:
            full_descriptors.extend(transition_descriptors(block, memory))
        else:
            full_descriptors.extend(normal_descriptors(block, memory))
    full_descriptors.extend(classifier_descriptors(memory))
    require(len(full_descriptors) == 69, f"full program has {len(full_descriptors)} descriptors")
    model_id, program_id = MODEL_IDS["full"]
    specs["kws_nfu69.json"] = make_spec(
        name="kws_nfu69",
        model_id=model_id,
        program_id=program_id,
        program={
            "kind": "kws_nfu69",
            "dma_input_elements": 4040,
            "descriptor_count": 69,
            "final_output_elements": 12,
            "largest_spad_rows": 8080,
            "weight_bytes_used": memory.weights.cursor,
            "parameter_records_used": memory.params.cursor,
            "checkpoint_sha256": FROZEN_CHECKPOINT_SHA256,
            "scope": "Header + 12 BCResBlocks + classifier, all-NFU numerical baseline",
        },
        descriptors=full_descriptors,
        weight_images=list(memory.weights.images),
        parameter_images=list(memory.params.images),
        input_shape=(WIDTH, 40, 1),
        source_lock=model.source_lock,
        lut_values=lut_values,
    )
    return specs


def canonical_json(spec: dict[str, Any]) -> bytes:
    return (json.dumps(spec, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def write_or_check(specs: dict[str, dict[str, Any]], output_dir: Path, check: bool) -> None:
    output_dir = output_dir.resolve()
    if check:
        failures = []
        for filename, spec in specs.items():
            path = output_dir / filename
            expected = canonical_json(spec)
            if not path.is_file():
                failures.append(f"missing {path}")
            elif path.read_bytes() != expected:
                failures.append(f"stale {path}")
        require(not failures, "; ".join(failures))
        print(f"PASS: {len(specs)} frozen QAT specs are byte-for-byte current")
        return

    output_dir.mkdir(parents=True, exist_ok=True)
    for filename, spec in specs.items():
        path = output_dir / filename
        path.write_bytes(canonical_json(spec))
        print(f"wrote {path}")


def infer_source_root(checkpoint: Path) -> Path:
    # .../KWS_serial/model/checkpoint.pth -> .../KWS_serial
    if checkpoint.parent.name.lower() == "model":
        return checkpoint.parent.parent
    return checkpoint.parent


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--checkpoint",
        type=Path,
        default=DEFAULT_CHECKPOINT,
        help="path to the frozen qat_1205_true_quant_8bit.pth",
    )
    parser.add_argument(
        "--source-root",
        type=Path,
        help="KWS_serial source root; default is inferred from --checkpoint",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help="directory receiving the five JSON specifications",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify existing specs byte-for-byte without modifying them",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    source_root = args.source_root or infer_source_root(args.checkpoint)
    try:
        model = CheckpointModel(args.checkpoint, source_root)
        memory = build_model_memory(model)
        specs = build_specs(model, memory)
        write_or_check(specs, args.output_dir, args.check)
    except (ExportError, OSError, ValueError, KeyError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    print(
        "PASS: checkpoint/source hashes frozen; "
        f"weights={memory.weights.cursor}/{WEIGHT_BYTES} bytes, "
        f"params={memory.params.cursor}/{PARAM_RECORDS} records"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
