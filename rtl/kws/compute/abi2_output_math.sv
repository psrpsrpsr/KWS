`timescale 1ns/1ps

// Combinational ABI 2 output-math primitive.
//
// ordinary: numerator = (acc32 + bias32) * multiplier32
// SSN:      numerator = acc32 * multiplier32 + offset64
//
// The image/program validator owns the semantic checks that an ordinary
// multiplier is nonnegative and that the selected record type matches the
// operation.  This block owns arithmetic overflow detection and never exposes
// a wrapped architectural value: every result is forced to zero on overflow.
module abi2_output_math (
  input  logic                              ssn_mode_i,
  input  kws_npu_abi2_pkg::acc32_t          acc_i,
  input  kws_npu_abi2_pkg::acc32_t          bias_i,
  input  kws_npu_abi2_pkg::acc32_t          multiplier_i,
  input  kws_npu_abi2_pkg::numerator64_t    offset_i,
  input  logic [kws_npu_abi2_pkg::PARAM_AFFINE_OC_SHIFT_WIDTH-1:0]
                                               shift_i,
  input  logic                              relu_i,

  output kws_npu_abi2_pkg::numerator64_t    numerator_o,
  output kws_npu_abi2_pkg::numerator64_t    rounded_o,
  output kws_npu_abi2_pkg::act8_t           result_o,
  output logic                              accumulator_overflow_o,
  output logic                              numerator_overflow_o,
  output logic                              overflow_o
);
  import kws_npu_abi2_pkg::*;

  localparam int unsigned SHIFT_WIDTH = PARAM_AFFINE_OC_SHIFT_WIDTH;

  logic signed [ACCUMULATOR_BITS:0] ordinary_acc_full_c;
  logic signed [NUMERATOR_BITS:0]   ordinary_numerator_full_c;
  logic signed [NUMERATOR_BITS-1:0] ssn_product_c;
  logic signed [NUMERATOR_BITS:0]   ssn_numerator_full_c;
  numerator64_t                     selected_numerator_c;
  numerator64_t                     rounded_c;
  numerator64_t                     activated_c;

  // Round abs(value) to nearest with an even quotient on an exact tie, then
  // restore the sign.  The explicit shift-zero path also handles INT64_MIN
  // without attempting to represent its positive magnitude as a signed value.
  function automatic numerator64_t signed_rne64(
    input numerator64_t                 value,
    input logic [SHIFT_WIDTH-1:0]       shift
  );
    logic [NUMERATOR_BITS-1:0] magnitude;
    logic [NUMERATOR_BITS-1:0] quotient;
    logic [NUMERATOR_BITS-1:0] remainder;
    logic [NUMERATOR_BITS-1:0] half;
    logic [NUMERATOR_BITS-1:0] rounded_magnitude;
    logic                      increment;
    begin
      magnitude         = '0;
      quotient          = '0;
      remainder         = '0;
      half              = '0;
      rounded_magnitude = '0;
      increment         = 1'b0;

      if (($unsigned(shift) < RNE_SHIFT_MIN) ||
          ($unsigned(shift) > RNE_SHIFT_MAX)) begin
        signed_rne64 = '0;
      end else if ($unsigned(shift) == RNE_SHIFT_MIN) begin
        signed_rne64 = value;
      end else begin
        magnitude = value[NUMERATOR_BITS-1] ?
                    (~$unsigned(value) + 1'b1) : $unsigned(value);
        quotient  = magnitude >> shift;
        remainder = magnitude - (quotient << shift);
        half      = {{(NUMERATOR_BITS-1){1'b0}}, 1'b1}
                    << (shift - 1'b1);
        increment = (remainder > half) ||
                    ((remainder == half) && quotient[0]);
        rounded_magnitude = quotient + increment;
        signed_rne64 = value[NUMERATOR_BITS-1] ?
                       -$signed(rounded_magnitude) :
                       $signed(rounded_magnitude);
      end
    end
  endfunction

  function automatic act8_t saturate_a8(input numerator64_t value);
    begin
      if (value > numerator64_t'(A8_MAX)) begin
        saturate_a8 = act8_t'(A8_MAX);
      end else if (value < numerator64_t'(A8_MIN)) begin
        saturate_a8 = act8_t'(A8_MIN);
      end else begin
        saturate_a8 = act8_t'(value);
      end
    end
  endfunction

  always_comb begin
    // Keep one guard bit for the architectural ACC32 bias addition.
    ordinary_acc_full_c =
        $signed({acc_i[ACCUMULATOR_BITS-1], acc_i}) +
        $signed({bias_i[ACCUMULATOR_BITS-1], bias_i});

    // The sign-extended operands make the full 33x32 result visible in 65
    // bits, so checking the upper two bits cannot be defeated by expression
    // sizing or an intermediate wrap.
    ordinary_numerator_full_c =
        $signed({{(NUMERATOR_BITS-ACCUMULATOR_BITS){
                      ordinary_acc_full_c[ACCUMULATOR_BITS]}},
                  ordinary_acc_full_c}) *
        $signed({{((NUMERATOR_BITS+1)-ACCUMULATOR_BITS){
                      multiplier_i[ACCUMULATOR_BITS-1]}},
                  multiplier_i});

    // A signed 32x32 product fits exactly in the generated INT64 numerator
    // width.  The following addition retains one extra bit for overflow.
    ssn_product_c =
        $signed({{(NUMERATOR_BITS-ACCUMULATOR_BITS){
                      acc_i[ACCUMULATOR_BITS-1]}}, acc_i}) *
        $signed({{(NUMERATOR_BITS-ACCUMULATOR_BITS){
                      multiplier_i[ACCUMULATOR_BITS-1]}}, multiplier_i});
    ssn_numerator_full_c =
        $signed({ssn_product_c[NUMERATOR_BITS-1], ssn_product_c}) +
        $signed({offset_i[NUMERATOR_BITS-1], offset_i});

    accumulator_overflow_o = !ssn_mode_i &&
        (ordinary_acc_full_c[ACCUMULATOR_BITS] !=
         ordinary_acc_full_c[ACCUMULATOR_BITS-1]);
    numerator_overflow_o = ssn_mode_i ?
        (ssn_numerator_full_c[NUMERATOR_BITS] !=
         ssn_numerator_full_c[NUMERATOR_BITS-1]) :
        (ordinary_numerator_full_c[NUMERATOR_BITS] !=
         ordinary_numerator_full_c[NUMERATOR_BITS-1]);
    overflow_o = accumulator_overflow_o || numerator_overflow_o;

    selected_numerator_c = ssn_mode_i ?
                           ssn_numerator_full_c[NUMERATOR_BITS-1:0] :
                           ordinary_numerator_full_c[NUMERATOR_BITS-1:0];
    rounded_c   = signed_rne64(selected_numerator_c, shift_i);
    activated_c = (relu_i && rounded_c[NUMERATOR_BITS-1]) ? '0 : rounded_c;

    if (overflow_o) begin
      numerator_o = '0;
      rounded_o   = '0;
      result_o    = '0;
    end else begin
      numerator_o = selected_numerator_c;
      rounded_o   = rounded_c;
      result_o    = saturate_a8(activated_c);
    end
  end

endmodule
