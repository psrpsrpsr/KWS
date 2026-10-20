#!/usr/bin/env python3
"""Validate the KWS-NPU ABI-2 schema and generate language bindings.

The JSON file in ``spec/abi2`` is the only hand-maintained ABI source.  This
generator is dependency-free so it can run in RTL, firmware and model CI.
"""

from __future__ import annotations

import argparse
import binascii
import hashlib
import json
from pathlib import Path
import pprint
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SCHEMA = ROOT / "spec" / "abi2" / "kws_npu_abi2.json"
DEFAULT_OUT = ROOT / "generated" / "abi2"


class SchemaError(ValueError):
    """The machine-readable ABI is internally inconsistent."""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SchemaError(message)


def load_schema(path: Path) -> tuple[dict[str, Any], str]:
    raw = path.read_bytes()
    try:
        schema = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise SchemaError(f"{path}: invalid JSON: {exc}") from exc
    require(isinstance(schema, dict), "schema root must be an object")
    return schema, hashlib.sha256(raw).hexdigest()


def selected_profile(schema: dict[str, Any]) -> dict[str, Any]:
    name = schema["selected_numeric_profile"]
    matches = [p for p in schema["numeric_profiles"] if p["name"] == name]
    require(len(matches) == 1, f"selected numeric profile {name!r} is not unique")
    return matches[0]


def resolve_ref(schema: dict[str, Any], reference: str) -> Any:
    if reference.startswith("selected_numeric_profile."):
        value: Any = selected_profile(schema)
        parts = reference.split(".")[1:]
    else:
        value = schema
        parts = reference.split(".")
    for part in parts:
        require(isinstance(value, dict) and part in value,
                f"unresolved schema reference {reference!r}")
        value = value[part]
    return value


def validate_enum(name: str, item: dict[str, Any]) -> None:
    width = item["width"]
    values = item["values"]
    require(isinstance(width, int) and width > 0, f"enum {name}: bad width")
    require(isinstance(values, dict) and values, f"enum {name}: no values")
    codes = list(values.values())
    require(all(isinstance(code, int) and 0 <= code < (1 << width)
                for code in codes), f"enum {name}: code outside width")
    require(len(codes) == len(set(codes)), f"enum {name}: duplicate code")


def validate_byte_layout(name: str, item: dict[str, Any]) -> None:
    size = item["size_bytes"]
    occupied: list[str | None] = [None] * size
    for field in item["fields"]:
        offset = field["offset"]
        count = field["bytes"]
        require(isinstance(offset, int) and isinstance(count, int) and count > 0,
                f"{name}.{field['name']}: invalid byte range")
        require(0 <= offset and offset + count <= size,
                f"{name}.{field['name']}: byte range outside object")
        for byte in range(offset, offset + count):
            require(occupied[byte] is None,
                    f"{name}: {field['name']} overlaps {occupied[byte]} at byte {byte}")
            occupied[byte] = field["name"]
    require(all(owner is not None for owner in occupied),
            f"{name}: byte layout contains a gap")


def validate_descriptor(schema: dict[str, Any]) -> None:
    desc = schema["descriptor"]
    require(desc["size_bytes"] == 16 and desc["word_bytes"] == 4,
            "descriptor must be four 32-bit words")
    require(desc["bus_word_order"] == ["W0", "W1", "W2", "W3"],
            "descriptor bus order must preserve v1.2 W0..W3")
    require(desc["text_fixture_order"] == ["W3", "W2", "W1", "W0"],
            "descriptor text order must preserve v1.2 W3..W0")
    occupied: list[list[str | None]] = [[None] * 32 for _ in range(4)]
    names: set[str] = set()
    for field in desc["fields"]:
        name = field["name"]
        require(name not in names, f"descriptor duplicate field {name}")
        names.add(name)
        word, lsb, width = field["word"], field["lsb"], field["width"]
        require(0 <= word < 4 and 0 <= lsb and width > 0 and lsb + width <= 32,
                f"descriptor.{name}: invalid bit range")
        if "enum" in field:
            enum = schema["enums"].get(field["enum"])
            require(enum is not None, f"descriptor.{name}: unknown enum")
            require(enum["width"] == width, f"descriptor.{name}: enum width mismatch")
        if "unit_ref" in field:
            resolve_ref(schema, field["unit_ref"])
        for bit in range(lsb, lsb + width):
            require(occupied[word][bit] is None,
                    f"descriptor W{word}[{bit}] overlap")
            occupied[word][bit] = name
    for word, bits in enumerate(occupied):
        require(all(owner is not None for owner in bits),
                f"descriptor W{word} contains an unassigned bit")
    required = {"opcode", "engine", "src_base", "dst_base", "weight_base", "param_base"}
    require(required <= names, "descriptor is missing a key preserved field")
    require(next(f for f in desc["fields"] if f["name"] == "src_base")["unit_ref"]
            == "address_units.descriptor_src_base", "src_base A8 unit is not explicit")


def validate_parameter_records(schema: dict[str, Any]) -> None:
    record = schema["parameter_record"]
    require(record["size_bytes"] == 16 and record["payload_bits"] == 120,
            "parameter record must be 128 bits with a 120-bit payload")
    require(record["ptype"] == {"lsb": 124, "width": 4, "enum": "parameter_type"},
            "parameter ptype must occupy [127:124]")
    require(record["pversion"]["lsb"] == 120 and record["pversion"]["width"] == 4,
            "parameter pversion must occupy [123:120]")
    enum_values = schema["enums"]["parameter_type"]["values"]
    seen_codes: set[int] = set()
    for ptype in record["types"]:
        name, code = ptype["name"], ptype["code"]
        require(enum_values.get(name) == code,
                f"parameter type {name}: enum/code mismatch")
        require(code not in seen_codes, f"parameter type {name}: duplicate code")
        seen_codes.add(code)
        occupied: list[str | None] = [None] * record["payload_bits"]
        for field in ptype["fields"]:
            lsb, width = field["lsb"], field["width"]
            require(0 <= lsb and width > 0 and lsb + width <= record["payload_bits"],
                    f"parameter {name}.{field['name']}: invalid bit range")
            for bit in range(lsb, lsb + width):
                require(occupied[bit] is None,
                        f"parameter {name}.{field['name']}: overlap at bit {bit}")
                occupied[bit] = field["name"]
            if "required_ref" in field:
                resolve_ref(schema, field["required_ref"])
            for key in ("minimum", "maximum", "required_value", "multiple_of"):
                if key in field:
                    require(isinstance(field[key], int),
                            f"parameter {name}.{field['name']}: {key} must be integer")
            if "minimum" in field:
                require(field["minimum"] >= 0 or field["kind"] == "sint",
                        f"parameter {name}.{field['name']}: invalid minimum")
            if "maximum" in field:
                maximum = ((1 << (width - 1)) - 1 if field["kind"] == "sint"
                           else (1 << width) - 1)
                require(field["maximum"] <= maximum,
                        f"parameter {name}.{field['name']}: maximum exceeds field")
    require(seen_codes == set(enum_values.values()),
            "parameter layouts do not cover every legal ptype")
    require(record["body_order"].get("SSN")
            == "SSN_CG_group_major_g_then_channel_c",
            "SSN parameter body order must be group-major [g][c]")
    type_by_name = {item["name"]: item for item in record["types"]}
    field_by_name = {
        type_name: {field["name"]: field for field in item["fields"]}
        for type_name, item in type_by_name.items()
    }
    require(field_by_name["AFFINE_OC"]["multiplier"].get("minimum") == 0,
            "AFFINE_OC multiplier must be nonnegative")
    require("minimum" not in field_by_name["SSN_CG"]["multiplier"],
            "SSN_CG multiplier must remain signed")
    require(field_by_name["SCALE"]["multiplier"].get("minimum") == 0,
            "SCALE multiplier must be nonnegative")


def validate_schema(schema: dict[str, Any]) -> None:
    require(isinstance(schema.get("schema_revision"), int)
            and schema["schema_revision"] >= 1,
            "schema_revision must be a positive evolution counter")
    require(schema.get("byte_order") == "little", "ABI 2 must be little-endian")
    require(schema.get("bit_numbering") == "lsb0", "ABI 2 must use LSB0 bits")
    versions = schema["versions"]
    require(versions == {
        "image_abi_major": 2,
        "image_abi_minor": 1,
        "image_abi_legacy_minor": 0,
        "descriptor_abi_major": 2,
        "parameter_abi_major": 2,
        "parameter_record_version": 0,
    }, "ABI version tuple differs from v2.1 causal extension specification")
    require(schema["causal_w_contract"] == {
        "descriptor_field": "causal_w",
        "required_image_abi_minor": 1,
        "required_image_flag": "CAUSAL_W_REQUIRED",
        "legacy_image_abi_minor": 0,
        "legacy_default": 0,
        "opcodes": ["CONV2D", "DWCONV"],
        "temporal_kernel_sizes": [3, 5],
        "temporal_stride": 1,
        "pad_modes": ["SAME_ZERO", "VALID_H_SAME_W"],
        "pad_w_before": "dilation * (kernel_w - 1)",
        "pad_w_after": 0,
        "frequency_padding": "unchanged_pad_mode_semantics",
        "valid_h_same_w_engine": "NFU",
        "old_reader_behavior": "reject_image_minor_1_and_descriptor_reserved_bit_26",
        "new_reader_behavior": "accept_minor_0_only_without_causal_w; require_minor_1_flag_and_causal_descriptor_together",
    }, "causal_w contract differs from supported execution semantics")
    for name, item in schema["enums"].items():
        validate_enum(name, item)
    profile = selected_profile(schema)
    require(profile["code"] == 2 and profile["accepted_by_abi2"],
            "W8A8_SYM_RNE code 0x02 must be selected")
    require(not next(p for p in schema["numeric_profiles"]
                     if p["name"] == "LEGACY_A24_Q12")["accepted_by_abi2"],
            "legacy A24 profile must fail ABI-2 validation")
    require(profile["activation_bits"] == 8 and profile["weight_bits"] == 8,
            "selected profile is not W8A8")
    require(profile["accumulator_bits"] == 32
            and profile["post_multiplier_bits"] == 32
            and profile["post_numerator_bits"] == 64,
            "selected profile must freeze ACC32/M32/INT64")

    header = schema["image_header"]
    section = schema["section_entry"]
    validate_byte_layout("image_header", header)
    validate_byte_layout("section_entry", section)
    require(header["size_bytes"] == 64, "image header must be 64 bytes")
    require(bytes.fromhex(header["fields"][0]["constant_hex"])
            == b"KWSNPU2\0", "image magic differs from KWSNPU2\\0")
    crc = header["crc32"]
    require(crc["reflected_polynomial"] == 0xEDB88320
            and crc["init"] == 0xFFFFFFFF and crc["xorout"] == 0xFFFFFFFF,
            "CRC parameters are not CRC-32/ISO-HDLC")
    require(binascii.crc32(crc["check_vector_ascii"].encode("ascii")) & 0xFFFFFFFF
            == crc["check_value"], "CRC check vector is inconsistent")
    require(crc["coverage_start"] == 0 and crc["coverage_end_exclusive"] == 48,
            "header CRC coverage must be bytes 0x00..0x2f")
    require(section["size_bytes"] == 32, "section entry must be 32 bytes")
    require(schema["limits"]["output_dma_bytes"] == 16,
            "W8A8 output DMA must be 16 bytes")
    require(schema["limits"]["ssn_group_count"] == 5,
            "production SSN must use exactly five groups")
    require(schema["address_units"]["descriptor_src_base"]["name"]
            == "A8_ENTRY_PER_BANK", "descriptor base unit is not A8 per-bank entry")
    weight_unit = schema["address_units"]["descriptor_weight_base"]
    require(weight_unit["mapping"] == {
        "row": "byte_address >> 4",
        "bank": "(byte_address >> 2) & 3",
        "byte": "byte_address & 3",
    }, "weight byte-address mapping differs from ABI 2")
    require(weight_unit["base_alignment_by_opcode"] == {
        "CONV2D": 16, "PWCONV": 16, "FC": 16, "DWCONV": 4,
    }, "weight base alignment contract is incomplete")
    storage = schema["physical_storage"]
    weight = storage["weight_banks"]
    parameter = storage["parameter_banks"]
    lut = storage["lut_backing"]
    require(weight["bank_count"] == 4 and weight["rows_per_bank"] == 512
            and weight["row_bytes"] == 4
            and weight["section_bytes_per_bank"] == 2048
            and weight["used_length_alignment"] == 4,
            "weight physical-bank geometry is inconsistent")
    require(parameter["bank_count"] == 4 and parameter["rows_per_bank"] == 512
            and parameter["row_bytes"] == 16
            and parameter["section_bytes_per_bank"] == 8192
            and parameter["used_length_alignment"] == 16,
            "parameter physical-bank geometry is inconsistent")
    require(parameter["op_header_record_index_mod4"] == 3
            and parameter["first_body_record_index_mod4"] == 0,
            "OP_HEADER/first-body bank alignment is not frozen")
    require(weight["section_payload"] == "full_capacity_zero_padded"
            and parameter["section_payload"] == "full_capacity_zero_padded"
            and lut["section_payload"] == "full_capacity_zero_padded",
            "constant bank sections must be full-capacity and zero-padded")
    require(lut["section_bytes"] == schema["limits"]["lut_backing_bytes"]
            and lut["used_length_alignment"] == 256,
            "LUT backing section size is inconsistent")
    require(storage["unused_byte_value"] == 0,
            "unused full-capacity section bytes must be zero")
    layouts = schema["weight_logical_layouts"]
    require(layouts["dense"] == {
        "layout_enum": "DENSE_OHWI",
        "applies_to": ["CONV2D", "PWCONV", "FC"],
        "source_order": "OIHW",
        "target_order": "OHWI",
        "target_indices": "[output_channel][tap_h][tap_w][input_channel]",
        "source_flat_index": "(((oc*cin+ic)*kernel_h+tap_h)*kernel_w+tap_w)",
        "target_flat_index": "(((oc*kernel_h+tap_h)*kernel_w+tap_w)*cin+ic)",
        "byte_count": "cout*cin*kernel_h*kernel_w",
    }, "dense weight logical layout differs from OIHW-to-OHWI contract")
    require(layouts["depthwise"] == {
        "layout_enum": "DEPTHWISE_HWC",
        "applies_to": ["DWCONV"],
        "source_order": "C1HW",
        "target_order": "HWC",
        "target_indices": "[tap_h][tap_w][channel]",
        "source_flat_index": "((channel*kernel_h+tap_h)*kernel_w+tap_w)",
        "target_flat_index": "((tap_h*kernel_w+tap_w)*channels+channel)",
        "byte_count": "cin*kernel_h*kernel_w",
        "descriptor_constraint": "cin_equals_cout",
    }, "depthwise weight logical layout differs from C1HW-to-HWC contract")
    require(schema["enums"]["weight_layout"]["values"] == {
        "DENSE_OHWI": 0, "DEPTHWISE_HWC": 1,
    }, "weight layout enum allocation differs from ABI-2 contract")
    manifest = schema["canonical_manifest"]
    require(manifest == {
        "encoding": "UTF-8",
        "json_object_keys": "lexicographic_sort",
        "json_separators": [",", ":"],
        "ensure_ascii": False,
        "allow_nan": False,
        "line_ending": "LF",
        "final_lf_count": 1,
        "carriage_return_allowed": False,
        "manifest_hash128": "SHA-256(exact_canonical_bytes)[0:16]",
    }, "canonical manifest serialization is not the frozen ABI-2 form")
    expected_numeric_contracts = {
        "output_math_version": 1,
        "integer_overflow": {
            "accumulator_bits": 32,
            "numerator_bits": 64,
            "policy": "image_compiler_and_loader_reject_before_side_effect",
            "runtime_wrap_allowed": False,
        },
        "signed_rne": {
            "input": "signed_integer_numerator",
            "shift_range": [0, 63],
            "quotient": "q = abs(numerator) >> shift",
            "remainder": "r = abs(numerator) - (q << shift)",
            "increment": ("shift > 0 and (r > 2^(shift-1) or "
                          "(r == 2^(shift-1) and q is odd))"),
            "result": "restore numerator sign to q + increment",
            "shift_zero": "identity",
        },
        "ordinary_affine": {
            "opcodes": ["CONV2D", "PWCONV", "DWCONV", "FC"],
            "accumulator": "acc = bias + sum(A8 * W8)",
            "multiplier": "signed_INT32_nonnegative",
            "numerator": "acc * multiplier",
            "rounding": "signed_rne_once_at_shift",
            "post_order": ["optional_relu", "saturate_A8"],
        },
        "ssn_bias_fold": {
            "expression": "offset_prime = offset + bias * multiplier",
            "offset_bits": 64,
            "offset_prime_bits": 64,
            "bias_bits": 32,
            "multiplier_bits": 32,
            "overflow_policy": "reject_image_before_side_effect",
        },
        "ssn": {
            "opcode": "DWCONV",
            "mac_bias": "none",
            "compiler_fold": "offset_prime = offset + bias * multiplier",
            "group": "min(floor(h * 5 / hout), 4)",
            "multiplier": "signed_INT32",
            "numerator": "acc * multiplier + offset_prime",
            "rounding": "signed_rne_once_at_shift",
            "post_order": ["optional_relu", "saturate_A8"],
        },
        "resadd": {
            "branch_count": "2 + has_shortcut",
            "branch_mapping": [
                {"branch_id": 0, "source": "aux_sel + src_base",
                 "geometry": "F1_H1_broadcast_over_H"},
                {"branch_id": 1, "source": "src_sel + src_base",
                 "geometry": "full_H_spatial"},
                {"branch_id": 2, "source": "ACT_SRC + src_base",
                 "geometry": "full_H_prior_shortcut_only_when_has_shortcut"},
            ],
            "multiplier": "signed_INT32_nonnegative",
            "divisor": "must_equal_1",
            "common_shift": "Scommon = max(Si)",
            "numerator": "sum(ai * Mi << (Scommon - Si))",
            "rounding": "signed_rne_once_at_Scommon",
            "post_order": ["optional_relu", "saturate_A8"],
        },
        "pool": {
            "opcodes": ["AVGPOOL_H", "GAP_W"],
            "accumulator": "sum_pool_elements_before_SCALE",
            "multiplier": ("signed_INT32_nonnegative_encoding_complete_"
                           "Sin_over_divisor_times_Sout"),
            "divisor": "audit_only_positive_no_runtime_divide",
            "divisor_audit": {
                "AVGPOOL_H": "descriptor.hin",
                "GAP_W": "descriptor.width",
            },
            "runtime_divide_count": 0,
            "rounding": "signed_rne_once_at_shift",
            "post_order": ["optional_relu", "saturate_A8"],
        },
        "temporal_lut": {
            "applies_when": "weighted_affine_descriptor_fuse_silu_is_1",
            "production_use": "temporal_CONV2D",
            "pre_lut": "ordinary_affine_RNE_then_saturate_A8_micro_boundary",
            "address": "pre_lut_a8 + 128",
            "lut_entries": 256,
            "lut_output": "signed_A8_direct",
            "post_lut_requantize": False,
        },
        "copy": {"opcode": "COPY", "semantics": "bit_exact_A8_no_arithmetic"},
    }
    require(schema["numeric_contracts"] == expected_numeric_contracts,
            "normative output numeric semantics differ from contract version 1")
    for kat in schema["known_answer_tests"]["weight_mapping"]:
        address = kat["address"]
        require(kat == {
            "address": address,
            "row": address >> 4,
            "bank": (address >> 2) & 3,
            "byte": address & 3,
        }, f"weight mapping KAT at address {address} is inconsistent")
    layout_kat = schema["known_answer_tests"]["weight_layout"]
    dense = layout_kat["dense_oihw_to_ohwi"]
    dshape = dense["shape"]
    dense_expected = []
    for oc in range(dshape["cout"]):
        for th in range(dshape["kernel_h"]):
            for tw in range(dshape["kernel_w"]):
                for ic in range(dshape["cin"]):
                    index = (((oc * dshape["cin"] + ic) * dshape["kernel_h"] + th)
                             * dshape["kernel_w"] + tw)
                    dense_expected.append(dense["source"][index])
    require(dense["target"] == dense_expected,
            "dense OIHW-to-OHWI layout KAT is inconsistent")
    depthwise = layout_kat["depthwise_c1hw_to_hwc"]
    wshape = depthwise["shape"]
    depthwise_expected = []
    for th in range(wshape["kernel_h"]):
        for tw in range(wshape["kernel_w"]):
            for channel in range(wshape["channels"]):
                index = ((channel * wshape["kernel_h"] + th)
                         * wshape["kernel_w"] + tw)
                depthwise_expected.append(depthwise["source"][index])
    require(depthwise["target"] == depthwise_expected,
            "depthwise C1HW-to-HWC layout KAT is inconsistent")
    expected_numeric_kat = {
        "signed_rne": [
            {"name": "positive_half_even", "numerator": 5, "shift": 1, "result": 2},
            {"name": "positive_half_odd", "numerator": 7, "shift": 1, "result": 4},
            {"name": "negative_half_even", "numerator": -5, "shift": 1, "result": -2},
            {"name": "negative_half_odd", "numerator": -7, "shift": 1, "result": -4},
            {"name": "shift_zero", "numerator": -123, "shift": 0, "result": -123},
            {"name": "shift_63_max", "numerator": (1 << 63) - 1,
             "shift": 63, "result": 1},
            {"name": "shift_63_min", "numerator": -(1 << 63),
             "shift": 63, "result": -1},
        ],
        "ordinary": {"mac_sum": 5, "bias": 1, "multiplier": 3,
                     "shift": 2, "relu": False, "result": 4},
        "ordinary_saturation": {"mac_sum": 200, "bias": 0, "multiplier": 1,
                                "shift": 0, "relu": False, "result": 127},
        "ssn_group": [
            {"h": 0, "hout": 3, "group": 0},
            {"h": 2, "hout": 3, "group": 3},
            {"h": 4, "hout": 5, "group": 4},
        ],
        "ssn": {"mac_sum": -3, "multiplier": -2, "offset_prime": 1,
                "shift": 1, "relu": False, "result": 4},
        "resadd": {"inputs": [1, 1], "multipliers": [1, 1],
                   "shifts": [1, 2], "relu": False, "common_shift": 2,
                   "numerator": 3, "result": 1},
        "pool_no_double_divide": {"sum": 12, "multiplier": 1, "shift": 1,
                                  "divisor": 3, "relu": False, "result": 6},
        "lut_address": [
            {"input": -128, "address": 0},
            {"input": 127, "address": 255},
        ],
        "temporal_lut": {"mac_sum": 200, "bias": 0, "multiplier": 1,
                         "shift": 0, "pre_lut": 127, "address": 255,
                         "lut_output": -7},
        "copy": {"input": -128, "result": -128},
    }
    require(schema["known_answer_tests"]["numeric_output"] == expected_numeric_kat,
            "numeric output KATs differ from contract version 1")
    validate_descriptor(schema)
    validate_parameter_records(schema)


