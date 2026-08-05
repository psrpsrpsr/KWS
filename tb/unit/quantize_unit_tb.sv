`timescale 1ns/1ps

module quantize_unit_tb;
  logic signed [23:0] value;
  logic signed [15:0] multiplier;
  logic        [4:0]  shift;
  logic signed [7:0]  zero_point;
  logic signed [7:0]  result;
  logic               saturated;

  int24_to_int8_quant dut (
    .value_i      (value),
    .multiplier_i (multiplier),
    .shift_i      (shift),
    .zero_point_i (zero_point),
    .value_o      (result),
    .saturated_o  (saturated)
  );

  task automatic check_case(
    input logic signed [23:0] test_value,
    input logic signed [15:0] test_multiplier,
    input logic        [4:0]  test_shift,
    input logic signed [7:0]  test_zero_point,
    input logic signed [7:0]  expected_result,
    input logic               expected_saturated,
    input string              case_name
  );
    begin
      value       = test_value;
      multiplier  = test_multiplier;
      shift       = test_shift;
      zero_point  = test_zero_point;
      #1;
      if ((result !== expected_result) ||
          (saturated !== expected_saturated)) begin
        $error("%s: result=%0d saturated=%0b, expected=%0d/%0b",
               case_name, result, saturated,
               expected_result, expected_saturated);
        $fatal(1);
      end
    end
  endtask

  initial begin
    value      = '0;
    multiplier = '0;
    shift      = '0;
    zero_point = '0;

    check_case(24'sd0,    16'sd1,  5'd0,  8'sd0,    8'sd0,    1'b0, "zero");
    check_case(24'sd1792, 16'sd1,  5'd4, -8'sd7,    8'sd105,  1'b0, "smoke vector");
    check_case(24'sd8,    16'sd1,  5'd4,  8'sd0,    8'sd1,    1'b0, "positive half away");
    check_case(-24'sd8,   16'sd1,  5'd4,  8'sd0,   -8'sd1,    1'b0, "negative half away");
    check_case(24'sd127,  16'sd1,  5'd0,  8'sd0,    8'sd127,  1'b0, "positive boundary");
    check_case(24'sd128,  16'sd1,  5'd0,  8'sd0,    8'sd127,  1'b1, "positive saturation");
    check_case(-24'sd128, 16'sd1,  5'd0,  8'sd0,   -8'sd128,  1'b0, "negative boundary");
    check_case(-24'sd129, 16'sd1,  5'd0,  8'sd0,   -8'sd128,  1'b1, "negative saturation");
    check_case(24'sd3,   -16'sd2,  5'd1,  8'sd5,    8'sd2,    1'b0, "negative multiplier");

    $display("PASS: INT24-to-INT8 quantization boundaries");
    $finish;
  end

endmodule
