`timescale 1ns/1ps

module cim_precision_bridge (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              clear_sat_count_i,

  input  logic                              req_valid_i,
  output logic                              req_ready_o,
  input  logic [kws_npu_pkg::CIM_N-1:0][23:0] act_i,
  input  logic signed [15:0]                pre_mult_i,
  input  logic [5:0]                        pre_shift_i,
  input  kws_npu_pkg::npu_round_e           pre_round_i,

  output logic                              rsp_valid_o,
  input  logic                              rsp_ready_i,
  output logic [kws_npu_pkg::CIM_XIN_W-1:0] xin_o,
  output logic [kws_npu_pkg::CIM_N-1:0]     saturated_lane_o,
  output logic                              param_error_o,
  output logic [31:0]                       saturation_count_o
);
  import kws_npu_pkg::*;

  logic        rsp_valid_q;
  logic [CIM_XIN_W-1:0] xin_q;
  logic [CIM_N-1:0] saturated_lane_q;
  logic        param_error_q;
  logic [31:0] saturation_count_q;

  function automatic logic signed [7:0] sat8(input wide56_t value);
    if (value > 56'sd127) begin
      return 8'sd127;
    end
    if (value < -56'sd128) begin
      return 8'sh80;
    end
    return value[7:0];
  endfunction

  assign req_ready_o        = rst_ni && (!rsp_valid_q || rsp_ready_i);
  assign rsp_valid_o        = rsp_valid_q;
  assign xin_o              = xin_q;
  assign saturated_lane_o   = saturated_lane_q;
  assign param_error_o      = param_error_q;
  assign saturation_count_o = saturation_count_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_bridge
    integer lane;
    logic signed [39:0] product40;
    wide56_t            product56;
    wide56_t            shifted;
    logic [6:0]         packet_sat_count;
    logic [32:0]        count_sum;
    logic               parameter_invalid;
    if (!rst_ni) begin
      rsp_valid_q         <= 1'b0;
      xin_q               <= '0;
      saturated_lane_q    <= '0;
      param_error_q       <= 1'b0;
      saturation_count_q  <= '0;
    end else begin
      if (clear_sat_count_i) begin
        saturation_count_q <= '0;
      end

      if (rsp_valid_q && rsp_ready_i) begin
        rsp_valid_q <= 1'b0;
      end

      if (req_valid_i && req_ready_o) begin
        parameter_invalid = (pre_shift_i > 6'd39) ||
                            ((pre_round_i != ROUND_ARSHIFT) &&
                             (pre_round_i != ROUND_TIES_AWAY));
        packet_sat_count = '0;
        rsp_valid_q      <= 1'b1;
        param_error_q    <= parameter_invalid;
        xin_q            <= '0;
        saturated_lane_q <= '0;

        if (!parameter_invalid) begin
          for (lane = 0; lane < CIM_N; lane = lane + 1) begin
            product40 = $signed(act_i[lane]) * $signed(pre_mult_i);
            product56 = $signed({{16{product40[39]}}, product40});
            shifted   = shift_round56(product56, pre_shift_i, pre_round_i);
            xin_q[lane*8 +: 8] <= sat8(shifted);
            if ((shifted > 56'sd127) || (shifted < -56'sd128)) begin
              saturated_lane_q[lane] <= 1'b1;
              packet_sat_count = packet_sat_count + 1'b1;
            end
          end

          count_sum = {1'b0, saturation_count_q} + packet_sat_count;
          if (count_sum[32]) begin
            saturation_count_q <= 32'hffff_ffff;
          end else if (!clear_sat_count_i) begin
            saturation_count_q <= count_sum[31:0];
          end else begin
            // A simultaneously accepted packet is counted into the newly
            // cleared job counter.
            saturation_count_q <= {{25{1'b0}}, packet_sat_count};
          end
        end
      end
    end
  end

endmodule