def py_literal(value: Any) -> str:
    return pprint.pformat(value, width=100, sort_dicts=False)


PY_RUNTIME = r'''

class AbiError(ValueError):
    """An ABI object is malformed or incompatible with ABI 2."""


def _require(condition, message):
    if not condition:
        raise AbiError(message)


def _uint(value, bits, name):
    _require(isinstance(value, int) and not isinstance(value, bool),
             f"{name}: expected integer")
    _require(0 <= value < (1 << bits), f"{name}: does not fit unsigned {bits}-bit")
    return value


def _sint(value, bits, name):
    _require(isinstance(value, int) and not isinstance(value, bool),
             f"{name}: expected integer")
    low, high = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    _require(low <= value <= high, f"{name}: does not fit signed {bits}-bit")
    return value & ((1 << bits) - 1)


def _signed(raw, bits):
    sign = 1 << (bits - 1)
    return raw - (1 << bits) if raw & sign else raw


def _signed_value(value, bits, name):
    _require(isinstance(value, int) and not isinstance(value, bool),
             f"{name}: expected integer")
    low, high = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    _require(low <= value <= high,
             f"{name}: does not fit signed INT{bits}; runtime wrap is forbidden")
    return value


def _nonnegative_m32(value, name="multiplier"):
    _signed_value(value, 32, name)
    _require(value >= 0, f"{name}: must be nonnegative")
    return value


def _shift63(value, name="shift"):
    _require(isinstance(value, int) and not isinstance(value, bool)
             and RNE_SHIFT_MIN <= value <= RNE_SHIFT_MAX,
             f"{name}: must be in {RNE_SHIFT_MIN}..{RNE_SHIFT_MAX}")
    return value


def signed_rne(numerator, shift):
    """Round signed INT64 numerator / 2**shift to nearest, ties to even."""
    _signed_value(numerator, NUMERATOR_BITS, "RNE numerator")
    shift = _shift63(shift)
    magnitude = abs(numerator)
    quotient = magnitude >> shift
    remainder = magnitude - (quotient << shift)
    increment = False
    if shift:
        half = 1 << (shift - 1)
        increment = remainder > half or (remainder == half and (quotient & 1) != 0)
    rounded_magnitude = quotient + int(increment)
    return -rounded_magnitude if numerator < 0 else rounded_magnitude


def saturate_a8(value):
    _require(isinstance(value, int) and not isinstance(value, bool),
             "A8 saturation input must be an integer")
    return min(A8_MAX, max(A8_MIN, value))


def _relu_then_saturate_a8(value, relu):
    _require(relu in (0, 1, False, True), "relu must be boolean")
    if relu and value < 0:
        value = 0
    return saturate_a8(value)


def ordinary_requantize(mac_sum, bias, multiplier, shift, relu=False):
    """CONV/PW/DW/FC output: bias, one signed RNE, optional ReLU, A8 sat."""
    _signed_value(mac_sum, ACCUMULATOR_BITS, "ordinary MAC sum")
    _signed_value(bias, 32, "AFFINE bias")
    multiplier = _nonnegative_m32(multiplier, "AFFINE multiplier")
    acc = _signed_value(mac_sum + bias, ACCUMULATOR_BITS,
                        "ordinary biased accumulator")
    numerator = _signed_value(acc * multiplier, NUMERATOR_BITS,
                              "ordinary numerator")
    return _relu_then_saturate_a8(signed_rne(numerator, shift), relu)


def ssn_group_index(h, hout):
    for name, value in (("h", h), ("hout", hout)):
        _require(isinstance(value, int) and not isinstance(value, bool),
                 f"{name}: expected integer")
    _require(hout > 0 and 0 <= h < hout, "SSN h coordinate outside output height")
    return min((h * SSN_GROUP_COUNT) // hout, SSN_GROUP_COUNT - 1)


def ssn_requantize(mac_sum, multiplier, offset_prime, shift, relu=False):
    """SSN output; MAC has no bias because it is compiler-folded into offset'."""
    acc = _signed_value(mac_sum, ACCUMULATOR_BITS, "SSN MAC accumulator")
    _signed_value(multiplier, 32, "SSN multiplier")
    _signed_value(offset_prime, NUMERATOR_BITS, "SSN offset_prime")
    numerator = _signed_value(acc * multiplier + offset_prime, NUMERATOR_BITS,
                              "SSN numerator")
    return _relu_then_saturate_a8(signed_rne(numerator, shift), relu)


def resadd_common_numerator(inputs, multipliers, shifts):
    inputs, multipliers, shifts = list(inputs), list(multipliers), list(shifts)
    _require(len(inputs) in (2, 3), "RESADD requires two or three branches")
    _require(len(multipliers) == len(inputs) and len(shifts) == len(inputs),
             "RESADD branch parameter counts differ")
    for index, value in enumerate(inputs):
        _require(isinstance(value, int) and not isinstance(value, bool)
                 and A8_MIN <= value <= A8_MAX,
                 f"RESADD input[{index}] must be signed A8")
    for index, multiplier in enumerate(multipliers):
        _nonnegative_m32(multiplier, f"RESADD multiplier[{index}]")
    normalized_shifts = [_shift63(shift, f"RESADD shift[{index}]")
                         for index, shift in enumerate(shifts)]
    common_shift = max(normalized_shifts)
    numerator = sum(value * multiplier << (common_shift - shift)
                    for value, multiplier, shift
                    in zip(inputs, multipliers, normalized_shifts))
    _signed_value(numerator, NUMERATOR_BITS, "RESADD aligned numerator")
    return common_shift, numerator


def resadd_requantize(inputs, multipliers, shifts, relu=False):
    common_shift, numerator = resadd_common_numerator(inputs, multipliers, shifts)
    return _relu_then_saturate_a8(signed_rne(numerator, common_shift), relu)


def pool_requantize(pool_sum, multiplier, shift, divisor, relu=False):
    """Pool SCALE; divisor is audit metadata and is not applied at runtime."""
    acc = _signed_value(pool_sum, ACCUMULATOR_BITS, "pool sum")
    multiplier = _nonnegative_m32(multiplier, "pool multiplier")
    _require(isinstance(divisor, int) and not isinstance(divisor, bool)
             and 1 <= divisor <= 255,
             "pool divisor audit field must be in 1..255")
    numerator = _signed_value(acc * multiplier, NUMERATOR_BITS, "pool numerator")
    return _relu_then_saturate_a8(signed_rne(numerator, shift), relu)


def lut_address_a8(pre_lut_a8):
    _require(isinstance(pre_lut_a8, int) and not isinstance(pre_lut_a8, bool)
             and A8_MIN <= pre_lut_a8 <= A8_MAX,
             "pre-LUT value must be signed A8")
    return pre_lut_a8 + LUT_ADDRESS_BIAS


def lut_lookup_a8(pre_lut_a8, lut):
    address = lut_address_a8(pre_lut_a8)
    if isinstance(lut, (bytes, bytearray, memoryview)):
        raw = bytes(lut)
        _require(len(raw) == LUT_ENTRY_COUNT, "LUT must contain exactly 256 A8 entries")
        return _signed(raw[address], 8)
    values = list(lut)
    _require(len(values) == LUT_ENTRY_COUNT, "LUT must contain exactly 256 A8 entries")
    result = values[address]
    _require(isinstance(result, int) and not isinstance(result, bool)
             and A8_MIN <= result <= A8_MAX,
             "LUT output must be signed A8")
    return result


def temporal_lut_output(mac_sum, bias, multiplier, shift, lut):
    """Saturate ordinary output at the A8 micro-boundary, then direct LUT."""
    pre_lut = ordinary_requantize(mac_sum, bias, multiplier, shift, relu=False)
    return lut_lookup_a8(pre_lut, lut)


def copy_a8(value):
    _require(isinstance(value, int) and not isinstance(value, bool)
             and A8_MIN <= value <= A8_MAX,
             "COPY input must be signed A8")
    return value


def _enum_value(enum_name, value, field_name):
    table = ENUMS[enum_name]
    if isinstance(value, str):
        _require(value in table, f"{field_name}: unknown {enum_name} name {value!r}")
        value = table[value]
    _uint(value, ENUM_WIDTHS[enum_name], field_name)
    _require(value in table.values(), f"{field_name}: unknown {enum_name} code {value}")
    illegal = {code for name, code in table.items() if name == "ILLEGAL"}
    _require(value not in illegal, f"{field_name}: illegal reserved enum code {value}")
    return value


def crc32_iso_hdlc(data):
    """Return CRC-32/ISO-HDLC (the same check value as Ethernet/zlib CRC32)."""
    return binascii.crc32(bytes(data)) & 0xFFFFFFFF


def sha256_prefix128(data):
    """Return SHA-256 digest bytes 0..15 without integer/word reversal."""
    return hashlib.sha256(bytes(data)).digest()[:16]


def canonical_json_bytes(value):
    """Serialize the exact ABI-2 canonical UTF-8 JSON form plus one LF."""
    try:
        text = json.dumps(value, ensure_ascii=False, sort_keys=True,
                          separators=(",", ":"), allow_nan=False)
    except (TypeError, ValueError) as exc:
        raise AbiError(f"manifest is not canonical-JSON encodable: {exc}") from exc
    return text.encode("utf-8") + b"\n"


def validate_manifest_bytes(raw):
    """Parse canonical manifest bytes and reject whitespace/CRLF drift."""
    raw = bytes(raw)
    _require(raw.endswith(b"\n") and not raw.endswith(b"\n\n"),
             "manifest must end in exactly one LF")
    _require(b"\r" not in raw, "manifest must not contain carriage returns")
    try:
        value = json.loads(raw[:-1].decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise AbiError(f"manifest is not valid canonical UTF-8 JSON: {exc}") from exc
    _require(isinstance(value, dict), "canonical manifest root must be an object")
    _require(canonical_json_bytes(value) == raw,
             "manifest bytes are not canonical sorted compact JSON")
    return value


def manifest_hash128(raw):
    validate_manifest_bytes(raw)
    return sha256_prefix128(raw)


def _put_uint(raw, offset, count, value, name):
    value = _uint(value, count * 8, name)
    raw[offset:offset + count] = value.to_bytes(count, "little")


def _get_uint(raw, offset, count):
    return int.from_bytes(raw[offset:offset + count], "little")


def validate_image_capabilities(image_abi_minor, flags, *, has_causal_w=None):
    """Fail closed before loading: causal descriptors require ABI 2.1."""
    _require(image_abi_minor in (IMAGE_ABI_LEGACY_MINOR, IMAGE_ABI_MINOR),
             "image header: incompatible image_abi_minor")
    causal_required = bool(flags & IMAGE_FLAG_CAUSAL_W_REQUIRED)
    _require(causal_required == (image_abi_minor == IMAGE_ABI_MINOR),
             "image header: causal_w capability requires ABI 2.1 and its flag")
    if has_causal_w is not None:
        _require(causal_required == bool(has_causal_w),
                 "image causal_w capability does not match descriptor program")


def pack_image_header(*, model_id, program_id, descriptor_count, section_count,
                      total_bytes, manifest_hash128, flags=0,
                      image_abi_minor=IMAGE_ABI_LEGACY_MINOR):
    validate_image_capabilities(image_abi_minor, flags)
    values = {
        "model_id": model_id,
        "program_id": program_id,
        "descriptor_count": descriptor_count,
        "section_count": section_count,
        "total_bytes": total_bytes,
        "manifest_hash128": bytes(manifest_hash128),
        "flags": flags,
        "image_abi_minor": image_abi_minor,
    }
    raw = bytearray(IMAGE_HEADER_BYTES)
    for field in IMAGE_HEADER_FIELDS:
        name, offset, count = field["name"], field["offset"], field["bytes"]
        if "constant_hex" in field:
            value = bytes.fromhex(field["constant_hex"])
            _require(len(value) == count, f"{name}: bad schema constant length")
            raw[offset:offset + count] = value
        elif "constant" in field:
            _put_uint(raw, offset, count, field["constant"], name)
        elif name == "header_crc32":
            continue
        elif field["kind"] == "bytes":
            value = values[name]
            _require(len(value) == count, f"{name}: expected {count} bytes")
            raw[offset:offset + count] = value
        else:
            value = values[name]
            if "minimum" in field:
                _require(value >= field["minimum"], f"{name}: below minimum")
            if "maximum" in field:
                _require(value <= field["maximum"], f"{name}: above maximum")
            if "allowed_mask" in field:
                _require((value & ~field["allowed_mask"]) == 0,
                         f"{name}: reserved flag bit set")
            if "allowed_values" in field:
                _require(value in field["allowed_values"],
                         f"{name}: incompatible value")
            _put_uint(raw, offset, count, value, name)
    crc = crc32_iso_hdlc(raw[HEADER_CRC_COVERAGE_START:HEADER_CRC_COVERAGE_END])
    _put_uint(raw, IMAGE_HEADER_OFFSETS["header_crc32"], 4, crc, "header_crc32")
    return bytes(raw)


def unpack_image_header(raw):
    raw = bytes(raw)
    _require(len(raw) == IMAGE_HEADER_BYTES,
             f"image header: expected {IMAGE_HEADER_BYTES} bytes")
    result = {}
    for field in IMAGE_HEADER_FIELDS:
        name, offset, count = field["name"], field["offset"], field["bytes"]
        value = (raw[offset:offset + count] if field["kind"] == "bytes"
                 else _get_uint(raw, offset, count))
        if "constant_hex" in field:
            _require(value == bytes.fromhex(field["constant_hex"]),
                     f"image header: bad {name}")
        elif "constant" in field:
            _require(value == field["constant"], f"image header: incompatible {name}")
        elif "allowed_mask" in field:
            _require((value & ~field["allowed_mask"]) == 0,
                     f"image header: {name} has reserved bits")
        elif "allowed_values" in field:
            _require(value in field["allowed_values"],
                     f"image header: incompatible {name}")
        result[name] = value
    validate_image_capabilities(result["image_abi_minor"], result["flags"])
    actual_crc = result["header_crc32"]
    expected_crc = crc32_iso_hdlc(
        raw[HEADER_CRC_COVERAGE_START:HEADER_CRC_COVERAGE_END])
    _require(actual_crc == expected_crc,
             f"image header: CRC mismatch 0x{actual_crc:08x} != 0x{expected_crc:08x}")
    _require(1 <= result["descriptor_count"] <= DESC_COUNT_MAX,
             "image header: invalid descriptor count")
    _require(result["section_count"] >= 1, "image header: empty section table")
    _require(result["total_bytes"] >= IMAGE_HEADER_BYTES,
             "image header: total_bytes is too small")
    return result


def pack_section_entry(*, section_type, offset, length, alignment,
                       sha256_prefix128, flags=0):
    section_type = _enum_value("section_type", section_type, "section_type")
    _require(flags == 0, "section flags are reserved in ABI 2.0")
    _require(length > 0, "section length must be nonzero")
    _require(alignment > 0 and (alignment & (alignment - 1)) == 0,
             "section alignment must be a power of two")
    _require(offset % alignment == 0, "section offset is misaligned")
    digest = bytes(sha256_prefix128)
    _require(len(digest) == 16, "section SHA-256 prefix must be 16 bytes")
    raw = bytearray(SECTION_ENTRY_BYTES)
    _put_uint(raw, 0, 2, section_type, "section_type")
    _put_uint(raw, 2, 2, flags, "flags")
    _put_uint(raw, 4, 4, offset, "offset")
    _put_uint(raw, 8, 4, length, "length")
    _put_uint(raw, 12, 4, alignment, "alignment")
    raw[16:32] = digest
    return bytes(raw)


def unpack_section_entry(raw):
    raw = bytes(raw)
    _require(len(raw) == SECTION_ENTRY_BYTES,
             f"section entry: expected {SECTION_ENTRY_BYTES} bytes")
    result = {
        "section_type": _get_uint(raw, 0, 2),
        "flags": _get_uint(raw, 2, 2),
        "offset": _get_uint(raw, 4, 4),
        "length": _get_uint(raw, 8, 4),
        "alignment": _get_uint(raw, 12, 4),
        "sha256_prefix128": raw[16:32],
    }
    _enum_value("section_type", result["section_type"], "section_type")
    _require(result["flags"] == 0, "section flags are reserved in ABI 2.0")
    _require(result["length"] > 0, "section length must be nonzero")
    alignment = result["alignment"]
    _require(alignment > 0 and (alignment & (alignment - 1)) == 0,
             "section alignment must be a power of two")
    _require(result["offset"] % alignment == 0, "section offset is misaligned")
    return result


def validate_image_layout(header, sections):
    """Validate table size, required sections, range, alignment and overlap."""
    _require(header["section_count"] == len(sections),
             "section_count does not match section table")
    table_end = IMAGE_HEADER_BYTES + len(sections) * SECTION_ENTRY_BYTES
    ranges = []
    seen = set()
    for entry in sections:
        code = _enum_value("section_type", entry["section_type"], "section_type")
        _require(code not in seen, "duplicate section type")
        seen.add(code)
        start, end = entry["offset"], entry["offset"] + entry["length"]
        _require(start >= table_end, "section overlaps image header/table")
        _require(end <= header["total_bytes"] and end >= start,
                 "section is outside total_bytes")
        _require(entry["alignment"] > 0
                 and (entry["alignment"] & (entry["alignment"] - 1)) == 0
                 and start % entry["alignment"] == 0,
                 "section has invalid alignment")
        if code in SECTION_EXACT_BYTES:
            _require(entry["length"] == SECTION_EXACT_BYTES[code],
                     "full-capacity section has an incompatible length")
        if code == SECTION_TYPES["DESCRIPTOR"]:
            _require(entry["length"] == header["descriptor_count"] * DESCRIPTOR_BYTES,
                     "descriptor section length does not match descriptor_count")
        ranges.append((start, end, code))
    ranges.sort()
    for previous, current in zip(ranges, ranges[1:]):
        _require(previous[1] <= current[0], "section payloads overlap")
    required = {
        SECTION_TYPES["DESCRIPTOR"],
        SECTION_TYPES["WEIGHT_BANK0"], SECTION_TYPES["WEIGHT_BANK1"],
        SECTION_TYPES["WEIGHT_BANK2"], SECTION_TYPES["WEIGHT_BANK3"],
        SECTION_TYPES["PARAMETER_BANK0"], SECTION_TYPES["PARAMETER_BANK1"],
        SECTION_TYPES["PARAMETER_BANK2"], SECTION_TYPES["PARAMETER_BANK3"],
        SECTION_TYPES["LUT_BACKING"], SECTION_TYPES["MODEL_METADATA"],
    }
    _require(required <= seen, "required ABI-2 section is missing")


def _normalize_used_lengths(value):
    _require(isinstance(value, dict),
             "section_used_bytes must be an object/map")
    reverse = {code: name for name, code in SECTION_TYPES.items()}
    normalized = {}
    for key, used in value.items():
        if isinstance(key, str) and key in SECTION_TYPES:
            code = SECTION_TYPES[key]
        elif isinstance(key, int) and key in reverse:
            code = key
        elif isinstance(key, str):
            try:
                code = int(key, 0)
            except ValueError as exc:
                raise AbiError(f"unknown section_used_bytes key {key!r}") from exc
            _require(code in reverse, f"unknown section type code {code}")
        else:
            raise AbiError(f"invalid section_used_bytes key {key!r}")
        _require(isinstance(used, int) and not isinstance(used, bool) and used >= 0,
                 f"{reverse[code]} used length must be a nonnegative integer")
        _require(code not in normalized, f"duplicate used length for {reverse[code]}")
        normalized[code] = used
    return normalized


def validate_image(image_bytes, *, manifest_bytes, used_lengths=None):
    """Validate a complete ABI-2 image before any loader side effect.

    The canonical manifest must contain ``section_used_bytes``.  An explicit
    ``used_lengths`` argument is only an assertion and must normalize to the
    exact same map; it cannot override the hash-bound manifest contract.
    """
    image = bytes(image_bytes)
    manifest_raw = bytes(manifest_bytes)
    manifest = validate_manifest_bytes(manifest_raw)
    _require("section_used_bytes" in manifest,
             "manifest lacks section_used_bytes for zero-tail validation")
    manifest_used = _normalize_used_lengths(manifest["section_used_bytes"])
    if used_lengths is not None:
        asserted_used = _normalize_used_lengths(used_lengths)
        _require(asserted_used == manifest_used,
                 "explicit used_lengths differs from hash-bound manifest")
    used_by_code = manifest_used

    _require(len(image) >= IMAGE_HEADER_BYTES, "image is shorter than its header")
    header = unpack_image_header(image[:IMAGE_HEADER_BYTES])
    _require(len(image) == header["total_bytes"],
             "image byte length differs from header total_bytes")
    _require(header["manifest_hash128"] == sha256_prefix128(manifest_raw),
             "image manifest_hash128 does not match exact canonical manifest bytes")

    table_end = IMAGE_HEADER_BYTES + header["section_count"] * SECTION_ENTRY_BYTES
    _require(table_end <= len(image), "section table extends beyond image")
    sections = []
    for index in range(header["section_count"]):
        start = IMAGE_HEADER_BYTES + index * SECTION_ENTRY_BYTES
        sections.append(unpack_section_entry(image[start:start + SECTION_ENTRY_BYTES]))
    validate_image_layout(header, sections)

    reverse = {code: name for name, code in SECTION_TYPES.items()}
    weight_codes = {
        SECTION_TYPES["WEIGHT_BANK0"], SECTION_TYPES["WEIGHT_BANK1"],
        SECTION_TYPES["WEIGHT_BANK2"], SECTION_TYPES["WEIGHT_BANK3"],
    }
    parameter_codes = {
        SECTION_TYPES["PARAMETER_BANK0"], SECTION_TYPES["PARAMETER_BANK1"],
        SECTION_TYPES["PARAMETER_BANK2"], SECTION_TYPES["PARAMETER_BANK3"],
    }
    payload_by_code = {}
    for entry in sections:
        code = entry["section_type"]
        start, end = entry["offset"], entry["offset"] + entry["length"]
        payload = image[start:end]
        payload_by_code[code] = payload
        _require(sha256_prefix128(payload) == entry["sha256_prefix128"],
                 f"{reverse[code]} section SHA-256 prefix mismatch")
        if code in SECTION_EXACT_BYTES:
            _require(code in used_by_code,
                     f"missing used length for full-capacity {reverse[code]}")
            used = used_by_code[code]
            _require(used <= len(payload),
                     f"{reverse[code]} used length exceeds section")
            alignment = (WEIGHT_USED_ALIGNMENT if code in weight_codes else
                         PARAMETER_USED_ALIGNMENT if code in parameter_codes else
                         LUT_USED_ALIGNMENT)
            _require(used % alignment == 0,
                     f"{reverse[code]} used length violates {alignment}-byte alignment")
            _require(not any(payload[used:]),
                     f"{reverse[code]} unused full-capacity tail is not zero")
            if code in weight_codes:
                _require(0x80 not in payload[:used],
                         f"{reverse[code]} contains forbidden signed W8 value -128")
    _require(set(used_by_code) <= set(payload_by_code),
             "manifest section_used_bytes names a section absent from image")

    descriptor_payload = payload_by_code[SECTION_TYPES["DESCRIPTOR"]]
    descriptors = []
    for index in range(header["descriptor_count"]):
        offset = index * DESCRIPTOR_BYTES
        desc = unpack_descriptor(descriptor_payload[offset:offset + DESCRIPTOR_BYTES])
        _require(bool(desc["last"]) == (index == header["descriptor_count"] - 1),
                 f"descriptor[{index}] last must be set only on final descriptor")
        descriptors.append(desc)
    validate_image_capabilities(
        header["image_abi_minor"], header["flags"],
        has_causal_w=any(desc["causal_w"] for desc in descriptors))

    parameter_payloads = [
        payload_by_code[SECTION_TYPES[f"PARAMETER_BANK{bank}"]]
        for bank in range(4)
    ]
    parameter_records = []
    for record_index in range(PARAMETER_RECORD_COUNT):
        bank, row = parameter_physical_location(record_index)
        offset = row * PARAMETER_RECORD_BYTES
        parameter_records.append(
            parameter_payloads[bank][offset:offset + PARAMETER_RECORD_BYTES])

    programs = []
    weight_section_codes = [SECTION_TYPES[f"WEIGHT_BANK{bank}"] for bank in range(4)]
    parameter_section_codes = [SECTION_TYPES[f"PARAMETER_BANK{bank}"] for bank in range(4)]
    lut_used = used_by_code[SECTION_TYPES["LUT_BACKING"]]
    for index, desc in enumerate(descriptors):
        try:
            program = validate_parameter_program(desc, parameter_records)
        except AbiError as exc:
            raise AbiError(f"descriptor[{index}] parameter program: {exc}") from exc
        for record_index in range(program["header_index"], program["end_index"]):
            bank, row = parameter_physical_location(record_index)
            required_end = (row + 1) * PARAMETER_RECORD_BYTES
            _require(required_end <= used_by_code[parameter_section_codes[bank]],
                     f"descriptor[{index}] parameter record exceeds bank used-prefix")
        for record in program["body"]:
            if record["ptype"] == "LUT_META":
                lut_end = record["lut_base_byte"] + record["lut_bytes"]
                _require(lut_end <= lut_used,
                         f"descriptor[{index}] LUT_META range exceeds LUT used-prefix")
        weight_base, weight_end, weight_count = descriptor_weight_span(desc)
        if weight_count:
            for address in range(weight_base, weight_end):
                row, bank, byte = weight_physical_location(address)
                physical_end = row * 4 + byte + 1
                _require(physical_end <= used_by_code[weight_section_codes[bank]],
                         f"descriptor[{index}] weight span exceeds bank used-prefix")
        programs.append(program)
    return {"header": header, "sections": sections, "manifest": manifest,
            "used_lengths": used_by_code, "descriptors": descriptors,
            "parameter_programs": programs}


def _descriptor_value(field, values):
    name = field["name"]
    if field["kind"] == "reserved":
        value = values.get(name, 0)
        _require(value == 0, f"{name}: reserved field must be zero")
        return 0
    _require(name in values or "default" in field, f"descriptor: missing {name}")
    value = values.get(name, field.get("default"))
    if field["kind"] == "bool":
        _require(type(value) in (int, bool) and value in (0, 1),
                 f"{name}: expected boolean")
        value = int(value)
    elif "enum" in field:
        value = _enum_value(field["enum"], value, name)
    else:
        value = _uint(value, field["width"], name)
    if "minimum" in field:
        _require(value >= field["minimum"], f"{name}: below minimum")
    if "maximum" in field:
        _require(value <= field["maximum"], f"{name}: above maximum")
    if "required_value" in field:
        _require(value == field["required_value"], f"{name}: incompatible with ABI 2")
    return value


def validate_descriptor_geometry(values):
    """Mirror production decoder flag/shape/opcode geometry rejection."""
    get = lambda name: _descriptor_value(DESCRIPTOR_FIELD_BY_NAME[name], values)
    opcode = get("opcode")
    opcode_name = next(name for name, code in OPCODES.items() if code == opcode)
    engine = get("engine")
    pad = get("pad_mode")
    causal_w = bool(get("causal_w"))
    kh, kw = KERNEL_SIZE_BY_CODE[get("kernel_h_code")], KERNEL_SIZE_BY_CODE[get("kernel_w_code")]
    dilation_log2 = get("dilation_log2")
    stride_h_2, stride_w_2 = bool(get("stride_h_2")), bool(get("stride_w_2"))
    cin, cout = get("cin"), get("cout")
    hin, hout, width = get("hin"), get("hout"), get("width")
    src_sel, aux_sel = get("src_sel"), get("aux_sel")
    _require(opcode_name == "RESADD" or aux_sel == BUFFERS["ACT_SRC"],
             "descriptor: non-RESADD aux_sel must be ACT_SRC")
    if opcode_name == "RESADD":
        _require(aux_sel in (BUFFERS["F1_P0"], BUFFERS["F1_P1"]),
                 "descriptor: RESADD branch0 aux_sel must be F1_P0 or F1_P1")
    if pad == PADS["VALID_H_SAME_W"]:
        _require(engine == ENGINES["NFU"] and opcode_name in ("CONV2D", "DWCONV"),
                 "descriptor: VALID_H_SAME_W is NFU CONV2D/DWCONV-only")
    if causal_w:
        _require(opcode_name in ("CONV2D", "DWCONV") and kw in (3, 5)
                 and not stride_w_2
                 and pad in (PADS["SAME_ZERO"], PADS["VALID_H_SAME_W"]),
                 "descriptor: causal_w requires temporal K3/K5 CONV2D/DWCONV with SAME_W and stride W1")
    if opcode_name == "NOP":
        _require(not any(bool(get(name)) for name in (
            "last", "swap_on_done", "has_shortcut", "fuse_bias", "fuse_bn",
            "fuse_ssn", "fuse_relu", "fuse_silu")),
            "descriptor: NOP carries illegal control/fuse flags")
    if opcode_name == "COPY":
        _require(not any(bool(get(name)) for name in (
            "fuse_bias", "fuse_bn", "fuse_ssn", "fuse_relu", "fuse_silu")),
            "descriptor: COPY arithmetic fuse flags must all be zero")

    dilation = 1 << dilation_log2
    effective_h = dilation * (kh - 1) + 1
    effective_w = dilation * (kw - 1) + 1
    pad_h = (effective_h - 1) // 2 if pad == PADS["SAME_ZERO"] else 0
    pad_w_before = ((effective_w - 1) if causal_w else
                    (effective_w - 1) // 2
                    if pad in (PADS["SAME_ZERO"], PADS["VALID_H_SAME_W"]) else 0)
    pad_w_after = 0 if causal_w else pad_w_before

    def conv_out(size, effective, padding, stride2):
        numerator = size + 2 * padding - effective
        return 0 if numerator < 0 else numerator // (2 if stride2 else 1) + 1

    calc_h = conv_out(hin, effective_h, pad_h, stride_h_2)
    numerator_w = width + pad_w_before + pad_w_after - effective_w
    calc_w = 0 if numerator_w < 0 else numerator_w // (2 if stride_w_2 else 1) + 1
    canonical_scalar = (kh == 1 and kw == 1 and dilation_log2 == 0
                        and pad == PADS["VALID"]
                        and not stride_h_2 and not stride_w_2)
    if opcode_name == "NOP":
        geometry_ok = canonical_scalar
    elif opcode_name == "CONV2D":
        geometry_ok = not stride_w_2 and calc_h == hout and calc_w == width
    elif opcode_name == "PWCONV":
        geometry_ok = canonical_scalar and hin == hout
    elif opcode_name == "DWCONV":
        geometry_ok = (cin == cout and not stride_w_2
                       and calc_h == hout and calc_w == width)
    elif opcode_name == "AVGPOOL_H":
        geometry_ok = (canonical_scalar and hout == 1 and cin == cout
                       and src_sel in (BUFFERS["ACT_SRC"], BUFFERS["ACT_DST"]))
    elif opcode_name == "GAP_W":
        geometry_ok = canonical_scalar and hin == 1 and hout == 1 and cin == cout
    elif opcode_name == "RESADD":
        geometry_ok = (canonical_scalar and hin == hout and cin == cout
                       and src_sel in (BUFFERS["ACT_SRC"], BUFFERS["ACT_DST"]))
    elif opcode_name == "COPY":
        geometry_ok = canonical_scalar and hin == hout and cin == cout
    elif opcode_name == "FC":
        geometry_ok = canonical_scalar and hin == 1 and hout == 1 and width == 1
    else:
        geometry_ok = False
    _require(geometry_ok,
             f"descriptor: {opcode_name} geometry is incompatible with production decoder")

    if opcode_name in ("CONV2D", "PWCONV", "DWCONV", "RESADD", "COPY"):
        output_count = width * hout * cout
    elif opcode_name == "AVGPOOL_H":
        output_count = width * cout
    elif opcode_name in ("GAP_W", "FC"):
        output_count = cout
    else:
        output_count = 0
    _require(output_count <= 0x1FFFF,
             "descriptor: expected output count exceeds 17 bits")


def descriptor_a8_footprints(values):
    """Return/check per-bank A8 entry ranges used by one descriptor."""
    opcode = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["opcode"], values)
    opcode_name = next(name for name, code in OPCODES.items() if code == opcode)
    src_sel = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["src_sel"], values)
    dst_sel = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["dst_sel"], values)
    aux_sel = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["aux_sel"], values)
    cin = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["cin"], values)
    cout = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["cout"], values)
    hin = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["hin"], values)
    hout = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["hout"], values)
    width = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["width"], values)
    src_base = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["src_base"], values)
    dst_base = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["dst_base"], values)
    source_is_f1 = src_sel in (BUFFERS["F1_P0"], BUFFERS["F1_P1"])
    destination_is_f1 = dst_sel in (BUFFERS["F1_P0"], BUFFERS["F1_P1"])
    if source_is_f1:
        _require(hin == 1, "descriptor: F1 source requires hin=1")
    if destination_is_f1:
        _require(hout == 1, "descriptor: F1 destination requires hout=1")
    cin_groups, cout_groups = (cin + 3) // 4, (cout + 3) // 4
    source_positions = width if source_is_f1 else width * hin
    if opcode_name in ("GAP_W", "FC"):
        destination_positions = 1
    elif opcode_name == "AVGPOOL_H" or destination_is_f1:
        destination_positions = width
    else:
        destination_positions = width * hout
    result = {
        "src": (src_sel, src_base, src_base + source_positions * cin_groups),
        "dst": (dst_sel, dst_base, dst_base + destination_positions * cout_groups),
    }
    if opcode_name == "RESADD":
        # ABI 2.0 has no independent aux base; RESADD aux shares src_base and
        # is a W-by-C/4 F1-like branch, matching the sequencer/AGU contract.
        result["aux"] = (aux_sel, src_base, src_base + width * cout_groups)
    if opcode_name != "NOP":
        for role, (selector, _start, end) in result.items():
            _require(end <= A8_BUFFER_CAPACITY[selector],
                     f"descriptor: {role} per-bank A8 footprint exceeds buffer capacity")
    return result


def descriptor_weight_span(values):
    """Return/check the logical dense byte span [base,end) for one op."""
    opcode = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["opcode"], values)
    opcode_name = next(name for name, code in OPCODES.items() if code == opcode)
    base = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["weight_base"], values)
    cin = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["cin"], values)
    cout = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["cout"], values)
    kh_code = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["kernel_h_code"], values)
    kw_code = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["kernel_w_code"], values)
    kh, kw = KERNEL_SIZE_BY_CODE[kh_code], KERNEL_SIZE_BY_CODE[kw_code]
    if opcode_name == "CONV2D":
        count = cout * cin * kh * kw
    elif opcode_name in ("PWCONV", "FC"):
        count = cout * cin
    elif opcode_name == "DWCONV":
        _require(cin == cout, "descriptor: DWCONV requires cin==cout")
        count = cin * kh * kw
    else:
        count = 0
    end = base + count
    _require(end <= WEIGHT_BYTES,
             "descriptor: logical dense weight span exceeds 8192-byte image")
    return base, end, count


def validate_descriptor_values(values):
    opcode = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["opcode"], values)
    engine = _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["engine"], values)
    opcode_name = next(name for name, code in OPCODES.items() if code == opcode)
    engine_name = next(name for name, code in ENGINES.items() if code == engine)
    _require(engine_name in ENGINE_OPCODE_COMPATIBILITY[opcode_name],
             f"descriptor: illegal {opcode_name}/{engine_name} pairing")
    weighted_affine_ops = ("CONV2D", "PWCONV", "DWCONV", "FC")
    fuse_bias = bool(_descriptor_value(DESCRIPTOR_FIELD_BY_NAME["fuse_bias"], values))
    fuse_ssn = bool(_descriptor_value(DESCRIPTOR_FIELD_BY_NAME["fuse_ssn"], values))
    fuse_silu = bool(_descriptor_value(DESCRIPTOR_FIELD_BY_NAME["fuse_silu"], values))
    if fuse_silu:
        _require(opcode_name in weighted_affine_ops,
                 "descriptor: fuse_silu is weighted-affine-only")
        _require(not fuse_ssn,
                 "descriptor: fuse_silu and fuse_ssn are mutually exclusive")
    if fuse_bias:
        _require(opcode_name in weighted_affine_ops,
                 "descriptor: fuse_bias is weighted-affine-only")
        _require(not fuse_ssn,
                 "descriptor: fuse_bias must be zero when fuse_ssn is set")
    if bool(values["swap_on_done"]):
        _require(bool(values["phase_barrier"]),
                 "descriptor: swap_on_done requires phase_barrier")
    if bool(values["has_shortcut"]):
        _require(opcode_name == "RESADD",
                 "descriptor: has_shortcut is RESADD-only")
    _require(not (bool(values["fuse_relu"]) and bool(values["fuse_silu"])),
             "descriptor: ReLU and SiLU are mutually exclusive")
    if fuse_ssn:
        _require(opcode_name == "DWCONV",
                 "descriptor: ABI 2.0 permits fuse_ssn only on DWCONV")
    if opcode_name in WEIGHT_BASE_ALIGNMENT:
        weight_base = _descriptor_value(
            DESCRIPTOR_FIELD_BY_NAME["weight_base"], values)
        alignment = WEIGHT_BASE_ALIGNMENT[opcode_name]
        _require(weight_base % alignment == 0,
                 f"descriptor: {opcode_name} weight_base must be {alignment}-byte aligned")
    for field in DESCRIPTOR_FIELDS:
        _descriptor_value(field, values)
    validate_descriptor_geometry(values)
    descriptor_a8_footprints(values)
    descriptor_weight_span(values)
    validate_op_header_index(
        _descriptor_value(DESCRIPTOR_FIELD_BY_NAME["param_base"], values))


def pack_descriptor(values):
    """Pack one descriptor to 16 bus-order bytes (W0, W1, W2, W3)."""
    values = dict(values)
    validate_descriptor_values(values)
    words = [0, 0, 0, 0]
    for field in DESCRIPTOR_FIELDS:
        value = _descriptor_value(field, values)
        words[field["word"]] |= value << field["lsb"]
    return struct.pack("<4I", *words)


def unpack_descriptor(raw):
    raw = bytes(raw)
    _require(len(raw) == DESCRIPTOR_BYTES,
             f"descriptor: expected {DESCRIPTOR_BYTES} bytes")
    words = struct.unpack("<4I", raw)
    values = {}
    for field in DESCRIPTOR_FIELDS:
        value = (words[field["word"]] >> field["lsb"]) & ((1 << field["width"]) - 1)
        values[field["name"]] = value
    validate_descriptor_values(values)
    return values


def descriptor_text_hex(raw):
    words = struct.unpack("<4I", bytes(raw))
    return "".join(f"{word:08x}" for word in reversed(words))


def descriptor_from_text_hex(text):
    normalized = str(text).replace("_", "").strip().lower()
    _require(len(normalized) == 32, "descriptor text must contain 128 bits")
    try:
        value = int(normalized, 16)
    except ValueError as exc:
        raise AbiError("descriptor text is not hexadecimal") from exc
    words = [(value >> (32 * index)) & 0xFFFFFFFF for index in range(4)]
    raw = struct.pack("<4I", *words)
    unpack_descriptor(raw)
    return raw


def a8_spad_location(base, w, h, c, height, channels, buffer):
    """Return (bank, logical_entry, row, byte_select) for WHC/C4 packing."""
    for name, value in (("base", base), ("w", w), ("h", h), ("c", c),
                        ("height", height), ("channels", channels)):
        _require(isinstance(value, int) and value >= 0, f"{name}: expected nonnegative int")
    _require(height > 0 and channels > 0 and h < height and c < channels,
             "WHC coordinate outside tensor")
    buffer_code = _enum_value("buffer", buffer, "buffer")
    bank = c & 3
    logical_entry = base + (w * height + h) * ((channels + 3) // 4) + c // 4
    _require(logical_entry < A8_BUFFER_CAPACITY[buffer_code],
             "A8 logical entry exceeds selected SPAD buffer capacity")
    return bank, logical_entry, logical_entry >> 2, logical_entry & 3


def weight_physical_location(byte_address):
    """Map the logical weight byte address to (row, bank, byte)."""
    _require(isinstance(byte_address, int) and not isinstance(byte_address, bool),
             "weight byte address must be an integer")
    _require(0 <= byte_address < WEIGHT_BYTES,
             "weight byte address outside logical weight image")
    return byte_address >> 4, (byte_address >> 2) & 3, byte_address & 3


def _pack_signed_weight_values(source, expected_count, name):
    try:
        values = list(source)
    except TypeError as exc:
        raise AbiError(f"{name}: source must be an iterable of signed W8 integers") from exc
    _require(len(values) == expected_count,
             f"{name}: source element count differs from declared shape")
    packed = bytearray(expected_count)
    for index, value in enumerate(values):
        _require(isinstance(value, int) and not isinstance(value, bool),
                 f"{name}[{index}]: expected signed integer")
        _require(-127 <= value <= 127,
                 f"{name}[{index}]: expected W8 value in -127..127")
        packed[index] = value & 0xFF
    return packed


def pack_weight_oihw(source, cout, cin, kernel_h, kernel_w):
    """Transpose signed dense OIHW values to logical target OHWI bytes."""
    for name, value in (("cout", cout), ("cin", cin),
                        ("kernel_h", kernel_h), ("kernel_w", kernel_w)):
        _require(isinstance(value, int) and not isinstance(value, bool) and value > 0,
                 f"{name}: expected positive integer")
    count = cout * cin * kernel_h * kernel_w
    source_values = _pack_signed_weight_values(source, count, "dense OIHW weight")
    target = bytearray()
    for oc in range(cout):
        for tap_h in range(kernel_h):
            for tap_w in range(kernel_w):
                for ic in range(cin):
                    source_index = (((oc * cin + ic) * kernel_h + tap_h)
                                    * kernel_w + tap_w)
                    target.append(source_values[source_index])
    return bytes(target)


def pack_weight_depthwise_c1hw(source, channels, kernel_h, kernel_w):
    """Transpose signed depthwise [channel][1][kh][kw] values to HWC bytes."""
    for name, value in (("channels", channels),
                        ("kernel_h", kernel_h), ("kernel_w", kernel_w)):
        _require(isinstance(value, int) and not isinstance(value, bool) and value > 0,
                 f"{name}: expected positive integer")
    count = channels * kernel_h * kernel_w
    source_values = _pack_signed_weight_values(source, count, "depthwise C1HW weight")
    target = bytearray()
    for tap_h in range(kernel_h):
        for tap_w in range(kernel_w):
            for channel in range(channels):
                source_index = ((channel * kernel_h + tap_h) * kernel_w + tap_w)
                target.append(source_values[source_index])
    return bytes(target)


def validate_weight_base(byte_address, opcode):
    opcode_code = _enum_value("opcode", opcode, "opcode")
    opcode_name = next(name for name, code in OPCODES.items() if code == opcode_code)
    _require(opcode_name in WEIGHT_BASE_ALIGNMENT,
             f"{opcode_name} does not consume a weight_base")
    weight_physical_location(byte_address)
    alignment = WEIGHT_BASE_ALIGNMENT[opcode_name]
    _require(byte_address % alignment == 0,
             f"{opcode_name} weight_base must be {alignment}-byte aligned")


def parameter_physical_location(record_index):
    """Map a global 128-bit parameter-record index to physical (bank, row)."""
    _uint(record_index, 11, "record_index")
    _require(record_index < PARAMETER_RECORD_COUNT, "record_index outside parameter SRAM")
    return record_index & 3, record_index >> 2


def validate_op_header_index(record_index, body_count=0):
    """Validate OP_HEADER placement and its inclusive header/body range."""
    parameter_physical_location(record_index)
    _uint(body_count, 8, "body_count")
    _require((record_index & 3) == OP_HEADER_INDEX_MOD4,
             "OP_HEADER record index must be congruent to 3 modulo 4")
    _require(record_index + 1 + body_count <= PARAMETER_RECORD_COUNT,
             "OP_HEADER/body range exceeds parameter SRAM")


def ssn_cg_record_index(op_header_index, group, channel, channels):
    """Return the contiguous group-major [g][c] SSN_CG record index."""
    validate_op_header_index(op_header_index)
    for name, value in (("group", group), ("channel", channel), ("channels", channels)):
        _require(isinstance(value, int) and not isinstance(value, bool),
                 f"{name}: expected integer")
    _require(0 <= group < SSN_GROUP_COUNT
             and channels > 0 and 0 <= channel < channels,
             "invalid SSN [group][channel] coordinate")
    index = op_header_index + 1 + group * channels + channel
    _require(index < PARAMETER_RECORD_COUNT, "SSN body exceeds parameter SRAM")
    return index


def ssn_fold_offset(offset, bias, multiplier):
    """Compute offset'=offset+bias*multiplier and reject signed-INT64 overflow."""
    _sint(offset, 64, "SSN offset")
    _sint(bias, 32, "SSN folded bias")
    _sint(multiplier, 32, "SSN multiplier")
    result = offset + bias * multiplier
    _require(-(1 << 63) <= result <= (1 << 63) - 1,
             "SSN folded offset does not fit signed INT64")
    return result


def _parameter_layout(ptype):
    if isinstance(ptype, str):
        _require(ptype in PARAMETER_TYPES, f"unknown parameter type {ptype!r}")
        name = ptype
    else:
        _uint(ptype, 4, "ptype")
        matches = [name for name, code in PARAMETER_TYPES.items() if code == ptype]
        _require(len(matches) == 1, f"unknown parameter type code {ptype}")
        name = matches[0]
    return name, PARAMETER_LAYOUTS[name]


def pack_parameter_record(ptype, **values):
    name, layout = _parameter_layout(ptype)
    raw = PARAMETER_TYPES[name] << PARAMETER_TYPE_LSB
    raw |= PARAMETER_RECORD_VERSION << PARAMETER_VERSION_LSB
    for field in layout:
        field_name = field["name"]
        if "required" in field:
            value = values.pop(field_name, field["required"])
            _require(value == field["required"],
                     f"{name}.{field_name}: incompatible fixed value")
        else:
            _require(field_name in values, f"{name}: missing {field_name}")
            value = values.pop(field_name)
        if field["kind"] == "sint":
            bits = _sint(value, field["width"], f"{name}.{field_name}")
        else:
            bits = _uint(value, field["width"], f"{name}.{field_name}")
        if "minimum" in field:
            _require(value >= field["minimum"], f"{name}.{field_name}: below minimum")
        if "maximum" in field:
            _require(value <= field["maximum"], f"{name}.{field_name}: above maximum")
        if "multiple_of" in field:
            _require(value % field["multiple_of"] == 0,
                     f"{name}.{field_name}: violates alignment/multiple")
        raw |= bits << field["lsb"]
    _require(not values, f"{name}: unknown fields {sorted(values)}")
    return raw.to_bytes(PARAMETER_RECORD_BYTES, "little")


def unpack_parameter_record(record):
    record = bytes(record)
    _require(len(record) == PARAMETER_RECORD_BYTES,
             f"parameter record: expected {PARAMETER_RECORD_BYTES} bytes")
    raw = int.from_bytes(record, "little")
    ptype = (raw >> PARAMETER_TYPE_LSB) & 0xF
    pversion = (raw >> PARAMETER_VERSION_LSB) & 0xF
    _require(pversion == PARAMETER_RECORD_VERSION,
             f"parameter record: unsupported pversion {pversion}")
    name, layout = _parameter_layout(ptype)
    used_mask = (0xF << PARAMETER_TYPE_LSB) | (0xF << PARAMETER_VERSION_LSB)
    result = {"ptype": name, "pversion": pversion}
    for field in layout:
        mask = (1 << field["width"]) - 1
        value = (raw >> field["lsb"]) & mask
        used_mask |= mask << field["lsb"]
        if field["kind"] == "sint":
            value = _signed(value, field["width"])
        if "required" in field:
            _require(value == field["required"],
                     f"{name}.{field['name']}: incompatible fixed value")
        if "minimum" in field:
            _require(value >= field["minimum"], f"{name}.{field['name']}: below minimum")
        if "maximum" in field:
            _require(value <= field["maximum"], f"{name}.{field['name']}: above maximum")
        if "multiple_of" in field:
            _require(value % field["multiple_of"] == 0,
                     f"{name}.{field['name']}: violates alignment/multiple")
        result[field["name"]] = value
    _require((raw & ~used_mask) == 0,
             f"{name}: undefined payload bits must be zero")
    return result


def validate_parameter_program(descriptor, records):
    """Validate one descriptor's OP_HEADER and contiguous typed body.

    ``records`` is a global-record-indexed sequence; physical bank/row mapping
    remains ``bank=i%4,row=i//4``.  This function performs no SRAM writes.
    """
    if isinstance(descriptor, (bytes, bytearray, memoryview)):
        desc = unpack_descriptor(descriptor)
    else:
        desc = unpack_descriptor(pack_descriptor(descriptor))
    _require(hasattr(records, "__len__") and hasattr(records, "__getitem__"),
             "parameter records must be a global-indexed sequence")
    _require(len(records) <= PARAMETER_RECORD_COUNT,
             "parameter record sequence exceeds physical capacity")
    base = desc["param_base"]
    _require(base < len(records), "descriptor param_base is outside supplied records")
    header = unpack_parameter_record(records[base])
    _require(header["ptype"] == "OP_HEADER",
             "descriptor param_base does not point to OP_HEADER")
    body_count = header["body_count"]
    validate_op_header_index(base, body_count)
    end = base + 1 + body_count
    _require(end <= len(records), "OP_HEADER body exceeds supplied records")

    opcode_name = next(name for name, code in OPCODES.items()
                       if code == desc["opcode"])
    _require(header["output_channels"] == desc["cout"],
             "OP_HEADER output_channels differs from descriptor cout")
    if not desc["fuse_silu"]:
        _require(header["lut_id"] == 0,
                 "non-SiLU OP_HEADER lut_id must be zero")
    _require(not (desc["fuse_ssn"] and desc["fuse_silu"]),
             "SSN and SiLU parameter bodies cannot be combined in ABI 2.0")
    expected = []
    if desc["fuse_ssn"]:
        _require(header["group_count"] == SSN_GROUP_COUNT,
                 f"SSN OP_HEADER group_count must be exactly {SSN_GROUP_COUNT}")
        _require(header["branch_count_m1"] == 0,
                 "SSN OP_HEADER branch count must encode one branch")
        expected = ["SSN_CG"] * (desc["cout"] * header["group_count"])
    elif opcode_name in ("CONV2D", "PWCONV", "DWCONV", "FC"):
        _require(header["group_count"] == 0 and header["branch_count_m1"] == 0,
                 "affine OP_HEADER has incompatible group/branch count")
        expected = ["AFFINE_OC"] * desc["cout"]
        if desc["fuse_silu"]:
            expected.append("LUT_META")
    elif opcode_name in ("AVGPOOL_H", "GAP_W"):
        _require(header["group_count"] == 0 and header["branch_count_m1"] == 0,
                 "pool OP_HEADER has incompatible group/branch count")
        expected = ["SCALE"]
    elif opcode_name == "RESADD":
        branches = 2 + int(bool(desc["has_shortcut"]))
        _require(header["group_count"] == 0
                 and header["branch_count_m1"] + 1 == branches,
                 "RESADD branch count must equal 2+has_shortcut")
        expected = ["SCALE"] * branches
    elif opcode_name in ("NOP", "COPY"):
        _require(header["group_count"] == 0 and header["branch_count_m1"] == 0,
                 f"{opcode_name} OP_HEADER has incompatible group/branch count")
    else:
        raise AbiError(f"no ABI-2 parameter-body rule for {opcode_name}")
    _require(body_count == len(expected),
             f"OP_HEADER body_count {body_count} != expected {len(expected)}")

    body = []
    for ordinal, expected_type in enumerate(expected):
        decoded = unpack_parameter_record(records[base + 1 + ordinal])
        _require(decoded["ptype"] == expected_type,
                 f"parameter body[{ordinal}] is {decoded['ptype']}, expected {expected_type}")
        if "flags" in decoded:
            _require(decoded["flags"] == 0,
                     f"parameter body[{ordinal}] flags must be zero")
        if expected_type == "SCALE":
            _require(decoded["divisor"] > 0,
                     f"parameter body[{ordinal}] SCALE divisor must be nonzero")
            if opcode_name == "RESADD":
                _require(decoded["divisor"] == 1,
                         "RESADD SCALE divisor must be one")
                _require(decoded["branch_id"] == ordinal,
                         "RESADD SCALE branch_id/order mismatch")
            else:
                _require(decoded["branch_id"] == 0,
                         "pool SCALE branch_id must be zero")
                expected_divisor = (desc["hin"] if opcode_name == "AVGPOOL_H"
                                    else desc["width"])
                _require(decoded["divisor"] == expected_divisor,
                         f"{opcode_name} SCALE divisor must equal descriptor "
                         + ("hin" if opcode_name == "AVGPOOL_H" else "width"))
        if expected_type == "LUT_META":
            _require(decoded["lut_bytes"] == 256,
                     "LUT_META length must be 256 bytes")
            _require(0 <= decoded["lut_id"] < 12,
                     "LUT_META lut_id must be 0..11")
            _require(decoded["lut_base_byte"] == decoded["lut_id"] * 256,
                     "LUT_META base must equal lut_id*256")
            _require(decoded["lut_base_byte"] + 256 <= LUT_BACKING_SECTION_BYTES,
                     "LUT_META range exceeds LUT backing")
            _require(header["lut_id"] == decoded["lut_id"],
                     "OP_HEADER/LUT_META lut_id mismatch")
        body.append(decoded)
    return {"descriptor": desc, "header_index": base,
            "header": header, "body": body, "end_index": end}
'''


