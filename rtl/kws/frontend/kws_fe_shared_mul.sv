`timescale 1ns/1ps
// Four mutually exclusive operator clients share the unchanged four-stage
// multiplier. This is a service/router, not an arbiter between active operators.
// Keep owner_i constant from the first offered request until idle_o. Soft abort
// belongs to the operator: it must drain accepted beats, not flush this service.
module kws_fe_shared_mul (
  input logic clk_i, rst_ni, flush_i,
  input logic [1:0] owner_i,
  input logic [3:0] req_valid_i, output logic [3:0] req_ready_o,
  input logic [31:0] a_i [0:3], b_i [0:3],
  input logic [3:0] signed_i, input logic [39:0] tag_i [0:3],
  output logic [3:0] rsp_valid_o, input logic [3:0] rsp_ready_i,
  output logic [63:0] product_o [0:3], output logic [39:0] tag_o [0:3],
  output logic [2:0] pending_o, output logic idle_o, protocol_error_o
);
  logic locked_q;
  logic [1:0] owner_q;
  logic [2:0] pending_q, pending_c;
  logic [3:0] owner_mask;
  logic owner_bad, requester_bad, capacity, mv, mr, rv, rr;
  logic [63:0] product;
  logic [41:0] result_tag;
  wire active = rst_ni && !flush_i;
  wire request_fire = mv && mr;
  wire response_fire = rv && rr;

  assign owner_mask = 4'b0001 << owner_i;
  assign owner_bad = locked_q && owner_i != owner_q;
  assign requester_bad = |(req_valid_i & ~owner_mask);
  // A full pipeline may replace a retiring beat on the very same edge.
  assign capacity = pending_q < 4 || response_fire;
  assign mv = active && !owner_bad && !requester_bad && capacity && req_valid_i[owner_i];
  assign rr = active && rsp_ready_i[result_tag[41:40]];
  assign pending_o = active ? pending_q : 3'd0;
  assign idle_o = active && pending_q == 0 && !locked_q && !(|req_valid_i) && !rv;

  always_comb begin
    req_ready_o = 0;
    rsp_valid_o = 0;
    if (active && !owner_bad && !requester_bad && capacity)
      req_ready_o[owner_i] = mr;
    if (active && rv) rsp_valid_o[result_tag[41:40]] = 1'b1;
    for (integer k=0; k<4; k++) begin
      product_o[k] = product;
      tag_o[k] = result_tag[39:0];
    end
    pending_c = pending_q;
    case ({request_fire,response_fire})
      2'b10: pending_c = pending_q + 3'd1;
      2'b01: pending_c = pending_q - 3'd1;
      default: begin end
    endcase
  end

  kws_fe_mul32 #(.TAG_W(42)) mul (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .req_valid_i(mv), .req_ready_o(mr), .a_i(a_i[owner_i]),
    .b_i(b_i[owner_i]), .signed_i(signed_i[owner_i]),
    .tag_i({owner_i,tag_i[owner_i]}), .rsp_valid_o(rv),
    .rsp_ready_i(rr), .product_o(product), .tag_o(result_tag)
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      locked_q <= 0; owner_q <= 0; pending_q <= 0; protocol_error_o <= 0;
    end else if (flush_i) begin
      locked_q <= 0; owner_q <= 0; pending_q <= 0; protocol_error_o <= 0;
    end else begin
      pending_q <= pending_c;
      // Diagnostics are sticky, but never prevent already accepted responses
      // from draining. Illegal new requests are not acknowledged or enqueued.
      if (owner_bad || requester_bad ||
          (response_fire && pending_q == 0) || pending_c > 4)
        protocol_error_o <= 1;
      if (!locked_q && req_valid_i[owner_i] && !requester_bad) begin
        locked_q <= 1;
        owner_q <= owner_i;
      end
      if (pending_c == 0 && !(|req_valid_i)) locked_q <= 0;
    end
  end
endmodule
