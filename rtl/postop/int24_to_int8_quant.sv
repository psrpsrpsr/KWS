`timescale 1ns/1ps

module int24_to_int8_quant (
  input  logic signed [23:0] value_i,
  input  logic signed [15:0] multiplier_i,
  input  logic        [4:0]  shift_i,
  input  logic signed [7:0]  zero_point_i,
  output logic signed [7:0]  value_o,
  output logic               saturated_o
);

  logic signed [39:0] product;
  logic        [39:0] magnitude;
  logic        [40:0] rounded_magnitude;
  logic signed [40:0] scaled;
  logic signed [40:0] biased;
  logic        [40:0] rounding_increment;

  // Round to nearest, with exact half-way cases away from zero.  The widened
  // magnitude path also handles the most-negative two's-complement product.
  always_comb begin
    product = value_i * multiplier_i;

    if (product < 0) begin
      magnitude = (~product) + 1'b1;
    end else begin
      magnitude = product;
    end

    if (shift_i == 0) begin
      rounding_increment = '0;
      rounded_magnitude  = {1'b0, magnitude};
    end else begin
      rounding_increment = 41'd1 << (shift_i - 1'b1);
      rounded_magnitude  = ({1'b0, magnitude} + rounding_increment) >> shift_i;
    end

    if (product < 0) begin
      scaled = -$signed(rounded_magnitude);
    end else begin
      scaled = $signed(rounded_magnitude);
    end

    biased = scaled + $signed(zero_point_i);
    saturated_o = 1'b0;
    if (biased > 41'sd127) begin
      value_o     = 8'sd127;
      saturated_o = 1'b1;
    end else if (biased < -41'sd128) begin
      value_o     = -8'sd128;
      saturated_o = 1'b1;
    end else begin
      value_o = biased[7:0];
    end
  end

endmodule
