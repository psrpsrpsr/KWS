"""Generated from spec/abi2/kws_npu_abi2.json; do not edit."""
from __future__ import annotations

import binascii
import hashlib
import json
import struct

SCHEMA_SHA256 = 'a42ce535663699895b324ba24a35d9a6fe212e72b58b3fa4bae2bbc101c2995b'
SCHEMA_REVISION = 8
IMAGE_ABI_MAJOR = 2
IMAGE_ABI_MINOR = 1
IMAGE_ABI_LEGACY_MINOR = 0
IMAGE_FLAG_CAUSAL_W_REQUIRED = 2
DESCRIPTOR_ABI_MAJOR = 2
PARAMETER_ABI_MAJOR = 2
PARAMETER_RECORD_VERSION = 0
NUMERIC_PROFILE = 2
OUTPUT_MATH_VERSION = 1
ACCUMULATOR_BITS = 32
NUMERATOR_BITS = 64
RNE_SHIFT_MIN = 0
RNE_SHIFT_MAX = 63
A8_MIN = -128
A8_MAX = 127
LUT_ADDRESS_BIAS = 128
LUT_ENTRY_COUNT = 256
POOL_RUNTIME_DIVIDE_COUNT = 0
RESADD_MAX_BRANCHES = 3
IMAGE_HEADER_BYTES = 64
SECTION_ENTRY_BYTES = 32
DESCRIPTOR_BYTES = 16
PARAMETER_RECORD_BYTES = 16
DESC_COUNT_MAX = 96
PRODUCTION_DESC_COUNT = 69
A8_ENTRY_BYTES = 1
SPAD_BANK_COUNT = 4
SPAD_WORD_BYTES = 4
ACTIVATION_ENTRIES_PER_BANK = 8192
F1_ENTRIES_PER_BANK = 512
SSN_GROUP_COUNT = 5
INPUT_ELEMENTS = 4040
OUTPUT_ELEMENTS = 12
OUTPUT_DMA_BYTES = 16
WEIGHT_BYTES = 8192
PARAMETER_RECORD_COUNT = 2048
WEIGHT_BANK_SECTION_BYTES = 2048
WEIGHT_USED_ALIGNMENT = 4
PARAMETER_BANK_SECTION_BYTES = 8192
PARAMETER_USED_ALIGNMENT = 16
LUT_BACKING_SECTION_BYTES = 3072
LUT_USED_ALIGNMENT = 256
OP_HEADER_INDEX_MOD4 = 3
HEADER_CRC_COVERAGE_START = 0
HEADER_CRC_COVERAGE_END = 48
PARAMETER_TYPE_LSB = 124
PARAMETER_VERSION_LSB = 120
DESC_FUSE_BN_REQUIRED_VALUE = 0
DESC_STRIDE_W_2_REQUIRED_VALUE = 0
DESC_CIN_MIN = 1
DESC_CIN_MAX = 32
DESC_COUT_MIN = 1
DESC_COUT_MAX = 32
DESC_HIN_MIN = 1
DESC_HIN_MAX = 40
DESC_HOUT_MIN = 1
DESC_HOUT_MAX = 40
DESC_WIDTH_MIN = 1
DESC_WIDTH_MAX = 101
PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE = 2
PARAM_OP_HEADER_LUT_ID_MAX = 11
PARAM_OP_HEADER_BRANCH_COUNT_M1_MAX = 2
PARAM_OP_HEADER_OUTPUT_CHANNELS_MIN = 1
PARAM_OP_HEADER_OUTPUT_CHANNELS_MAX = 32
PARAM_OP_HEADER_GROUP_COUNT_MAX = 5
PARAM_AFFINE_OC_MULTIPLIER_MIN = 0
PARAM_AFFINE_OC_SHIFT_MAX = 63
PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE = 0
PARAM_SSN_CG_SHIFT_MAX = 63
PARAM_SSN_CG_FLAGS_REQUIRED_VALUE = 0
PARAM_SCALE_MULTIPLIER_MIN = 0
PARAM_SCALE_SHIFT_MAX = 63
PARAM_SCALE_DIVISOR_MIN = 1
PARAM_SCALE_BRANCH_ID_MAX = 2
PARAM_SCALE_FLAGS_REQUIRED_VALUE = 0
PARAM_LUT_META_LUT_BASE_BYTE_MAX = 2816
PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF = 256
PARAM_LUT_META_LUT_ID_MAX = 11
PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE = 256
ENUMS = {'opcode': {'NOP': 0,
            'CONV2D': 1,
            'PWCONV': 2,
            'DWCONV': 3,
            'AVGPOOL_H': 4,
            'GAP_W': 5,
            'RESADD': 6,
            'FC': 7,
            'COPY': 8},
 'engine': {'CTRL': 0, 'NFU': 1, 'CIM': 2, 'ILLEGAL': 3},
 'pad_mode': {'VALID': 0, 'SAME_ZERO': 1, 'VALID_H_SAME_W': 2, 'ILLEGAL': 3},
 'buffer': {'ACT_SRC': 0, 'ACT_DST': 1, 'F1_P0': 2, 'F1_P1': 3},
 'kernel_code': {'K1': 0, 'K3': 1, 'K5': 2, 'ILLEGAL': 3},
 'section_type': {'DESCRIPTOR': 1,
                  'WEIGHT_BANK0': 16,
                  'WEIGHT_BANK1': 17,
                  'WEIGHT_BANK2': 18,
                  'WEIGHT_BANK3': 19,
                  'PARAMETER_BANK0': 32,
                  'PARAMETER_BANK1': 33,
                  'PARAMETER_BANK2': 34,
                  'PARAMETER_BANK3': 35,
                  'LUT_BACKING': 48,
                  'MODEL_METADATA': 64,
                  'TRACE_HASH': 65},
 'parameter_type': {'OP_HEADER': 0, 'AFFINE_OC': 1, 'SSN_CG': 2, 'SCALE': 3, 'LUT_META': 4},
 'weight_layout': {'DENSE_OHWI': 0, 'DEPTHWISE_HWC': 1}}
