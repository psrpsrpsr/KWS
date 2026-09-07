`timescale 1ns/1ps

module abi2_output_math_tb;
  import kws_npu_abi2_pkg::*;

  typedef logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] shift_t;

  localparam acc32_t ACC32_MAX_VALUE =
      {1'b0, {(ACCUMULATOR_BITS-1){1'b1}}};
  localparam acc32_t ACC32_MIN_VALUE =
      {1'b1, {(ACCUMULATOR_BITS-1){1'b0}}};
  localparam numerator64_t NUMERATOR_MAX_VALUE =
      {1'b0, {(NUMERATOR_BITS-1){1'b1}}};
  localparam numerator64_t NUMERATOR_MIN_VALUE =
      {1'b1, {(NUMERATOR_BITS-1){1'b0}}};

  logic           ssn_mode;
  acc32_t         acc;
  acc32_t         bias;
  acc32_t         multiplier;
  numerator64_t   offset;
  logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] shift;
  logic           relu;

  numerator64_t numerator;
  numerator64_t rounded;
  act8_t         result;
  logic          accumulator_overflow;
  logic          numerator_overflow;
  logic          overflow;

  integer checks;

  abi2_output_math dut (
    .ssn_mode_i             (ssn_mode),
    .acc_i                  (acc),
    .bias_i                 (bias),
    .multiplier_i           (multiplier),
    .offset_i               (offset),
    .shift_i                (shift),
    .relu_i                 (relu),
    .numerator_o            (numerator),
    .rounded_o              (rounded),
    .result_o               (result),
    .accumulator_overflow_o (accumulator_overflow),
    .numerator_overflow_o   (numerator_overflow),
    .overflow_o             (overflow)
  );

  task automatic check_case(
    input string          name,
    input logic           case_ssn,
    input acc32_t         case_acc,
    input acc32_t         case_bias,
    input acc32_t         case_multiplier,
    input numerator64_t   case_offset,
    input logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] case_shift,
    input logic           case_relu,
    input numerator64_t   expected_numerator,
    input numerator64_t   expected_rounded,
    input act8_t          expected_result,
    input logic           expected_acc_overflow,
    input logic           expected_num_overflow
  );
    begin
      ssn_mode  = case_ssn;
      acc       = case_acc;
      bias      = case_bias;
      multiplier = case_multiplier;
      offset    = case_offset;
      shift     = case_shift;
      relu      = case_relu;
      #1;

      if (accumulator_overflow !== expected_acc_overflow) begin
        $fatal(1, "%s: accumulator_overflow got=%b expected=%b",
               name, accumulator_overflow, expected_acc_overflow);
      end
      if (numerator_overflow !== expected_num_overflow) begin
        $fatal(1, "%s: numerator_overflow got=%b expected=%b",
               name, numerator_overflow, expected_num_overflow);
      end
      if (overflow !== (expected_acc_overflow || expected_num_overflow)) begin
        $fatal(1, "%s: aggregate overflow mismatch", name);
      end
      if (numerator !== expected_numerator) begin
        $fatal(1, "%s: numerator got=%0d expected=%0d",
               name, $signed(numerator), $signed(expected_numerator));
      end
      if (rounded !== expected_rounded) begin
        $fatal(1, "%s: rounded got=%0d expected=%0d",
               name, $signed(rounded), $signed(expected_rounded));
      end
      if (result !== expected_result) begin
        $fatal(1, "%s: result got=%0d expected=%0d",
               name, $signed(result), $signed(expected_result));
      end
      checks = checks + 1;
    end
  endtask

  initial begin
    checks     = 0;
    ssn_mode   = 1'b0;
    acc        = '0;
    bias       = '0;
    multiplier = '0;
    offset     = '0;
    shift      = '0;
    relu       = 1'b0;

    // Generated signed-RNE known-answer constants.
    check_case("generated positive half odd", 1'b0,
               acc32_t'(RNE_KAT_POS_HALF_ODD_NUMERATOR), '0, acc32_t'(1), '0,
               RNE_KAT_POS_HALF_ODD_SHIFT, 1'b0,
               RNE_KAT_POS_HALF_ODD_NUMERATOR,
               RNE_KAT_POS_HALF_ODD_RESULT,
               act8_t'(RNE_KAT_POS_HALF_ODD_RESULT), 1'b0, 1'b0);
    check_case("generated negative half odd", 1'b0,
               acc32_t'(RNE_KAT_NEG_HALF_ODD_NUMERATOR), '0, acc32_t'(1), '0,
               RNE_KAT_POS_HALF_ODD_SHIFT, 1'b0,
               RNE_KAT_NEG_HALF_ODD_NUMERATOR,
               RNE_KAT_NEG_HALF_ODD_RESULT,
               act8_t'(RNE_KAT_NEG_HALF_ODD_RESULT), 1'b0, 1'b0);

    // Exact ties whose truncated quotient is even must not increment.
    check_case("positive half even", 1'b0, acc32_t'(5), '0, acc32_t'(1), '0,
               shift_t'(1), 1'b0, numerator64_t'(5), numerator64_t'(2),
               act8_t'(2), 1'b0, 1'b0);
    check_case("negative half even", 1'b0, acc32_t'(-5), '0, acc32_t'(1), '0,
               shift_t'(1), 1'b0, numerator64_t'(-5), numerator64_t'(-2),
               act8_t'(-2), 1'b0, 1'b0);

    check_case("shift zero identity", 1'b0, acc32_t'(-123), '0,
               acc32_t'(1), '0, RNE_SHIFT_MIN, 1'b0,
               numerator64_t'(-123), numerator64_t'(-123), act8_t'(-123),
               1'b0, 1'b0);
    check_case("shift 63 positive", 1'b1, '0, '0, '0,
               NUMERATOR_MAX_VALUE, RNE_SHIFT_MAX, 1'b0,
               NUMERATOR_MAX_VALUE, numerator64_t'(1), act8_t'(1),
               1'b0, 1'b0);
    check_case("shift 63 negative", 1'b1, '0, '0, '0,
               NUMERATOR_MIN_VALUE, RNE_SHIFT_MAX, 1'b0,
               NUMERATOR_MIN_VALUE, numerator64_t'(-1), act8_t'(-1),
               1'b0, 1'b0);

    // Normative ordinary and SSN equations.
    check_case("ordinary affine KAT", 1'b0, acc32_t'(5), acc32_t'(1),
               acc32_t'(3), '0, shift_t'(2), 1'b0,
               numerator64_t'(18), numerator64_t'(4), act8_t'(4),
               1'b0, 1'b0);
    check_case("SSN affine KAT", 1'b1, acc32_t'(-3), '0,
               acc32_t'(-2), numerator64_t'(1), shift_t'(1), 1'b0,
               numerator64_t'(7), numerator64_t'(4), act8_t'(4),
               1'b0, 1'b0);

    check_case("positive saturation", 1'b0, acc32_t'(200), '0,
               acc32_t'(1), '0, RNE_SHIFT_MIN, 1'b0,
               numerator64_t'(200), numerator64_t'(200), act8_t'(A8_MAX),
               1'b0, 1'b0);
    check_case("negative saturation", 1'b0, acc32_t'(-200), '0,
               acc32_t'(1), '0, RNE_SHIFT_MIN, 1'b0,
               numerator64_t'(-200), numerator64_t'(-200), act8_t'(A8_MIN),
               1'b0, 1'b0);
    check_case("relu before saturation", 1'b1, '0, '0, '0,
               numerator64_t'(-300), RNE_SHIFT_MIN, 1'b1,
               numerator64_t'(-300), numerator64_t'(-300), act8_t'(0),
               1'b0, 1'b0);

    // Overflow paths must report the precise stage and expose no wrapped data.
    check_case("ordinary ACC32 positive overflow", 1'b0,
               ACC32_MAX_VALUE, acc32_t'(1), acc32_t'(1), '0,
               RNE_SHIFT_MIN, 1'b0, '0, '0, '0, 1'b1, 1'b0);
    check_case("ordinary ACC32 negative overflow", 1'b0,
               ACC32_MIN_VALUE, acc32_t'(-1), acc32_t'(1), '0,
               RNE_SHIFT_MIN, 1'b0, '0, '0, '0, 1'b1, 1'b0);
    check_case("SSN positive INT64 overflow", 1'b1,
               acc32_t'(1), '0, acc32_t'(1), NUMERATOR_MAX_VALUE,
               RNE_SHIFT_MIN, 1'b0, '0, '0, '0, 1'b0, 1'b1);
    check_case("SSN negative INT64 overflow", 1'b1,
               acc32_t'(-1), '0, acc32_t'(1), NUMERATOR_MIN_VALUE,
               RNE_SHIFT_MIN, 1'b0, '0, '0, '0, 1'b0, 1'b1);

    $display("abi2_output_math_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