def generate_python(schema: dict[str, Any], digest: str) -> str:
    profile = selected_profile(schema)
    enums = {name: item["values"] for name, item in schema["enums"].items()}
    enum_widths = {name: item["width"] for name, item in schema["enums"].items()}
    header_fields: list[dict[str, Any]] = []
    for field in schema["image_header"]["fields"]:
        item = dict(field)
        if "constant_ref" in item:
            item["constant"] = resolve_ref(schema, item.pop("constant_ref"))
        if "maximum_ref" in item:
            item["maximum"] = resolve_ref(schema, item.pop("maximum_ref"))
        header_fields.append(item)
    parameter_layouts: dict[str, list[dict[str, Any]]] = {}
    for ptype in schema["parameter_record"]["types"]:
        fields = []
        for field in ptype["fields"]:
            item = dict(field)
            if "required_ref" in item:
                item["required"] = resolve_ref(schema, item.pop("required_ref"))
            if "required_value" in item:
                item["required"] = item.pop("required_value")
            fields.append(item)
        parameter_layouts[ptype["name"]] = fields

    constants = {
        "SCHEMA_SHA256": digest,
        "SCHEMA_REVISION": schema["schema_revision"],
        "IMAGE_ABI_MAJOR": schema["versions"]["image_abi_major"],
        "IMAGE_ABI_MINOR": schema["versions"]["image_abi_minor"],
        "IMAGE_ABI_LEGACY_MINOR": schema["versions"]["image_abi_legacy_minor"],
        "IMAGE_FLAG_CAUSAL_W_REQUIRED": 1 << schema["image_header"]["flags"]["CAUSAL_W_REQUIRED"],
        "DESCRIPTOR_ABI_MAJOR": schema["versions"]["descriptor_abi_major"],
        "PARAMETER_ABI_MAJOR": schema["versions"]["parameter_abi_major"],
        "PARAMETER_RECORD_VERSION": schema["versions"]["parameter_record_version"],
        "NUMERIC_PROFILE": profile["code"],
        "OUTPUT_MATH_VERSION": schema["numeric_contracts"]["output_math_version"],
        "ACCUMULATOR_BITS": schema["numeric_contracts"]["integer_overflow"]["accumulator_bits"],
        "NUMERATOR_BITS": schema["numeric_contracts"]["integer_overflow"]["numerator_bits"],
        "RNE_SHIFT_MIN": schema["numeric_contracts"]["signed_rne"]["shift_range"][0],
        "RNE_SHIFT_MAX": schema["numeric_contracts"]["signed_rne"]["shift_range"][1],
        "A8_MIN": -(1 << (profile["activation_bits"] - 1)),
        "A8_MAX": (1 << (profile["activation_bits"] - 1)) - 1,
        "LUT_ADDRESS_BIAS": 1 << (profile["activation_bits"] - 1),
        "LUT_ENTRY_COUNT": schema["numeric_contracts"]["temporal_lut"]["lut_entries"],
        "POOL_RUNTIME_DIVIDE_COUNT": schema["numeric_contracts"]["pool"]["runtime_divide_count"],
        "RESADD_MAX_BRANCHES": 3,
        "IMAGE_HEADER_BYTES": schema["image_header"]["size_bytes"],
        "SECTION_ENTRY_BYTES": schema["section_entry"]["size_bytes"],
        "DESCRIPTOR_BYTES": schema["descriptor"]["size_bytes"],
        "PARAMETER_RECORD_BYTES": schema["parameter_record"]["size_bytes"],
        "DESC_COUNT_MAX": schema["limits"]["descriptor_count_max"],
        "PRODUCTION_DESC_COUNT": schema["limits"]["production_descriptor_count"],
        "A8_ENTRY_BYTES": schema["address_units"]["descriptor_src_base"]["bytes_per_entry"],
        "SPAD_BANK_COUNT": schema["limits"]["spad_bank_count"],
        "SPAD_WORD_BYTES": schema["limits"]["spad_word_bytes"],
        "ACTIVATION_ENTRIES_PER_BANK": schema["limits"]["activation_entries_per_bank"],
        "F1_ENTRIES_PER_BANK": schema["limits"]["f1_entries_per_bank"],
        "SSN_GROUP_COUNT": schema["limits"]["ssn_group_count"],
        "INPUT_ELEMENTS": schema["limits"]["input_elements"],
        "OUTPUT_ELEMENTS": schema["limits"]["output_elements"],
        "OUTPUT_DMA_BYTES": schema["limits"]["output_dma_bytes"],
        "WEIGHT_BYTES": schema["limits"]["weight_bytes"],
        "PARAMETER_RECORD_COUNT": schema["limits"]["parameter_record_count"],
        "WEIGHT_BANK_SECTION_BYTES": schema["physical_storage"]["weight_banks"]["section_bytes_per_bank"],
        "WEIGHT_USED_ALIGNMENT": schema["physical_storage"]["weight_banks"]["used_length_alignment"],
        "PARAMETER_BANK_SECTION_BYTES": schema["physical_storage"]["parameter_banks"]["section_bytes_per_bank"],
        "PARAMETER_USED_ALIGNMENT": schema["physical_storage"]["parameter_banks"]["used_length_alignment"],
        "LUT_BACKING_SECTION_BYTES": schema["physical_storage"]["lut_backing"]["section_bytes"],
        "LUT_USED_ALIGNMENT": schema["physical_storage"]["lut_backing"]["used_length_alignment"],
        "OP_HEADER_INDEX_MOD4": schema["physical_storage"]["parameter_banks"]["op_header_record_index_mod4"],
        "HEADER_CRC_COVERAGE_START": schema["image_header"]["crc32"]["coverage_start"],
        "HEADER_CRC_COVERAGE_END": schema["image_header"]["crc32"]["coverage_end_exclusive"],
        "PARAMETER_TYPE_LSB": schema["parameter_record"]["ptype"]["lsb"],
        "PARAMETER_VERSION_LSB": schema["parameter_record"]["pversion"]["lsb"],
    }
    for field in schema["descriptor"]["fields"]:
        prefix = f"DESC_{c_ident(field['name'])}"
        if "minimum" in field:
            constants[f"{prefix}_MIN"] = field["minimum"]
        if "maximum" in field:
            constants[f"{prefix}_MAX"] = field["maximum"]
        if "required_value" in field:
            constants[f"{prefix}_REQUIRED_VALUE"] = field["required_value"]
        if "multiple_of" in field:
            constants[f"{prefix}_MULTIPLE_OF"] = field["multiple_of"]
    for ptype in schema["parameter_record"]["types"]:
        for field in ptype["fields"]:
            prefix = f"PARAM_{c_ident(ptype['name'])}_{c_ident(field['name'])}"
            if "minimum" in field:
                constants[f"{prefix}_MIN"] = field["minimum"]
            if "maximum" in field:
                constants[f"{prefix}_MAX"] = field["maximum"]
            if "required_ref" in field:
                constants[f"{prefix}_REQUIRED_VALUE"] = resolve_ref(
                    schema, field["required_ref"]
                )
            if "required_value" in field:
                constants[f"{prefix}_REQUIRED_VALUE"] = field["required_value"]
            if "multiple_of" in field:
                constants[f"{prefix}_MULTIPLE_OF"] = field["multiple_of"]
    lines = [
        '"""Generated from spec/abi2/kws_npu_abi2.json; do not edit."""',
        "from __future__ import annotations",
        "",
        "import binascii",
        "import hashlib",
        "import json",
        "import struct",
        "",
    ]
    for name, value in constants.items():
        lines.append(f"{name} = {value!r}")
    lines.extend([
        f"ENUMS = {py_literal(enums)}",
        f"ENUM_WIDTHS = {py_literal(enum_widths)}",
        "OPCODES = ENUMS['opcode']",
        "ENGINES = ENUMS['engine']",
        "PADS = ENUMS['pad_mode']",
        "BUFFERS = ENUMS['buffer']",
        "KERNEL_CODES = ENUMS['kernel_code']",
        "KERNEL_SIZE_BY_CODE = {KERNEL_CODES['K1']: 1, KERNEL_CODES['K3']: 3, KERNEL_CODES['K5']: 5}",
        "SECTION_TYPES = ENUMS['section_type']",
        "PARAMETER_TYPES = ENUMS['parameter_type']",
        "WEIGHT_LAYOUTS = ENUMS['weight_layout']",
        "DENSE_WEIGHT_LAYOUT = WEIGHT_LAYOUTS['DENSE_OHWI']",
        "DEPTHWISE_WEIGHT_LAYOUT = WEIGHT_LAYOUTS['DEPTHWISE_HWC']",
        "A8_BUFFER_CAPACITY = {",
        "    BUFFERS['ACT_SRC']: ACTIVATION_ENTRIES_PER_BANK,",
        "    BUFFERS['ACT_DST']: ACTIVATION_ENTRIES_PER_BANK,",
        "    BUFFERS['F1_P0']: F1_ENTRIES_PER_BANK,",
        "    BUFFERS['F1_P1']: F1_ENTRIES_PER_BANK,",
        "}",
        "SECTION_EXACT_BYTES = {",
        "    SECTION_TYPES['WEIGHT_BANK0']: WEIGHT_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['WEIGHT_BANK1']: WEIGHT_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['WEIGHT_BANK2']: WEIGHT_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['WEIGHT_BANK3']: WEIGHT_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['PARAMETER_BANK0']: PARAMETER_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['PARAMETER_BANK1']: PARAMETER_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['PARAMETER_BANK2']: PARAMETER_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['PARAMETER_BANK3']: PARAMETER_BANK_SECTION_BYTES,",
        "    SECTION_TYPES['LUT_BACKING']: LUT_BACKING_SECTION_BYTES,",
        "}",
        f"ENGINE_OPCODE_COMPATIBILITY = {py_literal(schema['engine_opcode_compatibility'])}",
        f"WEIGHT_BASE_ALIGNMENT = {py_literal(schema['address_units']['descriptor_weight_base']['base_alignment_by_opcode'])}",
        f"WEIGHT_MAPPING_KAT = {py_literal(schema['known_answer_tests']['weight_mapping'])}",
        f"WEIGHT_LAYOUT_KAT = {py_literal(schema['known_answer_tests']['weight_layout'])}",
        f"NUMERIC_OUTPUT_KAT = {py_literal(schema['known_answer_tests']['numeric_output'])}",
        f"IMAGE_HEADER_FIELDS = {py_literal(header_fields)}",
        "IMAGE_HEADER_OFFSETS = {field['name']: field['offset'] for field in IMAGE_HEADER_FIELDS}",
        f"DESCRIPTOR_FIELDS = {py_literal(schema['descriptor']['fields'])}",
        "DESCRIPTOR_FIELD_BY_NAME = {field['name']: field for field in DESCRIPTOR_FIELDS}",
        f"PARAMETER_LAYOUTS = {py_literal(parameter_layouts)}",
    ])
    return "\n".join(lines) + PY_RUNTIME