ENUM_WIDTHS = {'opcode': 5,
 'engine': 2,
 'pad_mode': 2,
 'buffer': 2,
 'kernel_code': 2,
 'section_type': 16,
 'parameter_type': 4,
 'weight_layout': 2}
OPCODES = ENUMS['opcode']
ENGINES = ENUMS['engine']
PADS = ENUMS['pad_mode']
BUFFERS = ENUMS['buffer']
KERNEL_CODES = ENUMS['kernel_code']
KERNEL_SIZE_BY_CODE = {KERNEL_CODES['K1']: 1, KERNEL_CODES['K3']: 3, KERNEL_CODES['K5']: 5}
SECTION_TYPES = ENUMS['section_type']
PARAMETER_TYPES = ENUMS['parameter_type']
WEIGHT_LAYOUTS = ENUMS['weight_layout']
DENSE_WEIGHT_LAYOUT = WEIGHT_LAYOUTS['DENSE_OHWI']
DEPTHWISE_WEIGHT_LAYOUT = WEIGHT_LAYOUTS['DEPTHWISE_HWC']
A8_BUFFER_CAPACITY = {
    BUFFERS['ACT_SRC']: ACTIVATION_ENTRIES_PER_BANK,
    BUFFERS['ACT_DST']: ACTIVATION_ENTRIES_PER_BANK,
    BUFFERS['F1_P0']: F1_ENTRIES_PER_BANK,
    BUFFERS['F1_P1']: F1_ENTRIES_PER_BANK,
}
SECTION_EXACT_BYTES = {
    SECTION_TYPES['WEIGHT_BANK0']: WEIGHT_BANK_SECTION_BYTES,
    SECTION_TYPES['WEIGHT_BANK1']: WEIGHT_BANK_SECTION_BYTES,
    SECTION_TYPES['WEIGHT_BANK2']: WEIGHT_BANK_SECTION_BYTES,
    SECTION_TYPES['WEIGHT_BANK3']: WEIGHT_BANK_SECTION_BYTES,
    SECTION_TYPES['PARAMETER_BANK0']: PARAMETER_BANK_SECTION_BYTES,
    SECTION_TYPES['PARAMETER_BANK1']: PARAMETER_BANK_SECTION_BYTES,
    SECTION_TYPES['PARAMETER_BANK2']: PARAMETER_BANK_SECTION_BYTES,
    SECTION_TYPES['PARAMETER_BANK3']: PARAMETER_BANK_SECTION_BYTES,
    SECTION_TYPES['LUT_BACKING']: LUT_BACKING_SECTION_BYTES,
}
ENGINE_OPCODE_COMPATIBILITY = {'NOP': ['CTRL'],
 'CONV2D': ['NFU', 'CIM'],
 'PWCONV': ['NFU', 'CIM'],
 'DWCONV': ['NFU'],
 'AVGPOOL_H': ['NFU'],
 'GAP_W': ['NFU'],
 'RESADD': ['NFU'],
 'FC': ['NFU', 'CIM'],
 'COPY': ['NFU']}
