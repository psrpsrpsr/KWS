`timescale 1ns/1ps

// W8A8 NFU execution engine for the non-dense operators used by KWS.
//
// DWCONV uses a four-lane tap/reduction datapath.  AVGPOOL_H and GAP_W reuse
// the same ACC32 lanes.  RESADD gathers its original A8 branches in the ABI
// graph order and forwards them to abi2_shared_postop, where the required
// common-shift INT64 reduction is performed without an intermediate A8 loss.
// COPY remains a dedicated overlap-safe engine and is selected by the top.
module abi2_nfu_engine (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_op_command_t        cmd_i,

  output logic                                      packet_valid_o,
  input  logic                                      packet_ready_i,
  output abi2_runtime_pkg::abi2_acc32_packet_t      packet_o,
  output kws_npu_abi2_pkg::act8_t
             [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] resadd_branch0_o,
  output kws_npu_abi2_pkg::act8_t
             [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] resadd_branch1_o,
  output kws_npu_abi2_pkg::act8_t
             [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] resadd_branch2_o,

  output logic                                      completion_valid_o,
  input  logic                                      completion_ready_i,
  output abi2_runtime_pkg::abi2_engine_completion_t completion_o,
  output logic                                      busy_o,

  output logic                                      weight_req_valid_o,
  input  logic                                      weight_req_ready_i,
  output logic [8:0]                                weight_req_row_o,
  input  logic                                      weight_rsp_valid_i,
  output logic                                      weight_rsp_ready_o,
  input  logic [127:0]                              weight_rsp_data_i,
  input  logic                                      weight_rsp_error_i,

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
  input  logic                                      spad_rd_rsp_bounds_error_i
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned MAX_DW_WEIGHT_BYTES =
      DESC_CIN_MAX * ABI2_KERNEL_MAX * ABI2_KERNEL_MAX;
  localparam logic [7:0] DETAIL_BAD_COMMAND = 8'h21;
  localparam logic [7:0] DETAIL_WEIGHT = 8'h22;
  localparam logic [7:0] DETAIL_SPAD = 8'h23;
  localparam logic [7:0] DETAIL_ACC_OVERFLOW = 8'h24;
  localparam logic [7:0] DETAIL_COUNT = 8'h25;

  typedef enum logic [4:0] {
    ST_IDLE,
    ST_VALIDATE,
    ST_WEIGHT_REQ,
    ST_WEIGHT_RSP,
    ST_ELEMENT_BEGIN,
    ST_DW_NEXT,
    ST_DW_REQ,
    ST_DW_RSP,
    ST_REDUCE_REQ,
    ST_REDUCE_RSP,
    ST_RESADD_REQ,
    ST_RESADD_RSP,
    ST_EMIT,
    ST_COMPLETE,
    ST_ABORT_WEIGHT,
    ST_ABORT_SPAD
  } state_e;

  state_e state_q;
  abi2_op_command_t cmd_q;
  abi2_engine_completion_t completion_q;
  logic [7:0] dw_weight_cache_q [0:MAX_DW_WEIGHT_BYTES-1];
  logic [8:0] weight_line_q;
  logic [8:0] weight_last_line_q;
  logic [13:0] weight_base_q;
  logic [13:0] weight_end_q;

  logic [12:0] position_count_q;
  logic [12:0] position_index_q;
  logic [6:0] position_w_q;
  logic [5:0] position_h_q;
  logic [3:0] channel_group_q;
  logic [4:0] channel_group_count_q;
  logic [2:0] tap_h_q;
  logic [2:0] tap_w_q;
  logic [6:0] reduction_index_q;
  logic [1:0] resadd_branch_q;
  logic signed [31:0] accumulator_q [0:SPAD_BANK_COUNT-1];
  act8_t branch0_q [0:SPAD_BANK_COUNT-1];
  act8_t branch1_q [0:SPAD_BANK_COUNT-1];
  act8_t branch2_q [0:SPAD_BANK_COUNT-1];
  logic [31:0] produced_count_q;

  logic [SPAD_BANK_COUNT-1:0] lane_mask_c;
  integer dilation_c;
  integer pad_h_c;
  integer pad_w_c;
  integer input_h_c;
  integer input_w_c;
  integer source_addr_c;
  integer source_groups_c;
  integer destination_addr_c;
  integer destination_groups_c;
  integer current_tap_index_c;
  logic dw_padding_c;
  abi2_buffer_e request_buffer_c;
  integer request_addr_c;
  logic packet_final_c;
  logic [2:0] packet_lane_count_c;
  logic signed [32:0] dw_acc_next_c [0:SPAD_BANK_COUNT-1];
  logic signed [32:0] reduce_acc_next_c [0:SPAD_BANK_COUNT-1];
  logic [SPAD_BANK_COUNT-1:0] dw_acc_overflow_c;
  logic [SPAD_BANK_COUNT-1:0] reduce_acc_overflow_c;

  task automatic fail_command(input logic [7:0] detail);
    begin
      completion_q.job_id           <= cmd_q.job_id;
      completion_q.op_tag           <= cmd_q.op_tag;
      completion_q.descriptor_index <= cmd_q.descriptor_index;
      completion_q.error_class      <= ABI2_RUNTIME_ERROR_NFU;
      completion_q.error_detail     <= detail;
      completion_q.produced_count   <= produced_count_q;
      state_q                       <= ST_COMPLETE;
    end
  endtask

  always_comb begin : p_lane_mask
    integer lane;
    integer channel;
    lane_mask_c = '0;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      channel = int'(channel_group_q) * SPAD_BANK_COUNT + lane;
      if (channel < int'(cmd_q.descriptor.cout))
        lane_mask_c[lane] = 1'b1;
    end
  end

  always_comb begin : p_addresses
    dilation_c = 1 << cmd_q.descriptor.dilation_log2;
    pad_h_c = 0;
    pad_w_c = 0;
    if (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) begin
      pad_h_c = (dilation_c *
                  (int'(cmd_q.descriptor.kernel_h) - 1)) / 2;
      pad_w_c = (dilation_c *
                  (int'(cmd_q.descriptor.kernel_w) - 1)) / 2;
    end else if (cmd_q.descriptor.pad_mode ==
                 ABI2_PAD_MODE_VALID_H_SAME_W) begin
      pad_w_c = (dilation_c *
                  (int'(cmd_q.descriptor.kernel_w) - 1)) / 2;
    end
    input_h_c = int'(position_h_q) *
                (cmd_q.descriptor.stride_h_2 ? 2 : 1) +
                int'(tap_h_q) * dilation_c - pad_h_c;
    input_w_c = int'(position_w_q) *
                (cmd_q.descriptor.stride_w_2 ? 2 : 1) +
                int'(tap_w_q) * dilation_c - pad_w_c;
    dw_padding_c = (input_h_c < 0) ||
                   (input_h_c >= int'(cmd_q.descriptor.hin)) ||
                   (input_w_c < 0) ||
                   (input_w_c >= int'(cmd_q.descriptor.width));
    source_groups_c = (int'(cmd_q.descriptor.cin) +
                       SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
    source_addr_c = int'(cmd_q.descriptor.src_base) +
                    ((input_w_c * int'(cmd_q.descriptor.hin)) + input_h_c) *
                    source_groups_c + int'(channel_group_q);
    destination_groups_c = (int'(cmd_q.descriptor.cout) +
                            SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
    destination_addr_c = int'(cmd_q.descriptor.dst_base) +
                         int'(position_index_q) * destination_groups_c +
                         int'(channel_group_q);
    current_tap_index_c = int'(tap_h_q) *
                          int'(cmd_q.descriptor.kernel_w) + int'(tap_w_q);

    request_buffer_c = cmd_q.descriptor.src_sel;
    request_addr_c = source_addr_c;
    if ((state_q == ST_REDUCE_REQ) || (state_q == ST_REDUCE_RSP)) begin
      if (cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) begin
        request_addr_c = int'(cmd_q.descriptor.src_base) +
            ((int'(position_w_q) * int'(cmd_q.descriptor.hin)) +
             int'(reduction_index_q)) * source_groups_c +
            int'(channel_group_q);
      end else begin
        request_addr_c = int'(cmd_q.descriptor.src_base) +
            int'(reduction_index_q) * source_groups_c +
            int'(channel_group_q);
      end
    end else if ((state_q == ST_RESADD_REQ) ||
                 (state_q == ST_RESADD_RSP)) begin
      case (resadd_branch_q)
        2'd0: begin
          request_buffer_c = cmd_q.descriptor.aux_sel;
          request_addr_c = int'(cmd_q.descriptor.src_base) +
              int'(position_w_q) * destination_groups_c +
              int'(channel_group_q);
        end
        2'd1: begin
          request_buffer_c = cmd_q.descriptor.src_sel;
          request_addr_c = int'(cmd_q.descriptor.src_base) +
              int'(position_index_q) * destination_groups_c +
              int'(channel_group_q);
        end
        default: begin
          request_buffer_c = ABI2_BUFFER_ACT_SRC;
          request_addr_c = int'(cmd_q.descriptor.src_base) +
              int'(position_index_q) * destination_groups_c +
              int'(channel_group_q);
        end
      endcase
    end
  end

  always_comb begin : p_packet
    integer lane;
    integer channel;
    packet_o = '0;
    packet_o.job_id = cmd_q.job_id;
    packet_o.op_tag = cmd_q.op_tag;
    packet_o.descriptor_index = cmd_q.descriptor_index;
    packet_o.lane_valid = lane_mask_c;
    packet_o.h = position_h_q;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      channel = int'(channel_group_q) * SPAD_BANK_COUNT + lane;
      if (lane_mask_c[lane]) begin
        packet_o.lane_data[lane] = accumulator_q[lane];
        packet_o.dst_addr[lane] =
            destination_addr_c[ABI2_SPAD_ADDR_WIDTH-1:0];
        packet_o.oc[lane] = channel[ABI2_CHANNEL_WIDTH-1:0];
        if (cmd_q.descriptor.fuse_ssn) begin
          packet_o.param_index[lane] = cmd_q.descriptor.param_base + 1'b1 +
              int'(abi2_ssn_group(position_h_q,
                                  cmd_q.descriptor.hout)) *
              int'(cmd_q.descriptor.cout) + channel;
        end else if ((cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) ||
                     (cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) ||
                     (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD)) begin
          packet_o.param_index[lane] = cmd_q.descriptor.param_base + 1'b1;
        end else begin
          packet_o.param_index[lane] =
              cmd_q.descriptor.param_base + 1'b1 + channel;
        end
      end
      resadd_branch0_o[lane] = branch0_q[lane];
      resadd_branch1_o[lane] = branch1_q[lane];
      resadd_branch2_o[lane] = branch2_q[lane];
    end
    packet_final_c =
        (position_index_q + 1'b1 == position_count_q) &&
        (channel_group_q + 1'b1 == channel_group_count_q);
    packet_o.last_elem = packet_final_c;
    packet_lane_count_c = '0;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      packet_lane_count_c = packet_lane_count_c + lane_mask_c[lane];
  end

  // Keep a guard bit around every architectural ACC32 update.  In
  // particular, do not call fail_command from inside a per-lane loop: a
  // later state assignment in the same clocked process could otherwise mask
  // an overflow observed by an earlier lane.
  always_comb begin : p_accumulator_math
    integer lane;
    integer channel;
    integer weight_index;
    logic signed [15:0] product;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      channel = int'(channel_group_q) * SPAD_BANK_COUNT + lane;
      weight_index = current_tap_index_c * int'(cmd_q.descriptor.cin) +
                     channel;
      product = '0;
      if (lane_mask_c[lane]) begin
        product = $signed(spad_rd_rsp_data_i[lane]) *
                  $signed(dw_weight_cache_q[weight_index]);
      end
      dw_acc_next_c[lane] =
          $signed({accumulator_q[lane][31], accumulator_q[lane]}) +
          $signed({{17{product[15]}}, product});
      reduce_acc_next_c[lane] =
          $signed({accumulator_q[lane][31], accumulator_q[lane]}) +
          $signed({{25{spad_rd_rsp_data_i[lane][7]}},
                    spad_rd_rsp_data_i[lane]});
      dw_acc_overflow_c[lane] = lane_mask_c[lane] &&
          (dw_acc_next_c[lane][32] != dw_acc_next_c[lane][31]);
      reduce_acc_overflow_c[lane] = lane_mask_c[lane] &&
          (reduce_acc_next_c[lane][32] != reduce_acc_next_c[lane][31]);
    end
  end

  assign cmd_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign packet_valid_o = rst_ni && !flush_i && (state_q == ST_EMIT);
  assign completion_valid_o = rst_ni && !flush_i &&
                              (state_q == ST_COMPLETE);
  assign completion_o = completion_q;
  assign busy_o = state_q != ST_IDLE;

  assign weight_req_valid_o = rst_ni && !flush_i &&
                              (state_q == ST_WEIGHT_REQ);
  assign weight_req_row_o = weight_line_q;
  // A flush cancels architectural work but cannot cancel a request already
  // accepted by SRAM.  Consume that response either on the flush edge or in
  // the matching abort-drain state before advertising cmd_ready again.
  assign weight_rsp_ready_o = rst_ni &&
      (((state_q == ST_WEIGHT_RSP) && !flush_i) ||
       (state_q == ST_ABORT_WEIGHT) ||
       (flush_i && (state_q == ST_WEIGHT_RSP)));

  assign spad_rd_req_valid_o = rst_ni && !flush_i &&
      ((state_q == ST_DW_REQ) || (state_q == ST_REDUCE_REQ) ||
       (state_q == ST_RESADD_REQ));
  assign spad_rd_buffer_o = request_buffer_c;
  assign spad_rd_lane_valid_o = lane_mask_c;
  always_comb begin : p_spad_addr
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      spad_rd_addr_o[lane] = request_addr_c[12:0];
  end
  assign spad_rd_rsp_ready_o = rst_ni &&
      (((!flush_i) &&
        ((state_q == ST_DW_RSP) || (state_q == ST_REDUCE_RSP) ||
         (state_q == ST_RESADD_RSP))) ||
       (state_q == ST_ABORT_SPAD) ||
       (flush_i &&
        ((state_q == ST_DW_RSP) || (state_q == ST_REDUCE_RSP) ||
         (state_q == ST_RESADD_RSP))));

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_engine
    integer byte_index;
    integer absolute_byte;
    integer cache_index;
    integer weight_count;
    integer positions;
    integer expected;
    integer lane;
    integer produced_after;
    if (!rst_ni) begin
      state_q               <= ST_IDLE;
      cmd_q                 <= '0;
      completion_q          <= '0;
      weight_line_q         <= '0;
      weight_last_line_q    <= '0;
      weight_base_q         <= '0;
      weight_end_q          <= '0;
      position_count_q      <= '0;
      position_index_q      <= '0;
      position_w_q          <= '0;
      position_h_q          <= '0;
      channel_group_q       <= '0;
      channel_group_count_q <= '0;
      tap_h_q               <= '0;
      tap_w_q               <= '0;
      reduction_index_q     <= '0;
      resadd_branch_q       <= '0;
      produced_count_q      <= '0;
      for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        accumulator_q[lane] <= '0;
        branch0_q[lane] <= '0;
        branch1_q[lane] <= '0;
        branch2_q[lane] <= '0;
      end
    end else if (flush_i) begin
      unique case (state_q)
        ST_WEIGHT_RSP:
          state_q <= (weight_rsp_valid_i && weight_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_WEIGHT;
        ST_DW_RSP,
        ST_REDUCE_RSP,
        ST_RESADD_RSP:
          state_q <= (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_SPAD;
        ST_ABORT_WEIGHT:
          state_q <= (weight_rsp_valid_i && weight_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_WEIGHT;
        ST_ABORT_SPAD:
          state_q <= (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) ?
                     ST_IDLE : ST_ABORT_SPAD;
        default: state_q <= ST_IDLE;
      endcase
      completion_q     <= '0;
      produced_count_q <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            cmd_q            <= cmd_i;
            completion_q     <= '0;
            produced_count_q <= '0;
            state_q          <= ST_VALIDATE;
          end
        end

        ST_VALIDATE: begin
          positions = 0;
          case (cmd_q.descriptor.opcode)
            ABI2_OPCODE_DWCONV,
            ABI2_OPCODE_RESADD:
              positions = int'(cmd_q.descriptor.width) *
                          int'(cmd_q.descriptor.hout);
            ABI2_OPCODE_AVGPOOL_H:
              positions = int'(cmd_q.descriptor.width);
            ABI2_OPCODE_GAP_W:
              positions = 1;
            default: positions = 0;
          endcase
          expected = positions * int'(cmd_q.descriptor.cout);
          weight_count = int'(cmd_q.descriptor.kernel_h) *
                         int'(cmd_q.descriptor.kernel_w) *
                         int'(cmd_q.descriptor.cin);
          if ((cmd_q.descriptor.engine != ABI2_ENGINE_NFU) ||
              (positions == 0) ||
              (expected != int'(cmd_q.descriptor.expected_output_count)) ||
              !((cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD))) begin
            fail_command(DETAIL_BAD_COMMAND);
          end else begin
            position_count_q <= positions[12:0];
            channel_group_count_q <=
                (int'(cmd_q.descriptor.cout) + SPAD_BANK_COUNT - 1) /
                SPAD_BANK_COUNT;
            position_index_q <= '0;
            position_w_q <= '0;
            position_h_q <= '0;
            channel_group_q <= '0;
            if (cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) begin
              if ((weight_count <= 0) ||
                  (weight_count > MAX_DW_WEIGHT_BYTES) ||
                  (int'(cmd_q.descriptor.weight_end) -
                   int'(cmd_q.descriptor.weight_base) != weight_count)) begin
                fail_command(DETAIL_WEIGHT);
              end else begin
                weight_base_q <= cmd_q.descriptor.weight_base;
                weight_end_q <= cmd_q.descriptor.weight_end;
                weight_line_q <= cmd_q.descriptor.weight_base >> 4;
                weight_last_line_q <=
                    (cmd_q.descriptor.weight_end - 1'b1) >> 4;
                state_q <= ST_WEIGHT_REQ;
              end
            end else begin
              state_q <= ST_ELEMENT_BEGIN;
            end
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
                absolute_byte = int'(weight_line_q)*16 + byte_index;
                if ((absolute_byte >= int'(weight_base_q)) &&
                    (absolute_byte < int'(weight_end_q))) begin
                  cache_index = absolute_byte - int'(weight_base_q);
                  dw_weight_cache_q[cache_index] <=
                      weight_rsp_data_i[byte_index*8 +: 8];
                end
              end
              if (weight_line_q == weight_last_line_q)
                state_q <= ST_ELEMENT_BEGIN;
              else begin
                weight_line_q <= weight_line_q + 1'b1;
                state_q <= ST_WEIGHT_REQ;
              end
            end
          end
        end

        ST_ELEMENT_BEGIN: begin
          tap_h_q <= '0;
          tap_w_q <= '0;
          reduction_index_q <= '0;
          resadd_branch_q <= '0;
          for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
            accumulator_q[lane] <= '0;
            branch0_q[lane] <= '0;
            branch1_q[lane] <= '0;
            branch2_q[lane] <= '0;
          end
          case (cmd_q.descriptor.opcode)
            ABI2_OPCODE_DWCONV:   state_q <= ST_DW_NEXT;
            ABI2_OPCODE_AVGPOOL_H,
            ABI2_OPCODE_GAP_W:    state_q <= ST_REDUCE_REQ;
            ABI2_OPCODE_RESADD:   state_q <= ST_RESADD_REQ;
            default:              fail_command(DETAIL_BAD_COMMAND);
          endcase
        end

        ST_DW_NEXT: begin
          if (dw_padding_c) begin
            if ((tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) &&
                (tap_h_q + 1'b1 == cmd_q.descriptor.kernel_h)) begin
              state_q <= ST_EMIT;
            end else if (tap_w_q + 1'b1 ==
                         cmd_q.descriptor.kernel_w) begin
              tap_w_q <= '0;
              tap_h_q <= tap_h_q + 1'b1;
            end else begin
              tap_w_q <= tap_w_q + 1'b1;
            end
          end else begin
            state_q <= ST_DW_REQ;
          end
        end

        ST_DW_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i)
            state_q <= ST_DW_RSP;
        end

        ST_DW_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                ((spad_rd_rsp_lane_valid_i & lane_mask_c) != lane_mask_c)) begin
              fail_command(DETAIL_SPAD);
            end else if (|dw_acc_overflow_c) begin
              fail_command(DETAIL_ACC_OVERFLOW);
            end else begin
              for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
                if (lane_mask_c[lane]) begin
                  accumulator_q[lane] <= dw_acc_next_c[lane][31:0];
                end
              end
              if ((tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) &&
                  (tap_h_q + 1'b1 == cmd_q.descriptor.kernel_h)) begin
                state_q <= ST_EMIT;
              end else if (tap_w_q + 1'b1 ==
                           cmd_q.descriptor.kernel_w) begin
                tap_w_q <= '0;
                tap_h_q <= tap_h_q + 1'b1;
                state_q <= ST_DW_NEXT;
              end else begin
                tap_w_q <= tap_w_q + 1'b1;
                state_q <= ST_DW_NEXT;
              end
            end
          end
        end

        ST_REDUCE_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i)
            state_q <= ST_REDUCE_RSP;
        end

        ST_REDUCE_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                ((spad_rd_rsp_lane_valid_i & lane_mask_c) != lane_mask_c)) begin
              fail_command(DETAIL_SPAD);
            end else if (|reduce_acc_overflow_c) begin
              fail_command(DETAIL_ACC_OVERFLOW);
            end else begin
              for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
                if (lane_mask_c[lane])
                  accumulator_q[lane] <= reduce_acc_next_c[lane][31:0];
              if (((cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) &&
                   (reduction_index_q + 1'b1 == cmd_q.descriptor.hin)) ||
                  ((cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) &&
                   (reduction_index_q + 1'b1 == cmd_q.descriptor.width))) begin
                state_q <= ST_EMIT;
              end else begin
                reduction_index_q <= reduction_index_q + 1'b1;
                state_q <= ST_REDUCE_REQ;
              end
            end
          end
        end

        ST_RESADD_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i)
            state_q <= ST_RESADD_RSP;
        end

        ST_RESADD_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                ((spad_rd_rsp_lane_valid_i & lane_mask_c) != lane_mask_c)) begin
              fail_command(DETAIL_SPAD);
            end else begin
              for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
                if (lane_mask_c[lane]) begin
                  case (resadd_branch_q)
                    2'd0: branch0_q[lane] <= spad_rd_rsp_data_i[lane];
                    2'd1: branch1_q[lane] <= spad_rd_rsp_data_i[lane];
                    default: branch2_q[lane] <= spad_rd_rsp_data_i[lane];
                  endcase
                end
              if ((!cmd_q.descriptor.has_shortcut &&
                   (resadd_branch_q == 2'd1)) ||
                  (cmd_q.descriptor.has_shortcut &&
                   (resadd_branch_q == 2'd2))) begin
                state_q <= ST_EMIT;
              end else begin
                resadd_branch_q <= resadd_branch_q + 1'b1;
                state_q <= ST_RESADD_REQ;
              end
            end
          end
        end

        ST_EMIT: begin
          if (packet_valid_o && packet_ready_i) begin
            produced_after = int'(produced_count_q) +
                             int'(packet_lane_count_c);
            produced_count_q <= produced_after;
            if (packet_final_c) begin
              completion_q.job_id           <= cmd_q.job_id;
              completion_q.op_tag           <= cmd_q.op_tag;
              completion_q.descriptor_index <= cmd_q.descriptor_index;
              completion_q.produced_count   <= produced_after;
              if (produced_after !=
                  int'(cmd_q.descriptor.expected_output_count)) begin
                completion_q.error_class  <= ABI2_RUNTIME_ERROR_NFU;
                completion_q.error_detail <= DETAIL_COUNT;
              end else begin
                completion_q.error_class  <= ABI2_RUNTIME_ERROR_NONE;
                completion_q.error_detail <= 8'h00;
              end
              state_q <= ST_COMPLETE;
            end else begin
              if (channel_group_q + 1'b1 < channel_group_count_q) begin
                channel_group_q <= channel_group_q + 1'b1;
              end else begin
                channel_group_q <= '0;
                position_index_q <= position_index_q + 1'b1;
                if ((cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) ||
                    (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD)) begin
                  if (position_h_q + 1'b1 < cmd_q.descriptor.hout)
                    position_h_q <= position_h_q + 1'b1;
                  else begin
                    position_h_q <= '0;
                    position_w_q <= position_w_q + 1'b1;
                  end
                end else if (cmd_q.descriptor.opcode ==
                             ABI2_OPCODE_AVGPOOL_H) begin
                  position_w_q <= position_w_q + 1'b1;
                end
              end
              state_q <= ST_ELEMENT_BEGIN;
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

        default: fail_command(DETAIL_BAD_COMMAND);
      endcase
    end
  end
endmodule
