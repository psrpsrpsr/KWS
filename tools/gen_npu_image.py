#!/usr/bin/env python3
"""Generate and verify the immutable KWS-NPU v1 model image.

The generator is intentionally dependency-free.  A single JSON specification
drives descriptor encoding, SRAM packing and an independent integer golden
model.  Generation is deterministic and staged before the output directory is
swapped into place.  ``--check`` performs a byte-for-byte comparison and never
modifies the filesystem.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
from typing import Any, Iterable
import uuid


DESC_DEPTH = 96
ACT_BANKS = 4
ACT_BANK_DEPTH = 8192
F1_BANK_DEPTH = 512
WEIGHT_BANK_DEPTH = 512
WEIGHT_BYTES = ACT_BANKS * WEIGHT_BANK_DEPTH * 4
PARAM_BANK_DEPTH = 512
PARAM_RECORDS = ACT_BANKS * PARAM_BANK_DEPTH
PARAM_INDEX_BITS = 11
LUT_DEPTH = 256
OUTPUT_ELEMENTS = 12
INPUT_ELEMENTS = 4040
NPU_ABI_VERSION = "1.2"
LEGACY_NPU_ABI_VERSION = "1.1"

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
BUFFER_DEPTHS = {
    "ACT_SRC": ACT_BANK_DEPTH,
    "ACT_DST": ACT_BANK_DEPTH,
    "F1_P0": F1_BANK_DEPTH,
    "F1_P1": F1_BANK_DEPTH,
}
PADS = {
    "VALID": 0,
    "SAME_ZERO": 1,
    # Classifier DW5x5 uses PyTorch padding=(0, 2): no padding along H and
    # SAME-zero padding along W. Descriptor bits [19:18] already reserve two
    # bits, so ABI 1.2 consumes the previously illegal code 2 without moving
    # any other field.
    "VALID_H_SAME_W": 2,
}
ROUNDS = {"ARSHIFT": 0, "TIES_AWAY": 1}
KERNEL_CODES = {1: 0, 3: 1, 5: 2}

LEGACY_OUTPUT_NAMES = {
    "descriptors.mem",
    "weight_bank0.mem",
    "weight_bank1.mem",
    "weight_bank2.mem",
    "weight_bank3.mem",
    "param_bank0.mem",
    "param_bank1.mem",
    "param_bank2.mem",
    "param_bank3.mem",
    "lut.mem",
    "manifest.json",
}
V12_OUTPUT_NAMES = LEGACY_OUTPUT_NAMES | {
    "input.mem", "dma_output.mem", "final_tensor.mem"
}
# Public constant for clients creating ABI-1.2 output directories. Legacy
# specs intentionally retain their historical file set so committed v1.1
# fixtures continue to pass byte-for-byte --check.
EXPECTED_OUTPUT_NAMES = V12_OUTPUT_NAMES

V12_PROGRAM_KINDS = {"transition_w101", "classifier_w101", "kws_nfu69"}


class ImageError(ValueError):
    """Specification or generated-image validation failure."""


def fail(message: str) -> None:
    raise ImageError(message)


def require(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


def integer(value: Any, where: str) -> int:
    if isinstance(value, bool):
        fail(f"{where}: boolean is not an integer")
    if isinstance(value, int):
        return value
    if isinstance(value, str):
        try:
            return int(value, 0)
        except ValueError as exc:
            raise ImageError(f"{where}: invalid integer {value!r}") from exc
    fail(f"{where}: expected integer, got {type(value).__name__}")


def mapping(value: Any, where: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        fail(f"{where}: expected object")
    return value


def sequence(value: Any, where: str) -> list[Any]:
    if not isinstance(value, list):
        fail(f"{where}: expected array")
    return value


def boolean(value: Any, where: str, default: bool = False) -> bool:
    if value is None:
        return default
    if not isinstance(value, bool):
        fail(f"{where}: expected boolean")
    return value


def enum_value(table: dict[str, int], value: Any, where: str) -> int:
    if not isinstance(value, str) or value not in table:
        fail(f"{where}: expected one of {', '.join(table)}")
    return table[value]


def signed_range(value: int, bits: int, where: str) -> int:
    low = -(1 << (bits - 1))
    high = (1 << (bits - 1)) - 1
    require(low <= value <= high, f"{where}: {value} does not fit signed {bits}-bit")
    return value


def unsigned_range(value: int, bits: int, where: str) -> int:
    require(0 <= value < (1 << bits), f"{where}: {value} does not fit unsigned {bits}-bit")
    return value


def validate_parameter_range(param_base: int, param_count: int, where: str) -> None:
    """Validate an end-exclusive range in the physical parameter-record space."""
    require(param_count >= 0, f"{where}: negative parameter count")
    require(
        param_base + param_count <= PARAM_RECORDS,
        f"{where}: parameter range overflow",
    )


def twos(value: int, bits: int) -> int:
    return value & ((1 << bits) - 1)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def text_lines(values: Iterable[int], digits: int) -> bytes:
    return ("".join(f"{value:0{digits}x}\n" for value in values)).encode("ascii")


def normalize_raw(value: Any, where: str) -> str:
    if not isinstance(value, str):
        fail(f"{where}: expected hexadecimal string")
    normalized = value.lower().replace("_", "")
    require(len(normalized) == 32, f"{where}: descriptor must contain 128 bits")
    try:
        int(normalized, 16)
    except ValueError as exc:
        raise ImageError(f"{where}: invalid hexadecimal descriptor") from exc
    return normalized


def convolution_output_size(
    input_size: int,
    kernel: int,
    dilation: int,
    stride: int,
    pad: str,
    axis: str = "h",
) -> int:
    effective = dilation * (kernel - 1) + 1
    require(axis in ("h", "w"), "convolution axis must be h or w")
    padding = (
        (effective - 1) // 2
        if (pad == "SAME_ZERO" or
           (pad == "VALID_H_SAME_W" and axis == "w"))
        else 0
    )
    numerator = input_size + 2 * padding - effective
    return 0 if numerator < 0 else numerator // stride + 1


@dataclass(frozen=True)
class Descriptor:
    index: int
    name: str
    opcode: str
    engine: str
    last: bool
    phase_barrier: bool
    swap_on_done: bool
    has_shortcut: bool
    fuse_bias: bool
    fuse_bn: bool
    fuse_ssn: bool
    fuse_relu: bool
    fuse_silu: bool
    dilation_log2: int
    pad: str
    stride_h: int
    stride_w: int
    kernel_h: int
    kernel_w: int
    cin: int
    cout: int
    hin: int
    hout: int
    width: int
    src_base: int
    dst_base: int
    src: str
    dst: str
    aux: str
    weight_base: int
    param_base: int
    expected_output_count: int
    weight_count: int
    param_count: int
    words: tuple[int, int, int, int]
    raw: str


def decode_descriptor(
    item: Any,
    index: int,
    count: int,
    *,
    require_expected_raw: bool = True,
) -> Descriptor:
    obj = mapping(item, f"descriptors[{index}]")
    where = f"descriptors[{index}]"
    name = obj.get("name")
    require(isinstance(name, str) and name, f"{where}.name: expected non-empty string")
    opcode = obj.get("opcode")
    engine = obj.get("engine")
    opcode_code = enum_value(OPCODES, opcode, f"{where}.opcode")
    engine_code = enum_value(ENGINES, engine, f"{where}.engine")

    last = boolean(obj.get("last"), f"{where}.last")
    phase_barrier = boolean(obj.get("phase_barrier"), f"{where}.phase_barrier")
    swap_on_done = boolean(obj.get("swap_on_done"), f"{where}.swap_on_done")
    has_shortcut = boolean(obj.get("has_shortcut"), f"{where}.has_shortcut")
    fuse_bias = boolean(obj.get("fuse_bias"), f"{where}.fuse_bias")
    fuse_bn = boolean(obj.get("fuse_bn"), f"{where}.fuse_bn")
    fuse_ssn = boolean(obj.get("fuse_ssn"), f"{where}.fuse_ssn")
    fuse_relu = boolean(obj.get("fuse_relu"), f"{where}.fuse_relu")
    fuse_silu = boolean(obj.get("fuse_silu"), f"{where}.fuse_silu")

    dilation_log2 = integer(obj.get("dilation_log2", 0), f"{where}.dilation_log2")
    pad = obj.get("pad", "VALID")
    pad_code = enum_value(PADS, pad, f"{where}.pad")
    stride_h = integer(obj.get("stride_h", 1), f"{where}.stride_h")
    stride_w = integer(obj.get("stride_w", 1), f"{where}.stride_w")
    kernel_h = integer(obj.get("kernel_h", 1), f"{where}.kernel_h")
    kernel_w = integer(obj.get("kernel_w", 1), f"{where}.kernel_w")
    require(kernel_h in KERNEL_CODES, f"{where}.kernel_h: expected 1, 3 or 5")
    require(kernel_w in KERNEL_CODES, f"{where}.kernel_w: expected 1, 3 or 5")
    require(0 <= dilation_log2 <= 3, f"{where}.dilation_log2: expected 0..3")
    require(stride_h in (1, 2), f"{where}.stride_h: expected 1 or 2")
    require(stride_w in (1, 2), f"{where}.stride_w: expected 1 or 2")

    cin = integer(obj.get("cin"), f"{where}.cin")
    cout = integer(obj.get("cout"), f"{where}.cout")
    hin = integer(obj.get("hin"), f"{where}.hin")
    hout = integer(obj.get("hout"), f"{where}.hout")
    width = integer(obj.get("width"), f"{where}.width")
    require(1 <= cin <= 32, f"{where}.cin: expected 1..32")
    require(1 <= cout <= 32, f"{where}.cout: expected 1..32")
    require(1 <= hin <= 40, f"{where}.hin: expected 1..40")
    require(1 <= hout <= 40, f"{where}.hout: expected 1..40")
    require(1 <= width <= 101, f"{where}.width: expected 1..101")

    src_base = unsigned_range(integer(obj.get("src_base", 0), f"{where}.src_base"), 13, f"{where}.src_base")
    dst_base = unsigned_range(integer(obj.get("dst_base", 0), f"{where}.dst_base"), 13, f"{where}.dst_base")
    src = obj.get("src")
    dst = obj.get("dst")
    aux = obj.get("aux")
    src_code = enum_value(BUFFERS, src, f"{where}.src")
    dst_code = enum_value(BUFFERS, dst, f"{where}.dst")
    aux_code = enum_value(BUFFERS, aux, f"{where}.aux")
    weight_base = unsigned_range(integer(obj.get("weight_base", 0), f"{where}.weight_base"), 13, f"{where}.weight_base")
    param_base = unsigned_range(
        integer(obj.get("param_base", 0), f"{where}.param_base"),
        PARAM_INDEX_BITS,
        f"{where}.param_base",
    )

    legal_engines = {
        "NOP": {"CTRL"},
        "CONV2D": {"NFU", "CIM"},
        "PWCONV": {"NFU", "CIM"},
        "DWCONV": {"NFU"},
        "AVGPOOL_H": {"NFU"},
        "GAP_W": {"NFU"},
        "RESADD": {"NFU"},
        "FC": {"NFU", "CIM"},
        "COPY": {"NFU"},
    }
    require(engine in legal_engines[opcode], f"{where}: illegal {opcode}/{engine} pairing")
    if pad == "VALID_H_SAME_W":
        require(
            engine == "NFU" and opcode in ("CONV2D", "DWCONV"),
            f"{where}: VALID_H_SAME_W is NFU CONV2D/DWCONV-only",
        )
    require(not (fuse_relu and fuse_silu), f"{where}: ReLU and SiLU are mutually exclusive")
    require(not (fuse_bn and fuse_ssn), f"{where}: BN and SSN are mutually exclusive")
    require(not swap_on_done or phase_barrier, f"{where}: swap requires phase barrier")
    require(not has_shortcut or opcode == "RESADD", f"{where}: shortcut is RESADD-only")
    if opcode != "RESADD":
        require(aux == "ACT_SRC", f"{where}: non-RESADD aux must be ACT_SRC")
    if src.startswith("F1_"):
        require(hin == 1, f"{where}: F1 source requires Hin=1")
    if dst.startswith("F1_"):
        require(hout == 1, f"{where}: F1 destination requires Hout=1")

    dilation = 1 << dilation_log2
    if opcode in ("CONV2D", "DWCONV"):
        calc_h = convolution_output_size(
            hin, kernel_h, dilation, stride_h, pad, "h")
        calc_w = convolution_output_size(
            width, kernel_w, dilation, stride_w, pad, "w")
        require(calc_h == hout and calc_w == width, f"{where}: convolution geometry mismatch")
        require(stride_w == 1, f"{where}: v1 requires stride-W=1")
        if opcode == "DWCONV":
            require(cin == cout, f"{where}: DWCONV requires Cin=Cout")
    elif opcode == "PWCONV":
        require((kernel_h, kernel_w, dilation_log2, stride_h, stride_w) == (1, 1, 0, 1, 1), f"{where}: PW geometry is not canonical")
        require(hin == hout, f"{where}: PW requires Hin=Hout")
    elif opcode == "AVGPOOL_H":
        require((kernel_h, kernel_w, dilation_log2, stride_h, stride_w, pad) == (1, 1, 0, 1, 1, "VALID"), f"{where}: AVGPOOL_H geometry is not canonical")
        require(hout == 1 and cin == cout, f"{where}: AVGPOOL_H requires Hout=1 and Cin=Cout")
        require(src in ("ACT_SRC", "ACT_DST"), f"{where}: AVGPOOL_H source must be ACT")
    elif opcode == "RESADD":
        require((kernel_h, kernel_w, dilation_log2, stride_h, stride_w, pad) == (1, 1, 0, 1, 1, "VALID"), f"{where}: RESADD geometry is not canonical")
        require(hin == hout and cin == cout, f"{where}: RESADD shape mismatch")
        require(src in ("ACT_SRC", "ACT_DST"), f"{where}: RESADD source must be ACT")
    elif opcode == "GAP_W":
        require(
            (kernel_h, kernel_w, dilation_log2, stride_h, stride_w, pad)
            == (1, 1, 0, 1, 1, "VALID"),
            f"{where}: GAP_W geometry is not canonical",
        )
        require(hin == 1 and hout == 1 and cin == cout,
                f"{where}: GAP_W requires H=1 and Cin=Cout")
    elif opcode == "FC":
        require(
            (kernel_h, kernel_w, dilation_log2, stride_h, stride_w, pad)
            == (1, 1, 0, 1, 1, "VALID"),
            f"{where}: FC geometry is not canonical",
        )
        require(hin == 1 and hout == 1 and width == 1,
                f"{where}: FC requires a 1x1 source tensor")
    elif opcode == "COPY":
        require(
            (kernel_h, kernel_w, dilation_log2, stride_h, stride_w, pad)
            == (1, 1, 0, 1, 1, "VALID"),
            f"{where}: COPY geometry is not canonical",
        )
        require(hin == hout and cin == cout,
                f"{where}: COPY shape mismatch")
    else:
        fail(f"{where}: generator golden path does not support {opcode}")

    cin_groups = (cin + 3) // 4
    cout_groups = (cout + 3) // 4
    src_positions = width if src.startswith("F1_") else width * hin
    if opcode in ("GAP_W", "FC"):
        dst_positions = 1
    elif dst.startswith("F1_") or opcode == "AVGPOOL_H":
        dst_positions = width
    else:
        dst_positions = width * hout
    require(src_base + src_positions * cin_groups <= BUFFER_DEPTHS[src], f"{where}: source buffer overflow")
    require(dst_base + dst_positions * cout_groups <= BUFFER_DEPTHS[dst], f"{where}: destination buffer overflow")
    if opcode == "RESADD":
        require(src_base + width * cout_groups <= BUFFER_DEPTHS[aux], f"{where}: auxiliary buffer overflow")

    if opcode in ("CONV2D", "PWCONV", "FC"):
        weight_count = cin * cout * (kernel_h * kernel_w if opcode == "CONV2D" else 1)
        require(weight_base % 16 == 0, f"{where}: dense weight base must be 16-byte aligned")
    elif opcode == "DWCONV":
        weight_count = cin * kernel_h * kernel_w
        require(weight_base % 4 == 0, f"{where}: DW weight base must be 4-byte aligned")
    else:
        weight_count = 0
    require(weight_base + weight_count <= WEIGHT_BYTES, f"{where}: weight range overflow")

    if opcode == "NOP":
        param_count = 0
    elif fuse_ssn:
        param_count = 5 * cout
    elif opcode in ("AVGPOOL_H", "GAP_W"):
        param_count = 1
    else:
        param_count = cout
    validate_parameter_range(param_base, param_count, where)

    if opcode in ("CONV2D", "PWCONV", "DWCONV", "RESADD", "COPY"):
        output_count = width * hout * cout
    elif opcode == "AVGPOOL_H":
        output_count = width * cout
    else:
        output_count = cout
    require(output_count <= 0x1FFFF, f"{where}: output count exceeds 17 bits")
    require(last == (index == count - 1), f"{where}: last flag does not match descriptor position")

    w0 = opcode_code | (engine_code << 5)
    w0 |= int(last) << 7
    w0 |= int(phase_barrier) << 8
    w0 |= int(swap_on_done) << 9
    w0 |= int(has_shortcut) << 10
    w0 |= int(fuse_bias) << 11
    w0 |= int(fuse_bn) << 12
    w0 |= int(fuse_ssn) << 13
    w0 |= int(fuse_relu) << 14
    w0 |= int(fuse_silu) << 15
    w0 |= dilation_log2 << 16
    w0 |= pad_code << 18
    w0 |= (1 if stride_h == 2 else 0) << 20
    w0 |= (1 if stride_w == 2 else 0) << 21
    w0 |= KERNEL_CODES[kernel_h] << 22
    w0 |= KERNEL_CODES[kernel_w] << 24
    w1 = cin | (cout << 6) | (hin << 12) | (hout << 18) | (width << 24)
    w2 = src_base | (dst_base << 13) | (src_code << 26) | (dst_code << 28) | (aux_code << 30)
    w3 = weight_base | (param_base << 13)
    raw = f"{w3:08x}{w2:08x}{w1:08x}{w0:08x}"
    if require_expected_raw or ("expected_raw" in obj):
        expected_raw = normalize_raw(
            obj.get("expected_raw"), f"{where}.expected_raw")
        require(raw == expected_raw,
                f"{where}: encoded raw {raw} != frozen {expected_raw}")

    return Descriptor(
        index=index,
        name=name,
        opcode=opcode,
        engine=engine,
        last=last,
        phase_barrier=phase_barrier,
        swap_on_done=swap_on_done,
        has_shortcut=has_shortcut,
        fuse_bias=fuse_bias,
        fuse_bn=fuse_bn,
        fuse_ssn=fuse_ssn,
        fuse_relu=fuse_relu,
        fuse_silu=fuse_silu,
        dilation_log2=dilation_log2,
        pad=pad,
        stride_h=stride_h,
        stride_w=stride_w,
        kernel_h=kernel_h,
        kernel_w=kernel_w,
        cin=cin,
        cout=cout,
        hin=hin,
        hout=hout,
        width=width,
        src_base=src_base,
        dst_base=dst_base,
        src=src,
        dst=dst,
        aux=aux,
        weight_base=weight_base,
        param_base=param_base,
        expected_output_count=output_count,
        weight_count=weight_count,
        param_count=param_count,
        words=(w0, w1, w2, w3),
        raw=raw,
    )


TRANSITION_PROFILES: dict[int, tuple[int, int, int, int, int, int]] = {
    # block: Cin, Cout, Hin, Hout, stride-H, temporal dilation-log2
    0: (16, 8, 20, 20, 1, 0),
    2: (8, 12, 20, 10, 2, 1),
    4: (12, 16, 10, 5, 2, 2),
    8: (16, 20, 5, 5, 1, 3),
}
NORMAL_PROFILES: dict[int, tuple[int, int, int]] = {
    # block: channels, height, temporal dilation-log2
    1: (8, 20, 0),
    3: (12, 10, 1),
    5: (16, 5, 2),
    6: (16, 5, 2),
    7: (16, 5, 2),
    9: (20, 5, 3),
    10: (20, 5, 3),
    11: (20, 5, 3),
}


def fuse_profile(desc: Descriptor) -> tuple[bool, bool, bool, bool, bool]:
    return (
        desc.fuse_bias,
        desc.fuse_bn,
        desc.fuse_ssn,
        desc.fuse_relu,
        desc.fuse_silu,
    )


def require_program_value(
    program: dict[str, Any], key: str, expected: int, where: str
) -> None:
    require(
        integer(program.get(key), f"program.{key}") == expected,
        f"{where}: program.{key} must be {expected}",
    )


def validate_header_descriptor(desc: Descriptor, where: str) -> None:
    require(desc.opcode == "CONV2D" and desc.engine == "NFU",
            f"{where}: Header must be NFU CONV2D")
    require(desc.phase_barrier and desc.swap_on_done and not desc.has_shortcut,
            f"{where}: Header must use barrier+swap without shortcut")
    require(fuse_profile(desc) == (False, True, False, True, False),
            f"{where}: Header must fuse BN+ReLU only")
    require(
        (desc.kernel_h, desc.kernel_w, desc.dilation_log2,
         desc.pad, desc.stride_h, desc.stride_w)
        == (5, 5, 0, "SAME_ZERO", 2, 1),
        f"{where}: Header geometry mismatch",
    )
    require(
        (desc.cin, desc.cout, desc.hin, desc.hout, desc.width)
        == (1, 16, 40, 20, 101),
        f"{where}: Header shape mismatch",
    )
    require((desc.src, desc.dst, desc.aux) ==
            ("ACT_SRC", "ACT_DST", "ACT_SRC"),
            f"{where}: Header routing mismatch")
    require(desc.src_base == 0 and desc.dst_base == 0,
            f"{where}: Header activation bases must be zero")


def validate_transition_block(
    descriptors: list[Descriptor],
    block_index: int,
    where: str,
    expected_names: list[str] | None = None,
) -> None:
    require(block_index in TRANSITION_PROFILES,
            f"{where}: unsupported Transition block {block_index}")
    require(len(descriptors) == 6,
            f"{where}: Transition requires six descriptors")
    cin, cout, hin, hout, stride_h, temporal_dlog = \
        TRANSITION_PROFILES[block_index]
    d0, d1, d2, d3, d4, d5 = descriptors
    require(
        [d.opcode for d in descriptors]
        == ["PWCONV", "DWCONV", "AVGPOOL_H", "DWCONV", "PWCONV", "RESADD"],
        f"{where}: Transition opcode sequence mismatch",
    )
    require(all(d.engine == "NFU" for d in descriptors),
            f"{where}: NFU baseline contains a non-NFU descriptor")
    require([d.phase_barrier for d in descriptors]
            == [True, True, False, False, True, True],
            f"{where}: Transition barrier sequence mismatch")
    require([d.swap_on_done for d in descriptors]
            == [True, False, False, False, False, True],
            f"{where}: Transition role-swap sequence mismatch")
    if expected_names is not None:
        require([d.name for d in descriptors] == expected_names,
                f"{where}: descriptor names/index mapping changed")

    require(
        (d0.kernel_h, d0.kernel_w, d0.dilation_log2, d0.pad,
         d0.stride_h, d0.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d0.cin, d0.cout, d0.hin, d0.hout, d0.width)
        == (cin, cout, hin, hin, 101) and
        (d0.src, d0.dst, d0.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
        fuse_profile(d0) == (False, True, False, True, False),
        f"{where}: d0 must be production PW+BN+ReLU",
    )
    require(
        (d1.kernel_h, d1.kernel_w, d1.dilation_log2, d1.pad,
         d1.stride_h, d1.stride_w) ==
        (3, 1, 0, "SAME_ZERO", stride_h, 1) and
        (d1.cin, d1.cout, d1.hin, d1.hout, d1.width)
        == (cout, cout, hin, hout, 101) and
        (d1.src, d1.dst, d1.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
        fuse_profile(d1) == (False, False, True, False, False),
        f"{where}: d1 must own stride-H and fuse SSN",
    )
    require(
        (d2.kernel_h, d2.kernel_w, d2.dilation_log2, d2.pad,
         d2.stride_h, d2.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d2.cin, d2.cout, d2.hin, d2.hout, d2.width)
        == (cout, cout, hout, 1, 101) and
        (d2.src, d2.dst, d2.aux) == ("ACT_DST", "F1_P0", "ACT_SRC") and
        fuse_profile(d2) == (False, False, False, False, False),
        f"{where}: d2 AVGPOOL_H routing/shape mismatch",
    )
    require(
        (d3.kernel_h, d3.kernel_w, d3.dilation_log2, d3.pad,
         d3.stride_h, d3.stride_w) ==
        (1, 3, temporal_dlog, "SAME_ZERO", 1, 1) and
        (d3.cin, d3.cout, d3.hin, d3.hout, d3.width)
        == (cout, cout, 1, 1, 101) and
        (d3.src, d3.dst, d3.aux) == ("F1_P0", "F1_P1", "ACT_SRC") and
        fuse_profile(d3) == (False, True, False, False, True),
        f"{where}: d3 temporal DW+BN+SiLU mismatch",
    )
    require(
        (d4.kernel_h, d4.kernel_w, d4.dilation_log2, d4.pad,
         d4.stride_h, d4.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d4.cin, d4.cout, d4.hin, d4.hout, d4.width)
        == (cout, cout, 1, 1, 101) and
        (d4.src, d4.dst, d4.aux) == ("F1_P1", "F1_P0", "ACT_SRC") and
        fuse_profile(d4) == (False, False, False, False, False),
        f"{where}: d4 pointwise routing/shape mismatch",
    )
    require(
        (d5.kernel_h, d5.kernel_w, d5.dilation_log2, d5.pad,
         d5.stride_h, d5.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d5.cin, d5.cout, d5.hin, d5.hout, d5.width)
        == (cout, cout, hout, hout, 101) and
        (d5.src, d5.dst, d5.aux) == ("ACT_DST", "ACT_DST", "F1_P0") and
        not d5.has_shortcut and
        fuse_profile(d5) == (False, False, False, True, False),
        f"{where}: d5 no-shortcut RESADD+ReLU mismatch",
    )
    require(all(d.src_base == 0 and d.dst_base == 0 for d in descriptors),
            f"{where}: activation bases must be zero")


def validate_normal_block(
    descriptors: list[Descriptor],
    block_index: int,
    where: str,
    expected_names: list[str] | None = None,
) -> None:
    require(block_index in NORMAL_PROFILES,
            f"{where}: unsupported Normal block {block_index}")
    require(len(descriptors) == 5,
            f"{where}: Normal block requires five descriptors")
    channels, height, temporal_dlog = NORMAL_PROFILES[block_index]
    d0, d1, d2, d3, d4 = descriptors
    require([d.opcode for d in descriptors]
            == ["DWCONV", "AVGPOOL_H", "DWCONV", "PWCONV", "RESADD"],
            f"{where}: Normal opcode sequence mismatch")
    require(all(d.engine == "NFU" for d in descriptors),
            f"{where}: NFU baseline contains a non-NFU descriptor")
    require([d.phase_barrier for d in descriptors]
            == [True, False, False, True, True],
            f"{where}: Normal barrier sequence mismatch")
    require([d.swap_on_done for d in descriptors]
            == [False, False, False, False, True],
            f"{where}: Normal role-swap sequence mismatch")
    if expected_names is not None:
        require([d.name for d in descriptors] == expected_names,
                f"{where}: descriptor names/index mapping changed")

    require(
        (d0.kernel_h, d0.kernel_w, d0.dilation_log2, d0.pad,
         d0.stride_h, d0.stride_w) == (3, 1, 0, "SAME_ZERO", 1, 1) and
        (d0.cin, d0.cout, d0.hin, d0.hout, d0.width)
        == (channels, channels, height, height, 101) and
        (d0.src, d0.dst, d0.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
        fuse_profile(d0) == (False, False, True, False, False),
        f"{where}: d0 DW3x1+SSN mismatch",
    )
    require(
        (d1.cin, d1.cout, d1.hin, d1.hout, d1.width)
        == (channels, channels, height, 1, 101) and
        (d1.src, d1.dst, d1.aux) == ("ACT_DST", "F1_P0", "ACT_SRC") and
        fuse_profile(d1) == (False, False, False, False, False),
        f"{where}: d1 AVGPOOL_H mismatch",
    )
    require(
        (d2.kernel_h, d2.kernel_w, d2.dilation_log2, d2.pad,
         d2.stride_h, d2.stride_w) ==
        (1, 3, temporal_dlog, "SAME_ZERO", 1, 1) and
        (d2.cin, d2.cout, d2.hin, d2.hout, d2.width)
        == (channels, channels, 1, 1, 101) and
        (d2.src, d2.dst, d2.aux) == ("F1_P0", "F1_P1", "ACT_SRC") and
        fuse_profile(d2) == (False, True, False, False, True),
        f"{where}: d2 temporal DW+BN+SiLU mismatch",
    )
    require(
        (d3.cin, d3.cout, d3.hin, d3.hout, d3.width)
        == (channels, channels, 1, 1, 101) and
        (d3.src, d3.dst, d3.aux) == ("F1_P1", "F1_P0", "ACT_SRC") and
        fuse_profile(d3) == (False, False, False, False, False),
        f"{where}: d3 pointwise mismatch",
    )
    require(
        (d4.cin, d4.cout, d4.hin, d4.hout, d4.width)
        == (channels, channels, height, height, 101) and
        (d4.src, d4.dst, d4.aux) == ("ACT_DST", "ACT_DST", "F1_P0") and
        d4.has_shortcut and
        fuse_profile(d4) == (False, False, False, True, False),
        f"{where}: d4 shortcut RESADD+ReLU mismatch",
    )
    require(all(d.src_base == 0 and d.dst_base == 0 for d in descriptors),
            f"{where}: activation bases must be zero")


def validate_classifier_descriptors(
    descriptors: list[Descriptor], where: str, check_names: bool
) -> None:
    require(len(descriptors) == 4,
            f"{where}: Classifier requires four descriptors")
    d0, d1, d2, d3 = descriptors
    require([d.opcode for d in descriptors]
            == ["DWCONV", "PWCONV", "GAP_W", "FC"],
            f"{where}: Classifier opcode sequence mismatch")
    require(all(d.engine == "NFU" for d in descriptors),
            f"{where}: NFU Classifier contains a non-NFU descriptor")
    require([d.phase_barrier for d in descriptors]
            == [True, True, False, True],
            f"{where}: Classifier barrier sequence mismatch")
    require([d.swap_on_done for d in descriptors]
            == [True, True, False, True],
            f"{where}: Classifier role-swap sequence mismatch")
    if check_names:
        require(
            [d.name for d in descriptors]
            == ["classifier_dw5x5_shift", "classifier_pw_bn_relu",
                "classifier_gap_w", "classifier_fc_bias"],
            f"{where}: descriptor names/index mapping changed",
        )
    require(
        (d0.kernel_h, d0.kernel_w, d0.dilation_log2, d0.pad,
         d0.stride_h, d0.stride_w) ==
        (5, 5, 0, "VALID_H_SAME_W", 1, 1) and
        (d0.cin, d0.cout, d0.hin, d0.hout, d0.width)
        == (20, 20, 5, 1, 101) and
        (d0.src, d0.dst, d0.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
        fuse_profile(d0) == (False, False, False, False, False),
        f"{where}: d0 asymmetric-pad DW5x5+shift mismatch",
    )
    require(
        (d1.kernel_h, d1.kernel_w, d1.dilation_log2, d1.pad,
         d1.stride_h, d1.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d1.cin, d1.cout, d1.hin, d1.hout, d1.width)
        == (20, 32, 1, 1, 101) and
        (d1.src, d1.dst, d1.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
        fuse_profile(d1) == (False, True, False, True, False),
        f"{where}: d1 PW20x32+BN+ReLU mismatch",
    )
    require(
        (d2.kernel_h, d2.kernel_w, d2.dilation_log2, d2.pad,
         d2.stride_h, d2.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d2.cin, d2.cout, d2.hin, d2.hout, d2.width)
        == (32, 32, 1, 1, 101) and
        (d2.src, d2.dst, d2.aux) == ("ACT_SRC", "F1_P0", "ACT_SRC") and
        fuse_profile(d2) == (False, False, False, False, False),
        f"{where}: d2 GAP_W mismatch",
    )
    require(
        (d3.kernel_h, d3.kernel_w, d3.dilation_log2, d3.pad,
         d3.stride_h, d3.stride_w) == (1, 1, 0, "VALID", 1, 1) and
        (d3.cin, d3.cout, d3.hin, d3.hout, d3.width)
        == (32, 12, 1, 1, 1) and
        (d3.src, d3.dst, d3.aux) == ("F1_P0", "ACT_DST", "ACT_SRC") and
        fuse_profile(d3) == (True, False, False, False, False),
        f"{where}: d3 FC32x12+bias mismatch",
    )
    require(all(d.src_base == 0 and d.dst_base == 0 for d in descriptors),
            f"{where}: activation bases must be zero")
    require([d.expected_output_count for d in descriptors]
            == [2020, 3232, 32, 12],
            f"{where}: output-count sequence mismatch")


def validate_kws_nfu69(
    descriptors: list[Descriptor], program: dict[str, Any]
) -> None:
    require(len(descriptors) == 69,
            "kws_nfu69 requires exactly 69 descriptors")
    require(len({d.name for d in descriptors}) == 69,
            "kws_nfu69 descriptor names must be unique")
    require(all(d.engine == "NFU" for d in descriptors),
            "kws_nfu69 must be an all-NFU baseline")
    require(descriptors[0].name == "header_conv5x5_bn_relu",
            "kws_nfu69 descriptor 0 name changed")
    validate_header_descriptor(descriptors[0], "kws_nfu69[0]")

    starts = {0: 1, 1: 7, 2: 12, 3: 18, 4: 23, 5: 29,
              6: 34, 7: 39, 8: 44, 9: 50, 10: 55, 11: 60}
    for block_index in range(12):
        start = starts[block_index]
        if block_index in TRANSITION_PROFILES:
            suffixes = ["transition_pw_bn_relu", "transition_dw_h_ssn",
                        "transition_avgpool_h", "transition_dw_w_bn_silu",
                        "transition_pw_f1", "transition_resadd_relu"]
            names = [f"b{block_index}_{suffix}" for suffix in suffixes]
            validate_transition_block(
                descriptors[start:start + 6], block_index,
                f"kws_nfu69 block{block_index}", names)
        else:
            suffixes = ["normal_dw_h_ssn", "normal_avgpool_h",
                        "normal_dw_w_bn_silu", "normal_pw_f1",
                        "normal_resadd_relu"]
            names = [f"b{block_index}_{suffix}" for suffix in suffixes]
            validate_normal_block(
                descriptors[start:start + 5], block_index,
                f"kws_nfu69 block{block_index}", names)

    validate_classifier_descriptors(
        descriptors[65:69], "kws_nfu69 classifier", True)
    require_program_value(program, "descriptor_count", 69, "kws_nfu69")
    require_program_value(program, "dma_input_elements", INPUT_ELEMENTS,
                          "kws_nfu69")
    require_program_value(program, "final_output_elements", OUTPUT_ELEMENTS,
                          "kws_nfu69")
    require_program_value(program, "largest_spad_rows", 8080, "kws_nfu69")
    require_program_value(program, "weight_bytes_used", 6864, "kws_nfu69")
    require_program_value(program, "parameter_records_used", 1621,
                          "kws_nfu69")
    require(
        max(d.weight_base + d.weight_count for d in descriptors) == 6864,
        "kws_nfu69 descriptor weight allocation must end at byte 6864",
    )
    require(
        max(d.param_base + d.param_count for d in descriptors) == 1621,
        "kws_nfu69 descriptor parameter allocation must end at record 1621",
    )
    unsigned_range(integer(program.get("program_id"), "program.program_id"),
                   32, "program.program_id")
    checkpoint_sha = program.get("checkpoint_sha256")
    require(isinstance(checkpoint_sha, str) and len(checkpoint_sha) == 64,
            "kws_nfu69 program.checkpoint_sha256 must be 64 hex digits")
    try:
        int(checkpoint_sha, 16)
    except ValueError as exc:
        raise ImageError(
            "kws_nfu69 program.checkpoint_sha256 must be hexadecimal") from exc


def validate_frozen_program(spec: dict[str, Any], descriptors: list[Descriptor]) -> str:
    raw_program = spec.get("program", {"kind": "normal"})
    program = mapping(raw_program, "program")
    kind = program.get("kind", "normal")
    require(
        kind in ("normal", "header_w101", "header_w101_cim",
                 "header_transition_w101", "transition_t05",
                 "transition_w101", "classifier_w101", "kws_nfu69"),
        "program.kind: unsupported program template",
    )

    if kind == "transition_w101":
        block_index = integer(program.get("block_index"),
                              "program.block_index")
        require(block_index in (2, 4, 8),
                "transition_w101 block_index must be 2, 4 or 8")
        validate_transition_block(
            descriptors, block_index, f"transition_w101 block{block_index}")
        return kind

    if kind == "classifier_w101":
        validate_classifier_descriptors(
            descriptors, "classifier_w101", True)
        require_program_value(program, "dma_input_elements", 10100,
                              "classifier_w101")
        require_program_value(program, "input_spad_rows", 2525,
                              "classifier_w101")
        require_program_value(program, "classifier_output_elements", 12,
                              "classifier_w101")
        require_program_value(program, "largest_spad_rows", 2525,
                              "classifier_w101")
        return kind

    if kind == "kws_nfu69":
        validate_kws_nfu69(descriptors, program)
        return kind

    if kind == "normal":
        require(len(descriptors) == 5, "normal block image requires exactly five descriptors")
        require([d.opcode for d in descriptors] == ["DWCONV", "AVGPOOL_H", "DWCONV", "PWCONV", "RESADD"], "descriptor opcode sequence is not the frozen Normal block")
        require([d.phase_barrier for d in descriptors] == [True, False, False, True, True], "barrier placement must be descriptors 0, 3 and 4")
        require([d.swap_on_done for d in descriptors] == [False, False, False, False, True], "only final RESADD may swap roles")
        require(descriptors[0].fuse_ssn, "descriptor 0 must enable SSN")
        require(descriptors[2].fuse_bn and descriptors[2].fuse_silu, "descriptor 2 must enable BN+SiLU")
        require(descriptors[4].has_shortcut and descriptors[4].fuse_relu, "descriptor 4 must enable shortcut+ReLU")
        require((descriptors[4].src, descriptors[4].dst, descriptors[4].aux) == ("ACT_DST", "ACT_DST", "F1_P0"), "final RESADD buffer routing mismatch")
        require(descriptors[4].dst_base == 0, "output writer requires final destination base zero")
        return kind

    if kind in ("header_w101", "header_w101_cim"):
        require(len(descriptors) == 1, "Header W101 image requires exactly one descriptor")
        header = descriptors[0]
        require(header.opcode == "CONV2D", "Header W101 descriptor must be CONV2D")
        expected_engine = "CIM" if kind == "header_w101_cim" else "NFU"
        require(header.engine == expected_engine,
                f"Header W101 {kind} gate must execute on the {expected_engine}")
        require(
            header.last and header.phase_barrier and header.swap_on_done,
            "Header W101 descriptor must be last+barrier+swap",
        )
        require(
            header.fuse_bn and header.fuse_relu and not header.fuse_ssn and not header.fuse_silu,
            "Header W101 descriptor must fuse BN+ReLU only",
        )
        require(
            (header.kernel_h, header.kernel_w, header.dilation_log2) == (5, 5, 0) and
            (header.pad, header.stride_h, header.stride_w) == ("SAME_ZERO", 2, 1),
            "Header W101 convolution must be 5x5/SAME/dilation1/stride-H2",
        )
        require(
            (header.cin, header.cout, header.hin, header.hout, header.width)
            == (1, 16, 40, 20, 101),
            "Header W101 shape must be Cin1/Cout16/H40->H20/W101",
        )
        require(
            (header.src, header.dst, header.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC") and
            header.src_base == 0 and header.dst_base == 0,
            "Header W101 routing must be ACT_SRC[0] -> ACT_DST[0]",
        )
        require(header.weight_base == 0 and header.param_base == 0,
                "Header W101 fixture freezes zero weight/parameter bases")
        require(header.expected_output_count == 32320,
                "Header W101 output must contain 32320 A24 elements")
        require(
            integer(program.get("dma_input_elements"), "program.dma_input_elements") == 4040,
            "Header W101 must consume the fixed 4040-element input DMA",
        )
        require(
            integer(program.get("input_spad_rows"), "program.input_spad_rows") == 4040 and
            integer(program.get("output_spad_rows"), "program.output_spad_rows") == 8080,
            "Header W101 SPAD row accounting changed",
        )
        return kind

    if kind == "header_transition_w101":
        require(len(descriptors) == 7,
                "Header->Transition W101 image requires exactly seven descriptors")
        require(
            [d.opcode for d in descriptors]
            == ["CONV2D", "PWCONV", "DWCONV", "AVGPOOL_H", "DWCONV", "PWCONV", "RESADD"],
            "descriptor opcode sequence is not the frozen Header->Transition W101 program",
        )
        require(
            [d.phase_barrier for d in descriptors]
            == [True, True, True, False, False, True, True],
            "Header->Transition barriers must be descriptors 0, 1, 2, 5 and 6",
        )
        require(
            [d.swap_on_done for d in descriptors]
            == [True, True, False, False, False, False, True],
            "Header->Transition role swaps must be descriptors 0, 1 and 6",
        )
        require(all(d.engine == "NFU" for d in descriptors),
                "Header->Transition W101 gate is NFU-only")
        require(
            [d.expected_output_count for d in descriptors]
            == [32320, 16160, 16160, 808, 808, 808, 16160],
            "Header->Transition output-count sequence changed",
        )
        require(
            [d.weight_base for d in descriptors] == [0, 400, 528, 0, 560, 592, 0] and
            [d.param_base for d in descriptors] == [0, 16, 32, 80, 96, 112, 128],
            "Header->Transition constant-memory address plan changed",
        )

        header, pw0, dw_h, pool, dw_w, pw_f1, resadd = descriptors
        require(
            header.fuse_bn and header.fuse_relu and
            not header.fuse_bias and not header.fuse_ssn and not header.fuse_silu and
            (header.kernel_h, header.kernel_w, header.dilation_log2) == (5, 5, 0) and
            (header.pad, header.stride_h, header.stride_w) == ("SAME_ZERO", 2, 1) and
            (header.cin, header.cout, header.hin, header.hout, header.width)
            == (1, 16, 40, 20, 101) and
            (header.src, header.dst, header.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC"),
            "descriptor 0 must be Header CONV5x5+BN+ReLU",
        )
        require(
            pw0.fuse_bn and pw0.fuse_relu and
            not pw0.fuse_bias and not pw0.fuse_ssn and not pw0.fuse_silu and
            (pw0.cin, pw0.cout, pw0.hin, pw0.hout, pw0.width) == (16, 8, 20, 20, 101) and
            (pw0.src, pw0.dst, pw0.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC"),
            "descriptor 1 must be Transition PW+BN+ReLU",
        )
        require(
            dw_h.fuse_ssn and not dw_h.fuse_bias and not dw_h.fuse_bn and
            not dw_h.fuse_relu and not dw_h.fuse_silu and
            (dw_h.kernel_h, dw_h.kernel_w, dw_h.dilation_log2, dw_h.stride_h) == (3, 1, 0, 1) and
            (dw_h.cin, dw_h.cout, dw_h.hin, dw_h.hout, dw_h.width) == (8, 8, 20, 20, 101) and
            (dw_h.src, dw_h.dst) == ("ACT_SRC", "ACT_DST"),
            "descriptor 2 must be Transition DW3x1+SSN",
        )
        require(
            not (pool.fuse_bias or pool.fuse_bn or pool.fuse_ssn or pool.fuse_relu or pool.fuse_silu) and
            (pool.src, pool.dst, pool.cin, pool.cout, pool.hin, pool.hout, pool.width)
            == ("ACT_DST", "F1_P0", 8, 8, 20, 1, 101),
            "descriptor 3 AVGPOOL_H routing/shape mismatch",
        )
        require(
            dw_w.fuse_bn and dw_w.fuse_silu and not dw_w.fuse_bias and
            not dw_w.fuse_ssn and not dw_w.fuse_relu and dw_w.dilation_log2 == 0 and
            (dw_w.kernel_h, dw_w.kernel_w) == (1, 3) and
            (dw_w.src, dw_w.dst, dw_w.cin, dw_w.cout, dw_w.width)
            == ("F1_P0", "F1_P1", 8, 8, 101),
            "descriptor 4 must be Transition DW1x3+BN+SiLU",
        )
        require(
            not (pw_f1.fuse_bias or pw_f1.fuse_bn or pw_f1.fuse_ssn or pw_f1.fuse_relu or pw_f1.fuse_silu) and
            (pw_f1.src, pw_f1.dst, pw_f1.cin, pw_f1.cout, pw_f1.width)
            == ("F1_P1", "F1_P0", 8, 8, 101),
            "descriptor 5 Transition PW routing/shape mismatch",
        )
        require(
            not resadd.has_shortcut and resadd.fuse_relu and
            not resadd.fuse_bias and not resadd.fuse_bn and
            not resadd.fuse_ssn and not resadd.fuse_silu and
            (resadd.src, resadd.dst, resadd.aux) == ("ACT_DST", "ACT_DST", "F1_P0") and
            (resadd.cin, resadd.cout, resadd.hin, resadd.hout, resadd.width)
            == (8, 8, 20, 20, 101),
            "descriptor 6 must be no-shortcut Transition RESADD+ReLU",
        )
        require(all(d.src_base == 0 and d.dst_base == 0 for d in descriptors),
                "Header->Transition W101 fixture freezes zero activation bases")
        require(resadd.dst_base == 0, "output writer requires final destination base zero")
        require(
            integer(program.get("dma_input_elements"), "program.dma_input_elements") == 4040,
            "Header->Transition W101 must DMA only the raw 4040-element feature image",
        )
        require(
            integer(program.get("header_output_elements"), "program.header_output_elements") == 32320 and
            integer(program.get("transition_output_elements"), "program.transition_output_elements") == 16160,
            "Header->Transition W101 program metadata output counts changed",
        )
        require(
            integer(program.get("largest_spad_rows"), "program.largest_spad_rows") == 8080,
            "Header->Transition W101 largest SPAD allocation must remain 8080 rows",
        )
        return kind

    require(len(descriptors) == 6, "Transition T-05 image requires exactly six descriptors")
    require(
        [d.opcode for d in descriptors]
        == ["PWCONV", "DWCONV", "AVGPOOL_H", "DWCONV", "PWCONV", "RESADD"],
        "descriptor opcode sequence is not the frozen Transition block",
    )
    require(
        [d.phase_barrier for d in descriptors]
        == [True, True, False, False, True, True],
        "Transition barriers must be descriptors 0, 1, 4 and 5",
    )
    require(
        [d.swap_on_done for d in descriptors]
        == [True, False, False, False, False, True],
        "Transition role swaps must be descriptors 0 and 5",
    )
    require(all(d.engine == "NFU" for d in descriptors), "T-05 is the NFU-only Transition gate")

    d0, d1, d2, d3, d4, d5 = descriptors
    require(
        (d0.cin, d0.cout, d0.hin, d0.hout, d0.width) == (16, 8, 20, 20, 12),
        "T-05 fixture must retain block0 Cin16->Cout8/H20 and use approved W=12",
    )
    require(
        d0.fuse_bn and d0.fuse_relu and
        (d0.src, d0.dst, d0.aux) == ("ACT_SRC", "ACT_DST", "ACT_SRC"),
        "Transition d0 must be PW+BN+ReLU ACT_SRC->ACT_DST",
    )
    require(
        d1.fuse_ssn and (d1.kernel_h, d1.kernel_w, d1.stride_h) == (3, 1, 1) and
        (d1.hin, d1.hout, d1.cin, d1.cout) == (20, 20, 8, 8) and
        (d1.src, d1.dst) == ("ACT_SRC", "ACT_DST"),
        "Transition d1 must own stride-H and produce the ACT_DST auxiliary tensor",
    )
    require(
        (d2.src, d2.dst, d2.hin, d2.hout) == ("ACT_DST", "F1_P0", 20, 1),
        "Transition d2 AVGPOOL_H routing/shape mismatch",
    )
    require(
        d3.fuse_bn and d3.fuse_silu and d3.dilation_log2 == 0 and
        (d3.kernel_h, d3.kernel_w) == (1, 3) and
        (d3.src, d3.dst) == ("F1_P0", "F1_P1"),
        "Transition d3 must be dilation1 DW1x3+BN+SiLU",
    )
    require(
        (d4.src, d4.dst, d4.cin, d4.cout) == ("F1_P1", "F1_P0", 8, 8),
        "Transition d4 PW routing/shape mismatch",
    )
    require(
        not d5.has_shortcut and d5.fuse_relu and
        (d5.src, d5.dst, d5.aux) == ("ACT_DST", "ACT_DST", "F1_P0"),
        "Transition d5 must be no-shortcut RESADD+ReLU in ACT_DST",
    )
    require(d5.dst_base == 0, "output writer requires final destination base zero")

    valid_input_elements = d0.width * d0.hin * d0.cin
    require(valid_input_elements == 3840, "T-05 fixture valid input count changed")
    require(
        integer(program.get("dma_input_elements"), "program.dma_input_elements") == 4040,
        "T-05 fixture must use the fixed 4040-element input DMA",
    )
    require(
        integer(program.get("tail_poison_elements"), "program.tail_poison_elements") == 200,
        "T-05 fixture must account for all 200 non-tensor DMA tail elements",
    )
    require(
        integer(program.get("production_width"), "program.production_width") == 101,
        "T-05 metadata must retain the production W=101 target",
    )
    return kind


def write_once(storage: bytearray, written: list[str | None], address: int, value: int, owner: str) -> None:
    require(0 <= address < len(storage), f"{owner}: write address {address} out of range")
    if written[address] is not None:
        fail(f"{owner}: duplicate write at byte {address}, already owned by {written[address]}")
    signed_range(value, 8, f"{owner}.value")
    storage[address] = twos(value, 8)
    written[address] = owner


def build_weights(spec: dict[str, Any], descriptors: list[Descriptor]) -> tuple[list[list[int]], bytearray]:
    storage = bytearray(WEIGHT_BYTES)
    written: list[str | None] = [None] * WEIGHT_BYTES
    segments = sequence(spec.get("weight_images"), "weight_images")
    for seg_index, raw_segment in enumerate(segments):
        seg = mapping(raw_segment, f"weight_images[{seg_index}]")
        name = seg.get("name")
        require(isinstance(name, str) and name, f"weight_images[{seg_index}].name: expected string")
        base = integer(seg.get("base"), f"weight_images[{seg_index}].base")
        layout = seg.get("layout")
        if layout == "depthwise_tap_major":
            channels = integer(seg.get("channels"), f"weight_images[{seg_index}].channels")
            tap_values = [integer(value, f"weight_images[{seg_index}].tap_values") for value in sequence(seg.get("tap_values"), f"weight_images[{seg_index}].tap_values")]
            require(channels > 0 and tap_values, f"weight_images[{seg_index}]: empty DW image")
            for tap, value in enumerate(tap_values):
                for channel in range(channels):
                    write_once(storage, written, base + tap * channels + channel, value, name)
        elif layout == "dense_output_major_identity":
            cin = integer(seg.get("cin"), f"weight_images[{seg_index}].cin")
            cout = integer(seg.get("cout"), f"weight_images[{seg_index}].cout")
            diagonal = integer(seg.get("diagonal", 1), f"weight_images[{seg_index}].diagonal")
            off_diagonal = integer(seg.get("off_diagonal", 0), f"weight_images[{seg_index}].off_diagonal")
            require(cin > 0 and cout > 0, f"weight_images[{seg_index}]: empty dense image")
            for oc in range(cout):
                for ic in range(cin):
                    value = diagonal if oc == ic else off_diagonal
                    write_once(storage, written, base + oc * cin + ic, value, name)
        elif layout == "dense_output_major_pair_sum":
            cin = integer(seg.get("cin"), f"weight_images[{seg_index}].cin")
            cout = integer(seg.get("cout"), f"weight_images[{seg_index}].cout")
            primary = integer(seg.get("primary", 1), f"weight_images[{seg_index}].primary")
            secondary = integer(seg.get("secondary", 1), f"weight_images[{seg_index}].secondary")
            off_diagonal = integer(seg.get("off_diagonal", 0), f"weight_images[{seg_index}].off_diagonal")
            require(cin == 2 * cout and cout > 0, f"weight_images[{seg_index}]: pair-sum layout requires Cin=2*Cout")
            for oc in range(cout):
                for ic in range(cin):
                    if ic == oc:
                        value = primary
                    elif ic == oc + cout:
                        value = secondary
                    else:
                        value = off_diagonal
                    write_once(storage, written, base + oc * cin + ic, value, name)
        elif layout == "dense_conv_output_major_formula":
            cin = integer(seg.get("cin"), f"weight_images[{seg_index}].cin")
            cout = integer(seg.get("cout"), f"weight_images[{seg_index}].cout")
            kernel_h = integer(seg.get("kernel_h"), f"weight_images[{seg_index}].kernel_h")
            kernel_w = integer(seg.get("kernel_w"), f"weight_images[{seg_index}].kernel_w")
            formula = mapping(seg.get("formula"), f"weight_images[{seg_index}].formula")
            oc_mul = integer(formula.get("oc_mul"), f"weight_images[{seg_index}].formula.oc_mul")
            tap_mul = integer(formula.get("tap_mul"), f"weight_images[{seg_index}].formula.tap_mul")
            ic_mul = integer(formula.get("ic_mul"), f"weight_images[{seg_index}].formula.ic_mul")
            offset = integer(formula.get("offset"), f"weight_images[{seg_index}].formula.offset")
            modulus = integer(formula.get("modulus"), f"weight_images[{seg_index}].formula.modulus")
            subtract = integer(formula.get("subtract"), f"weight_images[{seg_index}].formula.subtract")
            require(cin > 0 and cout > 0 and kernel_h > 0 and kernel_w > 0,
                    f"weight_images[{seg_index}]: empty dense convolution image")
            require(modulus > 0, f"weight_images[{seg_index}].formula.modulus must be positive")
            taps = kernel_h * kernel_w
            for oc in range(cout):
                for tap in range(taps):
                    for ic in range(cin):
                        value = ((oc * oc_mul + tap * tap_mul + ic * ic_mul + offset) % modulus) - subtract
                        address = base + oc * taps * cin + tap * cin + ic
                        write_once(storage, written, address, value, name)
        elif layout == "explicit_bytes":
            values = [
                integer(value, f"weight_images[{seg_index}].values[{index}]")
                for index, value in enumerate(
                    sequence(seg.get("values"),
                             f"weight_images[{seg_index}].values"))
            ]
            require(values, f"weight_images[{seg_index}]: empty explicit image")
            for offset, value in enumerate(values):
                write_once(storage, written, base + offset, value, name)
        else:
            fail(f"weight_images[{seg_index}].layout: unsupported layout {layout!r}")

    for desc in descriptors:
        if desc.weight_count:
            for address in range(desc.weight_base, desc.weight_base + desc.weight_count):
                require(written[address] is not None, f"{desc.name}: weight byte {address} was not explicitly initialized")

    banks = [[0] * WEIGHT_BANK_DEPTH for _ in range(ACT_BANKS)]
    for row in range(WEIGHT_BANK_DEPTH):
        for bank in range(ACT_BANKS):
            start = row * 16 + bank * 4
            banks[bank][row] = int.from_bytes(storage[start : start + 4], "little")
    return banks, storage


def encode_param(record: dict[str, Any], where: str) -> int:
    post_mult = signed_range(integer(record.get("post_mult"), f"{where}.post_mult"), 16, f"{where}.post_mult")
    post_shift = integer(record.get("post_shift"), f"{where}.post_shift")
    require(0 <= post_shift <= 40, f"{where}.post_shift: expected 0..40")
    post_round = enum_value(ROUNDS, record.get("post_round"), f"{where}.post_round")
    post_add = signed_range(integer(record.get("post_add", 0), f"{where}.post_add"), 24, f"{where}.post_add")
    pre_mult = signed_range(integer(record.get("cim_pre_mult", 0), f"{where}.cim_pre_mult"), 16, f"{where}.cim_pre_mult")
    pre_shift = integer(record.get("cim_pre_shift", 0), f"{where}.cim_pre_shift")
    require(0 <= pre_shift <= 39, f"{where}.cim_pre_shift: expected 0..39")
    pre_round = enum_value(ROUNDS, record.get("cim_pre_round", "ARSHIFT"), f"{where}.cim_pre_round")
    raw = twos(post_mult, 16)
    raw |= post_shift << 16
    raw |= post_round << 22
    raw |= twos(post_add, 24) << 32
    raw |= twos(pre_mult, 16) << 64
    raw |= pre_shift << 80
    raw |= pre_round << 86
    return raw


def build_params(spec: dict[str, Any], descriptors: list[Descriptor]) -> tuple[list[list[int]], list[int]]:
    records = [0] * PARAM_RECORDS
    written: list[str | None] = [None] * PARAM_RECORDS
    segments = sequence(spec.get("parameter_images"), "parameter_images")
    for seg_index, raw_segment in enumerate(segments):
        seg = mapping(raw_segment, f"parameter_images[{seg_index}]")
        name = seg.get("name")
        require(isinstance(name, str) and name, f"parameter_images[{seg_index}].name: expected string")
        base = integer(seg.get("base"), f"parameter_images[{seg_index}].base")
        has_record = "record" in seg
        has_records = "records" in seg
        require(has_record != has_records,
                f"parameter_images[{seg_index}]: specify exactly one of record or records")
        if has_records:
            raw_records = sequence(
                seg.get("records"), f"parameter_images[{seg_index}].records")
            require(raw_records,
                    f"parameter_images[{seg_index}].records: expected non-empty array")
            encoded_records = [
                encode_param(
                    mapping(record,
                            f"parameter_images[{seg_index}].records[{offset}]"),
                    f"parameter_images[{seg_index}].records[{offset}]",
                )
                for offset, record in enumerate(raw_records)
            ]
            if "count" in seg:
                require(
                    integer(seg.get("count"),
                            f"parameter_images[{seg_index}].count")
                    == len(encoded_records),
                    f"parameter_images[{seg_index}].count disagrees with records",
                )
        else:
            count = integer(seg.get("count"),
                            f"parameter_images[{seg_index}].count")
            require(count > 0,
                    f"parameter_images[{seg_index}].count: expected positive value")
            encoded = encode_param(
                mapping(seg.get("record"),
                        f"parameter_images[{seg_index}].record"),
                f"parameter_images[{seg_index}].record",
            )
            encoded_records = [encoded] * count
        for offset, raw in enumerate(encoded_records):
            index = base + offset
            require(0 <= index < PARAM_RECORDS, f"{name}: parameter record {index} out of range")
            if written[index] is not None:
                fail(f"{name}: duplicate parameter record {index}, already owned by {written[index]}")
            written[index] = name
            records[index] = raw

    for desc in descriptors:
        for index in range(desc.param_base, desc.param_base + desc.param_count):
            require(written[index] is not None, f"{desc.name}: parameter record {index} was not explicitly initialized")

    banks = [[0] * PARAM_BANK_DEPTH for _ in range(ACT_BANKS)]
    for index, value in enumerate(records):
        banks[index & 3][index >> 2] = value
    return banks, records


def build_lut(spec: dict[str, Any]) -> list[int]:
    obj = mapping(spec.get("lut"), "lut")
    kind = obj.get("kind")
    if kind == "constant":
        value = unsigned_range(integer(obj.get("value"), "lut.value"), 8, "lut.value")
        return [value] * LUT_DEPTH
    if kind in ("values", "explicit"):
        values = [unsigned_range(integer(value, "lut.values"), 8, "lut.values") for value in sequence(obj.get("values"), "lut.values")]
        require(len(values) == LUT_DEPTH, "lut.values must contain exactly 256 entries")
        return values
    if kind == "ramp":
        base = integer(obj.get("base"), "lut.base")
        numerator = integer(obj.get("numerator", 1), "lut.numerator")
        denominator = integer(obj.get("denominator", 1), "lut.denominator")
        require(denominator > 0, "lut.denominator must be positive")
        values = [base + (index * numerator) // denominator for index in range(LUT_DEPTH)]
        return [unsigned_range(value, 8, f"lut.ramp[{index}]") for index, value in enumerate(values)]
    fail(f"lut.kind: unsupported kind {kind!r}")


def sign8(value: int) -> int:
    return value - 256 if value & 0x80 else value


def sign_extend(value: int, bits: int) -> int:
    sign = 1 << (bits - 1)
    return value - (1 << bits) if value & sign else value


def sat24(value: int) -> int:
    return min((1 << 23) - 1, max(-(1 << 23), value))


def sat40(value: int) -> int:
    return min((1 << 39) - 1, max(-(1 << 39), value))


def shift_round(value: int, shift: int, mode: int) -> int:
    if shift == 0:
        return value
    if mode == ROUNDS["ARSHIFT"]:
        return value >> shift
    require(mode == ROUNDS["TIES_AWAY"], f"golden: illegal round mode {mode}")
    magnitude = abs(value)
    rounded = (magnitude + (1 << (shift - 1))) >> shift
    return -rounded if value < 0 else rounded


def decode_param(raw: int) -> tuple[int, int, int, int]:
    mult = sign_extend(raw & 0xFFFF, 16)
    shift = (raw >> 16) & 0x3F
    mode = (raw >> 22) & 0x3
    add = sign_extend((raw >> 32) & 0xFFFFFF, 24)
    require(shift <= 40 and mode <= 1, "golden: illegal parameter encoding")
    return mult, shift, mode, add


@dataclass
class Tensor:
    width: int
    height: int
    channels: int
    data: list[int]

    @classmethod
    def zeros(cls, width: int, height: int, channels: int) -> "Tensor":
        return cls(width, height, channels, [0] * (width * height * channels))

    def index(self, w: int, h: int, c: int) -> int:
        require(0 <= w < self.width and 0 <= h < self.height and 0 <= c < self.channels, "golden tensor index out of range")
        return (w * self.height + h) * self.channels + c

    def get(self, w: int, h: int, c: int) -> int:
        return self.data[self.index(w, h, c)]

    def set(self, w: int, h: int, c: int, value: int) -> None:
        self.data[self.index(w, h, c)] = value


def parameter_index(desc: Descriptor, h: int, channel: int) -> int:
    if desc.opcode in ("AVGPOOL_H", "GAP_W"):
        return desc.param_base
    if desc.fuse_ssn:
        group = min((h * 5) // desc.hout, 4)
        return desc.param_base + channel * 5 + group
    return desc.param_base + channel


def apply_postop(value: int, desc: Descriptor, h: int, channel: int, params: list[int], lut: list[int]) -> int:
    raw = params[parameter_index(desc, h, channel)]
    mult, shift, mode, add = decode_param(raw)
    affine = shift_round(value * mult, shift, mode)
    if desc.fuse_bias or desc.fuse_bn or desc.fuse_ssn:
        affine += add
    if desc.fuse_silu:
        address = min(255, max(0, (affine >> 16) + 128))
        affine = (affine * lut[address]) >> 8
    if desc.fuse_relu and affine < 0:
        affine = 0
    return sat24(affine)


def tensor_shape_matches(tensor: Tensor, desc: Descriptor) -> None:
    require((tensor.width, tensor.height, tensor.channels) == (desc.width, desc.hin, desc.cin), f"{desc.name}: source tensor shape mismatch")


def build_input_tensor(spec: dict[str, Any], first: Descriptor) -> Tensor:
    golden = mapping(spec.get("golden"), "golden")
    shape = mapping(golden.get("input_shape"), "golden.input_shape")
    width = integer(shape.get("width"), "golden.input_shape.width")
    height = integer(shape.get("height"), "golden.input_shape.height")
    channels = integer(shape.get("channels"), "golden.input_shape.channels")
    require((width, height, channels) == (first.width, first.hin, first.cin), "golden input shape does not match descriptor 0")
    formula = mapping(golden.get("input_formula"), "golden.input_formula")
    w_mul = integer(formula.get("w_mul"), "golden.input_formula.w_mul")
    h_mul = integer(formula.get("h_mul"), "golden.input_formula.h_mul")
    c_mul = integer(formula.get("c_mul"), "golden.input_formula.c_mul")
    offset = integer(formula.get("offset"), "golden.input_formula.offset")
    modulus = integer(formula.get("modulus"), "golden.input_formula.modulus")
    subtract = integer(formula.get("subtract"), "golden.input_formula.subtract")
    require(modulus > 0, "golden.input_formula.modulus must be positive")
    tensor = Tensor.zeros(width, height, channels)
    for w in range(width):
        for h in range(height):
            for c in range(channels):
                value = ((w * w_mul + h * h_mul + c * c_mul + offset) % modulus) - subtract
                signed_range(value, 24, "golden input value")
                tensor.set(w, h, c, value)
    return tensor


def execute_program(
    spec: dict[str, Any],
    descriptors: list[Descriptor],
    weights: bytearray,
    params: list[int],
    lut: list[int],
) -> dict[str, Any]:
    input_tensor = build_input_tensor(spec, descriptors[0])
    buffers: dict[str, Tensor] = {"ACT_SRC": input_tensor}
    intermediates: dict[str, list[int]] = {}
    last_output: Tensor | None = None

    for desc in descriptors:
        require(desc.src in buffers, f"{desc.name}: source buffer {desc.src} has no tensor")
        source = buffers[desc.src]
        tensor_shape_matches(source, desc)
        # GAP_W collapses W and FC consumes/produces a true 1x1 tensor.  The
        # descriptor width still describes GAP's input traversal, so using it
        # as the destination width would make the following FC shape invalid.
        output = (
            Tensor.zeros(1, 1, desc.cout)
            if desc.opcode in ("GAP_W", "FC")
            else Tensor.zeros(desc.width, desc.hout, desc.cout)
        )

        if desc.opcode == "CONV2D":
            dilation = 1 << desc.dilation_log2
            pad_h = (
                (dilation * (desc.kernel_h - 1)) // 2
                if desc.pad == "SAME_ZERO" else 0
            )
            pad_w = (
                (dilation * (desc.kernel_w - 1)) // 2
                if desc.pad in ("SAME_ZERO", "VALID_H_SAME_W") else 0
            )
            taps = desc.kernel_h * desc.kernel_w
            for w in range(desc.width):
                for h in range(desc.hout):
                    for oc in range(desc.cout):
                        acc = 0
                        for tap_h in range(desc.kernel_h):
                            for tap_w in range(desc.kernel_w):
                                input_h = h * desc.stride_h + tap_h * dilation - pad_h
                                input_w = w * desc.stride_w + tap_w * dilation - pad_w
                                if 0 <= input_h < desc.hin and 0 <= input_w < desc.width:
                                    tap = tap_h * desc.kernel_w + tap_w
                                    for ic in range(desc.cin):
                                        address = desc.weight_base + oc * taps * desc.cin + tap * desc.cin + ic
                                        acc += source.get(input_w, input_h, ic) * sign8(weights[address])
                        output.set(w, h, oc, apply_postop(sat40(acc), desc, h, oc, params, lut))
        elif desc.opcode == "DWCONV":
            dilation = 1 << desc.dilation_log2
            pad_h = (
                (dilation * (desc.kernel_h - 1)) // 2
                if desc.pad == "SAME_ZERO" else 0
            )
            pad_w = (
                (dilation * (desc.kernel_w - 1)) // 2
                if desc.pad in ("SAME_ZERO", "VALID_H_SAME_W") else 0
            )
            for w in range(desc.width):
                for h in range(desc.hout):
                    for c in range(desc.cout):
                        acc = 0
                        for tap_h in range(desc.kernel_h):
                            for tap_w in range(desc.kernel_w):
                                input_h = h * desc.stride_h + tap_h * dilation - pad_h
                                input_w = w * desc.stride_w + tap_w * dilation - pad_w
                                if 0 <= input_h < desc.hin and 0 <= input_w < desc.width:
                                    tap = tap_h * desc.kernel_w + tap_w
                                    weight = sign8(weights[desc.weight_base + tap * desc.cin + c])
                                    acc += source.get(input_w, input_h, c) * weight
                        output.set(w, h, c, apply_postop(sat40(acc), desc, h, c, params, lut))
        elif desc.opcode == "AVGPOOL_H":
            for w in range(desc.width):
                for c in range(desc.cout):
                    acc = sum(source.get(w, h, c) for h in range(desc.hin))
                    output.set(w, 0, c, apply_postop(sat40(acc), desc, 0, c, params, lut))
        elif desc.opcode == "PWCONV":
            for w in range(desc.width):
                for h in range(desc.hout):
                    for oc in range(desc.cout):
                        acc = 0
                        for ic in range(desc.cin):
                            weight = sign8(weights[desc.weight_base + oc * desc.cin + ic])
                            acc += source.get(w, h, ic) * weight
                        output.set(w, h, oc, apply_postop(sat40(acc), desc, h, oc, params, lut))
        elif desc.opcode == "GAP_W":
            for c in range(desc.cout):
                acc = sum(source.get(w, 0, c) for w in range(desc.width))
                output.set(
                    0, 0, c,
                    apply_postop(sat40(acc), desc, 0, c, params, lut),
                )
        elif desc.opcode == "FC":
            for oc in range(desc.cout):
                acc = 0
                for ic in range(desc.cin):
                    weight = sign8(
                        weights[desc.weight_base + oc * desc.cin + ic])
                    acc += source.get(0, 0, ic) * weight
                output.set(
                    0, 0, oc,
                    apply_postop(sat40(acc), desc, 0, oc, params, lut),
                )
        elif desc.opcode == "COPY":
            for w in range(desc.width):
                for h in range(desc.hout):
                    for c in range(desc.cout):
                        output.set(
                            w, h, c,
                            apply_postop(
                                source.get(w, h, c), desc, h, c,
                                params, lut,
                            ),
                        )
        elif desc.opcode == "RESADD":
            require(desc.aux in buffers, f"{desc.name}: auxiliary buffer {desc.aux} has no tensor")
            auxiliary = buffers[desc.aux]
            require((auxiliary.width, auxiliary.height, auxiliary.channels) == (desc.width, 1, desc.cout), f"{desc.name}: auxiliary tensor shape mismatch")
            shortcut = buffers.get("ACT_SRC")
            if desc.has_shortcut:
                require(shortcut is not None, f"{desc.name}: shortcut tensor missing")
                tensor_shape_matches(shortcut, desc)
            for w in range(desc.width):
                for h in range(desc.hout):
                    for c in range(desc.cout):
                        acc = source.get(w, h, c) + auxiliary.get(w, 0, c)
                        if desc.has_shortcut and shortcut is not None:
                            acc += shortcut.get(w, h, c)
                        output.set(w, h, c, apply_postop(sat40(acc), desc, h, c, params, lut))
        else:
            fail(f"golden: unsupported opcode {desc.opcode}")

        buffers[desc.dst] = output
        intermediates[desc.name] = output.data.copy()
        last_output = output
        if desc.swap_on_done:
            require("ACT_DST" in buffers, f"{desc.name}: role swap has no ACT_DST tensor")
            old_source = buffers.get("ACT_SRC")
            buffers["ACT_SRC"] = buffers["ACT_DST"]
            if old_source is None:
                buffers.pop("ACT_DST", None)
            else:
                buffers["ACT_DST"] = old_source

    final_desc = descriptors[-1]
    require(last_output is not None, "golden: empty program")
    final_tensor = last_output
    require(final_desc.swap_on_done, "golden: final descriptor must swap destination into ACT_SRC")
    require(buffers.get("ACT_SRC") is final_tensor, "golden: final role swap did not publish the result")
    require(final_desc.dst_base == 0 and len(final_tensor.data) >= OUTPUT_ELEMENTS, "golden: output writer cannot address final tensor")
    dma_output = final_tensor.data[:OUTPUT_ELEMENTS]

    expected = mapping(mapping(spec.get("golden"), "golden").get("expected"), "golden.expected")
    expected_dma = [integer(value, "golden.expected.dma_output") for value in sequence(expected.get("dma_output"), "golden.expected.dma_output")]
    require(dma_output == expected_dma, f"golden DMA output {dma_output} != frozen {expected_dma}")
    checksum = sum(final_tensor.data)
    nonzero = sum(value != 0 for value in final_tensor.data)
    frozen_checksum = integer(expected.get("final_checksum"), "golden.expected.final_checksum")
    frozen_nonzero = integer(expected.get("final_nonzero"), "golden.expected.final_nonzero")
    frozen_min = integer(expected.get("final_min"), "golden.expected.final_min")
    frozen_max = integer(expected.get("final_max"), "golden.expected.final_max")
    require(checksum == frozen_checksum, f"golden final checksum {checksum} != frozen {frozen_checksum}")
    require(nonzero == frozen_nonzero, f"golden final nonzero count {nonzero} != frozen {frozen_nonzero}")
    require(min(final_tensor.data) == frozen_min, f"golden final minimum {min(final_tensor.data)} != frozen {frozen_min}")
    require(max(final_tensor.data) == frozen_max, f"golden final maximum {max(final_tensor.data)} != frozen {frozen_max}")

    return {
        "layout": "WHC (w-major, then h, then channel)",
        "input_tensor": input_tensor.data,
        "intermediates": intermediates,
        "final_tensor": final_tensor.data,
        "dma_output": dma_output,
        "final_checksum": checksum,
        "final_nonzero": nonzero,
        "final_min": min(final_tensor.data),
        "final_max": max(final_tensor.data),
    }


def load_spec(path: Path) -> tuple[dict[str, Any], bytes]:
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise ImageError(f"cannot read spec {path}: {exc}") from exc
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ImageError(f"invalid UTF-8 JSON spec {path}: {exc}") from exc
    spec = mapping(value, "spec")
    require(integer(spec.get("schema_version"), "schema_version") == 1, "unsupported schema_version")
    return spec, raw


def build_image(spec: dict[str, Any], spec_bytes: bytes) -> dict[str, bytes]:
    model = mapping(spec.get("model"), "model")
    name = model.get("name")
    require(isinstance(name, str) and name, "model.name: expected non-empty string")
    model_id = unsigned_range(integer(model.get("id"), "model.id"), 32, "model.id")
    profile = unsigned_range(integer(model.get("profile"), "model.profile"), 8, "model.profile")
    program_hint = mapping(spec.get("program", {"kind": "normal"}),
                           "program")
    kind_hint = program_hint.get("kind", "normal")
    is_v12 = kind_hint in V12_PROGRAM_KINDS
    raw_descriptors = sequence(spec.get("descriptors"), "descriptors")
    require(1 <= len(raw_descriptors) <= DESC_DEPTH, f"descriptor count must be 1..{DESC_DEPTH}")
    descriptors = [
        decode_descriptor(
            item, index, len(raw_descriptors),
            require_expected_raw=not is_v12,
        )
        for index, item in enumerate(raw_descriptors)
    ]
    program_kind = validate_frozen_program(spec, descriptors)
    require(is_v12 == (program_kind in V12_PROGRAM_KINDS),
            "internal error: program-kind ABI classification changed")

    weight_banks, linear_weights = build_weights(spec, descriptors)
    param_banks, linear_params = build_params(spec, descriptors)
    lut = build_lut(spec)
    golden = execute_program(spec, descriptors, linear_weights, linear_params, lut)

    contents: dict[str, bytes] = {
        "descriptors.mem": ("".join(f"{desc.raw}\n" for desc in descriptors)).encode("ascii"),
        **{f"weight_bank{bank}.mem": text_lines(weight_banks[bank], 8) for bank in range(ACT_BANKS)},
        **{f"param_bank{bank}.mem": text_lines(param_banks[bank], 32) for bank in range(ACT_BANKS)},
        "lut.mem": text_lines(lut, 2),
    }
    if is_v12:
        # input.mem mirrors the external DMA contract: one sign-extended
        # 32-bit word per A24 value. dma_output.mem is the architectural A24
        # golden expected after the output writer's sign extension, while
        # final_tensor.mem preserves the complete logical ACT_SRC result.
        contents["input.mem"] = text_lines(
            (twos(value, 32) for value in golden["input_tensor"]), 8)
        contents["dma_output.mem"] = text_lines(
            (twos(value, 24) for value in golden["dma_output"]), 6)
        contents["final_tensor.mem"] = text_lines(
            (twos(value, 24) for value in golden["final_tensor"]), 6)
    artifact_meta = {
        filename: {"bytes": len(data), "sha256": sha256(data)}
        for filename, data in sorted(contents.items())
    }
    manifest = {
        "schema_version": 1,
        "npu_abi_version": (
            NPU_ABI_VERSION if is_v12 else LEGACY_NPU_ABI_VERSION),
        "generator": "tools/gen_npu_image.py",
        "spec_sha256": sha256(spec_bytes),
        "model": {
            "name": name,
            "id": f"0x{model_id:08x}",
            "profile": profile,
            "descriptor_count": len(descriptors),
        },
        **(
            {
                "program": {
                    "kind": program_kind,
                    **mapping(spec.get("program", {"kind": program_kind}), "program"),
                }
            }
            if program_kind != "normal"
            else {}
        ),
        "memory": {
            "weight_bytes_used": max((d.weight_base + d.weight_count for d in descriptors), default=0),
            "weight_bank_depth": WEIGHT_BANK_DEPTH,
            "parameter_records_used": max((d.param_base + d.param_count for d in descriptors), default=0),
            "parameter_records_capacity": PARAM_RECORDS,
            "parameter_bank_depth": PARAM_BANK_DEPTH,
            "parameter_index_bits": PARAM_INDEX_BITS,
            "lut_entries": LUT_DEPTH,
        },
        "descriptors": [
            {
                "index": desc.index,
                "name": desc.name,
                "raw_w3_w2_w1_w0": desc.raw,
                "expected_output_count": desc.expected_output_count,
                "weight_range": [desc.weight_base, desc.weight_base + desc.weight_count],
                "parameter_range": [desc.param_base, desc.param_base + desc.param_count],
            }
            for desc in descriptors
        ],
        "golden": golden,
        "artifacts": artifact_meta,
    }
    contents["manifest.json"] = (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    expected_names = V12_OUTPUT_NAMES if is_v12 else LEGACY_OUTPUT_NAMES
    require(set(contents) == expected_names,
            "internal error: output filename set changed")
    return contents


def check_output(out_dir: Path, expected: dict[str, bytes]) -> None:
    require(out_dir.is_dir(), f"check failed: output directory does not exist: {out_dir}")
    expected_names = set(expected)
    actual_entries = {path.name for path in out_dir.iterdir()}
    require(actual_entries == expected_names,
            f"check failed: file set differs; expected={sorted(expected_names)}, actual={sorted(actual_entries)}")
    failures: list[str] = []
    for name in sorted(expected_names):
        path = out_dir / name
        if not path.is_file():
            failures.append(f"{name}: not a regular file")
            continue
        actual = path.read_bytes()
        wanted = expected[name]
        if actual != wanted:
            mismatch = next((index for index, pair in enumerate(zip(actual, wanted)) if pair[0] != pair[1]), min(len(actual), len(wanted)))
            failures.append(
                f"{name}: byte mismatch at offset {mismatch}; "
                f"actual size/hash={len(actual)}/{sha256(actual)}, "
                f"expected size/hash={len(wanted)}/{sha256(wanted)}"
            )
    if failures:
        fail("check failed:\n  " + "\n  ".join(failures))


def generate_output(out_dir: Path, contents: dict[str, bytes]) -> None:
    parent = out_dir.parent
    parent.mkdir(parents=True, exist_ok=True)
    if out_dir.exists():
        require(out_dir.is_dir() and not out_dir.is_symlink(), f"refusing to replace non-directory output {out_dir}")
        entries = {path.name for path in out_dir.iterdir()}
        unexpected = entries - V12_OUTPUT_NAMES
        require(not unexpected, f"refusing to remove unexpected output entries: {sorted(unexpected)}")

    # Create the staging directory ourselves so it inherits the workspace ACL.
    # ``tempfile.mkdtemp`` applies a private ACL on Windows which can make the
    # directory inaccessible when this command is run through a sandboxed CI
    # launcher whose setup and execution tokens differ.
    while True:
        stage = parent / f".{out_dir.name}.stage-{uuid.uuid4().hex}"
        try:
            stage.mkdir()
            break
        except FileExistsError:
            continue
    backup: Path | None = None
    try:
        for name, data in sorted(contents.items()):
            path = stage / name
            with path.open("xb") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        check_output(stage, contents)

        if out_dir.exists():
            backup = parent / f".{out_dir.name}.backup-{uuid.uuid4().hex}"
            os.replace(out_dir, backup)
        try:
            os.replace(stage, out_dir)
        except BaseException:
            if backup is not None and backup.exists() and not out_dir.exists():
                os.replace(backup, out_dir)
                backup = None
            raise
        if backup is not None:
            shutil.rmtree(backup)
            backup = None
    finally:
        if stage.exists():
            shutil.rmtree(stage)
        if backup is not None and backup.exists():
            if not out_dir.exists():
                os.replace(backup, out_dir)
            else:
                shutil.rmtree(backup)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec", type=Path, required=True, help="JSON model-image specification")
    parser.add_argument("--out", type=Path, required=True, help="generated output directory")
    parser.add_argument("--check", action="store_true", help="verify output byte-for-byte without modifying it")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        spec, spec_bytes = load_spec(args.spec)
        contents = build_image(spec, spec_bytes)
        if args.check:
            check_output(args.out, contents)
            print(f"PASS: {args.out} matches the generated model image byte-for-byte")
        else:
            generate_output(args.out, contents)
            print(f"Generated {len(contents)} files in {args.out}")
    except (ImageError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
