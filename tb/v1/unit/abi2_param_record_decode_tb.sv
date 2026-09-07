`timescale 1ns/1ps

module abi2_param_record_decode_tb;
  import kws_npu_abi2_pkg::*;

  localparam int unsigned PTYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PVERSION_WIDTH =
      PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;

  // These are decoder-local diagnostics, not ABI encodings.
  localparam logic [7:0] DETAIL_NONE        = 8'h00;
  localparam logic [7:0] DETAIL_PTYPE       = 8'h01;
  localparam logic [7:0] DETAIL_PVERSION    = 8'h02;
  localparam logic [7:0] DETAIL_RESERVED    = 8'h03;
  localparam logic [7:0] DETAIL_REQUIRED    = 8'h04;
  localparam logic [7:0] DETAIL_RANGE       = 8'h05;
  localparam logic [7:0] DETAIL_SIGN        = 8'h06;
  localparam logic [7:0] DETAIL_ALIGNMENT   = 8'h07;
  localparam logic [7:0] DETAIL_LUT_MAPPING = 8'h08;

  abi2_parameter_record_raw_t record;
  logic                       record_valid;
  logic [7:0]                 error_detail;
  abi2_parameter_type_e       ptype;
  logic [PVERSION_WIDTH-1:0]  pversion;

  logic [PARAM_OP_HEADER_OP_PROFILE_WIDTH-1:0]      op_header_op_profile;
  logic [PARAM_OP_HEADER_BODY_COUNT_WIDTH-1:0]      op_header_body_count;
  logic [PARAM_OP_HEADER_LUT_ID_WIDTH-1:0]          op_header_lut_id;
  logic [PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH-1:0] op_header_branch_count_m1;
  logic [PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH-1:0] op_header_output_channels;
  logic [PARAM_OP_HEADER_GROUP_COUNT_WIDTH-1:0]     op_header_group_count;

  acc32_t                                           affine_bias;
  acc32_t                                           affine_multiplier;
  logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0]           affine_shift;
  logic [PARAM_AFFINE_OC_FLAGS_WIDTH-1:0]           affine_flags;

  acc32_t                                           ssn_multiplier;
  numerator64_t                                     ssn_offset;
  logic [PARAM_SSN_CG_SHIFT_WIDTH-1:0]              ssn_shift;
  logic [PARAM_SSN_CG_FLAGS_WIDTH-1:0]              ssn_flags;

  acc32_t                                           scale_multiplier;
  logic [PARAM_SCALE_SHIFT_WIDTH-1:0]               scale_shift;
  logic [PARAM_SCALE_DIVISOR_WIDTH-1:0]             scale_divisor;
  logic [PARAM_SCALE_BRANCH_ID_WIDTH-1:0]           scale_branch_id;
  logic [PARAM_SCALE_FLAGS_WIDTH-1:0]               scale_flags;

  logic [PARAM_LUT_META_LUT_BASE_BYTE_WIDTH-1:0]    lut_base_byte;
  logic [PARAM_LUT_META_LUT_ID_WIDTH-1:0]           lut_id;
  logic [PARAM_LUT_META_LUT_BYTES_WIDTH-1:0]        lut_bytes;
  logic [PARAM_LUT_META_LUT_HASH32_WIDTH-1:0]       lut_hash32;

  logic op_outputs_nonzero;
  logic affine_outputs_nonzero;
  logic ssn_outputs_nonzero;
  logic scale_outputs_nonzero;
  logic lut_outputs_nonzero;

  abi2_parameter_record_raw_t op_valid_record;
  abi2_parameter_record_raw_t affine_valid_record;
  abi2_parameter_record_raw_t ssn_valid_record;
  abi2_parameter_record_raw_t scale_valid_record;
  abi2_parameter_record_raw_t lut_valid_record;
  int unsigned checks;

  abi2_param_record_decode dut (
    .record_i                    (record),
    .record_valid_o              (record_valid),
    .error_detail_o              (error_detail),
    .ptype_o                     (ptype),
    .pversion_o                  (pversion),
    .op_header_op_profile_o      (op_header_op_profile),
    .op_header_body_count_o      (op_header_body_count),
    .op_header_lut_id_o          (op_header_lut_id),
    .op_header_branch_count_m1_o (op_header_branch_count_m1),
    .op_header_output_channels_o (op_header_output_channels),
    .op_header_group_count_o     (op_header_group_count),
    .affine_bias_o               (affine_bias),
    .affine_multiplier_o         (affine_multiplier),
    .affine_shift_o              (affine_shift),
    .affine_flags_o              (affine_flags),
    .ssn_multiplier_o            (ssn_multiplier),
    .ssn_offset_o                (ssn_offset),
    .ssn_shift_o                 (ssn_shift),
    .ssn_flags_o                 (ssn_flags),
    .scale_multiplier_o          (scale_multiplier),
    .scale_shift_o               (scale_shift),
    .scale_divisor_o             (scale_divisor),
    .scale_branch_id_o           (scale_branch_id),
    .scale_flags_o               (scale_flags),
    .lut_base_byte_o             (lut_base_byte),
    .lut_id_o                    (lut_id),
    .lut_bytes_o                 (lut_bytes),
    .lut_hash32_o                (lut_hash32)
  );

  assign op_outputs_nonzero =
      |{op_header_op_profile, op_header_body_count, op_header_lut_id,
        op_header_branch_count_m1, op_header_output_channels,
        op_header_group_count};
  assign affine_outputs_nonzero =
      |{affine_bias, affine_multiplier, affine_shift, affine_flags};
  assign ssn_outputs_nonzero =
      |{ssn_multiplier, ssn_offset, ssn_shift, ssn_flags};
  assign scale_outputs_nonzero =
      |{scale_multiplier, scale_shift, scale_divisor,
        scale_branch_id, scale_flags};
  assign lut_outputs_nonzero =
      |{lut_base_byte, lut_id, lut_bytes, lut_hash32};

  function automatic abi2_parameter_record_raw_t base_record(
    input logic [PTYPE_WIDTH-1:0] record_ptype
  );
    begin
      base_record = '0;
      base_record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH] = record_ptype;
      base_record[PARAMETER_VERSION_LSB +: PVERSION_WIDTH] =
          PARAMETER_RECORD_VERSION;
    end
  endfunction

  task automatic check_inactive_outputs(
    input string                       name,
    input abi2_parameter_record_raw_t case_record
  );
    logic [PTYPE_WIDTH-1:0] case_ptype;
    begin
      case_ptype = case_record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH];
      case (case_ptype)
        ABI2_PARAMETER_TYPE_OP_HEADER: begin
          if (affine_outputs_nonzero || ssn_outputs_nonzero ||
              scale_outputs_nonzero || lut_outputs_nonzero)
            $fatal(1, "%s: non-OP_HEADER outputs were not zero", name);
        end
        ABI2_PARAMETER_TYPE_AFFINE_OC: begin
          if (op_outputs_nonzero || ssn_outputs_nonzero ||
              scale_outputs_nonzero || lut_outputs_nonzero)
            $fatal(1, "%s: non-AFFINE_OC outputs were not zero", name);
        end
        ABI2_PARAMETER_TYPE_SSN_CG: begin
          if (op_outputs_nonzero || affine_outputs_nonzero ||
              scale_outputs_nonzero || lut_outputs_nonzero)
            $fatal(1, "%s: non-SSN_CG outputs were not zero", name);
        end
        ABI2_PARAMETER_TYPE_SCALE: begin
          if (op_outputs_nonzero || affine_outputs_nonzero ||
              ssn_outputs_nonzero || lut_outputs_nonzero)
            $fatal(1, "%s: non-SCALE outputs were not zero", name);
        end
        ABI2_PARAMETER_TYPE_LUT_META: begin
          if (op_outputs_nonzero || affine_outputs_nonzero ||
              ssn_outputs_nonzero || scale_outputs_nonzero)
            $fatal(1, "%s: non-LUT_META outputs were not zero", name);
        end
        default: begin
          if (op_outputs_nonzero || affine_outputs_nonzero ||
              ssn_outputs_nonzero || scale_outputs_nonzero ||
              lut_outputs_nonzero)
            $fatal(1, "%s: unknown ptype exposed decoded fields", name);
        end
      endcase
    end
  endtask

  task automatic check_record(
    input string                       name,
    input abi2_parameter_record_raw_t case_record,
    input logic                        expected_valid,
    input logic [7:0]                  expected_detail
  );
    begin
      record = case_record;
      #1;
      checks = checks + 1;
      if ($unsigned(ptype) !==
          case_record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH])
        $fatal(1, "%s: ptype decode mismatch", name);
      if (pversion !==
          case_record[PARAMETER_VERSION_LSB +: PVERSION_WIDTH])
        $fatal(1, "%s: pversion decode mismatch", name);
      if (record_valid !== expected_valid)
        $fatal(1, "%s: valid=%b expected=%b", name,
               record_valid, expected_valid);
      if (error_detail !== expected_detail)
        $fatal(1, "%s: detail=%02h expected=%02h", name,
               error_detail, expected_detail);
      check_inactive_outputs(name, case_record);
    end
  endtask

  initial begin
    checks = 0;
    record = '0;

    op_valid_record = base_record(ABI2_PARAMETER_TYPE_OP_HEADER);
    op_valid_record[PARAM_OP_HEADER_OP_PROFILE_LSB +:
                    PARAM_OP_HEADER_OP_PROFILE_WIDTH] =
        PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE;
    op_valid_record[PARAM_OP_HEADER_BODY_COUNT_LSB +:
                    PARAM_OP_HEADER_BODY_COUNT_WIDTH] = 3;
    op_valid_record[PARAM_OP_HEADER_LUT_ID_LSB +:
                    PARAM_OP_HEADER_LUT_ID_WIDTH] = PARAM_OP_HEADER_LUT_ID_MAX;
    op_valid_record[PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB +:
                    PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH] =
        PARAM_OP_HEADER_BRANCH_COUNT_M1_MAX;
    op_valid_record[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
                    PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] =
        PARAM_OP_HEADER_OUTPUT_CHANNELS_MAX;
    op_valid_record[PARAM_OP_HEADER_GROUP_COUNT_LSB +:
                    PARAM_OP_HEADER_GROUP_COUNT_WIDTH] =
        PARAM_OP_HEADER_GROUP_COUNT_MAX;

    affine_valid_record = base_record(ABI2_PARAMETER_TYPE_AFFINE_OC);
    affine_valid_record[PARAM_AFFINE_OC_BIAS_LSB +:
                        PARAM_AFFINE_OC_BIAS_WIDTH] = acc32_t'(-7);
    affine_valid_record[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                        PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = acc32_t'(9);
    affine_valid_record[PARAM_AFFINE_OC_SHIFT_LSB +:
                        PARAM_AFFINE_OC_SHIFT_WIDTH] =
        PARAM_AFFINE_OC_SHIFT_MAX;
    affine_valid_record[PARAM_AFFINE_OC_FLAGS_LSB +:
                        PARAM_AFFINE_OC_FLAGS_WIDTH] =
        PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;

    ssn_valid_record = base_record(ABI2_PARAMETER_TYPE_SSN_CG);
    ssn_valid_record[PARAM_SSN_CG_MULTIPLIER_LSB +:
                     PARAM_SSN_CG_MULTIPLIER_WIDTH] = acc32_t'(-2);
    ssn_valid_record[PARAM_SSN_CG_OFFSET_LSB +:
                     PARAM_SSN_CG_OFFSET_WIDTH] = numerator64_t'(-1234);
    ssn_valid_record[PARAM_SSN_CG_SHIFT_LSB +:
                     PARAM_SSN_CG_SHIFT_WIDTH] = PARAM_SSN_CG_SHIFT_MAX;
    ssn_valid_record[PARAM_SSN_CG_FLAGS_LSB +:
                     PARAM_SSN_CG_FLAGS_WIDTH] =
        PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;

    scale_valid_record = base_record(ABI2_PARAMETER_TYPE_SCALE);
    scale_valid_record[PARAM_SCALE_MULTIPLIER_LSB +:
                       PARAM_SCALE_MULTIPLIER_WIDTH] = acc32_t'(5);
    scale_valid_record[PARAM_SCALE_SHIFT_LSB +:
                       PARAM_SCALE_SHIFT_WIDTH] = PARAM_SCALE_SHIFT_MAX;
    scale_valid_record[PARAM_SCALE_DIVISOR_LSB +:
                       PARAM_SCALE_DIVISOR_WIDTH] = PARAM_SCALE_DIVISOR_MIN;
    scale_valid_record[PARAM_SCALE_BRANCH_ID_LSB +:
                       PARAM_SCALE_BRANCH_ID_WIDTH] = PARAM_SCALE_BRANCH_ID_MAX;
    scale_valid_record[PARAM_SCALE_FLAGS_LSB +:
                       PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;

    lut_valid_record = base_record(ABI2_PARAMETER_TYPE_LUT_META);
    lut_valid_record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
                     PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] =
        PARAM_LUT_META_LUT_BASE_BYTE_MAX;
    lut_valid_record[PARAM_LUT_META_LUT_ID_LSB +:
                     PARAM_LUT_META_LUT_ID_WIDTH] = PARAM_LUT_META_LUT_ID_MAX;
    lut_valid_record[PARAM_LUT_META_LUT_BYTES_LSB +:
                     PARAM_LUT_META_LUT_BYTES_WIDTH] =
        PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE;
    lut_valid_record[PARAM_LUT_META_LUT_HASH32_LSB +:
                     PARAM_LUT_META_LUT_HASH32_WIDTH] = 32'h89abcdef;

    // Five legal records, including every representable max boundary and a
    // negative SSN multiplier (which is legal only for SSN_CG).
    check_record("valid OP_HEADER", op_valid_record, 1'b1, DETAIL_NONE);
    if ((op_header_op_profile !==
         op_valid_record[PARAM_OP_HEADER_OP_PROFILE_LSB +:
                         PARAM_OP_HEADER_OP_PROFILE_WIDTH]) ||
        (op_header_body_count !==
         op_valid_record[PARAM_OP_HEADER_BODY_COUNT_LSB +:
                         PARAM_OP_HEADER_BODY_COUNT_WIDTH]) ||
        (op_header_lut_id !==
         op_valid_record[PARAM_OP_HEADER_LUT_ID_LSB +:
                         PARAM_OP_HEADER_LUT_ID_WIDTH]) ||
        (op_header_branch_count_m1 !==
         op_valid_record[PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB +:
                         PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH]) ||
        (op_header_output_channels !==
         op_valid_record[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
                         PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH]) ||
        (op_header_group_count !==
         op_valid_record[PARAM_OP_HEADER_GROUP_COUNT_LSB +:
                         PARAM_OP_HEADER_GROUP_COUNT_WIDTH]))
      $fatal(1, "valid OP_HEADER field decode mismatch");

    check_record("valid AFFINE_OC", affine_valid_record, 1'b1, DETAIL_NONE);
    if ((affine_bias !== acc32_t'(-7)) ||
        (affine_multiplier !== acc32_t'(9)) ||
        (affine_shift !== PARAM_AFFINE_OC_SHIFT_MAX) ||
        (affine_flags !== PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE))
      $fatal(1, "valid AFFINE_OC field decode mismatch");

    check_record("valid SSN_CG signed multiplier", ssn_valid_record,
                 1'b1, DETAIL_NONE);
    if ((ssn_multiplier !== acc32_t'(-2)) ||
        (ssn_offset !== numerator64_t'(-1234)) ||
        (ssn_shift !== PARAM_SSN_CG_SHIFT_MAX) ||
        (ssn_flags !== PARAM_SSN_CG_FLAGS_REQUIRED_VALUE))
      $fatal(1, "valid SSN_CG field decode mismatch");

    check_record("valid SCALE", scale_valid_record, 1'b1, DETAIL_NONE);
    if ((scale_multiplier !== acc32_t'(5)) ||
        (scale_shift !== PARAM_SCALE_SHIFT_MAX) ||
        (scale_divisor !== PARAM_SCALE_DIVISOR_MIN) ||
        (scale_branch_id !== PARAM_SCALE_BRANCH_ID_MAX) ||
        (scale_flags !== PARAM_SCALE_FLAGS_REQUIRED_VALUE))
      $fatal(1, "valid SCALE field decode mismatch");

    check_record("valid LUT_META", lut_valid_record, 1'b1, DETAIL_NONE);
    if ((lut_base_byte !== PARAM_LUT_META_LUT_BASE_BYTE_MAX) ||
        (lut_id !== PARAM_LUT_META_LUT_ID_MAX) ||
        (lut_bytes !== PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE) ||
        (lut_hash32 !== 32'h89abcdef))
      $fatal(1, "valid LUT_META field decode mismatch");

    // Common header rejection.
    record = op_valid_record;
    record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH] =
        ABI2_PARAMETER_TYPE_LUT_META + 1'b1;
    check_record("unknown ptype", record, 1'b0, DETAIL_PTYPE);

    record = op_valid_record;
    record[PARAMETER_VERSION_LSB +: PVERSION_WIDTH] =
        PARAMETER_RECORD_VERSION + 1'b1;
    check_record("wrong pversion", record, 1'b0, DETAIL_PVERSION);

    // OP_HEADER required, range, and reserved-bit rejection.
    record = op_valid_record;
    record[PARAM_OP_HEADER_OP_PROFILE_LSB +:
           PARAM_OP_HEADER_OP_PROFILE_WIDTH] =
        PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE + 1'b1;
    check_record("OP_HEADER profile", record, 1'b0, DETAIL_REQUIRED);

    record = op_valid_record;
    record[PARAM_OP_HEADER_LUT_ID_LSB +: PARAM_OP_HEADER_LUT_ID_WIDTH] =
        PARAM_OP_HEADER_LUT_ID_MAX + 1'b1;
    check_record("OP_HEADER lut_id", record, 1'b0, DETAIL_RANGE);

    record = op_valid_record;
    record[PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB +:
           PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH] =
        PARAM_OP_HEADER_BRANCH_COUNT_M1_MAX + 1'b1;
    check_record("OP_HEADER branch_count", record, 1'b0, DETAIL_RANGE);

    record = op_valid_record;
    record[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
           PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] =
        PARAM_OP_HEADER_OUTPUT_CHANNELS_MIN - 1'b1;
    check_record("OP_HEADER output_channels min", record, 1'b0, DETAIL_RANGE);

    record = op_valid_record;
    record[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
           PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] =
        PARAM_OP_HEADER_OUTPUT_CHANNELS_MAX + 1'b1;
    check_record("OP_HEADER output_channels max", record, 1'b0, DETAIL_RANGE);

    record = op_valid_record;
    record[PARAM_OP_HEADER_GROUP_COUNT_LSB +:
           PARAM_OP_HEADER_GROUP_COUNT_WIDTH] =
        PARAM_OP_HEADER_GROUP_COUNT_MAX + 1'b1;
    check_record("OP_HEADER group_count", record, 1'b0, DETAIL_RANGE);

    record = op_valid_record;
    record[PARAM_OP_HEADER_GROUP_COUNT_LSB +
           PARAM_OP_HEADER_GROUP_COUNT_WIDTH] = 1'b1;
    check_record("OP_HEADER reserved payload", record, 1'b0, DETAIL_RESERVED);

    // AFFINE_OC rejects signed-negative multiplier, flags, and reserved bits.
    record = affine_valid_record;
    record[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
           PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = acc32_t'(-1);
    check_record("AFFINE_OC negative multiplier", record, 1'b0, DETAIL_SIGN);

    record = affine_valid_record;
    record[PARAM_AFFINE_OC_FLAGS_LSB +: PARAM_AFFINE_OC_FLAGS_WIDTH] =
        PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE + 1'b1;
    check_record("AFFINE_OC flags", record, 1'b0, DETAIL_REQUIRED);

    record = affine_valid_record;
    record[PARAM_AFFINE_OC_FLAGS_LSB + PARAM_AFFINE_OC_FLAGS_WIDTH] = 1'b1;
    check_record("AFFINE_OC reserved payload", record, 1'b0, DETAIL_RESERVED);

    // SSN_CG keeps its multiplier signed, but flags and reserved bits reject.
    record = ssn_valid_record;
    record[PARAM_SSN_CG_FLAGS_LSB +: PARAM_SSN_CG_FLAGS_WIDTH] =
        PARAM_SSN_CG_FLAGS_REQUIRED_VALUE + 1'b1;
    check_record("SSN_CG flags", record, 1'b0, DETAIL_REQUIRED);

    record = ssn_valid_record;
    record[PARAM_SSN_CG_FLAGS_LSB + PARAM_SSN_CG_FLAGS_WIDTH] = 1'b1;
    check_record("SSN_CG reserved payload", record, 1'b0, DETAIL_RESERVED);

    // SCALE signed multiplier, minimum divisor, branch range, flags, reserved.
    record = scale_valid_record;
    record[PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH] =
        acc32_t'(-1);
    check_record("SCALE negative multiplier", record, 1'b0, DETAIL_SIGN);

    record = scale_valid_record;
    record[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH] =
        PARAM_SCALE_DIVISOR_MIN - 1'b1;
    check_record("SCALE divisor min", record, 1'b0, DETAIL_RANGE);

    record = scale_valid_record;
    record[PARAM_SCALE_BRANCH_ID_LSB +: PARAM_SCALE_BRANCH_ID_WIDTH] =
        PARAM_SCALE_BRANCH_ID_MAX + 1'b1;
    check_record("SCALE branch_id", record, 1'b0, DETAIL_RANGE);

    record = scale_valid_record;
    record[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH] =
        PARAM_SCALE_FLAGS_REQUIRED_VALUE + 1'b1;
    check_record("SCALE flags", record, 1'b0, DETAIL_REQUIRED);

    record = scale_valid_record;
    record[PARAM_SCALE_FLAGS_LSB + PARAM_SCALE_FLAGS_WIDTH] = 1'b1;
    check_record("SCALE reserved payload", record, 1'b0, DETAIL_RESERVED);

    // LUT_META maximum, alignment, ID, bytes, mapping, and reserved checks.
    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
           PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] =
        PARAM_LUT_META_LUT_BASE_BYTE_MAX +
        PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF;
    check_record("LUT_META base max", record, 1'b0, DETAIL_RANGE);

    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
           PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] =
        PARAM_LUT_META_LUT_BASE_BYTE_MAX - 1'b1;
    check_record("LUT_META base alignment", record, 1'b0, DETAIL_ALIGNMENT);

    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_ID_LSB +: PARAM_LUT_META_LUT_ID_WIDTH] =
        PARAM_LUT_META_LUT_ID_MAX + 1'b1;
    check_record("LUT_META lut_id", record, 1'b0, DETAIL_RANGE);

    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_BYTES_LSB +: PARAM_LUT_META_LUT_BYTES_WIDTH] =
        PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE + 1'b1;
    check_record("LUT_META lut_bytes", record, 1'b0, DETAIL_REQUIRED);

    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
           PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] =
        PARAM_LUT_META_LUT_BASE_BYTE_MAX -
        PARAM_LUT_META_LUT_BASE_BYTE_MULTIPLE_OF;
    check_record("LUT_META base id mapping", record, 1'b0,
                 DETAIL_LUT_MAPPING);

    record = lut_valid_record;
    record[PARAM_LUT_META_LUT_HASH32_LSB +
           PARAM_LUT_META_LUT_HASH32_WIDTH] = 1'b1;
    check_record("LUT_META reserved payload", record, 1'b0, DETAIL_RESERVED);

    $display("abi2_param_record_decode_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
