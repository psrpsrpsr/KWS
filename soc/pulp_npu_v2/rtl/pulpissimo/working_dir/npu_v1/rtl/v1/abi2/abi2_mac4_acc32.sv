`timescale 1ns/1ps

// Four-lane ABI-2 A8 x W8 group accumulator.
//
// A group begins with group_start_i and ends inclusively with group_last_i.
// The lane-valid mask is captured on the start beat and must remain identical
// on every continuation beat.  Each active lane performs a signed INT8 x INT8
// product and a checked signed INT32 accumulation.
module abi2_mac4_acc32 (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              in_valid_i,
  output logic                              in_ready_o,
  input  logic                              group_start_i,
  input  logic                              group_last_i,
  input  logic [3:0]                        lane_valid_i,
  input  kws_npu_abi2_pkg::act8_t [3:0]     a8_i,
  input  kws_npu_abi2_pkg::weight8_t [3:0]  weight8_i,

  output logic                              result_valid_o,
  input  logic                              result_ready_i,
  output logic [3:0]                        result_lane_valid_o,
  output kws_npu_abi2_pkg::acc32_t [3:0]    result_acc_o,

  output logic                              error_valid_o,
  input  logic                              error_ready_i,
  output logic                              error_protocol_o,
  output logic                              error_overflow_o
);
  import kws_npu_abi2_pkg::*;

  acc32_t [3:0] accum_q;
  logic [3:0]   group_lane_mask_q;
  logic         group_active_q;

  acc32_t [3:0] result_acc_q;
  logic [3:0]   result_lane_valid_q;
  logic         result_valid_q;

  logic         error_valid_q;
  logic         error_protocol_q;
  logic         error_overflow_q;

  product16_t [3:0] product_c;
  acc32_t [3:0]     add_base_c;
  acc32_t [3:0]     add_result_c;
  logic signed [3:0][32:0] add_extended_c;
  logic [3:0]              add_overflow_c;
  logic                    protocol_error_c;
  logic                    any_overflow_c;

  wire result_retire = result_valid_q && result_ready_i;
  wire error_retire  = error_valid_q && error_ready_i;
  wire response_pending = result_valid_q || error_valid_q;
  wire response_retire  = result_retire || error_retire;
  wire in_fire = in_valid_i && in_ready_o;

  assign result_valid_o      = result_valid_q;
  assign result_lane_valid_o = result_lane_valid_q;
  assign result_acc_o        = result_acc_q;
  assign error_valid_o       = error_valid_q;
  assign error_protocol_o    = error_protocol_q;
  assign error_overflow_o    = error_overflow_q;

  // A retiring result/error can be replaced by a new input beat in the same
  // cycle.  Otherwise a pending response applies backpressure to the stream.
  assign in_ready_o = rst_ni && !flush_i &&
                      (!response_pending || response_retire);

  always_comb begin : p_protocol_check
    if (group_start_i) begin
      protocol_error_c = group_active_q || (lane_valid_i == '0);
    end else begin
      protocol_error_c = !group_active_q ||
                         (lane_valid_i != group_lane_mask_q);
    end
  end

  // Every lane uses a 33-bit signed addition.  A legal INT32 result has equal
  // sign bits in positions 32 and 31; a mismatch is positive/negative overflow.
  always_comb begin : p_checked_mac
    for (integer lane = 0; lane < 4; lane = lane + 1) begin
      product_c[lane] = product16_t'(
          $signed(a8_i[lane]) * $signed(weight8_i[lane]));
      add_base_c[lane] = group_start_i ? acc32_t'(0) : accum_q[lane];
      if (lane_valid_i[lane]) begin
        add_extended_c[lane] =
            {add_base_c[lane][31], add_base_c[lane]} +
            {{17{product_c[lane][15]}}, product_c[lane]};
      end else begin
        add_extended_c[lane] =
            {add_base_c[lane][31], add_base_c[lane]};
      end
      add_result_c[lane]   = acc32_t'(add_extended_c[lane][31:0]);
      add_overflow_c[lane] = lane_valid_i[lane] &&
                             (add_extended_c[lane][32] !=
                              add_extended_c[lane][31]);
    end
    any_overflow_c = |add_overflow_c;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_accumulator
    if (!rst_ni) begin
      accum_q             <= '0;
      group_lane_mask_q   <= '0;
      group_active_q      <= 1'b0;
      result_acc_q        <= '0;
      result_lane_valid_q <= '0;
      result_valid_q      <= 1'b0;
      error_valid_q       <= 1'b0;
      error_protocol_q    <= 1'b0;
      error_overflow_q    <= 1'b0;
    end else if (flush_i) begin
      accum_q             <= '0;
      group_lane_mask_q   <= '0;
      group_active_q      <= 1'b0;
      result_acc_q        <= '0;
      result_lane_valid_q <= '0;
      result_valid_q      <= 1'b0;
      error_valid_q       <= 1'b0;
      error_protocol_q    <= 1'b0;
      error_overflow_q    <= 1'b0;
    end else begin
      if (result_retire) begin
        result_valid_q <= 1'b0;
      end
      if (error_retire) begin
        error_valid_q    <= 1'b0;
        error_protocol_q <= 1'b0;
        error_overflow_q <= 1'b0;
      end

      if (in_fire) begin
        if (protocol_error_c) begin
          accum_q           <= '0;
          group_lane_mask_q <= '0;
          group_active_q    <= 1'b0;
          result_valid_q    <= 1'b0;
          error_valid_q     <= 1'b1;
          error_protocol_q  <= 1'b1;
          error_overflow_q  <= 1'b0;
        end else if (any_overflow_c) begin
          accum_q           <= '0;
          group_lane_mask_q <= '0;
          group_active_q    <= 1'b0;
          result_valid_q    <= 1'b0;
          error_valid_q     <= 1'b1;
          error_protocol_q  <= 1'b0;
          error_overflow_q  <= 1'b1;
        end else if (group_last_i) begin
          // group_last is inclusive: add_result_c contains this beat's product.
          result_acc_q        <= add_result_c;
          result_lane_valid_q <= group_start_i ? lane_valid_i :
                                                   group_lane_mask_q;
          result_valid_q      <= 1'b1;
          error_valid_q       <= 1'b0;
          error_protocol_q    <= 1'b0;
          error_overflow_q    <= 1'b0;
          accum_q             <= '0;
          group_lane_mask_q   <= '0;
          group_active_q      <= 1'b0;
        end else begin
          accum_q <= add_result_c;
          if (group_start_i) begin
            group_lane_mask_q <= lane_valid_i;
          end
          group_active_q <= 1'b1;
        end
      end
    end
  end

endmodule