WEIGHT_BASE_ALIGNMENT = {'CONV2D': 16, 'PWCONV': 16, 'FC': 16, 'DWCONV': 4}
WEIGHT_MAPPING_KAT = [{'address': 0, 'row': 0, 'bank': 0, 'byte': 0},
 {'address': 3, 'row': 0, 'bank': 0, 'byte': 3},
 {'address': 4, 'row': 0, 'bank': 1, 'byte': 0},
 {'address': 15, 'row': 0, 'bank': 3, 'byte': 3},
 {'address': 16, 'row': 1, 'bank': 0, 'byte': 0},
 {'address': 31, 'row': 1, 'bank': 3, 'byte': 3}]
WEIGHT_LAYOUT_KAT = {'dense_oihw_to_ohwi': {'shape': {'cout': 2, 'cin': 2, 'kernel_h': 3, 'kernel_w': 3},
                        'source': [1,
                                   2,
                                   3,
                                   4,
                                   5,
                                   6,
                                   7,
                                   8,
                                   9,
                                   10,
                                   11,
                                   12,
                                   13,
                                   14,
                                   15,
                                   16,
                                   17,
                                   18,
                                   19,
                                   20,
                                   21,
                                   22,
                                   23,
                                   24,
                                   25,
                                   26,
                                   27,
                                   28,
                                   29,
                                   30,
                                   31,
                                   32,
                                   33,
                                   34,
                                   35,
                                   36],
                        'target': [1,
                                   10,
                                   2,
                                   11,
                                   3,
                                   12,
                                   4,
                                   13,
                                   5,
                                   14,
                                   6,
                                   15,
                                   7,
                                   16,
                                   8,
                                   17,
                                   9,
                                   18,
                                   19,
                                   28,
                                   20,
                                   29,
                                   21,
                                   30,
                                   22,
                                   31,
                                   23,
                                   32,
                                   24,
                                   33,
                                   25,
                                   34,
                                   26,
                                   35,
                                   27,
                                   36]},
 'depthwise_c1hw_to_hwc': {'shape': {'channels': 2, 'kernel_h': 3, 'kernel_w': 3},
                           'source': [1,
                                      2,
                                      3,
                                      4,
                                      5,
                                      6,
                                      7,
                                      8,
                                      9,
                                      10,
                                      11,
                                      12,
                                      13,
                                      14,
                                      15,
                                      16,
                                      17,
                                      18],
                           'target': [1,
                                      10,
                                      2,
                                      11,
                                      3,
                                      12,
                                      4,
                                      13,
                                      5,
                                      14,
                                      6,
                                      15,
                                      7,
                                      16,
                                      8,
                                      17,
                                      9,
                                      18]}}
