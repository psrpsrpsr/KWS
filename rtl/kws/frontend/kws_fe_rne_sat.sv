`timescale 1ns/1ps
// Signed INT64, shift 0..63, ties-to-even. width_i: 0=8,1=16,2=32.
// Reserved width=3 returns error (zero data), never silently reinterpreted.
module kws_fe_rne_sat #(
  parameter integer TAG_W = 32
) (
  input logic clk_i, rst_ni, flush_i,
  input logic req_valid_i, output logic req_ready_o,
  input logic [63:0] value_i, input logic [5:0] shift_i,
  input logic [1:0] width_i, input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [31:0] value_o, output logic saturated_o, error_o,
  output logic [TAG_W-1:0] tag_o
);
  logic [3:0] valid_q;
  logic advance;
  logic [63:0] magnitude_q, quotient_q, remainder_q, half_q, rounded_q;
  logic [5:0] shift_q;
  logic [2:0] negative_q;
  logic [1:0] width_q [0:2];
  logic [TAG_W-1:0] tag_q [0:2];
  logic shifted_q;
  logic [63:0] limit_c;
  logic [31:0] positive_limit_c, negative_limit_c;
  assign advance = !valid_q[3] || rsp_ready_i;
  assign req_ready_o = rst_ni && !flush_i && advance;
  assign rsp_valid_o = rst_ni && !flush_i && valid_q[3];
  always_comb begin
    case (width_q[2])
      0: begin positive_limit_c=32'd127; negative_limit_c=32'hffffff80; end
      1: begin positive_limit_c=32'd32767; negative_limit_c=32'hffff8000; end
      default: begin positive_limit_c=32'h7fffffff; negative_limit_c=32'h80000000; end
    endcase
    limit_c = {32'b0,positive_limit_c} + (negative_q[2] ? 64'd1 : 64'd0);
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) valid_q <= '0;
    else if (flush_i) valid_q <= '0;
    else if (advance) begin
      valid_q <= {valid_q[2:0],req_valid_i};
      if (req_valid_i) begin
        magnitude_q <= value_i[63] ? (~value_i + 64'd1) : value_i;
        negative_q[0] <= value_i[63]; shift_q <= shift_i;
        width_q[0] <= width_i; tag_q[0] <= tag_i;
      end
      if (valid_q[0]) begin
        quotient_q <= magnitude_q >> shift_q;
        remainder_q <= magnitude_q & ((64'd1 << shift_q) - 64'd1);
        half_q <= shift_q == 0 ? 64'd0 : (64'd1 << (shift_q - 6'd1));
        shifted_q <= shift_q != 0;
        negative_q[1] <= negative_q[0]; width_q[1] <= width_q[0]; tag_q[1] <= tag_q[0];
      end
      if (valid_q[1]) begin
        rounded_q <= quotient_q + ((shifted_q && ((remainder_q > half_q) ||
                       ((remainder_q == half_q) && quotient_q[0]))) ? 64'd1 : 64'd0);
        negative_q[2] <= negative_q[1]; width_q[2] <= width_q[1]; tag_q[2] <= tag_q[1];
      end
      if (valid_q[2]) begin
        tag_o <= tag_q[2]; error_o <= width_q[2] == 3;
        saturated_o <= (width_q[2] != 3) && (rounded_q > limit_c);
        if (width_q[2] == 3) value_o <= 32'b0;
        else if (rounded_q > limit_c)
          value_o <= negative_q[2] ? negative_limit_c : positive_limit_c;
        else value_o <= negative_q[2] ? (~rounded_q[31:0] + 32'd1) : rounded_q[31:0];
      end
    end
  end
endmodule
