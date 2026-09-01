`timescale 1ns/1ps

// Expands one logical K64 CIM activation line into up to sixteen native
// four-bank activation_spad reads.  channel_base is required to be a multiple
// of 64 by the CIM K-tile schedule; row_base already includes position and
// channel-group offsets.
module cim_spad_line_fetch (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              line_req_valid_i,
  output logic                              line_req_ready_o,
  input  kws_npu_pkg::npu_buffer_e          line_buffer_i,
  input  logic [12:0]                       line_position_i,
  input  logic [10:0]                       line_channel_base_i,
  input  logic [12:0]                       line_row_base_i,
  input  logic [6:0]                        line_valid_count_i,
  output logic                              line_rsp_valid_o,
  input  logic                              line_rsp_ready_i,
  output logic [kws_npu_pkg::CIM_N-1:0][23:0] line_rsp_data_o,
  output logic                              line_rsp_error_o,

  output logic                              spad_rd_req_valid_o,
  input  logic                              spad_rd_req_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_rd_buffer_o,
  output logic [3:0]                        spad_rd_lane_valid_o,
  output logic [3:0][12:0]                  spad_rd_addr_o,
  input  logic                              spad_rd_rsp_valid_i,
  output logic                              spad_rd_rsp_ready_o,
  input  logic [3:0]                        spad_rd_rsp_lane_valid_i,
  input  logic [3:0][23:0]                  spad_rd_rsp_data_i,
  input  logic                              spad_rd_rsp_bounds_error_i,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  typedef enum logic [2:0] {ST_IDLE, ST_REQ, ST_RSP, ST_OUT} state_e;
  state_e state_q;
  npu_buffer_e buffer_q;
  logic [12:0] row_base_q;
  logic [6:0] valid_count_q;
  logic [3:0] group_q;
  logic [CIM_N-1:0][23:0] data_q;
  logic error_q;
  logic [3:0] current_lane_valid;
  integer comb_lane;
  integer seq_lane;

  always_comb begin
    current_lane_valid = '0;
    for (comb_lane = 0; comb_lane < 4; comb_lane = comb_lane + 1) begin
      current_lane_valid[comb_lane] = (({group_q, 2'b00} + comb_lane) <
                                       valid_count_q);
    end
  end

  assign line_req_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign line_rsp_valid_o = rst_ni && !flush_i && (state_q == ST_OUT);
  assign line_rsp_data_o  = data_q;
  assign line_rsp_error_o = error_q;

  assign spad_rd_req_valid_o  = rst_ni && !flush_i && (state_q == ST_REQ);
  assign spad_rd_buffer_o     = buffer_q;
  assign spad_rd_lane_valid_o = current_lane_valid;
  assign spad_rd_addr_o       = {4{row_base_q + group_q}};
  assign spad_rd_rsp_ready_o  = rst_ni && !flush_i && (state_q == ST_RSP);
  assign busy_o               = state_q != ST_IDLE;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic final_group;
    if (!rst_ni) begin
      state_q       <= ST_IDLE;
      buffer_q      <= BUF_ACT_SRC;
      row_base_q    <= '0;
      valid_count_q <= '0;
      group_q       <= '0;
      data_q        <= '0;
      error_q       <= 1'b0;
    end else if (flush_i) begin
      state_q <= ST_IDLE;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (line_req_valid_i && line_req_ready_o) begin
            buffer_q      <= line_buffer_i;
            row_base_q    <= line_row_base_i;
            valid_count_q <= line_valid_count_i;
            group_q       <= '0;
            data_q        <= '0;
            error_q       <= (line_valid_count_i == 0) ||
                             (line_valid_count_i > CIM_N) ||
                             (line_channel_base_i[5:0] != 0) ||
                             ((int'(line_row_base_i) +
                               ((int'(line_valid_count_i) - 1) >> 2)) >=
                              int'(buffer_depth(line_buffer_i)));
            // position is metadata already folded into row_base by the engine.
            state_q <= ((line_valid_count_i == 0) ||
                        (line_valid_count_i > CIM_N) ||
                        (line_channel_base_i[5:0] != 0) ||
                        ((int'(line_row_base_i) +
                          ((int'(line_valid_count_i) - 1) >> 2)) >=
                         int'(buffer_depth(line_buffer_i)))) ?
                       ST_OUT : ST_REQ;
          end
        end
        ST_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) state_q <= ST_RSP;
        end
        ST_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              if (current_lane_valid[seq_lane]) begin
                data_q[{group_q, 2'b00} + seq_lane] <=
                    spad_rd_rsp_data_i[seq_lane];
              end
            end
            if (spad_rd_rsp_bounds_error_i ||
                (spad_rd_rsp_lane_valid_i != current_lane_valid)) begin
              error_q <= 1'b1;
              state_q <= ST_OUT;
            end else begin
              final_group = (({group_q, 2'b00} + 4) >= valid_count_q);
              if (final_group) begin
                state_q <= ST_OUT;
              end else begin
                group_q <= group_q + 1'b1;
                state_q <= ST_REQ;
              end
            end
          end
        end
        ST_OUT: begin
          if (line_rsp_valid_o && line_rsp_ready_i) state_q <= ST_IDLE;
        end
        default: begin
          error_q <= 1'b1;
          state_q <= ST_OUT;
        end
      endcase
    end
  end

  // Keep the folded-position contract visible to lint without affecting logic.
  wire unused_position = ^line_position_i;

endmodule
