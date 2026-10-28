`timescale 1ns/1ps
// Four register boundaries: magnitude -> 16-bit products -> sum -> sign.
// Shared global enable freezes every token when the final slot is stalled.
module kws_fe_mul32 #(
  parameter integer TAG_W = 32
) (
  input logic clk_i, rst_ni, flush_i,
  input logic req_valid_i, output logic req_ready_o,
  input logic [31:0] a_i, b_i, input logic signed_i,
  input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [63:0] product_o, output logic [TAG_W-1:0] tag_o
);
  logic [3:0] valid_q;
  logic advance;
  logic [31:0] a_q, b_q, p00_q, p01_q, p10_q, p11_q;
  logic [63:0] magnitude_q;
  logic [2:0] negative_q;
  logic [TAG_W-1:0] tag_q [0:2];
  assign advance = !valid_q[3] || rsp_ready_i;
  assign req_ready_o = rst_ni && !flush_i && advance;
  assign rsp_valid_o = rst_ni && !flush_i && valid_q[3];
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) valid_q <= '0;
    else if (flush_i) valid_q <= '0;
    else if (advance) begin
      valid_q <= {valid_q[2:0], req_valid_i};
      if (req_valid_i) begin
        a_q <= signed_i && a_i[31] ? (~a_i + 32'd1) : a_i;
        b_q <= signed_i && b_i[31] ? (~b_i + 32'd1) : b_i;
        negative_q[0] <= signed_i && (a_i[31] ^ b_i[31]);
        tag_q[0] <= tag_i;
      end
      if (valid_q[0]) begin
        p00_q <= a_q[15:0] * b_q[15:0];
        p01_q <= a_q[15:0] * b_q[31:16];
        p10_q <= a_q[31:16] * b_q[15:0];
        p11_q <= a_q[31:16] * b_q[31:16];
        negative_q[1] <= negative_q[0]; tag_q[1] <= tag_q[0];
      end
      if (valid_q[1]) begin
        magnitude_q <= {32'b0,p00_q} + {16'b0,p01_q,16'b0}
                     + {16'b0,p10_q,16'b0} + {p11_q,32'b0};
        negative_q[2] <= negative_q[1]; tag_q[2] <= tag_q[1];
      end
      if (valid_q[2]) begin
        product_o <= negative_q[2] ? (~magnitude_q + 64'd1) : magnitude_q;
        tag_o <= tag_q[2];
      end
    end
  end
endmodule