NUMERIC_OUTPUT_KAT = {'signed_rne': [{'name': 'positive_half_even', 'numerator': 5, 'shift': 1, 'result': 2},
                {'name': 'positive_half_odd', 'numerator': 7, 'shift': 1, 'result': 4},
                {'name': 'negative_half_even', 'numerator': -5, 'shift': 1, 'result': -2},
                {'name': 'negative_half_odd', 'numerator': -7, 'shift': 1, 'result': -4},
                {'name': 'shift_zero', 'numerator': -123, 'shift': 0, 'result': -123},
                {'name': 'shift_63_max',
                 'numerator': 9223372036854775807,
                 'shift': 63,
                 'result': 1},
                {'name': 'shift_63_min',
                 'numerator': -9223372036854775808,
                 'shift': 63,
                 'result': -1}],
 'ordinary': {'mac_sum': 5, 'bias': 1, 'multiplier': 3, 'shift': 2, 'relu': False, 'result': 4},
 'ordinary_saturation': {'mac_sum': 200,
                         'bias': 0,
                         'multiplier': 1,
                         'shift': 0,
                         'relu': False,
                         'result': 127},
 'ssn_group': [{'h': 0, 'hout': 3, 'group': 0},
               {'h': 2, 'hout': 3, 'group': 3},
               {'h': 4, 'hout': 5, 'group': 4}],
 'ssn': {'mac_sum': -3,
         'multiplier': -2,
         'offset_prime': 1,
         'shift': 1,
         'relu': False,
         'result': 4},
 'resadd': {'inputs': [1, 1],
            'multipliers': [1, 1],
            'shifts': [1, 2],
            'relu': False,
            'common_shift': 2,
            'numerator': 3,
            'result': 1},
 'pool_no_double_divide': {'sum': 12,
                           'multiplier': 1,
                           'shift': 1,
                           'divisor': 3,
                           'relu': False,
                           'result': 6},
 'lut_address': [{'input': -128, 'address': 0}, {'input': 127, 'address': 255}],
 'temporal_lut': {'mac_sum': 200,
                  'bias': 0,
                  'multiplier': 1,
                  'shift': 0,
                  'pre_lut': 127,
                  'address': 255,
                  'lut_output': -7},
 'copy': {'input': -128, 'result': -128}}
IMAGE_HEADER_FIELDS = [{'name': 'magic', 'offset': 0, 'bytes': 8, 'kind': 'bytes', 'constant_hex': '4b57534e50553200'},
 {'name': 'header_bytes', 'offset': 8, 'bytes': 2, 'kind': 'uint', 'constant': 64},
 {'name': 'image_abi_major', 'offset': 10, 'bytes': 1, 'kind': 'uint', 'constant': 2},
 {'name': 'image_abi_minor', 'offset': 11, 'bytes': 1, 'kind': 'uint', 'allowed_values': [0, 1]},
 {'name': 'descriptor_abi_major', 'offset': 12, 'bytes': 1, 'kind': 'uint', 'constant': 2},
 {'name': 'parameter_abi_major', 'offset': 13, 'bytes': 1, 'kind': 'uint', 'constant': 2},
 {'name': 'numeric_profile', 'offset': 14, 'bytes': 1, 'kind': 'uint', 'constant': 2},
 {'name': 'flags', 'offset': 15, 'bytes': 1, 'kind': 'uint', 'allowed_mask': 3},
 {'name': 'model_id', 'offset': 16, 'bytes': 4, 'kind': 'uint'},
 {'name': 'program_id', 'offset': 20, 'bytes': 4, 'kind': 'uint'},
 {'name': 'descriptor_count',
  'offset': 24,
  'bytes': 2,
  'kind': 'uint',
  'minimum': 1,
  'maximum': 96},
 {'name': 'section_count', 'offset': 26, 'bytes': 2, 'kind': 'uint', 'minimum': 1},
 {'name': 'total_bytes', 'offset': 28, 'bytes': 4, 'kind': 'uint', 'minimum': 64},
 {'name': 'manifest_hash128', 'offset': 32, 'bytes': 16, 'kind': 'bytes'},
 {'name': 'header_crc32', 'offset': 48, 'bytes': 4, 'kind': 'uint', 'computed': True},
 {'name': 'reserved',
  'offset': 52,
  'bytes': 12,
  'kind': 'bytes',
  'constant_hex': '000000000000000000000000'}]
