`timescale 1ns/1ps

module abi2_postop_lane_tb;
  import kws_npu_abi2_pkg::*;

  localparam int unsigned PTYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PVERSION_WIDTH =
      PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;

  localparam acc32_t ACC32_MAX_VALUE =
      {1'b0, {(ACCUMULATOR_BITS-1){1'b1}}};
  localparam numerator64_t NUMERATOR_MAX_VALUE =
      {1'b0, {(NUMERATOR_BITS-1){1'b1}}};

  abi2_parameter_record_raw_t record;
  acc32_t                     acc;
  logic                       relu;
  abi2_parameter_type_e       ptype;
  numerator64_t               numerator;
  numerator64_t               rounded;
  act8_t                      result;
  logic                       valid;
  logic                       record_error;
  logic [7:0]                 record_error_detail;
  logic                       type_error;
  logic                       arithmetic_overflow;
  int unsigned                checks;

  abi2_postop_lane dut (
    .record_i                 (record),
    .acc_i                    (acc),
    .relu_i                   (relu),
    .ptype_o                  (ptype),
    .numerator_o              (numerator),
    .rounded_o                (rounded),
    .result_o                 (result),
    .valid_o                  (valid),
    .record_error_o           (record_error),
    .record_error_detail_o    (record_error_detail),
    .type_error_o             (type_error),
    .arithmetic_overflow_o    (arithmetic_overflow)
  );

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

  function automatic abi2_parameter_record_raw_t affine_record(
    input acc32_t record_bias,
    input acc32_t record_multiplier,
    input logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] record_shift
  );
    begin
      affine_record = base_record(ABI2_PARAMETER_TYPE_AFFINE_OC);
      affine_record[PARAM_AFFINE_OC_BIAS_LSB +:
                    PARAM_AFFINE_OC_BIAS_WIDTH] = record_bias;
      affine_record[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                    PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = record_multiplier;
      affine_record[PARAM_AFFINE_OC_SHIFT_LSB +:
                    PARAM_AFFINE_OC_SHIFT_WIDTH] = record_shift;
      affine_record[PARAM_AFFINE_OC_FLAGS_LSB +:
                    PARAM_AFFINE_OC_FLAGS_WIDTH] =
          PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t ssn_record(
    input acc32_t       record_multiplier,
    input numerator64_t record_offset,
    input logic [PARAM_SSN_CG_SHIFT_WIDTH-1:0] record_shift
  );
    begin
      ssn_record = base_record(ABI2_PARAMETER_TYPE_SSN_CG);
      ssn_record[PARAM_SSN_CG_MULTIPLIER_LSB +:
                 PARAM_SSN_CG_MULTIPLIER_WIDTH] = record_multiplier;
      ssn_record[PARAM_SSN_CG_OFFSET_LSB +:
                 PARAM_SSN_CG_OFFSET_WIDTH] = record_offset;
      ssn_record[PARAM_SSN_CG_SHIFT_LSB +:
                 PARAM_SSN_CG_SHIFT_WIDTH] = record_shift;
      ssn_record[PARAM_SSN_CG_FLAGS_LSB +:
                 PARAM_SSN_CG_FLAGS_WIDTH] =
          PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t scale_record(
    input acc32_t record_multiplier,
    input logic [PARAM_SCALE_SHIFT_WIDTH-1:0] record_shift,
    input logic [PARAM_SCALE_DIVISOR_WIDTH-1:0] record_divisor,
    input logic [PARAM_SCALE_BRANCH_ID_WIDTH-1:0] record_branch_id
  );
    begin
      scale_record = base_record(ABI2_PARAMETER_TYPE_SCALE);
      scale_record[PARAM_SCALE_MULTIPLIER_LSB +:
                   PARAM_SCALE_MULTIPLIER_WIDTH] = record_multiplier;
      scale_record[PARAM_SCALE_SHIFT_LSB +:
                   PARAM_SCALE_SHIFT_WIDTH] = record_shift;
      scale_record[PARAM_SCALE_DIVISOR_LSB +:
                   PARAM_SCALE_DIVISOR_WIDTH] = record_divisor;
      scale_record[PARAM_SCALE_BRANCH_ID_LSB +:
                   PARAM_SCALE_BRANCH_ID_WIDTH] = record_branch_id;
      scale_record[PARAM_SCALE_FLAGS_LSB +:
                   PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t op_header_record;
    begin
      op_header_record = base_record(ABI2_PARAMETER_TYPE_OP_HEADER);
      op_header_record[PARAM_OP_HEADER_OP_PROFILE_LSB +:
                       PARAM_OP_HEADER_OP_PROFILE_WIDTH] =
          PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE;
      op_header_record[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
                       PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] =
          PARAM_OP_HEADER_OUTPUT_CHANNELS_MIN;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t lut_meta_record;
    begin
      lut_meta_record = base_record(ABI2_PARAMETER_TYPE_LUT_META);
      lut_meta_record[PARAM_LUT_META_LUT_BYTES_LSB +:
                      PARAM_LUT_META_LUT_BYTES_WIDTH] =
          PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE;
    end
  endfunction

  task automatic check_lane(
    input string                       name,
    input abi2_parameter_record_raw_t case_record,
    input acc32_t                      case_acc,
    input logic                        case_relu,
    input abi2_parameter_type_e       expected_ptype,
    input numerator64_t                expected_numerator,
    input numerator64_t                expected_rounded,
    input act8_t                       expected_result,
    input logic                        expected_valid,
    input logic                        expected_record_error,
    input logic                        expected_type_error,
    input logic                        expected_arithmetic_overflow
  );
    begin
      record = case_record;
      acc    = case_acc;
      relu   = case_relu;
      #1;
      checks = checks + 1;

      if (ptype !== expected_ptype)
        $fatal(1, "%s: ptype=%h expected=%h", name,
               $unsigned(ptype), $unsigned(expected_ptype));
      if (valid !== expected_valid)
        $fatal(1, "%s: valid=%b expected=%b", name, valid, expected_valid);
      if (record_error !== expected_record_error)
        $fatal(1, "%s: record_error=%b expected=%b", name,
               record_error, expected_record_error);
      if (type_error !== expected_type_error)
        $fatal(1, "%s: type_error=%b expected=%b", name,
               type_error, expected_type_error);
      if (arithmetic_overflow !== expected_arithmetic_overflow)
        $fatal(1, "%s: arithmetic_overflow=%b expected=%b", name,
               arithmetic_overflow, expected_arithmetic_overflow);
      if (expected_record_error && (record_error_detail == '0))
        $fatal(1, "%s: record error lost decoder detail", name);
      if (!expected_record_error && (record_error_detail != '0))
        $fatal(1, "%s: unexpected record detail=%02h", name,
               record_error_detail);
      if ((record_error && type_error) ||
          (record_error && arithmetic_overflow) ||
          (type_error && arithmetic_overflow))
        $fatal(1, "%s: error classes were not mutually exclusive", name);
      if (valid !== !(record_error || type_error || arithmetic_overflow))
        $fatal(1, "%s: valid/error classification was incomplete", name);
      if ((numerator !== expected_numerator) ||
          (rounded !== expected_rounded) ||
          (result !== expected_result))
        $fatal(1, "%s: data got=(%0d,%0d,%0d) expected=(%0d,%0d,%0d)",
               name, numerator, rounded, result,
               expected_numerator, expected_rounded, expected_result);
      if ((record_error || type_error || arithmetic_overflow) &&
          ({numerator, rounded, result} !== '0))
        $fatal(1, "%s: error exposed nonzero/wrapped data", name);
    end
  endtask

  initial begin
    checks = 0;
    record = '0;
    acc    = '0;
    relu   = 1'b0;

    // Normative ordinary KAT: (5 + 1) * 3 = 18, RNE(18,2) = 4.
    check_lane("AFFINE_OC normative KAT",
               affine_record(acc32_t'(1), acc32_t'(3),
                             PARAM_AFFINE_OC_SHIFT_WIDTH'(2)),
               acc32_t'(5), 1'b0, ABI2_PARAMETER_TYPE_AFFINE_OC,
               numerator64_t'(18), numerator64_t'(4), act8_t'(4),
               1'b1, 1'b0, 1'b0, 1'b0);

    // Normative SSN KAT: -3 * -2 + 1 = 7, RNE(7,1) = 4.
    check_lane("SSN_CG normative KAT",
               ssn_record(acc32_t'(-2), numerator64_t'(1),
                          PARAM_SSN_CG_SHIFT_WIDTH'(1)),
               acc32_t'(-3), 1'b0, ABI2_PARAMETER_TYPE_SSN_CG,
               numerator64_t'(7), numerator64_t'(4), act8_t'(4),
               1'b1, 1'b0, 1'b0, 1'b0);

    // Pool SCALE divisor is audit metadata; runtime performs no second divide.
    check_lane("SCALE pool KAT",
               scale_record(acc32_t'(1), PARAM_SCALE_SHIFT_WIDTH'(1),
                            PARAM_SCALE_DIVISOR_WIDTH'(3), '0),
               acc32_t'(12), 1'b0, ABI2_PARAMETER_TYPE_SCALE,
               numerator64_t'(12), numerator64_t'(6), act8_t'(6),
               1'b1, 1'b0, 1'b0, 1'b0);

    // Generated positive and negative half-odd ties both round to even.
    check_lane("positive generated RNE KAT",
               affine_record('0, acc32_t'(1),
                             RNE_KAT_POS_HALF_ODD_SHIFT),
               acc32_t'(RNE_KAT_POS_HALF_ODD_NUMERATOR), 1'b0,
               ABI2_PARAMETER_TYPE_AFFINE_OC,
               RNE_KAT_POS_HALF_ODD_NUMERATOR,
               RNE_KAT_POS_HALF_ODD_RESULT,
               act8_t'(RNE_KAT_POS_HALF_ODD_RESULT),
               1'b1, 1'b0, 1'b0, 1'b0);

    check_lane("negative generated RNE KAT",
               affine_record('0, acc32_t'(1),
                             RNE_KAT_POS_HALF_ODD_SHIFT),
               acc32_t'(RNE_KAT_NEG_HALF_ODD_NUMERATOR), 1'b0,
               ABI2_PARAMETER_TYPE_AFFINE_OC,
               RNE_KAT_NEG_HALF_ODD_NUMERATOR,
               RNE_KAT_NEG_HALF_ODD_RESULT,
               act8_t'(RNE_KAT_NEG_HALF_ODD_RESULT),
               1'b1, 1'b0, 1'b0, 1'b0);

    check_lane("positive saturation",
               affine_record('0, acc32_t'(1), RNE_SHIFT_MIN),
               acc32_t'(200), 1'b0, ABI2_PARAMETER_TYPE_AFFINE_OC,
               numerator64_t'(200), numerator64_t'(200), act8_t'(A8_MAX),
               1'b1, 1'b0, 1'b0, 1'b0);

    check_lane("negative saturation",
               affine_record('0, acc32_t'(1), RNE_SHIFT_MIN),
               acc32_t'(-200), 1'b0, ABI2_PARAMETER_TYPE_AFFINE_OC,
               numerator64_t'(-200), numerator64_t'(-200), act8_t'(A8_MIN),
               1'b1, 1'b0, 1'b0, 1'b0);

    check_lane("ReLU after negative RNE",
               affine_record('0, acc32_t'(1),
                             RNE_KAT_POS_HALF_ODD_SHIFT),
               acc32_t'(RNE_KAT_NEG_HALF_ODD_NUMERATOR), 1'b1,
               ABI2_PARAMETER_TYPE_AFFINE_OC,
               RNE_KAT_NEG_HALF_ODD_NUMERATOR,
               RNE_KAT_NEG_HALF_ODD_RESULT, act8_t'(0),
               1'b1, 1'b0, 1'b0, 1'b0);

    // Decoder rejection has priority over type and arithmetic classification.
    check_lane("invalid AFFINE_OC record",
               affine_record('0, acc32_t'(-1), RNE_SHIFT_MIN),
               acc32_t'(5), 1'b0, ABI2_PARAMETER_TYPE_AFFINE_OC,
               '0, '0, '0, 1'b0, 1'b1, 1'b0, 1'b0);

    // Valid but non-body-math record types are classified separately.
    check_lane("OP_HEADER type reject", op_header_record(), '0, 1'b0,
               ABI2_PARAMETER_TYPE_OP_HEADER,
               '0, '0, '0, 1'b0, 1'b0, 1'b1, 1'b0);

    check_lane("LUT_META type reject", lut_meta_record(), '0, 1'b0,
               ABI2_PARAMETER_TYPE_LUT_META,
               '0, '0, '0, 1'b0, 1'b0, 1'b1, 1'b0);

    // Both ordinary ACC32 overflow and SSN INT64 overflow must be no-wrap.
    check_lane("AFFINE_OC accumulator overflow",
               affine_record(acc32_t'(1), acc32_t'(1), RNE_SHIFT_MIN),
               ACC32_MAX_VALUE, 1'b0, ABI2_PARAMETER_TYPE_AFFINE_OC,
               '0, '0, '0, 1'b0, 1'b0, 1'b0, 1'b1);

    check_lane("SSN_CG numerator overflow",
               ssn_record(acc32_t'(1), NUMERATOR_MAX_VALUE, RNE_SHIFT_MIN),
               acc32_t'(1), 1'b0, ABI2_PARAMETER_TYPE_SSN_CG,
               '0, '0, '0, 1'b0, 1'b0, 1'b0, 1'b1);

    $display("abi2_postop_lane_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