def c_ident(name: str) -> str:
    return "".join(ch if ch.isalnum() else "_" for ch in name).upper()


def generate_c(schema: dict[str, Any], digest: str) -> str:
    profile = selected_profile(schema)
    numeric = schema["numeric_contracts"]
    rne_kats = {item["name"]: item
                for item in schema["known_answer_tests"]["numeric_output"]["signed_rne"]}
    magic = int.from_bytes(bytes.fromhex(
        next(f for f in schema["image_header"]["fields"]
             if f["name"] == "magic")["constant_hex"]), "little")
    crc = schema["image_header"]["crc32"]
    lines = [
        "/* Generated from spec/abi2/kws_npu_abi2.json; do not edit. */",
        "#ifndef KWS_NPU_ABI2_H",
        "#define KWS_NPU_ABI2_H",
        "",
        "#include <stdint.h>",
        "",
        f'#define KWS_NPU_ABI2_SCHEMA_SHA256 "{digest}"',
        f"#define KWS_NPU_ABI2_SCHEMA_REVISION {schema['schema_revision']}u",
        f"#define KWS_NPU_IMAGE_ABI_MAJOR {schema['versions']['image_abi_major']}u",
        f"#define KWS_NPU_IMAGE_ABI_MINOR {schema['versions']['image_abi_minor']}u",
        f"#define KWS_NPU_IMAGE_ABI_LEGACY_MINOR {schema['versions']['image_abi_legacy_minor']}u",
        f"#define KWS_NPU_IMAGE_FLAG_CAUSAL_W_REQUIRED {1 << schema['image_header']['flags']['CAUSAL_W_REQUIRED']}u",
        f"#define KWS_NPU_DESCRIPTOR_ABI_MAJOR {schema['versions']['descriptor_abi_major']}u",
        f"#define KWS_NPU_PARAMETER_ABI_MAJOR {schema['versions']['parameter_abi_major']}u",
        f"#define KWS_NPU_NUMERIC_PROFILE_W8A8_SYM_RNE 0x{profile['code']:02x}u",
        f"#define KWS_NPU_OUTPUT_MATH_VERSION {numeric['output_math_version']}u",
        f"#define KWS_NPU_ACCUMULATOR_BITS {numeric['integer_overflow']['accumulator_bits']}u",
        f"#define KWS_NPU_NUMERATOR_BITS {numeric['integer_overflow']['numerator_bits']}u",
        f"#define KWS_NPU_RNE_SHIFT_MIN {numeric['signed_rne']['shift_range'][0]}u",
        f"#define KWS_NPU_RNE_SHIFT_MAX {numeric['signed_rne']['shift_range'][1]}u",
        f"#define KWS_NPU_A8_MIN (-{1 << (profile['activation_bits'] - 1)})",
        f"#define KWS_NPU_A8_MAX {(1 << (profile['activation_bits'] - 1)) - 1}",
        f"#define KWS_NPU_LUT_ADDRESS_BIAS {1 << (profile['activation_bits'] - 1)}u",
        f"#define KWS_NPU_LUT_ENTRY_COUNT {numeric['temporal_lut']['lut_entries']}u",
        f"#define KWS_NPU_POOL_RUNTIME_DIVIDE_COUNT {numeric['pool']['runtime_divide_count']}u",
        "#define KWS_NPU_RESADD_MAX_BRANCHES 3u",
        f"#define KWS_NPU_RNE_KAT_POS_HALF_ODD_NUMERATOR INT64_C({rne_kats['positive_half_odd']['numerator']})",
        f"#define KWS_NPU_RNE_KAT_POS_HALF_ODD_SHIFT {rne_kats['positive_half_odd']['shift']}u",
        f"#define KWS_NPU_RNE_KAT_POS_HALF_ODD_RESULT INT64_C({rne_kats['positive_half_odd']['result']})",
        f"#define KWS_NPU_RNE_KAT_NEG_HALF_ODD_NUMERATOR (-INT64_C({abs(rne_kats['negative_half_odd']['numerator'])}))",
        f"#define KWS_NPU_RNE_KAT_NEG_HALF_ODD_RESULT (-INT64_C({abs(rne_kats['negative_half_odd']['result'])}))",
        f"#define KWS_NPU_IMAGE_MAGIC_LE UINT64_C(0x{magic:016x})",
        f"#define KWS_NPU_HEADER_CRC32_POLY_REFLECTED UINT32_C(0x{crc['reflected_polynomial']:08x})",
        f"#define KWS_NPU_HEADER_CRC32_INIT UINT32_C(0x{crc['init']:08x})",
        f"#define KWS_NPU_HEADER_CRC32_XOROUT UINT32_C(0x{crc['xorout']:08x})",
        f"#define KWS_NPU_HEADER_CRC32_CHECK UINT32_C(0x{crc['check_value']:08x})",
        f"#define KWS_NPU_HEADER_CRC32_COVERAGE_START {crc['coverage_start']}u",
        f"#define KWS_NPU_HEADER_CRC32_COVERAGE_END {crc['coverage_end_exclusive']}u",
        f"#define KWS_NPU_IMAGE_HEADER_BYTES {schema['image_header']['size_bytes']}u",
        f"#define KWS_NPU_SECTION_ENTRY_BYTES {schema['section_entry']['size_bytes']}u",
        f"#define KWS_NPU_DESCRIPTOR_BYTES {schema['descriptor']['size_bytes']}u",
        f"#define KWS_NPU_PARAMETER_RECORD_BYTES {schema['parameter_record']['size_bytes']}u",
        f"#define KWS_NPU_A8_ENTRY_BYTES {schema['address_units']['descriptor_src_base']['bytes_per_entry']}u",
        f"#define KWS_NPU_SPAD_BANK_COUNT {schema['limits']['spad_bank_count']}u",
        f"#define KWS_NPU_SPAD_WORD_BYTES {schema['limits']['spad_word_bytes']}u",
        f"#define KWS_NPU_OUTPUT_DMA_BYTES {schema['limits']['output_dma_bytes']}u",
        f"#define KWS_NPU_DESCRIPTOR_COUNT_MAX {schema['limits']['descriptor_count_max']}u",
        f"#define KWS_NPU_PRODUCTION_DESCRIPTOR_COUNT {schema['limits']['production_descriptor_count']}u",
        f"#define KWS_NPU_WEIGHT_BYTES {schema['limits']['weight_bytes']}u",
        f"#define KWS_NPU_ACTIVATION_ENTRIES_PER_BANK {schema['limits']['activation_entries_per_bank']}u",
        f"#define KWS_NPU_F1_ENTRIES_PER_BANK {schema['limits']['f1_entries_per_bank']}u",
        f"#define KWS_NPU_SSN_GROUP_COUNT {schema['limits']['ssn_group_count']}u",
        f"#define KWS_NPU_INPUT_ELEMENTS {schema['limits']['input_elements']}u",
        f"#define KWS_NPU_OUTPUT_ELEMENTS {schema['limits']['output_elements']}u",
        f"#define KWS_NPU_PARAMETER_RECORD_COUNT {schema['limits']['parameter_record_count']}u",
        f"#define KWS_NPU_WEIGHT_BANK_SECTION_BYTES {schema['physical_storage']['weight_banks']['section_bytes_per_bank']}u",
        f"#define KWS_NPU_PARAMETER_BANK_SECTION_BYTES {schema['physical_storage']['parameter_banks']['section_bytes_per_bank']}u",
        f"#define KWS_NPU_LUT_BACKING_SECTION_BYTES {schema['physical_storage']['lut_backing']['section_bytes']}u",
        f"#define KWS_NPU_OP_HEADER_INDEX_MOD4 {schema['physical_storage']['parameter_banks']['op_header_record_index_mod4']}u",
        f"#define KWS_NPU_PARAMETER_TYPE_LSB {schema['parameter_record']['ptype']['lsb']}u",
        f"#define KWS_NPU_PARAMETER_VERSION_LSB {schema['parameter_record']['pversion']['lsb']}u",
        f"#define KWS_NPU_PARAMETER_RECORD_VERSION {schema['versions']['parameter_record_version']}u",
        f"#define KWS_NPU_DENSE_WEIGHT_ALIGNMENT {schema['address_units']['descriptor_weight_base']['base_alignment_by_opcode']['CONV2D']}u",
        f"#define KWS_NPU_DW_WEIGHT_ALIGNMENT {schema['address_units']['descriptor_weight_base']['base_alignment_by_opcode']['DWCONV']}u",
        f"#define KWS_NPU_SSN_OFFSET_BITS {schema['numeric_contracts']['ssn_bias_fold']['offset_prime_bits']}u",
        f"#define KWS_NPU_DENSE_WEIGHT_LAYOUT_ID {schema['enums']['weight_layout']['values']['DENSE_OHWI']}u",
        f"#define KWS_NPU_DEPTHWISE_WEIGHT_LAYOUT_ID {schema['enums']['weight_layout']['values']['DEPTHWISE_HWC']}u",
        "",
    ]
    for index, kat in enumerate(schema["known_answer_tests"]["weight_mapping"]):
        lines.append(f"#define KWS_NPU_WEIGHT_KAT{index}_ADDRESS {kat['address']}u")
        lines.append(f"#define KWS_NPU_WEIGHT_KAT{index}_ROW {kat['row']}u")
        lines.append(f"#define KWS_NPU_WEIGHT_KAT{index}_BANK {kat['bank']}u")
        lines.append(f"#define KWS_NPU_WEIGHT_KAT{index}_BYTE {kat['byte']}u")
    lines.append("")
    for field in schema["image_header"]["fields"]:
        name = c_ident(field["name"])
        lines.append(f"#define KWS_NPU_IMAGE_{name}_OFFSET {field['offset']}u")
        lines.append(f"#define KWS_NPU_IMAGE_{name}_BYTES {field['bytes']}u")
    lines.append("")
    for enum_name, enum in schema["enums"].items():
        lines.append(f"enum kws_npu_abi2_{enum_name} {{")
        entries = list(enum["values"].items())
        for index, (name, code) in enumerate(entries):
            comma = "," if index != len(entries) - 1 else ""
            lines.append(f"  KWS_NPU_{c_ident(enum_name)}_{c_ident(name)} = 0x{code:x}u{comma}")
        lines.append("};")
        lines.append("")
    for field in schema["descriptor"]["fields"]:
        prefix = f"KWS_NPU_DESC_{c_ident(field['name'])}"
        mask = ((1 << field["width"]) - 1) << field["lsb"]
        lines.append(f"#define {prefix}_WORD {field['word']}u")
        lines.append(f"#define {prefix}_SHIFT {field['lsb']}u")
        lines.append(f"#define {prefix}_MASK UINT32_C(0x{mask:08x})")
        if "minimum" in field:
            lines.append(f"#define {prefix}_MIN {field['minimum']}u")
        if "maximum" in field:
            lines.append(f"#define {prefix}_MAX {field['maximum']}u")
        if "required_value" in field:
            lines.append(f"#define {prefix}_REQUIRED_VALUE {field['required_value']}u")
        if "multiple_of" in field:
            lines.append(f"#define {prefix}_MULTIPLE_OF {field['multiple_of']}u")
    lines.append("")
    for ptype in schema["parameter_record"]["types"]:
        for field in ptype["fields"]:
            prefix = f"KWS_NPU_PARAM_{c_ident(ptype['name'])}_{c_ident(field['name'])}"
            lines.append(f"#define {prefix}_LSB {field['lsb']}u")
            lines.append(f"#define {prefix}_WIDTH {field['width']}u")
            if "minimum" in field:
                lines.append(f"#define {prefix}_MIN {field['minimum']}u")
            if "maximum" in field:
                lines.append(f"#define {prefix}_MAX {field['maximum']}u")
            if "required_ref" in field:
                lines.append(
                    f"#define {prefix}_REQUIRED_VALUE "
                    f"{resolve_ref(schema, field['required_ref'])}u"
                )
            if "required_value" in field:
                lines.append(f"#define {prefix}_REQUIRED_VALUE {field['required_value']}u")
            if "multiple_of" in field:
                lines.append(f"#define {prefix}_MULTIPLE_OF {field['multiple_of']}u")
    lines.extend([
        "",
        "#if defined(_MSC_VER)",
        "#pragma pack(push, 1)",
        "#define KWS_NPU_ABI2_PACKED",
        "#else",
        "#define KWS_NPU_ABI2_PACKED __attribute__((packed))",
        "#endif",
        "",
        "struct KWS_NPU_ABI2_PACKED kws_npu_abi2_image_header {",
        "  uint8_t magic[8];",
        "  uint8_t header_bytes_le[2];",
        "  uint8_t image_abi_major;",
        "  uint8_t image_abi_minor;",
        "  uint8_t descriptor_abi_major;",
        "  uint8_t parameter_abi_major;",
        "  uint8_t numeric_profile;",
        "  uint8_t flags;",
        "  uint8_t model_id_le[4];",
        "  uint8_t program_id_le[4];",
        "  uint8_t descriptor_count_le[2];",
        "  uint8_t section_count_le[2];",
        "  uint8_t total_bytes_le[4];",
        "  uint8_t manifest_hash128[16];",
        "  uint8_t header_crc32_le[4];",
        "  uint8_t reserved[12];",
        "};",
        "",
        "struct KWS_NPU_ABI2_PACKED kws_npu_abi2_section_entry {",
        "  uint8_t type_le[2];",
        "  uint8_t flags_le[2];",
        "  uint8_t offset_le[4];",
        "  uint8_t length_le[4];",
        "  uint8_t alignment_le[4];",
        "  uint8_t sha256_prefix128[16];",
        "};",
        "",
        "struct KWS_NPU_ABI2_PACKED kws_npu_abi2_descriptor { uint8_t bytes[16]; };",
        "struct KWS_NPU_ABI2_PACKED kws_npu_abi2_parameter_record { uint8_t bytes[16]; };",
        "",
        "#if defined(_MSC_VER)",
        "#pragma pack(pop)",
        "#endif",
        "",
        "#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L",
        "_Static_assert(sizeof(struct kws_npu_abi2_image_header) == 64, \"ABI-2 header size\");",
        "_Static_assert(sizeof(struct kws_npu_abi2_section_entry) == 32, \"ABI-2 section size\");",
        "_Static_assert(sizeof(struct kws_npu_abi2_descriptor) == 16, \"ABI-2 descriptor size\");",
        "_Static_assert(sizeof(struct kws_npu_abi2_parameter_record) == 16, \"ABI-2 parameter size\");",
        "#endif",
        "",
        "static inline uint32_t kws_npu_abi2_get_le32(const uint8_t *p) {",
        "  return ((uint32_t)p[0]) | ((uint32_t)p[1] << 8) |",
        "         ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);",
        "}",
        "",
        "static inline uint32_t kws_npu_abi2_desc_field(const struct kws_npu_abi2_descriptor *d,",
        "                                                uint32_t word, uint32_t mask, uint32_t shift) {",
        "  return (kws_npu_abi2_get_le32(&d->bytes[word * 4u]) & mask) >> shift;",
        "}",
        "",
        "static inline uint32_t kws_npu_abi2_a8_row(uint32_t logical_entry) { return logical_entry >> 2; }",
        "static inline uint32_t kws_npu_abi2_a8_byte_select(uint32_t logical_entry) { return logical_entry & 3u; }",
        "static inline uint32_t kws_npu_abi2_a8_bank(uint32_t channel) { return channel & 3u; }",
        "static inline uint32_t kws_npu_abi2_a8_entry_valid(uint32_t entry, uint32_t buffer) {",
        "  if (buffer > KWS_NPU_BUFFER_F1_P1) return 0u;",
        "  return (buffer <= KWS_NPU_BUFFER_ACT_DST) ?",
        "      (entry < KWS_NPU_ACTIVATION_ENTRIES_PER_BANK) :",
        "      (entry < KWS_NPU_F1_ENTRIES_PER_BANK);",
        "}",
        "static inline uint32_t kws_npu_abi2_weight_row(uint32_t address) { return address >> 4; }",
        "static inline uint32_t kws_npu_abi2_weight_bank(uint32_t address) { return (address >> 2) & 3u; }",
        "static inline uint32_t kws_npu_abi2_weight_byte(uint32_t address) { return address & 3u; }",
        "static inline uint32_t kws_npu_abi2_weight_base_valid(uint32_t address, uint32_t opcode) {",
        "  if (address >= KWS_NPU_WEIGHT_BYTES) return 0u;",
        "  if (opcode == KWS_NPU_OPCODE_DWCONV) return (address & (KWS_NPU_DW_WEIGHT_ALIGNMENT - 1u)) == 0u;",
        "  if (opcode == KWS_NPU_OPCODE_CONV2D || opcode == KWS_NPU_OPCODE_PWCONV ||",
        "      opcode == KWS_NPU_OPCODE_FC) return (address & (KWS_NPU_DENSE_WEIGHT_ALIGNMENT - 1u)) == 0u;",
        "  return 0u;",
        "}",
        "static inline uint32_t kws_npu_abi2_parameter_bank(uint32_t index) { return index & 3u; }",
        "static inline uint32_t kws_npu_abi2_parameter_row(uint32_t index) { return index >> 2; }",
        "static inline uint32_t kws_npu_abi2_op_header_range_valid(uint32_t index, uint32_t body_count) {",
        "  return (index < KWS_NPU_PARAMETER_RECORD_COUNT) &&",
        "         ((index & 3u) == KWS_NPU_OP_HEADER_INDEX_MOD4) &&",
        "         (body_count <= 255u) &&",
        "         (body_count <= (KWS_NPU_PARAMETER_RECORD_COUNT - 1u - index));",
        "}",
        "",
        "#undef KWS_NPU_ABI2_PACKED",
        "#endif /* KWS_NPU_ABI2_H */",
        "",
    ])
    return "\n".join(lines)


