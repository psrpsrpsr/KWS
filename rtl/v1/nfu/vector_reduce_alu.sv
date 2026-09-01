`timescale 1ns/1ps

// Four-lane arithmetic primitive used by the NFU datapath.
//
// Mode encoding (frozen for v1 integration):
//   0 DOT_MAC       signed A24 * signed W8 accumulated into ACC40
//   1 VECTOR_ADD    A + B + optional C
//   2 VECTOR_MAX    signed max(A, B)
//   3 VECTOR_COPY   A
//   4 REDUCE_SUM    running signed A24 sum
//   5 REDUCE_AVG    same running sum; Q16 reciprocal is a shared-post-op job
//
// DOT/REDUCE commands form a group. group_start clears ACC explicitly before
// applying the current contribution, and group_last emits the inclusive sum.
// Vector commands must assert both group_start and group_last and emit once.
module vector_reduce_alu (
  input  logic                          clk_i,
  input  logic                          rst_ni,
  input  logic                          flush_i,

  input  logic                          cmd_valid_i,
  output logic                          cmd_ready_o,
  input  logic [15:0]                   cmd_job_id_i,
  input  logic [6:0]                    cmd_op_tag_i,
  input  logic [6:0]                    cmd_desc_index_i,
  input  logic [2:0]                    cmd_mode_i,
  input  logic                          cmd_group_start_i,
  input  logic                          cmd_group_last_i,
  input  logic [3:0]                    cmd_lane_valid_i,
  input  logic [3:0][23:0]              cmd_a_i,
  input  logic [3:0][7:0]               cmd_weight_i,
  input  logic [3:0][23:0]              cmd_b_i,
  input  logic [3:0][23:0]              cmd_c_i,
  input  logic                          cmd_use_c_i,

  output logic                          result_valid_o,
  input  logic                          result_ready_i,
  output logic [15:0]                   result_job_id_o,
  output logic [6:0]                    result_op_tag_o,
  output logic [6:0]                    result_desc_index_o,
  output logic [2:0]                    result_mode_o,
  output logic [3:0]                    result_lane_valid_o,
  output logic [3:0][39:0]              result_data_o,

  output logic                          err_valid_o,
  input  logic                          err_ready_i,
  output kws_npu_pkg::npu_error_event_t err_o
);

  import kws_npu_pkg::*;

  localparam logic [2:0] MODE_DOT_MAC     = 3'd0;
  localparam logic [2:0] MODE_VECTOR_ADD  = 3'd1;
  localparam logic [2:0] MODE_VECTOR_MAX  = 3'd2;
  localparam logic [2:0] MODE_VECTOR_COPY = 3'd3;
  localparam logic [2:0] MODE_REDUCE_SUM  = 3'd4;
  localparam logic [2:0] MODE_REDUCE_AVG  = 3'd5;

  localparam logic [7:0] DETAIL_ACC_OVERFLOW = 8'h01;
  localparam logic [7:0] DETAIL_BAD_MODE     = 8'h02;
  localparam logic [7:0] DETAIL_BAD_GROUP    = 8'h03;

  localparam logic signed [40:0] ACC40_MAX_EXT = 41'sd549_755_813_887;
  localparam logic signed [40:0] ACC40_MIN_EXT = -41'sd549_755_813_888;

  logic [3:0][39:0] acc_q;
  logic             group_active_q;
  logic [2:0]       active_mode_q;
  logic [15:0]      active_job_id_q;
  logic [6:0]       active_op_tag_q;
  logic [6:0]       active_desc_index_q;
  logic [3:0]       active_lane_valid_q;

  logic             result_valid_q;
  logic [15:0]      result_job_id_q;
  logic [6:0]       result_op_tag_q;
  logic [6:0]       result_desc_index_q;
  logic [2:0]       result_mode_q;
  logic [3:0]       result_lane_valid_q;
  logic [3:0][39:0] result_data_q;

  logic             err_valid_q;
  npu_error_event_t err_q;

  logic mode_known_c;
  logic accumulator_mode_c;
  logic vector_mode_c;
  logic protocol_error_c;
  logic overflow_c;
  logic command_error_c;
  logic emit_result_c;
  logic [1:0] overflow_lane_c;

  logic signed [31:0] product_c [0:3];
  logic signed [40:0] base_c [0:3];
  logic signed [40:0] candidate_c [0:3];
  logic signed [40:0] a_ext_c [0:3];
  logic signed [40:0] b_ext_c [0:3];
  logic signed [40:0] c_ext_c [0:3];

  integer comb_lane;
  integer seq_lane;

  assign result_valid_o      = rst_ni && !flush_i && result_valid_q;
  assign result_job_id_o     = result_job_id_q;
  assign result_op_tag_o     = result_op_tag_q;
  assign result_desc_index_o = result_desc_index_q;
  assign result_mode_o       = result_mode_q;
  assign result_lane_valid_o = result_lane_valid_q;
  assign result_data_o       = result_data_q;
  assign err_valid_o         = rst_ni && !flush_i && err_valid_q;
  assign err_o               = err_q;

  // A consumed response may be replaced on the same edge. There is only one
  // arithmetic command stream and result/error are mutually exclusive.
  assign cmd_ready_o = rst_ni && !flush_i &&
                       (!result_valid_q || result_ready_i) &&
                       (!err_valid_q || err_ready_i);

  always_comb begin
    mode_known_c = (cmd_mode_i <= MODE_REDUCE_AVG);
    accumulator_mode_c = (cmd_mode_i == MODE_DOT_MAC) ||
                         (cmd_mode_i == MODE_REDUCE_SUM) ||
                         (cmd_mode_i == MODE_REDUCE_AVG);
    vector_mode_c = (cmd_mode_i == MODE_VECTOR_ADD) ||
                    (cmd_mode_i == MODE_VECTOR_MAX) ||
                    (cmd_mode_i == MODE_VECTOR_COPY);

    protocol_error_c = 1'b0;
    if (mode_known_c && accumulator_mode_c) begin
      if (cmd_group_start_i) begin
        protocol_error_c = group_active_q;
      end else begin
        protocol_error_c = !group_active_q ||
                           (cmd_mode_i != active_mode_q) ||
                           (cmd_job_id_i != active_job_id_q) ||
                           (cmd_op_tag_i != active_op_tag_q) ||
                           (cmd_desc_index_i != active_desc_index_q) ||
                           (cmd_lane_valid_i != active_lane_valid_q);
      end
    end else if (mode_known_c && vector_mode_c) begin
      protocol_error_c = group_active_q || !cmd_group_start_i ||
                         !cmd_group_last_i;
    end

    overflow_c      = 1'b0;
    overflow_lane_c = '0;
    for (comb_lane = 0; comb_lane < 4; comb_lane = comb_lane + 1) begin
      product_c[comb_lane] = $signed(cmd_a_i[comb_lane]) *
                             $signed(cmd_weight_i[comb_lane]);
      a_ext_c[comb_lane] = {{17{cmd_a_i[comb_lane][23]}}, cmd_a_i[comb_lane]};
      b_ext_c[comb_lane] = {{17{cmd_b_i[comb_lane][23]}}, cmd_b_i[comb_lane]};
      c_ext_c[comb_lane] = {{17{cmd_c_i[comb_lane][23]}}, cmd_c_i[comb_lane]};
      base_c[comb_lane] = cmd_group_start_i ? 41'sd0 :
                          $signed({acc_q[comb_lane][39], acc_q[comb_lane]});
      candidate_c[comb_lane] = base_c[comb_lane];

      unique case (cmd_mode_i)
        MODE_DOT_MAC: begin
          if (cmd_lane_valid_i[comb_lane]) begin
            candidate_c[comb_lane] = base_c[comb_lane] +
                                     {{9{product_c[comb_lane][31]}},
                                      product_c[comb_lane]};
          end
        end
        MODE_REDUCE_SUM,
        MODE_REDUCE_AVG: begin
          if (cmd_lane_valid_i[comb_lane]) begin
            candidate_c[comb_lane] = base_c[comb_lane] + a_ext_c[comb_lane];
          end
        end
        MODE_VECTOR_ADD: begin
          candidate_c[comb_lane] = cmd_lane_valid_i[comb_lane] ?
                                   (a_ext_c[comb_lane] + b_ext_c[comb_lane] +
                                    (cmd_use_c_i ? c_ext_c[comb_lane] :
                                     41'sd0)) : 41'sd0;
        end
        MODE_VECTOR_MAX: begin
          candidate_c[comb_lane] = cmd_lane_valid_i[comb_lane] ?
                                   (($signed(cmd_a_i[comb_lane]) >=
                                     $signed(cmd_b_i[comb_lane])) ?
                                    a_ext_c[comb_lane] : b_ext_c[comb_lane]) :
                                   41'sd0;
        end
        MODE_VECTOR_COPY: begin
          candidate_c[comb_lane] = cmd_lane_valid_i[comb_lane] ?
                                   a_ext_c[comb_lane] : 41'sd0;
        end
        default: candidate_c[comb_lane] = 41'sd0;
      endcase

      if (cmd_lane_valid_i[comb_lane] &&
          ((candidate_c[comb_lane] > ACC40_MAX_EXT) ||
           (candidate_c[comb_lane] < ACC40_MIN_EXT))) begin
        if (!overflow_c) begin
          overflow_lane_c = comb_lane[1:0];
        end
        overflow_c = 1'b1;
      end
    end

    command_error_c = !mode_known_c || protocol_error_c || overflow_c;
    emit_result_c = vector_mode_c ||
                    (accumulator_mode_c && cmd_group_last_i);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      acc_q                 <= '0;
      group_active_q        <= 1'b0;
      active_mode_q         <= '0;
      active_job_id_q       <= '0;
      active_op_tag_q       <= '0;
      active_desc_index_q   <= '0;
      active_lane_valid_q   <= '0;
      result_valid_q        <= 1'b0;
      result_job_id_q       <= '0;
      result_op_tag_q       <= '0;
      result_desc_index_q   <= '0;
      result_mode_q         <= '0;
      result_lane_valid_q   <= '0;
      result_data_q         <= '0;
      err_valid_q           <= 1'b0;
      err_q                 <= '0;
    end else if (flush_i) begin
      acc_q                 <= '0;
      group_active_q        <= 1'b0;
      active_mode_q         <= '0;
      active_job_id_q       <= '0;
      active_op_tag_q       <= '0;
      active_desc_index_q   <= '0;
      active_lane_valid_q   <= '0;
      result_valid_q        <= 1'b0;
      result_job_id_q       <= '0;
      result_op_tag_q       <= '0;
      result_desc_index_q   <= '0;
      result_mode_q         <= '0;
      result_lane_valid_q   <= '0;
      result_data_q         <= '0;
      err_valid_q           <= 1'b0;
      err_q                 <= '0;
    end else begin
      if (result_valid_q && result_ready_i) begin
        result_valid_q <= 1'b0;
      end
      if (err_valid_q && err_ready_i) begin
        err_valid_q <= 1'b0;
      end

      if (cmd_valid_i && cmd_ready_o) begin
        if (command_error_c) begin
          err_valid_q             <= 1'b1;
          err_q.code              <= NPU_ERR_NFU;
          err_q.desc_index        <= cmd_desc_index_i;
          err_q.controller_state  <= CTRL_RUN;
          err_q.detail            <= !mode_known_c ? DETAIL_BAD_MODE :
                                     protocol_error_c ? DETAIL_BAD_GROUP :
                                     DETAIL_ACC_OVERFLOW;
          err_q.address           <= overflow_c ? {62'd0, overflow_lane_c} : 64'd0;
          group_active_q          <= 1'b0;
        end else begin
          if (accumulator_mode_c) begin
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              acc_q[seq_lane] <= candidate_c[seq_lane][39:0];
            end
            group_active_q <= !cmd_group_last_i;
            if (cmd_group_start_i) begin
              active_mode_q       <= cmd_mode_i;
              active_job_id_q     <= cmd_job_id_i;
              active_op_tag_q     <= cmd_op_tag_i;
              active_desc_index_q <= cmd_desc_index_i;
              active_lane_valid_q <= cmd_lane_valid_i;
            end
          end

          if (emit_result_c) begin
            result_valid_q      <= 1'b1;
            result_job_id_q     <= cmd_job_id_i;
            result_op_tag_q     <= cmd_op_tag_i;
            result_desc_index_q <= cmd_desc_index_i;
            result_mode_q       <= cmd_mode_i;
            result_lane_valid_q <= cmd_lane_valid_i;
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              result_data_q[seq_lane] <= candidate_c[seq_lane][39:0];
            end
          end
        end
      end
    end
  end

endmodule