IMAGE_HEADER_OFFSETS = {field['name']: field['offset'] for field in IMAGE_HEADER_FIELDS}
DESCRIPTOR_FIELDS = [{'name': 'opcode', 'word': 0, 'lsb': 0, 'width': 5, 'kind': 'uint', 'enum': 'opcode'},
 {'name': 'engine', 'word': 0, 'lsb': 5, 'width': 2, 'kind': 'uint', 'enum': 'engine'},
 {'name': 'last', 'word': 0, 'lsb': 7, 'width': 1, 'kind': 'bool'},
 {'name': 'phase_barrier', 'word': 0, 'lsb': 8, 'width': 1, 'kind': 'bool'},
 {'name': 'swap_on_done', 'word': 0, 'lsb': 9, 'width': 1, 'kind': 'bool'},
 {'name': 'has_shortcut', 'word': 0, 'lsb': 10, 'width': 1, 'kind': 'bool'},
 {'name': 'fuse_bias', 'word': 0, 'lsb': 11, 'width': 1, 'kind': 'bool'},
 {'name': 'fuse_bn', 'word': 0, 'lsb': 12, 'width': 1, 'kind': 'bool', 'required_value': 0},
 {'name': 'fuse_ssn', 'word': 0, 'lsb': 13, 'width': 1, 'kind': 'bool'},
 {'name': 'fuse_relu', 'word': 0, 'lsb': 14, 'width': 1, 'kind': 'bool'},
 {'name': 'fuse_silu', 'word': 0, 'lsb': 15, 'width': 1, 'kind': 'bool'},
 {'name': 'dilation_log2', 'word': 0, 'lsb': 16, 'width': 2, 'kind': 'uint'},
 {'name': 'pad_mode', 'word': 0, 'lsb': 18, 'width': 2, 'kind': 'uint', 'enum': 'pad_mode'},
 {'name': 'stride_h_2', 'word': 0, 'lsb': 20, 'width': 1, 'kind': 'bool'},
 {'name': 'stride_w_2', 'word': 0, 'lsb': 21, 'width': 1, 'kind': 'bool', 'required_value': 0},
 {'name': 'kernel_h_code', 'word': 0, 'lsb': 22, 'width': 2, 'kind': 'uint', 'enum': 'kernel_code'},
 {'name': 'kernel_w_code', 'word': 0, 'lsb': 24, 'width': 2, 'kind': 'uint', 'enum': 'kernel_code'},
 {'name': 'causal_w', 'word': 0, 'lsb': 26, 'width': 1, 'kind': 'bool', 'default': 0},
 {'name': 'reserved_w0', 'word': 0, 'lsb': 27, 'width': 5, 'kind': 'reserved'},
 {'name': 'cin', 'word': 1, 'lsb': 0, 'width': 6, 'kind': 'uint', 'minimum': 1, 'maximum': 32},
 {'name': 'cout', 'word': 1, 'lsb': 6, 'width': 6, 'kind': 'uint', 'minimum': 1, 'maximum': 32},
 {'name': 'hin', 'word': 1, 'lsb': 12, 'width': 6, 'kind': 'uint', 'minimum': 1, 'maximum': 40},
 {'name': 'hout', 'word': 1, 'lsb': 18, 'width': 6, 'kind': 'uint', 'minimum': 1, 'maximum': 40},
 {'name': 'width', 'word': 1, 'lsb': 24, 'width': 7, 'kind': 'uint', 'minimum': 1, 'maximum': 101},
 {'name': 'reserved_w1', 'word': 1, 'lsb': 31, 'width': 1, 'kind': 'reserved'},
 {'name': 'src_base',
  'word': 2,
  'lsb': 0,
  'width': 13,
  'kind': 'uint',
  'unit_ref': 'address_units.descriptor_src_base'},
 {'name': 'dst_base',
  'word': 2,
  'lsb': 13,
  'width': 13,
  'kind': 'uint',
  'unit_ref': 'address_units.descriptor_dst_base'},
 {'name': 'src_sel', 'word': 2, 'lsb': 26, 'width': 2, 'kind': 'uint', 'enum': 'buffer'},
 {'name': 'dst_sel', 'word': 2, 'lsb': 28, 'width': 2, 'kind': 'uint', 'enum': 'buffer'},
 {'name': 'aux_sel', 'word': 2, 'lsb': 30, 'width': 2, 'kind': 'uint', 'enum': 'buffer'},
 {'name': 'weight_base',
  'word': 3,
  'lsb': 0,
  'width': 13,
  'kind': 'uint',
  'unit_ref': 'address_units.descriptor_weight_base'},
 {'name': 'param_base',
  'word': 3,
  'lsb': 13,
  'width': 11,
  'kind': 'uint',
  'unit_ref': 'address_units.descriptor_param_base'},
 {'name': 'reserved_w3', 'word': 3, 'lsb': 24, 'width': 8, 'kind': 'reserved'}]
