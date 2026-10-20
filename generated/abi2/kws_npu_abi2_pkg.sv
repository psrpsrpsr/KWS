// Generated from spec/abi2/kws_npu_abi2.json; do not edit.
package kws_npu_abi2_pkg;

  localparam logic [255:0] ABI2_SCHEMA_SHA256 = 256'ha42ce535663699895b324ba24a35d9a6fe212e72b58b3fa4bae2bbc101c2995b;
  localparam int unsigned ABI2_SCHEMA_REVISION = 8;
  localparam int unsigned IMAGE_ABI_MAJOR = 2;
  localparam int unsigned IMAGE_ABI_MINOR = 1;
  localparam int unsigned IMAGE_ABI_LEGACY_MINOR = 0;
  localparam logic [7:0] IMAGE_FLAG_CAUSAL_W_REQUIRED = 8'd2;
  localparam int unsigned DESCRIPTOR_ABI_MAJOR = 2;
  localparam int unsigned PARAMETER_ABI_MAJOR = 2;
  localparam logic [7:0] NUMERIC_PROFILE_W8A8_SYM_RNE = 8'h02;
  localparam int unsigned OUTPUT_MATH_VERSION = 1;
  localparam int unsigned ACCUMULATOR_BITS = 32;
  localparam int unsigned NUMERATOR_BITS = 64;
  localparam int unsigned RNE_SHIFT_MIN = 0;
  localparam int unsigned RNE_SHIFT_MAX = 63;
  localparam int signed A8_MIN = -128;
  localparam int signed A8_MAX = 127;
  localparam int unsigned LUT_ADDRESS_BIAS = 128;
  localparam int unsigned LUT_ENTRY_COUNT = 256;
  localparam int unsigned POOL_RUNTIME_DIVIDE_COUNT = 0;
  localparam int unsigned RESADD_MAX_BRANCHES = 3;
  localparam logic signed [63:0] RNE_KAT_POS_HALF_ODD_NUMERATOR = 64'sd7;
  localparam int unsigned RNE_KAT_POS_HALF_ODD_SHIFT = 1;
  localparam logic signed [63:0] RNE_KAT_POS_HALF_ODD_RESULT = 64'sd4;
  localparam logic signed [63:0] RNE_KAT_NEG_HALF_ODD_NUMERATOR = -64'sd7;
  localparam logic signed [63:0] RNE_KAT_NEG_HALF_ODD_RESULT = -64'sd4;
  localparam logic [63:0] IMAGE_MAGIC_LE = 64'h003255504e53574b;
  localparam logic [31:0] HEADER_CRC32_POLY_REFLECTED = 32'hedb88320;
  localparam logic [31:0] HEADER_CRC32_INIT = 32'hffffffff;
  localparam logic [31:0] HEADER_CRC32_XOROUT = 32'hffffffff;
  localparam logic [31:0] HEADER_CRC32_CHECK = 32'hcbf43926;
  localparam int unsigned HEADER_CRC32_COVERAGE_START = 0;
  localparam int unsigned HEADER_CRC32_COVERAGE_END = 48;
  localparam int unsigned IMAGE_HEADER_BYTES = 64;
  localparam int unsigned SECTION_ENTRY_BYTES = 32;
  localparam int unsigned DESCRIPTOR_BYTES = 16;
  localparam int unsigned PARAMETER_RECORD_BYTES = 16;
  localparam int unsigned A8_ENTRY_BYTES = 1;
  localparam int unsigned SPAD_BANK_COUNT = 4;
  localparam int unsigned SPAD_WORD_BYTES = 4;
  localparam int unsigned OUTPUT_DMA_BYTES = 16;
  localparam int unsigned DESCRIPTOR_COUNT_MAX = 96;
  localparam int unsigned PRODUCTION_DESCRIPTOR_COUNT = 69;
  localparam int unsigned WEIGHT_BYTES = 8192;
  localparam int unsigned ACTIVATION_ENTRIES_PER_BANK = 8192;
  localparam int unsigned F1_ENTRIES_PER_BANK = 512;
  localparam int unsigned SSN_GROUP_COUNT = 5;
  localparam int unsigned INPUT_ELEMENTS = 4040;
  localparam int unsigned OUTPUT_ELEMENTS = 12;
  localparam int unsigned PARAMETER_RECORD_COUNT = 2048;
  localparam int unsigned WEIGHT_BANK_SECTION_BYTES = 2048;
  localparam int unsigned PARAMETER_BANK_SECTION_BYTES = 8192;
  localparam int unsigned LUT_BACKING_SECTION_BYTES = 3072;
  localparam logic [1:0] OP_HEADER_INDEX_MOD4 = 2'd3;
  localparam int unsigned DENSE_WEIGHT_ALIGNMENT = 16;
  localparam int unsigned DW_WEIGHT_ALIGNMENT = 4;
  localparam int unsigned SSN_OFFSET_BITS = 64;
  localparam int unsigned DENSE_WEIGHT_LAYOUT_ID = 0;
  localparam int unsigned DEPTHWISE_WEIGHT_LAYOUT_ID = 1;

  typedef logic signed [7:0]  act8_t;
  typedef logic signed [7:0]  weight8_t;
  typedef logic signed [15:0] product16_t;
  typedef logic signed [31:0] acc32_t;
  typedef logic signed [63:0] numerator64_t;

  localparam logic [12:0] WEIGHT_KAT0_ADDRESS = 13'd0;
  localparam logic [8:0] WEIGHT_KAT0_ROW = 9'd0;
  localparam logic [1:0] WEIGHT_KAT0_BANK = 2'd0;
  localparam logic [1:0] WEIGHT_KAT0_BYTE = 2'd0;
  localparam logic [12:0] WEIGHT_KAT1_ADDRESS = 13'd3;
  localparam logic [8:0] WEIGHT_KAT1_ROW = 9'd0;
  localparam logic [1:0] WEIGHT_KAT1_BANK = 2'd0;
  localparam logic [1:0] WEIGHT_KAT1_BYTE = 2'd3;
  localparam logic [12:0] WEIGHT_KAT2_ADDRESS = 13'd4;
  localparam logic [8:0] WEIGHT_KAT2_ROW = 9'd0;
  localparam logic [1:0] WEIGHT_KAT2_BANK = 2'd1;
  localparam logic [1:0] WEIGHT_KAT2_BYTE = 2'd0;
  localparam logic [12:0] WEIGHT_KAT3_ADDRESS = 13'd15;
  localparam logic [8:0] WEIGHT_KAT3_ROW = 9'd0;
  localparam logic [1:0] WEIGHT_KAT3_BANK = 2'd3;
  localparam logic [1:0] WEIGHT_KAT3_BYTE = 2'd3;
  localparam logic [12:0] WEIGHT_KAT4_ADDRESS = 13'd16;
  localparam logic [8:0] WEIGHT_KAT4_ROW = 9'd1;
  localparam logic [1:0] WEIGHT_KAT4_BANK = 2'd0;
  localparam logic [1:0] WEIGHT_KAT4_BYTE = 2'd0;
  localparam logic [12:0] WEIGHT_KAT5_ADDRESS = 13'd31;
  localparam logic [8:0] WEIGHT_KAT5_ROW = 9'd1;
  localparam logic [1:0] WEIGHT_KAT5_BANK = 2'd3;
  localparam logic [1:0] WEIGHT_KAT5_BYTE = 2'd3;

  typedef enum logic [4:0] {
    ABI2_OPCODE_NOP = 5'h00,
    ABI2_OPCODE_CONV2D = 5'h01,
    ABI2_OPCODE_PWCONV = 5'h02,
    ABI2_OPCODE_DWCONV = 5'h03,
    ABI2_OPCODE_AVGPOOL_H = 5'h04,
    ABI2_OPCODE_GAP_W = 5'h05,
    ABI2_OPCODE_RESADD = 5'h06,
    ABI2_OPCODE_FC = 5'h07,
    ABI2_OPCODE_COPY = 5'h08
  } abi2_opcode_e;

  typedef enum logic [1:0] {
    ABI2_ENGINE_CTRL = 2'h0,
    ABI2_ENGINE_NFU = 2'h1,
    ABI2_ENGINE_CIM = 2'h2,
    ABI2_ENGINE_ILLEGAL = 2'h3
  } abi2_engine_e;

  typedef enum logic [1:0] {
    ABI2_PAD_MODE_VALID = 2'h0,
    ABI2_PAD_MODE_SAME_ZERO = 2'h1,
    ABI2_PAD_MODE_VALID_H_SAME_W = 2'h2,
    ABI2_PAD_MODE_ILLEGAL = 2'h3
  } abi2_pad_e;

  typedef enum logic [1:0] {
    ABI2_BUFFER_ACT_SRC = 2'h0,
    ABI2_BUFFER_ACT_DST = 2'h1,
    ABI2_BUFFER_F1_P0 = 2'h2,
    ABI2_BUFFER_F1_P1 = 2'h3
  } abi2_buffer_e;

  typedef enum logic [1:0] {
    ABI2_KERNEL_CODE_K1 = 2'h0,
    ABI2_KERNEL_CODE_K3 = 2'h1,
    ABI2_KERNEL_CODE_K5 = 2'h2,
    ABI2_KERNEL_CODE_ILLEGAL = 2'h3
  } abi2_kernel_code_e;

  typedef enum logic [15:0] {
    ABI2_SECTION_TYPE_DESCRIPTOR = 16'h0001,
    ABI2_SECTION_TYPE_WEIGHT_BANK0 = 16'h0010,
    ABI2_SECTION_TYPE_WEIGHT_BANK1 = 16'h0011,
    ABI2_SECTION_TYPE_WEIGHT_BANK2 = 16'h0012,
    ABI2_SECTION_TYPE_WEIGHT_BANK3 = 16'h0013,
    ABI2_SECTION_TYPE_PARAMETER_BANK0 = 16'h0020,
    ABI2_SECTION_TYPE_PARAMETER_BANK1 = 16'h0021,
    ABI2_SECTION_TYPE_PARAMETER_BANK2 = 16'h0022,
    ABI2_SECTION_TYPE_PARAMETER_BANK3 = 16'h0023,
    ABI2_SECTION_TYPE_LUT_BACKING = 16'h0030,
    ABI2_SECTION_TYPE_MODEL_METADATA = 16'h0040,
    ABI2_SECTION_TYPE_TRACE_HASH = 16'h0041
  } abi2_section_type_e;

  typedef enum logic [3:0] {
    ABI2_PARAMETER_TYPE_OP_HEADER = 4'h0,
    ABI2_PARAMETER_TYPE_AFFINE_OC = 4'h1,
    ABI2_PARAMETER_TYPE_SSN_CG = 4'h2,
    ABI2_PARAMETER_TYPE_SCALE = 4'h3,
    ABI2_PARAMETER_TYPE_LUT_META = 4'h4
  } abi2_parameter_type_e;

  typedef enum logic [1:0] {
    ABI2_WEIGHT_LAYOUT_DENSE_OHWI = 2'h0,
    ABI2_WEIGHT_LAYOUT_DEPTHWISE_HWC = 2'h1
  } abi2_weight_layout_e;

  // Packed so raw[31:0] is W0 and CPU bus order is W0,W1,W2,W3.
  typedef struct packed {
    logic [31:0] w3;
    logic [31:0] w2;
    logic [31:0] w1;
    logic [31:0] w0;
  } abi2_descriptor_raw_t;

  typedef logic [127:0] abi2_parameter_record_raw_t;

  localparam int unsigned IMAGE_MAGIC_OFFSET = 0;
  localparam int unsigned IMAGE_MAGIC_BYTES = 8;
  localparam int unsigned IMAGE_HEADER_BYTES_OFFSET = 8;
  localparam int unsigned IMAGE_HEADER_BYTES_BYTES = 2;
  localparam int unsigned IMAGE_IMAGE_ABI_MAJOR_OFFSET = 10;
  localparam int unsigned IMAGE_IMAGE_ABI_MAJOR_BYTES = 1;
  localparam int unsigned IMAGE_IMAGE_ABI_MINOR_OFFSET = 11;
  localparam int unsigned IMAGE_IMAGE_ABI_MINOR_BYTES = 1;
  localparam int unsigned IMAGE_DESCRIPTOR_ABI_MAJOR_OFFSET = 12;
  localparam int unsigned IMAGE_DESCRIPTOR_ABI_MAJOR_BYTES = 1;
  localparam int unsigned IMAGE_PARAMETER_ABI_MAJOR_OFFSET = 13;
  localparam int unsigned IMAGE_PARAMETER_ABI_MAJOR_BYTES = 1;
  localparam int unsigned IMAGE_NUMERIC_PROFILE_OFFSET = 14;
  localparam int unsigned IMAGE_NUMERIC_PROFILE_BYTES = 1;
  localparam int unsigned IMAGE_FLAGS_OFFSET = 15;
  localparam int unsigned IMAGE_FLAGS_BYTES = 1;
  localparam int unsigned IMAGE_MODEL_ID_OFFSET = 16;
  localparam int unsigned IMAGE_MODEL_ID_BYTES = 4;
  localparam int unsigned IMAGE_PROGRAM_ID_OFFSET = 20;
  localparam int unsigned IMAGE_PROGRAM_ID_BYTES = 4;
  localparam int unsigned IMAGE_DESCRIPTOR_COUNT_OFFSET = 24;
  localparam int unsigned IMAGE_DESCRIPTOR_COUNT_BYTES = 2;
  localparam int unsigned IMAGE_SECTION_COUNT_OFFSET = 26;
  localparam int unsigned IMAGE_SECTION_COUNT_BYTES = 2;
  localparam int unsigned IMAGE_TOTAL_BYTES_OFFSET = 28;
  localparam int unsigned IMAGE_TOTAL_BYTES_BYTES = 4;
  localparam int unsigned IMAGE_MANIFEST_HASH128_OFFSET = 32;
  localparam int unsigned IMAGE_MANIFEST_HASH128_BYTES = 16;
  localparam int unsigned IMAGE_HEADER_CRC32_OFFSET = 48;
  localparam int unsigned IMAGE_HEADER_CRC32_BYTES = 4;
  localparam int unsigned IMAGE_RESERVED_OFFSET = 52;
  localparam int unsigned IMAGE_RESERVED_BYTES = 12;

  localparam int unsigned DESC_OPCODE_WORD = 0;
  localparam int unsigned DESC_OPCODE_SHIFT = 0;
  localparam logic [31:0] DESC_OPCODE_MASK = 32'h0000001f;
  localparam int unsigned DESC_ENGINE_WORD = 0;
  localparam int unsigned DESC_ENGINE_SHIFT = 5;
  localparam logic [31:0] DESC_ENGINE_MASK = 32'h00000060;
  localparam int unsigned DESC_LAST_WORD = 0;
  localparam int unsigned DESC_LAST_SHIFT = 7;
  localparam logic [31:0] DESC_LAST_MASK = 32'h00000080;
  localparam int unsigned DESC_PHASE_BARRIER_WORD = 0;
  localparam int unsigned DESC_PHASE_BARRIER_SHIFT = 8;
  localparam logic [31:0] DESC_PHASE_BARRIER_MASK = 32'h00000100;
  localparam int unsigned DESC_SWAP_ON_DONE_WORD = 0;
  localparam int unsigned DESC_SWAP_ON_DONE_SHIFT = 9;
  localparam logic [31:0] DESC_SWAP_ON_DONE_MASK = 32'h00000200;
  localparam int unsigned DESC_HAS_SHORTCUT_WORD = 0;
  localparam int unsigned DESC_HAS_SHORTCUT_SHIFT = 10;
  localparam logic [31:0] DESC_HAS_SHORTCUT_MASK = 32'h00000400;
  localparam int unsigned DESC_FUSE_BIAS_WORD = 0;
  localparam int unsigned DESC_FUSE_BIAS_SHIFT = 11;
  localparam logic [31:0] DESC_FUSE_BIAS_MASK = 32'h00000800;
  localparam int unsigned DESC_FUSE_BN_WORD = 0;
  localparam int unsigned DESC_FUSE_BN_SHIFT = 12;
  localparam logic [31:0] DESC_FUSE_BN_MASK = 32'h00001000;
  localparam int unsigned DESC_FUSE_BN_REQUIRED_VALUE = 0;
  localparam int unsigned DESC_FUSE_SSN_WORD = 0;
  localparam int unsigned DESC_FUSE_SSN_SHIFT = 13;
  localparam logic [31:0] DESC_FUSE_SSN_MASK = 32'h00002000;
  localparam int unsigned DESC_FUSE_RELU_WORD = 0;
  localparam int unsigned DESC_FUSE_RELU_SHIFT = 14;
  localparam logic [31:0] DESC_FUSE_RELU_MASK = 32'h00004000;
  localparam int unsigned DESC_FUSE_SILU_WORD = 0;
  localparam int unsigned DESC_FUSE_SILU_SHIFT = 15;
  localparam logic [31:0] DESC_FUSE_SILU_MASK = 32'h00008000;
  localparam int unsigned DESC_DILATION_LOG2_WORD = 0;
  localparam int unsigned DESC_DILATION_LOG2_SHIFT = 16;
  localparam logic [31:0] DESC_DILATION_LOG2_MASK = 32'h00030000;
  localparam int unsigned DESC_PAD_MODE_WORD = 0;
  localparam int unsigned DESC_PAD_MODE_SHIFT = 18;
  localparam logic [31:0] DESC_PAD_MODE_MASK = 32'h000c0000;
  localparam int unsigned DESC_STRIDE_H_2_WORD = 0;
  localparam int unsigned DESC_STRIDE_H_2_SHIFT = 20;
  localparam logic [31:0] DESC_STRIDE_H_2_MASK = 32'h00100000;
  localparam int unsigned DESC_STRIDE_W_2_WORD = 0;
  localparam int unsigned DESC_STRIDE_W_2_SHIFT = 21;
  localparam logic [31:0] DESC_STRIDE_W_2_MASK = 32'h00200000;
  localparam int unsigned DESC_STRIDE_W_2_REQUIRED_VALUE = 0;
  localparam int unsigned DESC_KERNEL_H_CODE_WORD = 0;
  localparam int unsigned DESC_KERNEL_H_CODE_SHIFT = 22;
  localparam logic [31:0] DESC_KERNEL_H_CODE_MASK = 32'h00c00000;
  localparam int unsigned DESC_KERNEL_W_CODE_WORD = 0;
  localparam int unsigned DESC_KERNEL_W_CODE_SHIFT = 24;
  localparam logic [31:0] DESC_KERNEL_W_CODE_MASK = 32'h03000000;
  localparam int unsigned DESC_CAUSAL_W_WORD = 0;
  localparam int unsigned DESC_CAUSAL_W_SHIFT = 26;
  localparam logic [31:0] DESC_CAUSAL_W_MASK = 32'h04000000;
  localparam int unsigned DESC_RESERVED_W0_WORD = 0;
  localparam int unsigned DESC_RESERVED_W0_SHIFT = 27;
  localparam logic [31:0] DESC_RESERVED_W0_MASK = 32'hf8000000;
  localparam int unsigned DESC_CIN_WORD = 1;
  localparam int unsigned DESC_CIN_SHIFT = 0;
  localparam logic [31:0] DESC_CIN_MASK = 32'h0000003f;
  localparam int unsigned DESC_CIN_MIN = 1;
  localparam int unsigned DESC_CIN_MAX = 32;
  localparam int unsigned DESC_COUT_WORD = 1;
  localparam int unsigned DESC_COUT_SHIFT = 6;
  localparam logic [31:0] DESC_COUT_MASK = 32'h00000fc0;
  localparam int unsigned DESC_COUT_MIN = 1;
  localparam int unsigned DESC_COUT_MAX = 32;
  localparam int unsigned DESC_HIN_WORD = 1;
  localparam int unsigned DESC_HIN_SHIFT = 12;
  localparam logic [31:0] DESC_HIN_MASK = 32'h0003f000;
  localparam int unsigned DESC_HIN_MIN = 1;
  localparam int unsigned DESC_HIN_MAX = 40;
  localparam int unsigned DESC_HOUT_WORD = 1;
  localparam int unsigned DESC_HOUT_SHIFT = 18;
  localparam logic [31:0] DESC_HOUT_MASK = 32'h00fc0000;
  localparam int unsigned DESC_HOUT_MIN = 1;
  localparam int unsigned DESC_HOUT_MAX = 40;
  localparam int unsigned DESC_WIDTH_WORD = 1;
  localparam int unsigned DESC_WIDTH_SHIFT = 24;
  localparam logic [31:0] DESC_WIDTH_MASK = 32'h7f000000;
  localparam int unsigned DESC_WIDTH_MIN = 1;
  localparam int unsigned DESC_WIDTH_MAX = 101;
  localparam int unsigned DESC_RESERVED_W1_WORD = 1;
  localparam int unsigned DESC_RESERVED_W1_SHIFT = 31;
  localparam logic [31:0] DESC_RESERVED_W1_MASK = 32'h80000000;
  localparam int unsigned DESC_SRC_BASE_WORD = 2;
  localparam int unsigned DESC_SRC_BASE_SHIFT = 0;
  localparam logic [31:0] DESC_SRC_BASE_MASK = 32'h00001fff;
  localparam int unsigned DESC_DST_BASE_WORD = 2;
  localparam int unsigned DESC_DST_BASE_SHIFT = 13;
  localparam logic [31:0] DESC_DST_BASE_MASK = 32'h03ffe000;
  localparam int unsigned DESC_SRC_SEL_WORD = 2;
  localparam int unsigned DESC_SRC_SEL_SHIFT = 26;
  localparam logic [31:0] DESC_SRC_SEL_MASK = 32'h0c000000;
  localparam int unsigned DESC_DST_SEL_WORD = 2;
  localparam int unsigned DESC_DST_SEL_SHIFT = 28;
  localparam logic [31:0] DESC_DST_SEL_MASK = 32'h30000000;
  localparam int unsigned DESC_AUX_SEL_WORD = 2;
  localparam int unsigned DESC_AUX_SEL_SHIFT = 30;
  localparam logic [31:0] DESC_AUX_SEL_MASK = 32'hc0000000;
  localparam int unsigned DESC_WEIGHT_BASE_WORD = 3;
  localparam int unsigned DESC_WEIGHT_BASE_SHIFT = 0;
  localparam logic [31:0] DESC_WEIGHT_BASE_MASK = 32'h00001fff;
  localparam int unsigned DESC_PARAM_BASE_WORD = 3;
  localparam int unsigned DESC_PARAM_BASE_SHIFT = 13;
  localparam logic [31:0] DESC_PARAM_BASE_MASK = 32'h00ffe000;
  localparam int unsigned DESC_RESERVED_W3_WORD = 3;
  localparam int unsigned DESC_RESERVED_W3_SHIFT = 24;
  localparam logic [31:0] DESC_RESERVED_W3_MASK = 32'hff000000;

  localparam int unsigned PARAMETER_TYPE_LSB = 124;
  localparam int unsigned PARAMETER_VERSION_LSB = 120;
  localparam logic [3:0] PARAMETER_RECORD_VERSION = 4'h0;

  localparam int unsigned PARAM_OP_HEADER_OP_PROFILE_LSB = 0;
  localparam int unsigned PARAM_OP_HEADER_OP_PROFILE_WIDTH = 8;
  localparam int unsigned PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE = 2;
  localparam int unsigned PARAM_OP_HEADER_BODY_COUNT_LSB = 8;
  localparam int unsigned PARAM_OP_HEADER_BODY_COUNT_WIDTH = 8;
  localparam int unsigned PARAM_OP_HEADER_LUT_ID_LSB = 16;
  localparam int unsigned PARAM_OP_HEADER_LUT_ID_WIDTH = 4;
  localparam int unsigned PARAM_OP_HEADER_LUT_ID_MAX = 11;
  localparam int unsigned PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB = 20;
  localparam int unsigned PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH = 2;
  localparam int unsigned PARAM_OP_HEADER_BRANCH_COUNT_M1_MAX = 2;
  localparam int unsigned PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB = 22;
  localparam int unsigned PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH = 16;
  localparam int unsigned PARAM_OP_HEADER_OUTPUT_CHANNELS_MIN = 1;
  localparam int unsigned PARAM_OP_HEADER_OUTPUT_CHANNELS_MAX = 32;
  localparam int unsigned PARAM_OP_HEADER_GROUP_COUNT_LSB = 38;
  localparam int unsigned PARAM_OP_HEADER_GROUP_COUNT_WIDTH = 16;
  localparam int unsigned PARAM_OP_HEADER_GROUP_COUNT_MAX = 5;
  localparam int unsigned PARAM_AFFINE_OC_BIAS_LSB = 0;
  localparam int unsigned PARAM_AFFINE_OC_BIAS_WIDTH = 32;
  localparam int unsigned PARAM_AFFINE_OC_MULTIPLIER_LSB = 32;
  localparam int unsigned PARAM_AFFINE_OC_MULTIPLIER_WIDTH = 32;
  localparam int unsigned PARAM_AFFINE_OC_MULTIPLIER_MIN = 0;
  localparam int unsigned PARAM_AFFINE_OC_SHIFT_LSB = 64;
  localparam int unsigned PARAM_AFFINE_OC_SHIFT_WIDTH = 6;
  localparam int unsigned PARAM_AFFINE_OC_SHIFT_MAX = 63;
  localparam int unsigned PARAM_AFFINE_OC_FLAGS_LSB = 70;
  localparam int unsigned PARAM_AFFINE_OC_FLAGS_WIDTH = 3;
  localparam int unsigned PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE = 0;
  localparam int unsigned PARAM_SSN_CG_MULTIPLIER_LSB = 0;
  localparam int unsigned PARAM_SSN_CG_MULTIPLIER_WIDTH = 32;
  localparam int unsigned PARAM_SSN_CG_OFFSET_LSB = 32;
  localparam int unsigned PARAM_SSN_CG_OFFSET_WIDTH = 64;
  localparam int unsigned PARAM_SSN_CG_SHIFT_LSB = 96;
  localparam int unsigned PARAM_SSN_CG_SHIFT_WIDTH = 6;
  localparam int unsigned PARAM_SSN_CG_SHIFT_MAX = 63;
  localparam int unsigned PARAM_SSN_CG_FLAGS_LSB = 102;
  localparam int unsigned PARAM_SSN_CG_FLAGS_WIDTH = 3;
  localparam int unsigned PARAM_SSN_CG_FLAGS_REQUIRED_VALUE = 0;
  localparam int unsigned PARAM_SCALE_MULTIPLIER_LSB = 0;
  localparam int unsigned PARAM_SCALE_MULTIPLIER_WIDTH = 32;
  localparam int unsigned PARAM_SCALE_MULTIPLIER_MIN = 0;
  localparam int unsigned PARAM_SCALE_SHIFT_LSB = 32;
  localparam int unsigned PARAM_SCALE_SHIFT_WIDTH = 6;
  localparam int unsigned PARAM_SCALE_SHIFT_MAX = 63;
  localparam int unsigned PARAM_SCALE_DIVISOR_LSB = 38;
  localparam int unsigned PARAM_SCALE_DIVISOR_WIDTH = 8;
  localparam int unsigned PARAM_SCALE_DIVISOR_MIN = 1;
  localparam int unsigned PARAM_SCALE_BRANCH_ID_LSB = 46;
  localparam int unsigned PARAM_SCALE_BRANCH_ID_WIDTH = 2;
  localparam int unsigned PARAM_SCALE_BRANCH_ID_MAX = 2;
  localparam int unsigned PARAM_SCALE_FLAGS_LSB = 48;
  localparam int unsigned PARAM_SCALE_FLAGS_WIDTH = 8;
  localparam int unsigned PARAM_SCALE_FLAGS_REQUIRED_VALUE = 0;
  localparam int unsigned PARAM_LUT_META_LUT_BASE_BYTE_LSB = 0;
  localparam int unsigned PARAM_LUT_META_LUT_BASE_BYTE_WIDTH = 12;
  localparam int unsigned PARAM_LUT_META_LUT_BASE_BYTE_MAX = 2816;
  localparam int unsigned PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF = 256;
  localparam int unsigned PARAM_LUT_META_LUT_ID_LSB = 12;
  localparam int unsigned PARAM_LUT_META_LUT_ID_WIDTH = 4;
  localparam int unsigned PARAM_LUT_META_LUT_ID_MAX = 11;
  localparam int unsigned PARAM_LUT_META_LUT_BYTES_LSB = 16;
  localparam int unsigned PARAM_LUT_META_LUT_BYTES_WIDTH = 16;
  localparam int unsigned PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE = 256;
  localparam int unsigned PARAM_LUT_META_LUT_HASH32_LSB = 32;
  localparam int unsigned PARAM_LUT_META_LUT_HASH32_WIDTH = 32;

  function automatic logic [1:0] a8_byte_select(input logic [12:0] logical_entry);
    return logical_entry[1:0];
  endfunction

  function automatic logic [10:0] a8_row(input logic [12:0] logical_entry);
    return logical_entry[12:2];
  endfunction

  function automatic logic a8_entry_valid(input abi2_buffer_e buffer_sel,
                                            input logic [12:0] logical_entry);
    if ((buffer_sel == ABI2_BUFFER_ACT_SRC) || (buffer_sel == ABI2_BUFFER_ACT_DST))
      return logical_entry < ACTIVATION_ENTRIES_PER_BANK;
    return logical_entry < F1_ENTRIES_PER_BANK;
  endfunction

  function automatic logic [8:0] weight_row(input logic [12:0] byte_address);
    return byte_address[12:4];
  endfunction

  function automatic logic [1:0] weight_bank(input logic [12:0] byte_address);
    return byte_address[3:2];
  endfunction

  function automatic logic [1:0] weight_byte(input logic [12:0] byte_address);
    return byte_address[1:0];
  endfunction

  function automatic logic weight_base_valid(input logic [12:0] byte_address,
                                                input abi2_opcode_e opcode);
    case (opcode)
      ABI2_OPCODE_DWCONV: return byte_address[1:0] == 2'b00;
      ABI2_OPCODE_CONV2D, ABI2_OPCODE_PWCONV, ABI2_OPCODE_FC:
        return byte_address[3:0] == 4'b0000;
      default: return 1'b0;
    endcase
  endfunction

  function automatic logic [1:0] parameter_bank(input logic [10:0] record_index);
    return record_index[1:0];
  endfunction

  function automatic logic [8:0] parameter_row(input logic [10:0] record_index);
    return record_index[10:2];
  endfunction

  function automatic logic op_header_range_valid(input logic [10:0] record_index,
                                                 input logic [7:0] body_count);
    logic [11:0] end_index;
    begin
      end_index = {1'b0, record_index} + 12'd1 + {4'b0, body_count};
      return (record_index[1:0] == OP_HEADER_INDEX_MOD4) &&
             (end_index <= PARAMETER_RECORD_COUNT);
    end
  endfunction

endpackage
