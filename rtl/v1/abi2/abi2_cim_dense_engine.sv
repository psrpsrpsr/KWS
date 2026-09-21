`timescale 1ns/1ps

// Direct-W8A8 dense engine for the N64/M8 Macro-CIM boundary.
//
// This first production-correct slice deliberately supports one K64 tile.
// Every dense layer in the frozen 69-op KWS program has K<=32 (the header is
// K=25), so no activation precision conversion or partial-sum truncation is
// present.  A later throughput revision may use more Macro rows and position
// reuse without changing this command/result contract.
module abi2_cim_dense_engine (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  // Common-domain cancellation: responders/Macro cancel the same requests.
  input  logic                                      hard_flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_op_command_t        cmd_i,

  output logic                                      packet_valid_o,
  input  logic                                      packet_ready_i,
  output abi2_runtime_pkg::abi2_acc32_packet_t      packet_o,

  output logic                                      completion_valid_o,
  input  logic                                      completion_ready_i,
  output abi2_runtime_pkg::abi2_engine_completion_t completion_o,
  output logic                                      busy_o,
  output logic [31:0]                               macro_program_count_o,
  output logic [31:0]                               macro_compute_count_o,

  // Logical 16-byte W8 line.  byte n is rsp_data[8*n +: 8].
  output logic                                      weight_req_valid_o,
  input  logic                                      weight_req_ready_i,
  output logic [8:0]                                weight_req_row_o,
  input  logic                                      weight_rsp_valid_i,
  output logic                                      weight_rsp_ready_o,
  input  logic [127:0]                              weight_rsp_data_i,
  input  logic                                      weight_rsp_error_i,

  // Packed-A8 SPAD read service.  This engine issues one active lane while
  // gathering a K64 vector; padding taps issue no memory transaction.
  output logic                                      spad_rd_req_valid_o,
  input  logic                                      spad_rd_req_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_rd_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     spad_rd_addr_o,
  input  logic                                      spad_rd_rsp_valid_i,
  output logic                                      spad_rd_rsp_ready_o,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_rsp_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_rd_rsp_data_i,
  input  logic                                      spad_rd_rsp_bounds_error_i,

  // Published N64/M8/R18/ACC24 Macro-CIM functional pins.  The top level may
  // bind these to a verification model, delivered physical wrapper or macro
  // black box; the dense engine itself never substitutes a digital DOT path.
  output logic                                      macro_cim_en_o,
  output logic [4:0]                                macro_cim_row_addr_o,
  output logic [511:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [191:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [9:0]                                macro_global_row_addr_o,
  output logic [127:0]                              macro_global_wdata_o,
  output logic [15:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,
  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i
);
  import kws_npu_abi2_pkg::*;
  logic cancel_c;
  assign cancel_c = flush_i || hard_flush_i;
  import abi2_runtime_pkg::*;

  localparam int unsigned CIM_N = 64;
  localparam int unsigned CIM_M = 8;
  localparam int unsigned CIM_R = 18;
  localparam int unsigned CIM_ICP = CIM_N / 2;
  localparam logic [7:0] DETAIL_BAD_COMMAND = 8'h01;
  localparam logic [7:0] DETAIL_K_GT_64 = 8'h02;
  localparam logic [7:0] DETAIL_WEIGHT = 8'h03;
  localparam logic [7:0] DETAIL_SPAD = 8'h04;
  localparam logic [7:0] DETAIL_MACRO = 8'h05;
  localparam logic [7:0] DETAIL_COUNT = 8'h06;

  typedef enum logic [4:0] {
    ST_IDLE,
    ST_VALIDATE,
    ST_GROUP_SETUP,
    ST_WEIGHT_REQ,
    ST_WEIGHT_RSP,
    ST_PROG_READY,
    ST_PROG_PULSE,
    ST_PROG_DONE,
    ST_X_CLEAR,
    ST_X_NEXT,
    ST_X_REQ,
    ST_X_RSP,
    ST_COMPUTE_READY,
    ST_COMPUTE_RESULT,
    ST_EMIT_LO,
    ST_EMIT_HI,
    ST_COMPLETE,
    ST_ABORT_WEIGHT,
    ST_ABORT_SPAD,
    ST_ABORT_PROGRAM,
    ST_ABORT_COMPUTE
  } state_e;

  state_e state_q;
  abi2_op_command_t cmd_q;
  abi2_engine_completion_t completion_q;

  logic [9:0]  k_total_q;
  logic [12:0] position_count_q;
  logic [12:0] position_index_q;
  logic [6:0]  position_w_q;
  logic [5:0]  position_h_q;
  logic [5:0]  oc_base_q;
  logic [5:0]  valid_outputs_q;
  logic [13:0] weight_group_base_q;
  logic [13:0] weight_group_end_q;
  logic [8:0]  weight_line_q;
  logic [8:0]  weight_last_line_q;
  logic [5:0]  program_icp_q;

  logic [9:0]  gather_k_q;
  logic [5:0]  gather_ic_q;
  logic [2:0]  gather_tap_h_q;
  logic [2:0]  gather_tap_w_q;
  logic [511:0] xin_q;
  logic [191:0] macro_acc_q;
  logic [31:0] produced_count_q;
  logic [31:0] macro_program_count_q;
  logic [31:0] macro_compute_count_q;

  // At most 8 output channels x 64 K bytes.  Only the valid group prefix is
  // written; all K/output tails are forced to zero while programming Macro.
  logic [7:0] weight_cache_q [0:511];

  integer pad_h_c;
  integer pad_w_c;
  integer dilation_c;
  integer input_h_c;
  integer input_w_c;
  integer groups_c;
  integer spad_addr_c;
  logic   gather_is_padding_c;
  logic [3:0] gather_lane_onehot_c;
  logic [12:0] gather_spad_addr_c;
  logic emit_has_hi_c;
  logic emit_final_packet_c;
  logic [2:0] emit_lane_count_c;

  task automatic fail_command(input logic [7:0] detail);
    begin
      completion_q.job_id           <= cmd_q.job_id;
      completion_q.op_tag           <= cmd_q.op_tag;
      completion_q.descriptor_index <= cmd_q.descriptor_index;
      completion_q.error_class      <= ABI2_RUNTIME_ERROR_CIM;
      completion_q.error_detail     <= detail;
      completion_q.produced_count   <= produced_count_q;
      state_q                       <= ST_COMPLETE;
    end
  endtask

  task automatic advance_gather_index;
    begin
      gather_k_q <= gather_k_q + 1'b1;
      if (gather_ic_q + 1'b1 < cmd_q.descriptor.cin) begin
        gather_ic_q <= gather_ic_q + 1'b1;
      end else begin
        gather_ic_q <= '0;
        if (gather_tap_w_q + 1'b1 < cmd_q.descriptor.kernel_w) begin
          gather_tap_w_q <= gather_tap_w_q + 1'b1;
        end else begin
          gather_tap_w_q <= '0;
          gather_tap_h_q <= gather_tap_h_q + 1'b1;
        end
      end
    end
  endtask

  always_comb begin : p_gather_address
    dilation_c = 1 << cmd_q.descriptor.dilation_log2;
    pad_h_c = 0;
    pad_w_c = 0;
    if (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) begin
      pad_h_c = (dilation_c * (int'(cmd_q.descriptor.kernel_h) - 1)) / 2;
      pad_w_c = (dilation_c * (int'(cmd_q.descriptor.kernel_w) - 1)) / 2;
    end else if (cmd_q.descriptor.pad_mode ==
                 ABI2_PAD_MODE_VALID_H_SAME_W) begin
      pad_w_c = (dilation_c * (int'(cmd_q.descriptor.kernel_w) - 1)) / 2;
    end

    input_h_c = int'(position_h_q) *
                (cmd_q.descriptor.stride_h_2 ? 2 : 1) +
                int'(gather_tap_h_q) * dilation_c - pad_h_c;
    input_w_c = int'(position_w_q) *
                (cmd_q.descriptor.stride_w_2 ? 2 : 1) +
                int'(gather_tap_w_q) * dilation_c - pad_w_c;
    gather_is_padding_c = (input_h_c < 0) ||
                          (input_h_c >= int'(cmd_q.descriptor.hin)) ||
                          (input_w_c < 0) ||
                          (input_w_c >= int'(cmd_q.descriptor.width));
    groups_c = (int'(cmd_q.descriptor.cin) + SPAD_BANK_COUNT - 1) /
               SPAD_BANK_COUNT;
    spad_addr_c = int'(cmd_q.descriptor.src_base) +
                  ((input_w_c * int'(cmd_q.descriptor.hin)) + input_h_c) *
                  groups_c + (int'(gather_ic_q) / SPAD_BANK_COUNT);
    gather_spad_addr_c = spad_addr_c[12:0];
    gather_lane_onehot_c = 4'b0001 << gather_ic_q[1:0];
  end

  always_comb begin : p_packet
    integer lane;
    integer oc;
    integer dst_row;
    logic upper_half;
    packet_o = '0;
    packet_o.job_id = cmd_q.job_id;
    packet_o.op_tag = cmd_q.op_tag;
    packet_o.descriptor_index = cmd_q.descriptor_index;
    packet_o.h = position_h_q;
    upper_half = (state_q == ST_EMIT_HI);
    dst_row = int'(cmd_q.descriptor.dst_base) +
              int'(position_index_q) *
              ((int'(cmd_q.descriptor.cout) + SPAD_BANK_COUNT - 1) /
               SPAD_BANK_COUNT) +
              ((int'(oc_base_q) + (upper_half ? 4 : 0)) /
               SPAD_BANK_COUNT);
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      oc = int'(oc_base_q) + (upper_half ? 4 : 0) + lane;
      if (oc < int'(cmd_q.descriptor.cout)) begin
        packet_o.lane_valid[lane] = 1'b1;
        packet_o.lane_data[lane] =
            {{8{macro_acc_q[((upper_half ? 4 : 0) + lane)*24 + 23]}},
              macro_acc_q[((upper_half ? 4 : 0) + lane)*24 +: 24]};
        packet_o.dst_addr[lane] = dst_row[ABI2_SPAD_ADDR_WIDTH-1:0];
        packet_o.param_index[lane] =
            cmd_q.descriptor.param_base + 1'b1 + oc;
        packet_o.oc[lane] = oc[ABI2_CHANNEL_WIDTH-1:0];
      end
    end
    emit_has_hi_c = (int'(oc_base_q) + 4) <
                    int'(cmd_q.descriptor.cout);
    emit_final_packet_c =
        (position_index_q + 1'b1 == position_count_q) &&
        (int'(oc_base_q) + CIM_M >= int'(cmd_q.descriptor.cout)) &&
        (upper_half || !emit_has_hi_c);
    packet_o.last_elem = emit_final_packet_c;
    emit_lane_count_c = '0;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      emit_lane_count_c = emit_lane_count_c + packet_o.lane_valid[lane];
    end
  end

  always_comb begin : p_macro_program_data
    integer lane;
    integer k0;
    integer k1;
    macro_global_wdata_o = '0;
    k0 = 2 * int'(program_icp_q);
    k1 = k0 + 1;
    for (lane = 0; lane < CIM_M; lane = lane + 1) begin
      if ((lane < int'(valid_outputs_q)) && (k0 < int'(k_total_q))) begin
        macro_global_wdata_o[(2*lane)*8 +: 8] =
            weight_cache_q[lane*int'(k_total_q) + k0];
      end
      if ((lane < int'(valid_outputs_q)) && (k1 < int'(k_total_q))) begin
        macro_global_wdata_o[(2*lane + 1)*8 +: 8] =
            weight_cache_q[lane*int'(k_total_q) + k1];
      end
    end
  end

  assign cmd_ready_o = rst_ni && !cancel_c && (state_q == ST_IDLE);
  assign packet_valid_o = !cancel_c &&
                          ((state_q == ST_EMIT_LO) ||
                           (state_q == ST_EMIT_HI));
  assign completion_valid_o = !cancel_c && (state_q == ST_COMPLETE);
  assign completion_o = completion_q;
  assign busy_o = (state_q != ST_IDLE);
  assign macro_program_count_o = macro_program_count_q;
  assign macro_compute_count_o = macro_compute_count_q;

  assign weight_req_valid_o = !cancel_c && (state_q == ST_WEIGHT_REQ);
  assign weight_req_row_o = weight_line_q;
  // A request accepted before flush still owns one response.  Keep ready high
  // while aborting so the shared memory fabric cannot retain a stale response
  // that would block the next descriptor.
  assign weight_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_WEIGHT_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_WEIGHT) ||
       (cancel_c && (state_q == ST_WEIGHT_RSP)));

  assign spad_rd_req_valid_o = !cancel_c && (state_q == ST_X_REQ);
  assign spad_rd_buffer_o = cmd_q.descriptor.src_sel;
  assign spad_rd_lane_valid_o = gather_lane_onehot_c;
  always_comb begin : p_spad_addresses
    spad_rd_addr_o = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      spad_rd_addr_o[lane] = gather_spad_addr_c;
    end
  end
  assign spad_rd_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_X_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_SPAD) ||
       (cancel_c && (state_q == ST_X_RSP)));

  // compute_ready is a launch qualification, not an indication that may be
  // sampled one cycle before cim_en.  Qualifying the pulse in the same cycle
  // is required when the Macro temporarily removes its compute window.
  assign macro_cim_en_o = !cancel_c && (state_q == ST_COMPUTE_READY) &&
                          macro_compute_ready_i;
  assign macro_cim_row_addr_o = 5'd0;
  assign macro_xin_o = xin_q;
  assign macro_wsignd_cfg_o = 1'b1;
  // The launch cycle itself produces the sole result; there are no reuse
  // cycles in this correctness-first engine.
  assign macro_reuse_count_cfg_o = 8'd0;
  assign macro_global_rw_en_o = !cancel_c && (state_q == ST_PROG_PULSE);
  assign macro_global_rw_mode_o = 1'b1;
  assign macro_global_row_addr_o = program_icp_q * CIM_R;
  // Macro byte write enables are active-low.  Programming all bytes also
  // clears K/output tails, preventing residue from the prior output group.
  assign macro_global_bwen_o = 16'h0000;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_engine
    integer byte_index;
    integer absolute_byte;
    integer cache_index;
    integer k_calc;
    integer positions_calc;
    integer expected_calc;
    integer group_valid_calc;
    integer group_base_calc;
    integer group_end_calc;
    integer produced_after;
    if (!rst_ni) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      completion_q            <= '0;
      k_total_q               <= '0;
      position_count_q        <= '0;
      position_index_q        <= '0;
      position_w_q            <= '0;
      position_h_q            <= '0;
      oc_base_q               <= '0;
      valid_outputs_q         <= '0;
      weight_group_base_q     <= '0;
      weight_group_end_q      <= '0;
      weight_line_q           <= '0;
      weight_last_line_q      <= '0;
      program_icp_q           <= '0;
      gather_k_q              <= '0;
      gather_ic_q             <= '0;
      gather_tap_h_q          <= '0;
      gather_tap_w_q          <= '0;
      xin_q                   <= '0;
      macro_acc_q             <= '0;
      produced_count_q        <= '0;
      macro_program_count_q   <= '0;
      macro_compute_count_q   <= '0;
    end else if (cancel_c) begin
      // Do not expose an aborted completion, but drain any response belonging
      // to a request that crossed the boundary before flush.  The Macro pins
      // have no response-ready signal, so their terminal pulse is observed in
      // a dedicated abort state before cmd_ready can rise again.
      if (hard_flush_i) state_q <= ST_IDLE;
      else unique case (state_q)
        ST_WEIGHT_RSP:
          state_q <= (weight_rsp_valid_i && weight_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_WEIGHT;
        ST_X_RSP:
          state_q <= (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_SPAD;
        ST_PROG_DONE:
          state_q <= (macro_global_done_i || macro_err_valid_i) ?
                     ST_IDLE : ST_ABORT_PROGRAM;
        ST_COMPUTE_RESULT:
          state_q <= (macro_acc_valid_i || macro_err_valid_i) ?
                     ST_IDLE : ST_ABORT_COMPUTE;
        ST_ABORT_WEIGHT:
          state_q <= (weight_rsp_valid_i && weight_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_WEIGHT;
        ST_ABORT_SPAD:
          state_q <= (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_SPAD;
        ST_ABORT_PROGRAM:
          state_q <= (macro_global_done_i || macro_err_valid_i) ?
                     ST_IDLE : ST_ABORT_PROGRAM;
        ST_ABORT_COMPUTE:
          state_q <= (macro_acc_valid_i || macro_err_valid_i) ?
                     ST_IDLE : ST_ABORT_COMPUTE;
        default:
          state_q <= ST_IDLE;
      endcase
      completion_q            <= '0;
      produced_count_q        <= '0;
      macro_program_count_q   <= '0;
      macro_compute_count_q   <= '0;
    end else begin
      if (macro_err_valid_i &&
          (state_q != ST_IDLE) && (state_q != ST_COMPLETE) &&
          (state_q != ST_ABORT_WEIGHT) &&
          (state_q != ST_ABORT_SPAD) &&
          (state_q != ST_ABORT_PROGRAM) &&
          (state_q != ST_ABORT_COMPUTE)) begin
        completion_q.job_id           <= cmd_q.job_id;
        completion_q.op_tag           <= cmd_q.op_tag;
        completion_q.descriptor_index <= cmd_q.descriptor_index;
        completion_q.error_class      <= ABI2_RUNTIME_ERROR_CIM;
        completion_q.error_detail     <=
            DETAIL_MACRO | {4'h0, macro_err_code_i};
        completion_q.produced_count   <= produced_count_q;
        state_q                       <= ST_COMPLETE;
      end else begin
        unique case (state_q)
          ST_IDLE: begin
            if (cmd_valid_i && cmd_ready_o) begin
              cmd_q                 <= cmd_i;
              completion_q          <= '0;
              produced_count_q      <= '0;
              macro_program_count_q <= '0;
              macro_compute_count_q <= '0;
              state_q               <= ST_VALIDATE;
            end
          end

          ST_VALIDATE: begin
            k_calc = int'(cmd_q.descriptor.kernel_h) *
                     int'(cmd_q.descriptor.kernel_w) *
                     int'(cmd_q.descriptor.cin);
            positions_calc = int'(cmd_q.descriptor.width) *
                             int'(cmd_q.descriptor.hout);
            expected_calc = positions_calc * int'(cmd_q.descriptor.cout);
            if ((cmd_q.descriptor.engine != ABI2_ENGINE_CIM) ||
                !abi2_dense_opcode(cmd_q.descriptor.opcode) ||
                (cmd_q.descriptor.kernel_h == 0) ||
                (cmd_q.descriptor.kernel_w == 0) ||
                (positions_calc == 0) ||
                (expected_calc !=
                 int'(cmd_q.descriptor.expected_output_count))) begin
              fail_command(DETAIL_BAD_COMMAND);
            end else if ((k_calc == 0) || (k_calc > CIM_N)) begin
              fail_command(DETAIL_K_GT_64);
            end else begin
              k_total_q        <= k_calc[9:0];
              position_count_q <= positions_calc[12:0];
              position_index_q <= '0;
              position_w_q     <= '0;
              position_h_q     <= '0;
              oc_base_q        <= '0;
              state_q          <= ST_GROUP_SETUP;
            end
          end

          ST_GROUP_SETUP: begin
            group_valid_calc = int'(cmd_q.descriptor.cout) - int'(oc_base_q);
            if (group_valid_calc > CIM_M) group_valid_calc = CIM_M;
            group_base_calc = int'(cmd_q.descriptor.weight_base) +
                              int'(oc_base_q) * int'(k_total_q);
            group_end_calc = group_base_calc +
                             group_valid_calc * int'(k_total_q);
            if ((group_valid_calc <= 0) ||
                (group_end_calc > WEIGHT_BYTES) ||
                (group_end_calc > int'(cmd_q.descriptor.weight_end))) begin
              fail_command(DETAIL_WEIGHT);
            end else begin
              valid_outputs_q     <= group_valid_calc[5:0];
              weight_group_base_q <= group_base_calc[13:0];
              weight_group_end_q  <= group_end_calc[13:0];
              weight_line_q       <= (group_base_calc >> 4);
              weight_last_line_q  <= ((group_end_calc - 1) >> 4);
              state_q             <= ST_WEIGHT_REQ;
            end
          end

          ST_WEIGHT_REQ: begin
            if (weight_req_valid_o && weight_req_ready_i)
              state_q <= ST_WEIGHT_RSP;
          end

          ST_WEIGHT_RSP: begin
            if (weight_rsp_valid_i && weight_rsp_ready_o) begin
              if (weight_rsp_error_i) begin
                fail_command(DETAIL_WEIGHT);
              end else begin
                for (byte_index = 0; byte_index < 16;
                     byte_index = byte_index + 1) begin
                  absolute_byte = int'(weight_line_q) * 16 + byte_index;
                  if ((absolute_byte >= int'(weight_group_base_q)) &&
                      (absolute_byte < int'(weight_group_end_q))) begin
                    cache_index = absolute_byte -
                                  int'(weight_group_base_q);
                    weight_cache_q[cache_index] <=
                        weight_rsp_data_i[byte_index*8 +: 8];
                  end
                end
                if (weight_line_q == weight_last_line_q) begin
                  program_icp_q <= '0;
                  state_q       <= ST_PROG_READY;
                end else begin
                  weight_line_q <= weight_line_q + 1'b1;
                  state_q       <= ST_WEIGHT_REQ;
                end
              end
            end
          end

          ST_PROG_READY: begin
            if (macro_global_ready_i) state_q <= ST_PROG_PULSE;
          end

          ST_PROG_PULSE: begin
            macro_program_count_q <= macro_program_count_q + 1'b1;
            state_q <= ST_PROG_DONE;
          end

          ST_PROG_DONE: begin
            if (macro_global_done_i) begin
              if (program_icp_q + 1'b1 == CIM_ICP) begin
                position_index_q <= '0;
                position_w_q     <= '0;
                position_h_q     <= '0;
                state_q          <= ST_X_CLEAR;
              end else begin
                program_icp_q <= program_icp_q + 1'b1;
                state_q       <= ST_PROG_READY;
              end
            end
          end

          ST_X_CLEAR: begin
            xin_q          <= '0;
            gather_k_q     <= '0;
            gather_ic_q    <= '0;
            gather_tap_h_q <= '0;
            gather_tap_w_q <= '0;
            state_q        <= ST_X_NEXT;
          end

          ST_X_NEXT: begin
            if (gather_is_padding_c) begin
              if (gather_k_q + 1'b1 == k_total_q)
                state_q <= ST_COMPUTE_READY;
              else
                advance_gather_index();
            end else begin
              state_q <= ST_X_REQ;
            end
          end

          ST_X_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i)
              state_q <= ST_X_RSP;
          end

          ST_X_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  ((spad_rd_rsp_lane_valid_i & gather_lane_onehot_c) !=
                   gather_lane_onehot_c)) begin
                fail_command(DETAIL_SPAD);
              end else begin
                xin_q[gather_k_q*8 +: 8] <=
                    spad_rd_rsp_data_i[gather_ic_q[1:0]];
                if (gather_k_q + 1'b1 == k_total_q)
                  state_q <= ST_COMPUTE_READY;
                else begin
                  advance_gather_index();
                  state_q <= ST_X_NEXT;
                end
              end
            end
          end

          ST_COMPUTE_READY: begin
            if (macro_compute_ready_i) begin
              macro_compute_count_q <= macro_compute_count_q + 1'b1;
              state_q <= ST_COMPUTE_RESULT;
            end
          end

          ST_COMPUTE_RESULT: begin
            if (macro_acc_valid_i) begin
              macro_acc_q <= macro_acc_out_i;
              state_q     <= ST_EMIT_LO;
            end
          end

          ST_EMIT_LO,
          ST_EMIT_HI: begin
            if (packet_valid_o && packet_ready_i) begin
              produced_after = int'(produced_count_q) +
                               int'(emit_lane_count_c);
              produced_count_q <= produced_after[31:0];
              if ((state_q == ST_EMIT_LO) && emit_has_hi_c) begin
                state_q <= ST_EMIT_HI;
              end else if (position_index_q + 1'b1 < position_count_q) begin
                position_index_q <= position_index_q + 1'b1;
                if (position_h_q + 1'b1 < cmd_q.descriptor.hout) begin
                  position_h_q <= position_h_q + 1'b1;
                end else begin
                  position_h_q <= '0;
                  position_w_q <= position_w_q + 1'b1;
                end
                state_q <= ST_X_CLEAR;
              end else if (int'(oc_base_q) + CIM_M <
                           int'(cmd_q.descriptor.cout)) begin
                oc_base_q        <= oc_base_q + CIM_M;
                position_index_q <= '0;
                position_w_q     <= '0;
                position_h_q     <= '0;
                state_q          <= ST_GROUP_SETUP;
              end else begin
                completion_q.job_id           <= cmd_q.job_id;
                completion_q.op_tag           <= cmd_q.op_tag;
                completion_q.descriptor_index <= cmd_q.descriptor_index;
                completion_q.produced_count   <= produced_after;
                if (produced_after !=
                    int'(cmd_q.descriptor.expected_output_count)) begin
                  completion_q.error_class  <= ABI2_RUNTIME_ERROR_CIM;
                  completion_q.error_detail <= DETAIL_COUNT;
                end else begin
                  completion_q.error_class  <= ABI2_RUNTIME_ERROR_NONE;
                  completion_q.error_detail <= 8'h00;
                end
                state_q <= ST_COMPLETE;
              end
            end
          end

          ST_COMPLETE: begin
            if (completion_valid_o && completion_ready_i)
              state_q <= ST_IDLE;
          end

          ST_ABORT_WEIGHT: begin
            if (weight_rsp_valid_i && weight_rsp_ready_o)
              state_q <= ST_IDLE;
          end

          ST_ABORT_SPAD: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o)
              state_q <= ST_IDLE;
          end

          ST_ABORT_PROGRAM: begin
            if (macro_global_done_i || macro_err_valid_i)
              state_q <= ST_IDLE;
          end

          ST_ABORT_COMPUTE: begin
            if (macro_acc_valid_i || macro_err_valid_i)
              state_q <= ST_IDLE;
          end

          default: begin
            fail_command(DETAIL_BAD_COMMAND);
          end
        endcase
      end
    end
  end
endmodule