DESCRIPTOR_FIELD_BY_NAME = {field['name']: field for field in DESCRIPTOR_FIELDS}
PARAMETER_LAYOUTS = {'OP_HEADER': [{'name': 'op_profile', 'lsb': 0, 'width': 8, 'kind': 'uint', 'required': 2},
               {'name': 'body_count', 'lsb': 8, 'width': 8, 'kind': 'uint'},
               {'name': 'lut_id', 'lsb': 16, 'width': 4, 'kind': 'uint', 'maximum': 11},
               {'name': 'branch_count_m1', 'lsb': 20, 'width': 2, 'kind': 'uint', 'maximum': 2},
               {'name': 'output_channels',
                'lsb': 22,
                'width': 16,
                'kind': 'uint',
                'minimum': 1,
                'maximum': 32},
               {'name': 'group_count', 'lsb': 38, 'width': 16, 'kind': 'uint', 'maximum': 5}],
 'AFFINE_OC': [{'name': 'bias', 'lsb': 0, 'width': 32, 'kind': 'sint'},
               {'name': 'multiplier', 'lsb': 32, 'width': 32, 'kind': 'sint', 'minimum': 0},
               {'name': 'shift', 'lsb': 64, 'width': 6, 'kind': 'uint', 'maximum': 63},
               {'name': 'flags', 'lsb': 70, 'width': 3, 'kind': 'uint', 'required': 0}],
 'SSN_CG': [{'name': 'multiplier', 'lsb': 0, 'width': 32, 'kind': 'sint'},
            {'name': 'offset', 'lsb': 32, 'width': 64, 'kind': 'sint'},
            {'name': 'shift', 'lsb': 96, 'width': 6, 'kind': 'uint', 'maximum': 63},
            {'name': 'flags', 'lsb': 102, 'width': 3, 'kind': 'uint', 'required': 0}],
 'SCALE': [{'name': 'multiplier', 'lsb': 0, 'width': 32, 'kind': 'sint', 'minimum': 0},
           {'name': 'shift', 'lsb': 32, 'width': 6, 'kind': 'uint', 'maximum': 63},
           {'name': 'divisor', 'lsb': 38, 'width': 8, 'kind': 'uint', 'minimum': 1},
           {'name': 'branch_id', 'lsb': 46, 'width': 2, 'kind': 'uint', 'maximum': 2},
           {'name': 'flags', 'lsb': 48, 'width': 8, 'kind': 'uint', 'required': 0}],
 'LUT_META': [{'name': 'lut_base_byte',
               'lsb': 0,
               'width': 12,
               'kind': 'uint',
               'maximum': 2816,
               'multiple_of': 256},
              {'name': 'lut_id', 'lsb': 12, 'width': 4, 'kind': 'uint', 'maximum': 11},
              {'name': 'lut_bytes', 'lsb': 16, 'width': 16, 'kind': 'uint', 'required': 256},
              {'name': 'lut_hash32', 'lsb': 32, 'width': 32, 'kind': 'uint'}]}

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
