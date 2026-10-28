`timescale 1ns/1ps

// Combinational decoder and validator for one ABI 2.0 parameter record.
//
// This block deliberately does not validate OP_HEADER placement, body order,
// descriptor-dependent branch counts, or any other cross-record contract.
// All ABI encodings, field positions, and field constraints come from the
// generated package.
module abi2_param_record_decode (
  input  kws_npu_abi2_pkg::abi2_parameter_record_raw_t record_i,

  output logic                                         record_valid_o,
  output logic [7:0]                                   error_detail_o,
  output kws_npu_abi2_pkg::abi2_parameter_type_e       ptype_o,
  output logic [kws_npu_abi2_pkg::PARAMETER_TYPE_LSB -
                kws_npu_abi2_pkg::PARAMETER_VERSION_LSB - 1:0] pversion_o,

  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_OP_PROFILE_WIDTH-1:0]
                                                       op_header_op_profile_o,
  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_BODY_COUNT_WIDTH-1:0]
                                                       op_header_body_count_o,
  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_LUT_ID_WIDTH-1:0]
                                                       op_header_lut_id_o,
  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH-1:0]
                                                       op_header_branch_count_m1_o,
  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH-1:0]
                                                       op_header_output_channels_o,
  output logic [kws_npu_abi2_pkg::PARAM_OP_HEADER_GROUP_COUNT_WIDTH-1:0]
                                                       op_header_group_count_o,

  output kws_npu_abi2_pkg::acc32_t                     affine_bias_o,
  output kws_npu_abi2_pkg::acc32_t                     affine_multiplier_o,
  output logic [kws_npu_abi2_pkg::PARAM_AFFINE_OC_SHIFT_WIDTH-1:0]
                                                       affine_shift_o,
  output logic [kws_npu_abi2_pkg::PARAM_AFFINE_OC_FLAGS_WIDTH-1:0]
                                                       affine_flags_o,

  output kws_npu_abi2_pkg::acc32_t                     ssn_multiplier_o,
  output kws_npu_abi2_pkg::numerator64_t               ssn_offset_o,
  output logic [kws_npu_abi2_pkg::PARAM_SSN_CG_SHIFT_WIDTH-1:0]
                                                       ssn_shift_o,
  output logic [kws_npu_abi2_pkg::PARAM_SSN_CG_FLAGS_WIDTH-1:0]
                                                       ssn_flags_o,

  output kws_npu_abi2_pkg::acc32_t                     scale_multiplier_o,
  output logic [kws_npu_abi2_pkg::PARAM_SCALE_SHIFT_WIDTH-1:0]
                                                       scale_shift_o,
  output logic [kws_npu_abi2_pkg::PARAM_SCALE_DIVISOR_WIDTH-1:0]
                                                       scale_divisor_o,
  output logic [kws_npu_abi2_pkg::PARAM_SCALE_BRANCH_ID_WIDTH-1:0]
                                                       scale_branch_id_o,
  output logic [kws_npu_abi2_pkg::PARAM_SCALE_FLAGS_WIDTH-1:0]
                                                       scale_flags_o,

  output logic [kws_npu_abi2_pkg::PARAM_LUT_META_LUT_BASE_BYTE_WIDTH-1:0]
                                                       lut_base_byte_o,
  output logic [kws_npu_abi2_pkg::PARAM_LUT_META_LUT_ID_WIDTH-1:0]
                                                       lut_id_o,
  output logic [kws_npu_abi2_pkg::PARAM_LUT_META_LUT_BYTES_WIDTH-1:0]
                                                       lut_bytes_o,
  output logic [kws_npu_abi2_pkg::PARAM_LUT_META_LUT_HASH32_WIDTH-1:0]
                                                       lut_hash32_o
);

  import kws_npu_abi2_pkg::*;

  localparam int unsigned PARAMETER_TYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PARAMETER_VERSION_WIDTH =
      PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;

  // Local diagnostic subcodes; these are not ABI bit encodings.
  localparam logic [7:0] DETAIL_NONE        = 8'h00;
  localparam logic [7:0] DETAIL_PTYPE       = 8'h01;
  localparam logic [7:0] DETAIL_PVERSION    = 8'h02;
  localparam logic [7:0] DETAIL_RESERVED    = 8'h03;
  localparam logic [7:0] DETAIL_REQUIRED    = 8'h04;
  localparam logic [7:0] DETAIL_RANGE       = 8'h05;
  localparam logic [7:0] DETAIL_SIGN        = 8'h06;
  localparam logic [7:0] DETAIL_ALIGNMENT   = 8'h07;
  localparam logic [7:0] DETAIL_LUT_MAPPING = 8'h08;

  logic ptype_known_c;
  logic reserved_zero_c;
  logic required_legal_c;
  logic range_legal_c;
  logic sign_legal_c;
  logic alignment_legal_c;
  logic lut_mapping_legal_c;

  always_comb begin
    ptype_o = abi2_parameter_type_e'(
        record_i[PARAMETER_TYPE_LSB +: PARAMETER_TYPE_WIDTH]);
    pversion_o = record_i[PARAMETER_VERSION_LSB +: PARAMETER_VERSION_WIDTH];

    op_header_op_profile_o      = '0;
    op_header_body_count_o      = '0;
    op_header_lut_id_o          = '0;
    op_header_branch_count_m1_o = '0;
    op_header_output_channels_o = '0;
    op_header_group_count_o     = '0;

    affine_bias_o       = '0;
    affine_multiplier_o = '0;
    affine_shift_o      = '0;
    affine_flags_o      = '0;

    ssn_multiplier_o = '0;
    ssn_offset_o     = '0;
    ssn_shift_o      = '0;
    ssn_flags_o      = '0;

    scale_multiplier_o = '0;
    scale_shift_o      = '0;
    scale_divisor_o    = '0;
    scale_branch_id_o  = '0;
    scale_flags_o      = '0;

    lut_base_byte_o = '0;
    lut_id_o        = '0;
    lut_bytes_o     = '0;
    lut_hash32_o    = '0;

    ptype_known_c       = 1'b0;
    reserved_zero_c     = 1'b1;
    required_legal_c    = 1'b1;
    range_legal_c       = 1'b1;
    sign_legal_c        = 1'b1;
    alignment_legal_c   = 1'b1;
    lut_mapping_legal_c = 1'b1;

    case (ptype_o)
      ABI2_PARAMETER_TYPE_OP_HEADER: begin
        ptype_known_c = 1'b1;
        op_header_op_profile_o =
            record_i[PARAM_OP_HEADER_OP_PROFILE_LSB +:
                     PARAM_OP_HEADER_OP_PROFILE_WIDTH];
        op_header_body_count_o =
            record_i[PARAM_OP_HEADER_BODY_COUNT_LSB +:
                     PARAM_OP_HEADER_BODY_COUNT_WIDTH];
        op_header_lut_id_o =
            record_i[PARAM_OP_HEADER_LUT_ID_LSB +:
                     PARAM_OP_HEADER_LUT_ID_WIDTH];
        op_header_branch_count_m1_o =
            record_i[PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB +:
                     PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH];
        op_header_output_channels_o =
            record_i[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
                     PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH];
        op_header_group_count_o =
            record_i[PARAM_OP_HEADER_GROUP_COUNT_LSB +:
                     PARAM_OP_HEADER_GROUP_COUNT_WIDTH];

        reserved_zero_c =
            record_i[PARAMETER_VERSION_LSB-1:
                     PARAM_OP_HEADER_GROUP_COUNT_LSB +
                     PARAM_OP_HEADER_GROUP_COUNT_WIDTH] == '0;
        required_legal_c =
            op_header_op_profile_o ==
            PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE;
        range_legal_c =
            (op_header_lut_id_o <= PARAM_OP_HEADER_LUT_ID_MAX) &&
            (op_header_branch_count_m1_o <=
             PARAM_OP_HEADER_BRANCH_COUNT_M1_MAX) &&
            (op_header_output_channels_o >=
             PARAM_OP_HEADER_OUTPUT_CHANNELS_MIN) &&
            (op_header_output_channels_o <=
             PARAM_OP_HEADER_OUTPUT_CHANNELS_MAX) &&
            (op_header_group_count_o <= PARAM_OP_HEADER_GROUP_COUNT_MAX);
      end

      ABI2_PARAMETER_TYPE_AFFINE_OC: begin
        ptype_known_c = 1'b1;
        affine_bias_o = $signed(
            record_i[PARAM_AFFINE_OC_BIAS_LSB +:
                     PARAM_AFFINE_OC_BIAS_WIDTH]);
        affine_multiplier_o = $signed(
            record_i[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                     PARAM_AFFINE_OC_MULTIPLIER_WIDTH]);
        affine_shift_o =
            record_i[PARAM_AFFINE_OC_SHIFT_LSB +:
                     PARAM_AFFINE_OC_SHIFT_WIDTH];
        affine_flags_o =
            record_i[PARAM_AFFINE_OC_FLAGS_LSB +:
                     PARAM_AFFINE_OC_FLAGS_WIDTH];

        reserved_zero_c =
            record_i[PARAMETER_VERSION_LSB-1:
                     PARAM_AFFINE_OC_FLAGS_LSB +
                     PARAM_AFFINE_OC_FLAGS_WIDTH] == '0;
        required_legal_c =
            affine_flags_o == PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
        sign_legal_c =
            $signed(affine_multiplier_o) >=
            $signed(PARAM_AFFINE_OC_MULTIPLIER_MIN);
        range_legal_c = affine_shift_o <= PARAM_AFFINE_OC_SHIFT_MAX;
      end

      ABI2_PARAMETER_TYPE_SSN_CG: begin
        ptype_known_c = 1'b1;
        ssn_multiplier_o = $signed(
            record_i[PARAM_SSN_CG_MULTIPLIER_LSB +:
                     PARAM_SSN_CG_MULTIPLIER_WIDTH]);
        ssn_offset_o = $signed(
            record_i[PARAM_SSN_CG_OFFSET_LSB +:
                     PARAM_SSN_CG_OFFSET_WIDTH]);
        ssn_shift_o =
            record_i[PARAM_SSN_CG_SHIFT_LSB +:
                     PARAM_SSN_CG_SHIFT_WIDTH];
        ssn_flags_o =
            record_i[PARAM_SSN_CG_FLAGS_LSB +:
                     PARAM_SSN_CG_FLAGS_WIDTH];

        reserved_zero_c =
            record_i[PARAMETER_VERSION_LSB-1:
                     PARAM_SSN_CG_FLAGS_LSB +
                     PARAM_SSN_CG_FLAGS_WIDTH] == '0;
        required_legal_c =
            ssn_flags_o == PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
        range_legal_c = ssn_shift_o <= PARAM_SSN_CG_SHIFT_MAX;
        // SSN multipliers are signed; both sign encodings are legal.
        sign_legal_c = 1'b1;
      end

      ABI2_PARAMETER_TYPE_SCALE: begin
        ptype_known_c = 1'b1;
        scale_multiplier_o = $signed(
            record_i[PARAM_SCALE_MULTIPLIER_LSB +:
                     PARAM_SCALE_MULTIPLIER_WIDTH]);
        scale_shift_o =
            record_i[PARAM_SCALE_SHIFT_LSB +: PARAM_SCALE_SHIFT_WIDTH];
        scale_divisor_o =
            record_i[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH];
        scale_branch_id_o =
            record_i[PARAM_SCALE_BRANCH_ID_LSB +:
                     PARAM_SCALE_BRANCH_ID_WIDTH];
        scale_flags_o =
            record_i[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH];

        reserved_zero_c =
            record_i[PARAMETER_VERSION_LSB-1:
                     PARAM_SCALE_FLAGS_LSB + PARAM_SCALE_FLAGS_WIDTH] == '0;
        required_legal_c =
            scale_flags_o == PARAM_SCALE_FLAGS_REQUIRED_VALUE;
        sign_legal_c =
            $signed(scale_multiplier_o) >=
            $signed(PARAM_SCALE_MULTIPLIER_MIN);
        range_legal_c =
            (scale_shift_o <= PARAM_SCALE_SHIFT_MAX) &&
            (scale_divisor_o >= PARAM_SCALE_DIVISOR_MIN) &&
            (scale_branch_id_o <= PARAM_SCALE_BRANCH_ID_MAX);
      end

      ABI2_PARAMETER_TYPE_LUT_META: begin
        ptype_known_c = 1'b1;
        lut_base_byte_o =
            record_i[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
                     PARAM_LUT_META_LUT_BASE_BYTE_WIDTH];
        lut_id_o =
            record_i[PARAM_LUT_META_LUT_ID_LSB +:
                     PARAM_LUT_META_LUT_ID_WIDTH];
        lut_bytes_o =
            record_i[PARAM_LUT_META_LUT_BYTES_LSB +:
                     PARAM_LUT_META_LUT_BYTES_WIDTH];
        lut_hash32_o =
            record_i[PARAM_LUT_META_LUT_HASH32_LSB +:
                     PARAM_LUT_META_LUT_HASH32_WIDTH];

        reserved_zero_c =
            record_i[PARAMETER_VERSION_LSB-1:
                     PARAM_LUT_META_LUT_HASH32_LSB +
                     PARAM_LUT_META_LUT_HASH32_WIDTH] == '0;
        required_legal_c =
            lut_bytes_o == PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE;
        range_legal_c =
            (lut_base_byte_o <= PARAM_LUT_META_LUT_BASE_BYTE_MAX) &&
            (lut_id_o <= PARAM_LUT_META_LUT_ID_MAX);
        alignment_legal_c =
            (lut_base_byte_o %
             PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF) == '0;
        lut_mapping_legal_c =
            lut_base_byte_o ==
            (lut_id_o * PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF);
      end

      default: begin
        ptype_known_c = 1'b0;
      end
    endcase

    record_valid_o = 1'b0;
    error_detail_o = DETAIL_NONE;
    if (!ptype_known_c) begin
      error_detail_o = DETAIL_PTYPE;
    end else if (pversion_o != PARAMETER_RECORD_VERSION) begin
      error_detail_o = DETAIL_PVERSION;
    end else if (!reserved_zero_c) begin
      error_detail_o = DETAIL_RESERVED;
    end else if (!required_legal_c) begin
      error_detail_o = DETAIL_REQUIRED;
    end else if (!sign_legal_c) begin
      error_detail_o = DETAIL_SIGN;
    end else if (!range_legal_c) begin
      error_detail_o = DETAIL_RANGE;
    end else if (!alignment_legal_c) begin
      error_detail_o = DETAIL_ALIGNMENT;
    end else if (!lut_mapping_legal_c) begin
      error_detail_o = DETAIL_LUT_MAPPING;
    end else begin
      record_valid_o = 1'b1;
      error_detail_o = DETAIL_NONE;
    end
  end

endmodule
