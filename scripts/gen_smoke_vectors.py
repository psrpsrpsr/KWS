#!/usr/bin/env python3
"""Generate the deterministic single-Macro NPU v0.1 smoke vectors."""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
from pathlib import Path
from typing import Dict, Iterable, List


REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT_DIR = REPO_ROOT / "vectors"

INPUT_VALUES = [127, -128, 127, 127, 3, -2, 7, 11]
WEIGHT_VALUES = [127, -128, -128, -128, -4, 9, 2, -3]
INPUT_ADDR = 0x1040
WEIGHT_ADDR = 0x2004
OUTPUT_ADDR = 0x3000
ELEMENT_COUNT = 8
QUANT_MULTIPLIER = 1
QUANT_SHIFT = 2
ZERO_POINT = 5
OPCODE = 1  # MACRO_OP_DOT
TAG = 1
JOB_ID = 42  # Software-only metadata; intentionally different from RTL tag.
OPCODE_NAMES = {0: "NOP", 1: "DOT", 2: "ADD", 3: "MUL"}


def quantize(accumulator: int, multiplier: int, shift: int, zero_point: int) -> int:
    """Round to nearest, ties away from zero, add zero point, saturate."""
    if shift < 0 or shift > 31:
        raise ValueError("shift must be in the range 0..31")
    product = accumulator * multiplier
    if shift:
        bias = 1 << (shift - 1)
        if product >= 0:
            scaled = (product + bias) >> shift
        else:
            scaled = -(((-product) + bias) >> shift)
    else:
        scaled = product
    return max(-128, min(127, scaled + zero_point))


def signed_hex(value: int, bits: int) -> str:
    mask = (1 << bits) - 1
    return f"{value & mask:0{bits // 4}x}"


def sv_signed_decimal(value: int, bits: int) -> str:
    if value < 0:
        return f"-{bits}'sd{-value}"
    return f"{bits}'sd{value}"


def hex_lines(values: Iterable[int], bits: int) -> str:
    return "".join(f"{signed_hex(value, bits)}\n" for value in values)