def sv_hex(width: int, value: int) -> str:
    digits = (width + 3) // 4
    return f"{width}'h{value:0{digits}x}"


def generate_sv(schema: dict[str, Any], digest: str) -> str:
    profile = selected_profile(schema)
    numeric = schema["numeric_contracts"]
    rne_kats = {item["name"]: item
                for item in schema["known_answer_tests"]["numeric_output"]["signed_rne"]}
    magic = int.from_bytes(bytes.fromhex(
        next(f for f in schema["image_header"]["fields"]
             if f["name"] == "magic")["constant_hex"]), "little")
    crc = schema["image_header"]["crc32"]
    lines = [
        "// Generated from spec/abi2/kws_npu_abi2.json; do not edit.",
        "package kws_npu_abi2_pkg;",
        "",
        f"  localparam logic [255:0] ABI2_SCHEMA_SHA256 = 256'h{digest};",
        f"  localparam int unsigned ABI2_SCHEMA_REVISION = {schema['schema_revision']};",
        f"  localparam int unsigned IMAGE_ABI_MAJOR = {schema['versions']['image_abi_major']};",
        f"  localparam int unsigned IMAGE_ABI_MINOR = {schema['versions']['image_abi_minor']};",
        f"  localparam int unsigned IMAGE_ABI_LEGACY_MINOR = {schema['versions']['image_abi_legacy_minor']};",
        f"  localparam logic [7:0] IMAGE_FLAG_CAUSAL_W_REQUIRED = 8'd{1 << schema['image_header']['flags']['CAUSAL_W_REQUIRED']};",
        f"  localparam int unsigned DESCRIPTOR_ABI_MAJOR = {schema['versions']['descriptor_abi_major']};",
        f"  localparam int unsigned PARAMETER_ABI_MAJOR = {schema['versions']['parameter_abi_major']};",
        f"  localparam logic [7:0] NUMERIC_PROFILE_W8A8_SYM_RNE = 8'h{profile['code']:02x};",
        f"  localparam int unsigned OUTPUT_MATH_VERSION = {numeric['output_math_version']};",
        f"  localparam int unsigned ACCUMULATOR_BITS = {numeric['integer_overflow']['accumulator_bits']};",
        f"  localparam int unsigned NUMERATOR_BITS = {numeric['integer_overflow']['numerator_bits']};",
        f"  localparam int unsigned RNE_SHIFT_MIN = {numeric['signed_rne']['shift_range'][0]};",
        f"  localparam int unsigned RNE_SHIFT_MAX = {numeric['signed_rne']['shift_range'][1]};",
        f"  localparam int signed A8_MIN = -{1 << (profile['activation_bits'] - 1)};",
        f"  localparam int signed A8_MAX = {(1 << (profile['activation_bits'] - 1)) - 1};",
        f"  localparam int unsigned LUT_ADDRESS_BIAS = {1 << (profile['activation_bits'] - 1)};",
        f"  localparam int unsigned LUT_ENTRY_COUNT = {numeric['temporal_lut']['lut_entries']};",
        f"  localparam int unsigned POOL_RUNTIME_DIVIDE_COUNT = {numeric['pool']['runtime_divide_count']};",
        "  localparam int unsigned RESADD_MAX_BRANCHES = 3;",
        f"  localparam logic signed [63:0] RNE_KAT_POS_HALF_ODD_NUMERATOR = 64'sd{rne_kats['positive_half_odd']['numerator']};",
        f"  localparam int unsigned RNE_KAT_POS_HALF_ODD_SHIFT = {rne_kats['positive_half_odd']['shift']};",
        f"  localparam logic signed [63:0] RNE_KAT_POS_HALF_ODD_RESULT = 64'sd{rne_kats['positive_half_odd']['result']};",
        f"  localparam logic signed [63:0] RNE_KAT_NEG_HALF_ODD_NUMERATOR = -64'sd{abs(rne_kats['negative_half_odd']['numerator'])};",
        f"  localparam logic signed [63:0] RNE_KAT_NEG_HALF_ODD_RESULT = -64'sd{abs(rne_kats['negative_half_odd']['result'])};",
        f"  localparam logic [63:0] IMAGE_MAGIC_LE = 64'h{magic:016x};",
        f"  localparam logic [31:0] HEADER_CRC32_POLY_REFLECTED = 32'h{crc['reflected_polynomial']:08x};",
        f"  localparam logic [31:0] HEADER_CRC32_INIT = 32'h{crc['init']:08x};",
        f"  localparam logic [31:0] HEADER_CRC32_XOROUT = 32'h{crc['xorout']:08x};",
        f"  localparam logic [31:0] HEADER_CRC32_CHECK = 32'h{crc['check_value']:08x};",
        f"  localparam int unsigned HEADER_CRC32_COVERAGE_START = {crc['coverage_start']};",
        f"  localparam int unsigned HEADER_CRC32_COVERAGE_END = {crc['coverage_end_exclusive']};",
        f"  localparam int unsigned IMAGE_HEADER_BYTES = {schema['image_header']['size_bytes']};",
        f"  localparam int unsigned SECTION_ENTRY_BYTES = {schema['section_entry']['size_bytes']};",
        f"  localparam int unsigned DESCRIPTOR_BYTES = {schema['descriptor']['size_bytes']};",
        f"  localparam int unsigned PARAMETER_RECORD_BYTES = {schema['parameter_record']['size_bytes']};",
        f"  localparam int unsigned A8_ENTRY_BYTES = {schema['address_units']['descriptor_src_base']['bytes_per_entry']};",
        f"  localparam int unsigned SPAD_BANK_COUNT = {schema['limits']['spad_bank_count']};",
        f"  localparam int unsigned SPAD_WORD_BYTES = {schema['limits']['spad_word_bytes']};",
        f"  localparam int unsigned OUTPUT_DMA_BYTES = {schema['limits']['output_dma_bytes']};",
        f"  localparam int unsigned DESCRIPTOR_COUNT_MAX = {schema['limits']['descriptor_count_max']};",
        f"  localparam int unsigned PRODUCTION_DESCRIPTOR_COUNT = {schema['limits']['production_descriptor_count']};",
        f"  localparam int unsigned WEIGHT_BYTES = {schema['limits']['weight_bytes']};",
        f"  localparam int unsigned ACTIVATION_ENTRIES_PER_BANK = {schema['limits']['activation_entries_per_bank']};",
        f"  localparam int unsigned F1_ENTRIES_PER_BANK = {schema['limits']['f1_entries_per_bank']};",
        f"  localparam int unsigned SSN_GROUP_COUNT = {schema['limits']['ssn_group_count']};",
        f"  localparam int unsigned INPUT_ELEMENTS = {schema['limits']['input_elements']};",
        f"  localparam int unsigned OUTPUT_ELEMENTS = {schema['limits']['output_elements']};",
        f"  localparam int unsigned PARAMETER_RECORD_COUNT = {schema['limits']['parameter_record_count']};",
        f"  localparam int unsigned WEIGHT_BANK_SECTION_BYTES = {schema['physical_storage']['weight_banks']['section_bytes_per_bank']};",
        f"  localparam int unsigned PARAMETER_BANK_SECTION_BYTES = {schema['physical_storage']['parameter_banks']['section_bytes_per_bank']};",
        f"  localparam int unsigned LUT_BACKING_SECTION_BYTES = {schema['physical_storage']['lut_backing']['section_bytes']};",
        f"  localparam logic [1:0] OP_HEADER_INDEX_MOD4 = 2'd{schema['physical_storage']['parameter_banks']['op_header_record_index_mod4']};",
        f"  localparam int unsigned DENSE_WEIGHT_ALIGNMENT = {schema['address_units']['descriptor_weight_base']['base_alignment_by_opcode']['CONV2D']};",
        f"  localparam int unsigned DW_WEIGHT_ALIGNMENT = {schema['address_units']['descriptor_weight_base']['base_alignment_by_opcode']['DWCONV']};",
        f"  localparam int unsigned SSN_OFFSET_BITS = {schema['numeric_contracts']['ssn_bias_fold']['offset_prime_bits']};",
        f"  localparam int unsigned DENSE_WEIGHT_LAYOUT_ID = {schema['enums']['weight_layout']['values']['DENSE_OHWI']};",
        f"  localparam int unsigned DEPTHWISE_WEIGHT_LAYOUT_ID = {schema['enums']['weight_layout']['values']['DEPTHWISE_HWC']};",
        "",
        "  typedef logic signed [7:0]  act8_t;",
        "  typedef logic signed [7:0]  weight8_t;",
        "  typedef logic signed [15:0] product16_t;",
        "  typedef logic signed [31:0] acc32_t;",
        "  typedef logic signed [63:0] numerator64_t;",
        "",
    ]
    for index, kat in enumerate(schema["known_answer_tests"]["weight_mapping"]):
        lines.append(f"  localparam logic [12:0] WEIGHT_KAT{index}_ADDRESS = 13'd{kat['address']};")
        lines.append(f"  localparam logic [8:0] WEIGHT_KAT{index}_ROW = 9'd{kat['row']};")
        lines.append(f"  localparam logic [1:0] WEIGHT_KAT{index}_BANK = 2'd{kat['bank']};")
        lines.append(f"  localparam logic [1:0] WEIGHT_KAT{index}_BYTE = 2'd{kat['byte']};")
    lines.append("")
    sv_enum_width = {"opcode": 5, "engine": 2, "pad_mode": 2,
                     "buffer": 2, "kernel_code": 2,
                     "section_type": 16, "parameter_type": 4,
                     "weight_layout": 2}
    sv_enum_typename = {"opcode": "abi2_opcode_e", "engine": "abi2_engine_e",
                        "pad_mode": "abi2_pad_e", "buffer": "abi2_buffer_e",
                        "kernel_code": "abi2_kernel_code_e",
                        "section_type": "abi2_section_type_e",
                        "parameter_type": "abi2_parameter_type_e",
                        "weight_layout": "abi2_weight_layout_e"}
    for enum_name, width in sv_enum_width.items():
        values = list(schema["enums"][enum_name]["values"].items())
        lines.append(f"  typedef enum logic [{width - 1}:0] {{")
        for index, (name, value) in enumerate(values):
            comma = "," if index != len(values) - 1 else ""
            lines.append(f"    ABI2_{c_ident(enum_name)}_{c_ident(name)} = {sv_hex(width, value)}{comma}")
        lines.append(f"  }} {sv_enum_typename[enum_name]};")
        lines.append("")
    lines.extend([
        "  // Packed so raw[31:0] is W0 and CPU bus order is W0,W1,W2,W3.",
        "  typedef struct packed {",
        "    logic [31:0] w3;",
        "    logic [31:0] w2;",
        "    logic [31:0] w1;",
        "    logic [31:0] w0;",
        "  } abi2_descriptor_raw_t;",
        "",
        "  typedef logic [127:0] abi2_parameter_record_raw_t;",
        "",
    ])
    for field in schema["image_header"]["fields"]:
        name = c_ident(field["name"])
        lines.append(f"  localparam int unsigned IMAGE_{name}_OFFSET = {field['offset']};")
        lines.append(f"  localparam int unsigned IMAGE_{name}_BYTES = {field['bytes']};")
    lines.append("")
    for field in schema["descriptor"]["fields"]:
        name = c_ident(field["name"])
        mask = ((1 << field["width"]) - 1) << field["lsb"]
        lines.append(f"  localparam int unsigned DESC_{name}_WORD = {field['word']};")
        lines.append(f"  localparam int unsigned DESC_{name}_SHIFT = {field['lsb']};")
        lines.append(f"  localparam logic [31:0] DESC_{name}_MASK = 32'h{mask:08x};")
        if "minimum" in field:
            lines.append(f"  localparam int unsigned DESC_{name}_MIN = {field['minimum']};")
        if "maximum" in field:
            lines.append(f"  localparam int unsigned DESC_{name}_MAX = {field['maximum']};")
        if "required_value" in field:
            lines.append(f"  localparam int unsigned DESC_{name}_REQUIRED_VALUE = {field['required_value']};")
        if "multiple_of" in field:
            lines.append(f"  localparam int unsigned DESC_{name}_MULTIPLE_OF = {field['multiple_of']};")
    lines.extend([
        "",
        f"  localparam int unsigned PARAMETER_TYPE_LSB = {schema['parameter_record']['ptype']['lsb']};",
        f"  localparam int unsigned PARAMETER_VERSION_LSB = {schema['parameter_record']['pversion']['lsb']};",
        f"  localparam logic [3:0] PARAMETER_RECORD_VERSION = 4'h{schema['versions']['parameter_record_version']:x};",
        "",
    ])
    for ptype in schema["parameter_record"]["types"]:
        for field in ptype["fields"]:
            prefix = f"PARAM_{c_ident(ptype['name'])}_{c_ident(field['name'])}"
            lines.append(f"  localparam int unsigned {prefix}_LSB = {field['lsb']};")
            lines.append(f"  localparam int unsigned {prefix}_WIDTH = {field['width']};")
            if "minimum" in field:
                lines.append(f"  localparam int unsigned {prefix}_MIN = {field['minimum']};")
            if "maximum" in field:
                lines.append(f"  localparam int unsigned {prefix}_MAX = {field['maximum']};")
            if "required_ref" in field:
                lines.append(
                    f"  localparam int unsigned {prefix}_REQUIRED_VALUE = "
                    f"{resolve_ref(schema, field['required_ref'])};"
                )
            if "required_value" in field:
                lines.append(f"  localparam int unsigned {prefix}_REQUIRED_VALUE = {field['required_value']};")
            if "multiple_of" in field:
                lines.append(f"  localparam int unsigned {prefix}_MULTIPLE_OF = {field['multiple_of']};")
    lines.extend([
        "",
        "  function automatic logic [1:0] a8_byte_select(input logic [12:0] logical_entry);",
        "    return logical_entry[1:0];",
        "  endfunction",
        "",
        "  function automatic logic [10:0] a8_row(input logic [12:0] logical_entry);",
        "    return logical_entry[12:2];",
        "  endfunction",
        "",
        "  function automatic logic a8_entry_valid(input abi2_buffer_e buffer_sel,",
        "                                            input logic [12:0] logical_entry);",
        "    if ((buffer_sel == ABI2_BUFFER_ACT_SRC) || (buffer_sel == ABI2_BUFFER_ACT_DST))",
        "      return logical_entry < ACTIVATION_ENTRIES_PER_BANK;",
        "    return logical_entry < F1_ENTRIES_PER_BANK;",
        "  endfunction",
        "",
        "  function automatic logic [8:0] weight_row(input logic [12:0] byte_address);",
        "    return byte_address[12:4];",
        "  endfunction",
        "",
        "  function automatic logic [1:0] weight_bank(input logic [12:0] byte_address);",
        "    return byte_address[3:2];",
        "  endfunction",
        "",
        "  function automatic logic [1:0] weight_byte(input logic [12:0] byte_address);",
        "    return byte_address[1:0];",
        "  endfunction",
        "",
        "  function automatic logic weight_base_valid(input logic [12:0] byte_address,",
        "                                                input abi2_opcode_e opcode);",
        "    case (opcode)",
        "      ABI2_OPCODE_DWCONV: return byte_address[1:0] == 2'b00;",
        "      ABI2_OPCODE_CONV2D, ABI2_OPCODE_PWCONV, ABI2_OPCODE_FC:",
        "        return byte_address[3:0] == 4'b0000;",
        "      default: return 1'b0;",
        "    endcase",
        "  endfunction",
        "",
        "  function automatic logic [1:0] parameter_bank(input logic [10:0] record_index);",
        "    return record_index[1:0];",
        "  endfunction",
        "",
        "  function automatic logic [8:0] parameter_row(input logic [10:0] record_index);",
        "    return record_index[10:2];",
        "  endfunction",
        "",
        "  function automatic logic op_header_range_valid(input logic [10:0] record_index,",
        "                                                 input logic [7:0] body_count);",
        "    logic [11:0] end_index;",
        "    begin",
        "      end_index = {1'b0, record_index} + 12'd1 + {4'b0, body_count};",
        "      return (record_index[1:0] == OP_HEADER_INDEX_MOD4) &&",
        "             (end_index <= PARAMETER_RECORD_COUNT);",
        "    end",
        "  endfunction",
        "",
        "endpackage",
        "",
    ])
    return "\n".join(lines)


def generated_files(schema: dict[str, Any], digest: str) -> dict[str, str]:
    return {
        "kws_npu_abi2.py": generate_python(schema, digest),
        "kws_npu_abi2.h": generate_c(schema, digest),
        "kws_npu_abi2_pkg.sv": generate_sv(schema, digest),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--schema", type=Path, default=DEFAULT_SCHEMA)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--check", action="store_true",
                        help="fail if checked-in generated files differ")
    args = parser.parse_args(argv)
    try:
        schema, digest = load_schema(args.schema)
        validate_schema(schema)
        files = generated_files(schema, digest)
        if args.check:
            mismatches = []
            for name, expected in files.items():
                path = args.out / name
                if not path.is_file() or path.read_text(encoding="utf-8") != expected:
                    mismatches.append(name)
            if mismatches:
                raise SchemaError("generated ABI-2 bindings are stale: " + ", ".join(mismatches))
        else:
            args.out.mkdir(parents=True, exist_ok=True)
            for name, content in files.items():
                (args.out / name).write_text(content, encoding="utf-8", newline="\n")
        print(f"ABI-2 schema OK: sha256={digest}; files={len(files)}")
        return 0
    except (OSError, SchemaError) as exc:
        print(f"ABI-2 generation failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