def build_trace(accumulator: int, output: int) -> str:
    stream = io.StringIO(newline="")
    writer = csv.writer(stream, lineterminator="\n")
    writer.writerow(["cycle", "tag", "event", "state", "address", "data", "status"])
    rows = [
        (0, TAG, "DESC_ACCEPT", "IDLE", "", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (1, TAG, "DMA_WEIGHT_START", "WEIGHT_REQ", f"0x{WEIGHT_ADDR:016x}", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (2, TAG, "DMA_WEIGHT_DONE", "WEIGHT_WAIT", f"0x{WEIGHT_ADDR:016x}", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (3, TAG, "DMA_INPUT_START", "INPUT_REQ", f"0x{INPUT_ADDR:016x}", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (4, TAG, "DMA_INPUT_DONE", "INPUT_WAIT", f"0x{INPUT_ADDR:016x}", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (5, TAG, "MACRO_PROGRAM", "MACRO_REQ", "", f"0x{OPCODE:08x}", "OK"),
        (6, TAG, "COMPUTE_START", "MACRO_WAIT", "", f"0x{ELEMENT_COUNT:08x}", "OK"),
        (7, TAG, "MACRO_RESULT", "MACRO_WAIT", "", f"0x00{signed_hex(accumulator, 24)}", "OK"),
        (8, TAG, "POST_OP_DONE", "POST_OP", "", f"0x000000{signed_hex(output, 8)}", "OK"),
        (9, TAG, "WRITEBACK_START", "WRITEBACK_REQ", f"0x{OUTPUT_ADDR:016x}", "0x00000001", "OK"),
        (10, TAG, "WRITEBACK_DONE", "WRITEBACK_WAIT", f"0x{OUTPUT_ADDR:016x}", f"0x000000{signed_hex(output, 8)}", "OK"),
        (11, TAG, "COMPLETE", "COMPLETE", "", "0x00000000", "OK"),
    ]
    writer.writerows(rows)
    return stream.getvalue()


def build_files() -> Dict[str, str]:
    if len(INPUT_VALUES) != ELEMENT_COUNT or len(WEIGHT_VALUES) != ELEMENT_COUNT:
        raise AssertionError("input and weight vector lengths must equal ELEMENT_COUNT")
    if any(address == 0 or (address & 0x3) for address in (INPUT_ADDR, WEIGHT_ADDR, OUTPUT_ADDR)):
        raise AssertionError("descriptor addresses must be non-zero and 4-byte aligned")
    if OPCODE not in OPCODE_NAMES:
        raise AssertionError("OPCODE must match macro_opcode_e")
    if not (-32768 <= QUANT_MULTIPLIER <= 32767):
        raise AssertionError("QUANT_MULTIPLIER must fit signed 16 bits")
    if not (-128 <= ZERO_POINT <= 127) or not (0 <= TAG <= 255):
        raise AssertionError("ZERO_POINT or TAG is out of range")
    accumulator = sum(a * b for a, b in zip(INPUT_VALUES, WEIGHT_VALUES))
    address_model_accumulator = (
        ((INPUT_ADDR & 0xFF) - (0x100 if (INPUT_ADDR & 0x80) else 0))
        * ((WEIGHT_ADDR & 0xFF) - (0x100 if (WEIGHT_ADDR & 0x80) else 0))
        * ELEMENT_COUNT
    )
    if accumulator == address_model_accumulator:
        raise AssertionError("smoke vector must distinguish payload data from address seeds")
    output = quantize(accumulator, QUANT_MULTIPLIER, QUANT_SHIFT, ZERO_POINT)
    if output == quantize(
        address_model_accumulator, QUANT_MULTIPLIER, QUANT_SHIFT, ZERO_POINT
    ):
        raise AssertionError("address-seed placeholder would produce the same output")
    params_word = (
        (QUANT_SHIFT & 0x1F)
        | ((ZERO_POINT & 0xFF) << 8)
        | ((OPCODE & 0x3) << 16)
        | ((TAG & 0xFF) << 24)
    )
    descriptor = {
        "format": "single-macro-npu-descriptor-v0.1",
        "job_id": JOB_ID,
        "tag": TAG,
        "addresses": {
            "input": f"0x{INPUT_ADDR:016x}",
            "weight": f"0x{WEIGHT_ADDR:016x}",
            "output": f"0x{OUTPUT_ADDR:016x}",
        },
        "shape": {
            "input_elements": ELEMENT_COUNT,
            "output_elements": 1,
            "weight_elements": ELEMENT_COUNT,
        },
        "layout": {"weight": "linear", "output": "scalar-int8"},
        "implementation_limits": {"max_elements": 256},
        "memory_interface": {
            "protocol": "axi4-single-outstanding",
            "data_bits": 32,
            "transfer_bits": 8,
        },
        "operation": {
            "opcode": OPCODE_NAMES[OPCODE],
            "opcode_value": OPCODE,
            "accumulator_bits": 24,
        },
        "quantization": {
            "shift": QUANT_SHIFT,
            "multiplier": QUANT_MULTIPLIER,
            "zero_point": ZERO_POINT,
            "rounding": "nearest_ties_away_from_zero",
            "saturation": "signed_int8",
        },
    }
    files: Dict[str, str] = {
        "descriptors/smoke_descriptor.json": json.dumps(descriptor, indent=2, sort_keys=True) + "\n",
        "input/smoke_input.hex": hex_lines(INPUT_VALUES, 8),
        "weights/smoke_weights.hex": hex_lines(WEIGHT_VALUES, 8),
        "golden/smoke_accum24.hex": hex_lines([accumulator], 24),
        "golden/smoke_output.hex": (
            f"@{OUTPUT_ADDR:016x}\n" + hex_lines([output], 8)
        ),
        "golden/smoke_trace.csv": build_trace(accumulator, output),
        "generated/smoke_params.svh": (
            "`ifndef NPU_SMOKE_PARAMS_SVH\n"
            "`define NPU_SMOKE_PARAMS_SVH\n"
            f"localparam logic [63:0] SMOKE_INPUT_ADDR = 64'h{INPUT_ADDR:016x};\n"
            f"localparam logic [63:0] SMOKE_WEIGHT_ADDR = 64'h{WEIGHT_ADDR:016x};\n"
            f"localparam logic [63:0] SMOKE_OUTPUT_ADDR = 64'h{OUTPUT_ADDR:016x};\n"
            f"localparam logic [15:0] SMOKE_ELEMENT_COUNT = 16'd{ELEMENT_COUNT};\n"
            f"localparam logic signed [15:0] SMOKE_QUANT_MULTIPLIER = {sv_signed_decimal(QUANT_MULTIPLIER, 16)};\n"
            f"localparam logic [4:0] SMOKE_QUANT_SHIFT = 5'd{QUANT_SHIFT};\n"
            f"localparam logic signed [7:0] SMOKE_ZERO_POINT = {sv_signed_decimal(ZERO_POINT, 8)};\n"
            f"localparam logic [1:0] SMOKE_OPCODE = 2'd{OPCODE};\n"
            f"localparam logic [7:0] SMOKE_TAG = 8'h{TAG:02x};\n"
            f"localparam logic signed [23:0] SMOKE_EXPECTED_ACCUM = {sv_signed_decimal(accumulator, 24)};\n"
            f"localparam logic signed [7:0] SMOKE_EXPECTED_OUTPUT = {sv_signed_decimal(output, 8)};\n"
            f"localparam logic [31:0] SMOKE_PARAMS_WORD = 32'h{params_word:08x};\n"
            "`endif\n"
        ),
    }
    manifest = {
        "format": "single-macro-npu-vector-manifest-v0.1",
        "generator": "scripts/gen_smoke_vectors.py",
        "files": {
            name: {"sha256": hashlib.sha256(content.encode("utf-8")).hexdigest()}
            for name, content in sorted(files.items())
        },
    }
    files["manifest.json"] = json.dumps(manifest, indent=2, sort_keys=True) + "\n"
    return files


def check_files(output_dir: Path, files: Dict[str, str]) -> int:
    failures = []
    for relative, expected in files.items():
        path = output_dir / relative
        if not path.is_file():
            failures.append(f"missing: {path}")
        elif path.read_text(encoding="utf-8") != expected:
            failures.append(f"stale:   {path}")
    if failures:
        print("[FAIL] smoke vectors do not match the generator")
        for failure in failures:
            print(f"       {failure}")
        print("       run: python scripts/gen_smoke_vectors.py")
        return 1
    print(f"[PASS] {len(files)} generated smoke-vector files are current")
    return 0


def write_files(output_dir: Path, files: Dict[str, str]) -> int:
    for relative, content in files.items():
        path = output_dir / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8", newline="\n")
        print(f"[WRITE] {path}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR)
    parser.add_argument("--check", action="store_true", help="verify committed files without modifying them")
    args = parser.parse_args()
    files = build_files()
    return check_files(args.output_dir.resolve(), files) if args.check else write_files(args.output_dir.resolve(), files)


if __name__ == "__main__":
    raise SystemExit(main())
