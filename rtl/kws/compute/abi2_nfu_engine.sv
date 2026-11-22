`timescale 1ns/1ps

// W8A8 NFU execution engine for the non-dense operators used by KWS.
//
// DWCONV uses a four-lane tap/reduction datapath.  AVGPOOL_H and GAP_W reuse
// the same ACC32 lanes.  RESADD gathers its original A8 branches in the ABI
// graph order and forwards them to abi2_shared_postop, where the required
// common-shift INT64 reduction is performed without an intermediate A8 loss.
// COPY remains a dedicated overlap-safe engine and is selected by the top.
module abi2_nfu_engine #(
  parameter bit STREAM_SUPPORT = 1'b0,
  parameter bit QUIET_RESTORE_SUPPORT = 1'b0
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  // Common-domain cancellation: responders/Macro cancel the same requests.
  input  logic                                      hard_flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_op_command_t        cmd_i,
  input  abi2_runtime_pkg::abi2_stream_context_t    stream_context_i = '0,

  // The producer presents all 32 channel sums after the state SRAM commits.
  input  logic                                      quiet_gap_restore_valid_i = 1'b0,
  output logic                                      quiet_gap_restore_ready_o,
  input  logic [31:0][31:0]                         quiet_gap_restore_sum_i = '0,
  input  logic [31:0]                               quiet_gap_restore_generation_i = '0,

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
  logic cancel_c;
  assign cancel_c = flush_i || hard_flush_i;
  import abi2_runtime_pkg::*;

  localparam int unsigned MAX_DW_WEIGHT_BYTES =
      DESC_CIN_MAX * ABI2_KERNEL_MAX * ABI2_KERNEL_MAX;
  localparam int unsigned WEIGHT_LINE_BYTES = 16;
  localparam int unsigned QUIET_GAP_CHANNELS = 32;
  // Retain complete physical lines, including an unaligned first/last line.
  // ceil((800 + maximum 15-byte prefix) / 16) = 51 lines.
  localparam int unsigned DW_WEIGHT_CACHE_ROWS =
      (MAX_DW_WEIGHT_BYTES + 2*WEIGHT_LINE_BYTES - 2) / WEIGHT_LINE_BYTES;
  localparam int unsigned DW_WEIGHT_CACHE_ROW_W = $clog2(DW_WEIGHT_CACHE_ROWS);
  localparam logic [7:0] DETAIL_BAD_COMMAND = 8'h21;
  localparam logic [7:0] DETAIL_WEIGHT = 8'h22;
  localparam logic [7:0] DETAIL_SPAD = 8'h23;
  localparam logic [7:0] DETAIL_ACC_OVERFLOW = 8'h24;
  localparam logic [7:0] DETAIL_COUNT = 8'h25;

  typedef enum logic [4:0] {
    ST_IDLE,
    ST_CMD_GEOMETRY,
    ST_CMD_COUNTS,
    ST_VALIDATE,
    ST_WEIGHT_REQ,
    ST_WEIGHT_RSP,
    ST_ELEMENT_BEGIN,
    ST_ADDR_COORD,
    ST_ADDR_PRODUCT,
    ST_ADDR_SUM,
    ST_DW_NEXT,
    ST_DW_WEIGHT_RSP,
    ST_DW_WEIGHT_NEXT_RSP,
    ST_DW_REQ,
    ST_DW_RSP,
    ST_REDUCE_REQ,
    ST_REDUCE_RSP,
    ST_RESADD_REQ,
    ST_RESADD_RSP,
    ST_EMIT,
    ST_COMPLETE,
    ST_ABORT_WEIGHT,
    ST_ABORT_SPAD,
    ST_ACC_COMMIT
  } state_e;

  state_e state_q;
  abi2_op_command_t cmd_q;
  abi2_stream_context_t stream_context_q;
  logic stream_c;
  logic stream_gap_c;
  assign stream_c = STREAM_SUPPORT && stream_context_q.enable;
  assign stream_gap_c = stream_c &&
      (cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W);
  // A GAP command stages all channel sums. Only its final accepted packet
  // publishes the next private sum. The single-command fabric cannot issue
  // another command until post-op/SPAD retirement; any later failure flushes
  // this validity before a subsequent frame can consume speculative state.
  logic signed [31:0] gap_sum_q [0:DESC_COUT_MAX-1];
  logic signed [31:0] gap_work_q [0:DESC_COUT_MAX-1];
  logic gap_valid_q;
  logic [31:0] gap_generation_q;
  abi2_channel_t gap_channels_q;
  logic quiet_gap_restore_fire;
  abi2_engine_completion_t completion_q;
  // One synchronous read/write port; no reset on the memory array or read
  // data. Every command completes its preload before any DW cache read.
  // Deliberately no vendor primitive or FPGA-specific ram_style attribute.
  logic [127:0] dw_weight_rows_q [0:DW_WEIGHT_CACHE_ROWS-1];
  logic [127:0] weight_cache_rdata_q;
  logic [DW_WEIGHT_CACHE_ROW_W-1:0] weight_fill_row_q;
  logic [DW_WEIGHT_CACHE_ROW_W-1:0] weight_read_row_q;
  logic [DW_WEIGHT_CACHE_ROW_W-1:0] weight_cache_raddr_c;
  logic [DW_WEIGHT_CACHE_ROW_W-1:0] weight_cache_addr_c;
  logic weight_cache_read_c;
  logic weight_cache_write_c;
  logic [3:0] weight_byte_offset_q;
  logic weight_cross_row_q;
  logic [127:0] weight_first_row_q;
  logic [SPAD_BANK_COUNT-1:0][7:0] dw_lane_weight_q;
  logic [SPAD_BANK_COUNT-1:0][7:0] weight_extract_c;
  logic [255:0] weight_joined_c;
  integer weight_window_start_c;
  integer weight_window_end_c;
  logic weight_window_valid_c;
  logic weight_window_valid_q;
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
  // Keep 32-bit signed intermediates, including negative padding coordinates.
  // The public command port does not repeat the decoder's full ABI checks;
  // this timing-only change preserves its existing final-address truncation.
  integer setup_positions_q;
  integer setup_kernel_taps_q;
  integer setup_expected_q;
  integer setup_weight_count_q;
  integer dilation_q;
  integer pad_h_q;
  integer pad_w_q;
  integer source_groups_q;
  integer destination_groups_q;
  integer source_w_stride_q;
  integer dw_h_step_q;
  integer dw_w_step_q;
  integer input_h_c;
  integer input_w_c;
  integer current_tap_index_c;
  integer address_h_c;
  integer address_w_c;
  integer address_h_stride_c;
  abi2_buffer_e address_buffer_c;
  integer agu_h_q;
  integer agu_w_q;
  integer agu_h_stride_q;
  integer agu_tap_index_q;
  integer agu_h_product_q;
  integer agu_w_product_q;
  integer agu_weight_product_q;
  integer agu_destination_product_q;
  integer agu_first_w_q;
  integer agu_first_w_product_q;
  integer request_addr_sum_c;
  integer destination_addr_sum_c;
  logic dw_padding_q;
  abi2_buffer_e request_buffer_q;
  logic [SPAD_BANK_COUNT-1:0] request_lanes_q;
  abi2_spad_addr_t request_addr_q;
  abi2_spad_addr_t destination_addr_q;
  abi2_spad_addr_t resadd_spatial_addr_q;

  // SSN metadata uses the existing per-output preparation edges; it does
  // not add bubbles or delay the ACC32 packet handshake. Keep the carry of
  // param_base+1 and subsequent sums until the final 11-bit interface cast.
  // Full encoded Cout (six bits), not only decoder-approved Cout<=32, fits
  // the conservative group-width + channel-width product below.
  localparam int unsigned SSN_OFFSET_W = ABI2_SSN_GROUP_WIDTH + ABI2_CHANNEL_WIDTH;
  typedef logic [ABI2_PARAM_INDEX_WIDTH:0] nfu_param_sum_t;
  nfu_param_sum_t ssn_param_base_q;
  logic ssn_per_channel_q;
  logic [ABI2_SSN_GROUP_WIDTH-1:0] ssn_group_q;
  logic [SSN_OFFSET_W-1:0] ssn_offset_q;
  nfu_param_sum_t ssn_channel_base_q;
  nfu_param_sum_t ssn_lane_base_q;
  abi2_param_index_t [SPAD_BANK_COUNT-1:0] ssn_param_index_c;
  abi2_param_index_t [SPAD_BANK_COUNT-1:0] ssn_param_index_q;
  logic packet_final_c;
  logic [2:0] packet_lane_count_c;
  logic signed [32:0] dw_acc_next_c [0:SPAD_BANK_COUNT-1];
  logic signed [32:0] reduce_acc_next_c [0:SPAD_BANK_COUNT-1];
  // One pending response, shared by DW and AVG/GAP. ST_ACC_COMMIT is its
  // validity token: no new SPAD request/response or context advance can occur
  // between capture and commit. Keep the guard bit until the commit decision.
  logic [SPAD_BANK_COUNT-1:0][32:0] acc_candidate_c;
  logic [SPAD_BANK_COUNT-1:0][32:0] acc_candidate_q;
  logic [SPAD_BANK_COUNT-1:0] acc_candidate_mask_q;
  logic acc_candidate_spad_error_q;
  logic [SPAD_BANK_COUNT-1:0] acc_commit_overflow_c;

  task automatic fail_command(input logic [7:0] detail);
    begin
      if (stream_c) gap_valid_q <= 1'b0;
      completion_q.job_id           <= cmd_q.job_id;
      completion_q.op_tag           <= cmd_q.op_tag;
      completion_q.descriptor_index <= cmd_q.descriptor_index;
      completion_q.error_class      <= ABI2_RUNTIME_ERROR_NFU;
      completion_q.error_detail     <= detail;
      completion_q.produced_count   <= produced_count_q;
      state_q                       <= ST_COMPLETE;
    end
  endtask

  // Architectural tap advancement occurs only after a padding skip or a
  // successful checked commit. Internal next-tap arithmetic is prepared in
  // DW_NEXT, independently of the MAC overflow decision. Only this success
  // path allows SUM to consume it and make another cache/SPAD request.
  task automatic advance_dw_tap;
    begin
      if ((tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) &&
          (tap_h_q + 1'b1 == cmd_q.descriptor.kernel_h)) begin
        state_q <= ST_EMIT;
      end else begin
        if (tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) begin
          tap_w_q <= '0;
          tap_h_q <= tap_h_q + 1'b1;
        end else begin
          tap_w_q <= tap_w_q + 1'b1;
        end
        state_q <= ST_ADDR_SUM;
      end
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

  // First tap/reduction/branch per output: E0 captures coordinates; E1
  // captures products; E2 captures sums/request metadata/cache checks.
  // Successors reuse registered strides rather than repeat the multiplies.
  // No variable multiply drives a SPAD output or cache read enable directly.
  always_comb begin : p_address_coordinates
    input_h_c = int'(position_h_q) *
                (cmd_q.descriptor.stride_h_2 ? 2 : 1) +
                int'(tap_h_q) * dilation_q - pad_h_q;
    input_w_c = int'(position_w_q) *
                (cmd_q.descriptor.stride_w_2 ? 2 : 1) +
                int'(tap_w_q) * dilation_q - pad_w_q;
    current_tap_index_c = int'(tap_h_q) *
                          int'(cmd_q.descriptor.kernel_w) + int'(tap_w_q);

    address_buffer_c = cmd_q.descriptor.src_sel;
    address_h_c = input_h_c;
    address_w_c = input_w_c;
    address_h_stride_c = source_groups_q;
    if (cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) begin
      address_h_c = int'(reduction_index_q);
      address_w_c = int'(position_w_q);
    end else if (cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) begin
      address_h_c = int'(reduction_index_q);
      address_w_c = 0;
    end else if (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD) begin
      address_w_c = 0;
      address_h_stride_c = destination_groups_q;
      case (resadd_branch_q)
        2'd0: begin
          address_buffer_c = cmd_q.descriptor.aux_sel;
          address_h_c = int'(position_w_q);
        end
        2'd1: begin
          address_buffer_c = cmd_q.descriptor.src_sel;
          address_h_c = int'(position_index_q);
        end
        default: begin
          address_buffer_c = ABI2_BUFFER_ACT_SRC;
          address_h_c = int'(position_index_q);
        end
      endcase
    end
  end

  always_comb begin : p_address_sums
    request_addr_sum_c = (agu_w_product_q + agu_h_product_q) +
        (int'(cmd_q.descriptor.src_base) + int'(channel_group_q));
    if (stream_c) begin
      case (cmd_q.descriptor.opcode)
        ABI2_OPCODE_DWCONV:
          request_addr_sum_c = int'(stream_context_q.time_base[tap_w_q]) +
              agu_h_product_q + int'(channel_group_q);
        ABI2_OPCODE_AVGPOOL_H:
          request_addr_sum_c = int'(stream_context_q.time_base[0]) +
              agu_h_product_q + int'(channel_group_q);
        ABI2_OPCODE_RESADD:
          request_addr_sum_c = int'(stream_context_q.branch_base[0]) +
              int'(channel_group_q);
        ABI2_OPCODE_GAP_W:
          request_addr_sum_c = int'(stream_context_q.gap_new_base) +
              int'(channel_group_q);
        default: request_addr_sum_c = 0;
      endcase
    end
    destination_addr_sum_c = agu_destination_product_q +
        (int'(cmd_q.descriptor.dst_base) + int'(channel_group_q));
  end

  always_comb begin : p_ssn_final_indices
    ssn_param_index_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      if (lane_mask_c[lane])
        ssn_param_index_c[lane] = abi2_param_index_t'(ssn_lane_base_q +
            (ssn_per_channel_q ? nfu_param_sum_t'(lane) : nfu_param_sum_t'(0)));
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
            destination_addr_q;
        packet_o.oc[lane] = channel[ABI2_CHANNEL_WIDTH-1:0];
        packet_o.param_index[lane] = ssn_param_index_q[lane];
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

  // A tap uses consecutive channel bytes, not ceil(Cin/4)-padded weights.
  // Check full-width offsets before narrowing a memory address. Invalid
  // active lanes must never consume poison bytes outside this command.
  always_comb begin : p_weight_window
    weight_window_start_c = int'(weight_base_q[3:0]) +
        agu_weight_product_q +
        int'(channel_group_q) * SPAD_BANK_COUNT;
    weight_window_end_c = weight_window_start_c + int'(packet_lane_count_c);
    weight_window_valid_c = (packet_lane_count_c != 0) &&
        (weight_window_start_c >= int'(weight_base_q[3:0])) &&
        (weight_window_end_c <= int'(weight_base_q[3:0]) +
            int'(weight_end_q) - int'(weight_base_q)) &&
        ((weight_window_start_c >> 4) < DW_WEIGHT_CACHE_ROWS) &&
        (((weight_window_end_c - 1) >> 4) <= int'(weight_fill_row_q));

  end

  always_comb begin : p_weight_cache_port
    weight_cache_raddr_c = weight_read_row_q;
    weight_cache_read_c = rst_ni && !cancel_c &&
        (state_q == ST_DW_NEXT) && !dw_padding_q && weight_window_valid_q;
    if (state_q == ST_DW_WEIGHT_RSP) begin
      weight_cache_raddr_c = weight_read_row_q + 1'b1;
      weight_cache_read_c = rst_ni && !cancel_c && weight_cross_row_q;
    end
    weight_cache_write_c = rst_ni && !cancel_c &&
        (state_q == ST_WEIGHT_RSP) && weight_rsp_valid_i &&
        weight_rsp_ready_o && !weight_rsp_error_i;
  end

  // Both operations share an address bus, as required by a 1RW SRAM port.
  assign weight_cache_addr_c = weight_cache_write_c ? weight_fill_row_q :
                                                     weight_cache_raddr_c;

  always_ff @(posedge clk_i) begin : p_weight_cache
    if (weight_cache_write_c)
      dw_weight_rows_q[weight_cache_addr_c] <= weight_rsp_data_i;
    else if (weight_cache_read_c)
      weight_cache_rdata_q <= dw_weight_rows_q[weight_cache_addr_c];
  end

  // The first line is low in byte address order. Only active lanes are
  // selected, so a masked tail never requires an extra physical-line read.
  always_comb begin : p_weight_extract
    if (state_q == ST_DW_WEIGHT_NEXT_RSP)
      weight_joined_c = {weight_cache_rdata_q, weight_first_row_q};
    else
      weight_joined_c = {128'b0, weight_cache_rdata_q};
    weight_extract_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      if (lane_mask_c[lane])
        weight_extract_c[lane] =
            weight_joined_c[(int'(weight_byte_offset_q) + lane)*8 +: 8];
  end

  // RSP arithmetic only prepares a candidate; it cannot enable architectural
  // writes or select a success/failure state. The candidate capture enable
  // must not depend on this same cycle's arithmetic or SPAD error result.
  always_comb begin : p_accumulator_math
    integer lane;
    logic signed [15:0] product;
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      product = '0;
      if (lane_mask_c[lane]) begin
        product = $signed(spad_rd_rsp_data_i[lane]) *
                  $signed(dw_lane_weight_q[lane]);
      end
      dw_acc_next_c[lane] =
          $signed({accumulator_q[lane][31], accumulator_q[lane]}) +
          $signed({{17{product[15]}}, product});
      reduce_acc_next_c[lane] =
          $signed({accumulator_q[lane][31], accumulator_q[lane]}) +
          $signed({{25{spad_rd_rsp_data_i[lane][7]}},
                    spad_rd_rsp_data_i[lane]});
      if (stream_gap_c && (reduction_index_q != 0))
        reduce_acc_next_c[lane] =
            $signed({accumulator_q[lane][31], accumulator_q[lane]}) -
            $signed({{25{spad_rd_rsp_data_i[lane][7]}},
                      spad_rd_rsp_data_i[lane]});
    end
  end

  always_comb begin : p_acc_candidate
    acc_candidate_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      if (lane_mask_c[lane])
        acc_candidate_c[lane] = (state_q == ST_DW_RSP) ?
            dw_acc_next_c[lane] : reduce_acc_next_c[lane];
  end

  // This guard/any-lane check starts ONLY at registered response data. An
  // error in any active lane blocks all ACC writes, not merely that lane.
  always_comb begin : p_acc_commit_guard
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      acc_commit_overflow_c[lane] = acc_candidate_mask_q[lane] &&
          (acc_candidate_q[lane][32] != acc_candidate_q[lane][31]);
  end

  assign quiet_gap_restore_ready_o = STREAM_SUPPORT && QUIET_RESTORE_SUPPORT &&
      rst_ni && !cancel_c && (state_q == ST_IDLE);
  assign quiet_gap_restore_fire = quiet_gap_restore_valid_i && quiet_gap_restore_ready_o;
  assign cmd_ready_o = rst_ni && !cancel_c && (state_q == ST_IDLE) && !quiet_gap_restore_fire;
  assign packet_valid_o = rst_ni && !cancel_c && (state_q == ST_EMIT);
  assign completion_valid_o = rst_ni && !cancel_c &&
                              (state_q == ST_COMPLETE);
  assign completion_o = completion_q;
  assign busy_o = state_q != ST_IDLE;

  assign weight_req_valid_o = rst_ni && !cancel_c &&
                              (state_q == ST_WEIGHT_REQ);
  assign weight_req_row_o = weight_line_q;
  // A flush cancels architectural work but cannot cancel a request already
  // accepted by SRAM.  Consume that response either on the flush edge or in
  // the matching abort-drain state before advertising cmd_ready again.
  assign weight_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_WEIGHT_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_WEIGHT) ||
       (cancel_c && (state_q == ST_WEIGHT_RSP)));

  assign spad_rd_req_valid_o = rst_ni && !cancel_c &&
      ((state_q == ST_DW_REQ) || (state_q == ST_REDUCE_REQ) ||
       (state_q == ST_RESADD_REQ));
  assign spad_rd_buffer_o = request_buffer_q;
  assign spad_rd_lane_valid_o = request_lanes_q;
  always_comb begin : p_spad_addr
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      spad_rd_addr_o[lane] = request_addr_q;
  end
  assign spad_rd_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((!cancel_c) &&
        ((state_q == ST_DW_RSP) || (state_q == ST_REDUCE_RSP) ||
         (state_q == ST_RESADD_RSP))) ||
       (state_q == ST_ABORT_SPAD) ||
       (cancel_c &&
        ((state_q == ST_DW_RSP) || (state_q == ST_REDUCE_RSP) ||
         (state_q == ST_RESADD_RSP))));

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_engine
    integer lane;
    integer channel;
    integer produced_after;
    if (!rst_ni) begin
      state_q               <= ST_IDLE;
      cmd_q                 <= '0;
      stream_context_q      <= '0;
      gap_valid_q           <= 1'b0;
      gap_generation_q      <= '0;
      gap_channels_q        <= '0;
      completion_q          <= '0;
      weight_line_q         <= '0;
      weight_last_line_q    <= '0;
      weight_base_q         <= '0;
      weight_end_q          <= '0;
      weight_fill_row_q     <= '0;
      weight_read_row_q     <= '0;
      weight_byte_offset_q  <= '0;
      weight_cross_row_q    <= 1'b0;
      weight_first_row_q    <= '0;
      dw_lane_weight_q      <= '0;
      weight_window_valid_q <= 1'b0;
      setup_positions_q    <= 0;
      setup_kernel_taps_q  <= 0;
      setup_expected_q     <= 0;
      setup_weight_count_q <= 0;
      dilation_q           <= 0;
      pad_h_q              <= 0;
      pad_w_q              <= 0;
      source_groups_q      <= 0;
      destination_groups_q <= 0;
      source_w_stride_q    <= 0;
      dw_h_step_q          <= 0;
      dw_w_step_q          <= 0;
      agu_h_q              <= 0;
      agu_w_q              <= 0;
      agu_h_stride_q       <= 0;
      agu_tap_index_q      <= 0;
      agu_h_product_q      <= 0;
      agu_w_product_q      <= 0;
      agu_weight_product_q <= 0;
      agu_destination_product_q <= 0;
      agu_first_w_q        <= 0;
      agu_first_w_product_q <= 0;
      dw_padding_q         <= 1'b0;
      request_buffer_q     <= ABI2_BUFFER_ACT_SRC;
      request_lanes_q      <= '0;
      request_addr_q       <= '0;
      destination_addr_q   <= '0;
      resadd_spatial_addr_q <= '0;
      ssn_param_base_q     <= '0;
      ssn_per_channel_q    <= 1'b0;
      ssn_group_q          <= '0;
      ssn_offset_q         <= '0;
      ssn_channel_base_q   <= '0;
      ssn_lane_base_q      <= '0;
      ssn_param_index_q    <= '0;
      acc_candidate_q      <= '0;
      acc_candidate_mask_q <= '0;
      acc_candidate_spad_error_q <= 1'b0;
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
    end else if (cancel_c) begin
      gap_valid_q <= 1'b0;
      if (hard_flush_i) state_q <= ST_IDLE;
      else unique case (state_q)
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
      weight_window_valid_q <= 1'b0;
      request_lanes_q <= '0;
      // The FSM invalidates SSN metadata; leave its data registers unchanged
      // to avoid a flush-to-data short path. Every new output traverses all
      // four preparation edges before EMIT, including K1/all-padding cases.
      // ST_ACC_COMMIT has already consumed its response. The default above
      // cancels this internal token directly, without a second SPAD drain.
      // Candidate data needs no flush clear: the next RSP overwrites it all.
    end else if (quiet_gap_restore_fire) begin
      // Commit values and authorizing metadata together, with cancellation
      // taking priority over the load on this edge.
      for (channel = 0; channel < QUIET_GAP_CHANNELS; channel = channel + 1)
        gap_sum_q[channel] <= $signed(quiet_gap_restore_sum_i[channel]);
      gap_valid_q <= 1'b1;
      gap_generation_q <= quiet_gap_restore_generation_i;
      gap_channels_q <= abi2_channel_t'(QUIET_GAP_CHANNELS);
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            cmd_q            <= cmd_i;
            stream_context_q <= STREAM_SUPPORT ? stream_context_i : '0;
            completion_q     <= '0;
            produced_count_q <= '0;
            state_q          <= ST_CMD_GEOMETRY;
          end
        end

        ST_CMD_GEOMETRY: begin
          ssn_param_base_q <= {1'b0, cmd_q.descriptor.param_base} +
                              nfu_param_sum_t'(1);
          // Preserve fuse_ssn priority even for direct non-DW commands; the
          // downstream post-op retains its own descriptor/index validation.
          ssn_per_channel_q <= cmd_q.descriptor.fuse_ssn ||
              (cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV);
          case (cmd_q.descriptor.opcode)
            ABI2_OPCODE_DWCONV,
            ABI2_OPCODE_RESADD:
              setup_positions_q <= int'(cmd_q.descriptor.width) *
                                   int'(cmd_q.descriptor.hout);
            ABI2_OPCODE_AVGPOOL_H:
              setup_positions_q <= int'(cmd_q.descriptor.width);
            ABI2_OPCODE_GAP_W:
              setup_positions_q <= 1;
            default: setup_positions_q <= 0;
          endcase
          setup_kernel_taps_q <= int'(cmd_q.descriptor.kernel_h) *
                                 int'(cmd_q.descriptor.kernel_w);
          source_groups_q <= (int'(cmd_q.descriptor.cin) + 3) / 4;
          destination_groups_q <= (int'(cmd_q.descriptor.cout) + 3) / 4;
          dilation_q <= 1 << cmd_q.descriptor.dilation_log2;
          state_q <= ST_CMD_COUNTS;
        end

        ST_CMD_COUNTS: begin
          setup_expected_q <= setup_positions_q * int'(cmd_q.descriptor.cout);
          setup_weight_count_q <= setup_kernel_taps_q * int'(cmd_q.descriptor.cin);
          source_w_stride_q <= int'(cmd_q.descriptor.hin) * source_groups_q;
          pad_h_q <= 0;
          pad_w_q <= 0;
          if (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) begin
            pad_h_q <= (dilation_q * (int'(cmd_q.descriptor.kernel_h)-1)) / 2;
            pad_w_q <= (dilation_q * (int'(cmd_q.descriptor.kernel_w)-1)) / 2;
          end else if (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_VALID_H_SAME_W)
            pad_w_q <= (dilation_q * (int'(cmd_q.descriptor.kernel_w)-1)) / 2;
          if (cmd_q.descriptor.causal_w)
            pad_w_q <= dilation_q * (int'(cmd_q.descriptor.kernel_w)-1);
          state_q <= ST_VALIDATE;
        end

        ST_VALIDATE: begin
          // source_w_stride_q was captured in COUNTS. Do not chain its
          // Hin*Gsrc multiply with dilation in that same preparation stage.
          dw_h_step_q <= dilation_q * source_groups_q;
          dw_w_step_q <= dilation_q * source_w_stride_q;
          if ((stream_c && !abi2_stream_context_legal(cmd_q, stream_context_q)) ||
              (stream_gap_c &&
               ((!gap_valid_q || (gap_generation_q != stream_context_q.generation)) &&
                !stream_context_q.gap_old_zero)) ||
              (stream_gap_c && gap_valid_q &&
               (gap_generation_q == stream_context_q.generation) &&
               (gap_channels_q != cmd_q.descriptor.cout)) ||
              (cmd_q.descriptor.engine != ABI2_ENGINE_NFU) ||
              (setup_positions_q == 0) ||
              (setup_expected_q != int'(cmd_q.descriptor.expected_output_count)) ||
              !((cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_GAP_W) ||
                (cmd_q.descriptor.opcode == ABI2_OPCODE_RESADD))) begin
            fail_command(DETAIL_BAD_COMMAND);
          end else begin
            position_count_q <= setup_positions_q[12:0];
            channel_group_count_q <= destination_groups_q;
            position_index_q <= '0;
            position_w_q <= '0;
            position_h_q <= '0;
            channel_group_q <= '0;
            if (cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) begin
              if ((setup_weight_count_q <= 0) ||
                  (setup_weight_count_q > MAX_DW_WEIGHT_BYTES) ||
                  (int'(cmd_q.descriptor.weight_end) > WEIGHT_BYTES) ||
                  (int'(cmd_q.descriptor.weight_end) -
                   int'(cmd_q.descriptor.weight_base) != setup_weight_count_q)) begin
                fail_command(DETAIL_WEIGHT);
              end else begin
                weight_base_q <= cmd_q.descriptor.weight_base;
                weight_end_q <= cmd_q.descriptor.weight_end;
                weight_fill_row_q <= '0;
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
              // p_weight_cache writes this response once, as a physical row.
              if (weight_line_q == weight_last_line_q)
                state_q <= ST_ELEMENT_BEGIN;
              else begin
                weight_line_q <= weight_line_q + 1'b1;
                weight_fill_row_q <= weight_fill_row_q + 1'b1;
                state_q <= ST_WEIGHT_REQ;
              end
            end
          end
        end

        ST_ELEMENT_BEGIN: begin
          // E0: current h/group/job are already frozen for this output.
          // Keep the shared helper's total behavior for invalid h/hout.
          ssn_group_q <= abi2_ssn_group(position_h_q, cmd_q.descriptor.hout);
          tap_h_q <= '0;
          tap_w_q <= '0;
          reduction_index_q <= '0;
          resadd_branch_q <= '0;
          for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
            if (stream_gap_c && gap_valid_q &&
                (gap_generation_q == stream_context_q.generation) &&
                ((int'(channel_group_q)*SPAD_BANK_COUNT + lane) < DESC_COUT_MAX))
              accumulator_q[lane] <= gap_sum_q[int'(channel_group_q)*SPAD_BANK_COUNT + lane];
            else
              accumulator_q[lane] <= '0;
            branch0_q[lane] <= '0;
            branch1_q[lane] <= '0;
            branch2_q[lane] <= '0;
          end
          case (cmd_q.descriptor.opcode)
            ABI2_OPCODE_DWCONV,
            ABI2_OPCODE_AVGPOOL_H,
            ABI2_OPCODE_GAP_W,
            ABI2_OPCODE_RESADD:   state_q <= ST_ADDR_COORD;
            default:              fail_command(DETAIL_BAD_COMMAND);
          endcase
        end

        ST_ADDR_COORD: begin
          // E1: independent product and common per-channel base. Explicit
          // extension avoids an expression-width-dependent small multiply.
          ssn_offset_q <= SSN_OFFSET_W'(ssn_group_q) *
                          SSN_OFFSET_W'(cmd_q.descriptor.cout);
          ssn_channel_base_q <= ssn_param_base_q +
              (ssn_per_channel_q ? nfu_param_sum_t'(channel_group_q) *
                                   nfu_param_sum_t'(SPAD_BANK_COUNT) :
                                   nfu_param_sum_t'(0));
          agu_h_q <= address_h_c;
          agu_w_q <= address_w_c;
          agu_h_stride_q <= address_h_stride_c;
          agu_tap_index_q <= current_tap_index_c;
          request_buffer_q <= stream_c ? ABI2_BUFFER_ACT_SRC : address_buffer_c;
          request_lanes_q <= lane_mask_c;
          state_q <= ST_ADDR_PRODUCT;
        end

        ST_ADDR_PRODUCT: begin
          // E2: one addition after the registered product, shared by lanes.
          ssn_lane_base_q <= ssn_channel_base_q +
              (cmd_q.descriptor.fuse_ssn ? nfu_param_sum_t'(ssn_offset_q) :
                                           nfu_param_sum_t'(0));
          agu_h_product_q <= agu_h_q * agu_h_stride_q;
          agu_w_product_q <= agu_w_q * source_w_stride_q;
          agu_weight_product_q <= agu_tap_index_q * int'(cmd_q.descriptor.cin);
          agu_destination_product_q <= int'(position_index_q) * destination_groups_q;
          agu_first_w_q <= agu_w_q;
          agu_first_w_product_q <= agu_w_q * source_w_stride_q;
          state_q <= ST_ADDR_SUM;
        end

        ST_ADDR_SUM: begin
          // E3: final per-lane constant increment and interface truncation.
          // DW revisits SUM for later taps, but h/channel context is unchanged;
          // it simply recaptures the same index. No updates during EMIT stall
          // and no MAC/overflow combinational condition on these enables.
          ssn_param_index_q <= ssn_param_index_c;
          // Preserve the existing low-13-bit SPAD interface semantics. No new
          // descriptor rejection or modulo change is introduced by this cut.
          request_addr_q <= request_addr_sum_c[ABI2_SPAD_ADDR_WIDTH-1:0];
          destination_addr_q <= destination_addr_sum_c[ABI2_SPAD_ADDR_WIDTH-1:0];
          // RESADD branches 1/2 share the spatial index and original src_base;
          // branch 0 retains its broadcast index/aux buffer. Keep source and
          // destination bases independent even when final 13-bit sums wrap.
          resadd_spatial_addr_q <= agu_destination_product_q +
              (int'(cmd_q.descriptor.src_base) + int'(channel_group_q));
          dw_padding_q <= (agu_h_q < 0) || (agu_h_q >= int'(cmd_q.descriptor.hin)) ||
                          (stream_c ? stream_context_q.time_zero[tap_w_q] :
                           ((agu_w_q < 0) || (agu_w_q >= int'(cmd_q.descriptor.width))));
          weight_read_row_q <= weight_window_start_c >> 4;
          weight_byte_offset_q <= weight_window_start_c[3:0];
          weight_cross_row_q <= (int'(weight_window_start_c[3:0]) +
                                  int'(packet_lane_count_c)) > WEIGHT_LINE_BYTES;
          weight_window_valid_q <= weight_window_valid_c;
          case (cmd_q.descriptor.opcode)
            ABI2_OPCODE_DWCONV: state_q <= ST_DW_NEXT;
            ABI2_OPCODE_AVGPOOL_H,
            ABI2_OPCODE_GAP_W: state_q <= ST_REDUCE_REQ;
            ABI2_OPCODE_RESADD: state_q <= ST_RESADD_REQ;
            default: fail_command(DETAIL_BAD_COMMAND);
          endcase
        end

        ST_DW_NEXT: begin
          // Current tap address, padding and cache metadata were already
          // captured in SUM and stay frozen until that tap retires. Prepare
          // the next signed-32-bit terms once, without putting MAC overflow
          // on their register enables. Errors/flush discard this lookahead;
          // no speculative external request or architectural tap increment.
          if (!((tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) &&
                (tap_h_q + 1'b1 == cmd_q.descriptor.kernel_h))) begin
            agu_weight_product_q <= agu_weight_product_q + int'(cmd_q.descriptor.cin);
            if (tap_w_q + 1'b1 == cmd_q.descriptor.kernel_w) begin
              agu_h_q <= agu_h_q + dilation_q;
              agu_h_product_q <= agu_h_product_q + dw_h_step_q;
              agu_w_q <= agu_first_w_q;
              agu_w_product_q <= agu_first_w_product_q;
            end else begin
              agu_w_q <= agu_w_q + dilation_q;
              agu_w_product_q <= agu_w_product_q + dw_w_step_q;
            end
          end
          // Padding has priority over weight-window errors, as before.
          if (dw_padding_q) begin
            advance_dw_tap();
          end else if (!weight_window_valid_q) begin
            fail_command(DETAIL_WEIGHT);
          end else begin
            // The synchronous cache reads the first row on this same edge.
            state_q <= ST_DW_WEIGHT_RSP;
          end
        end

        ST_DW_WEIGHT_RSP: begin
          if (weight_cross_row_q) begin
            weight_first_row_q <= weight_cache_rdata_q;
            // The single cache port reads the adjacent row on this edge.
            state_q <= ST_DW_WEIGHT_NEXT_RSP;
          end else begin
            dw_lane_weight_q <= weight_extract_c;
            state_q <= ST_DW_REQ;
          end
        end

        ST_DW_WEIGHT_NEXT_RSP: begin
          dw_lane_weight_q <= weight_extract_c;
          state_q <= ST_DW_REQ;
        end

        ST_DW_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i)
            state_q <= ST_DW_RSP;
        end

        ST_DW_RSP,
        ST_REDUCE_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            // R: capture every response, even a faulty one. No overflow or
            // bounds check may gate these data/metadata register enables.
            acc_candidate_q <= acc_candidate_c;
            acc_candidate_mask_q <= lane_mask_c;
            acc_candidate_spad_error_q <= spad_rd_rsp_bounds_error_i ||
                ((spad_rd_rsp_lane_valid_i & lane_mask_c) != lane_mask_c);
            state_q <= ST_ACC_COMMIT;
          end
        end

        ST_REDUCE_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            // The receiver samples the old address on this edge. During RSP
            // request-valid is low, so prepare the next address without the
            // reduction-overflow chain on its enable. Only a good response
            // can return to REQ. Low-13-bit truncation commutes with addition.
            if (stream_gap_c)
              request_addr_q <= stream_context_q.gap_old_base + channel_group_q;
            else
              request_addr_q <= request_addr_q + source_groups_q;
            state_q <= ST_REDUCE_RSP;
          end
        end

        ST_ACC_COMMIT: begin
          // R+1: inputs are no longer live. Preserve error priority and make
          // the four-lane update atomic. The final product is already in the
          // candidate; EMIT can observe the committed ACC on the next cycle.
          if (acc_candidate_spad_error_q) begin
            fail_command(DETAIL_SPAD);
          end else if (|acc_commit_overflow_c) begin
            fail_command(DETAIL_ACC_OVERFLOW);
          end else begin
            for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
              if (acc_candidate_mask_q[lane])
                accumulator_q[lane] <= acc_candidate_q[lane][31:0];
            if (cmd_q.descriptor.opcode == ABI2_OPCODE_DWCONV) begin
              advance_dw_tap();
            end else if (stream_gap_c) begin
              if ((reduction_index_q != 0) || stream_context_q.gap_old_zero)
                state_q <= ST_EMIT;
              else begin
                reduction_index_q <= 1;
                state_q <= ST_REDUCE_REQ;
              end
            end else begin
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
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            // Prepare next branch metadata after the current request has
            // been accepted; resadd_branch_q still tags the current response.
            if (stream_c) begin
              request_addr_q <= stream_context_q.branch_base[
                  (resadd_branch_q == 0) ? 1 : 2] +
                  int'(position_h_q) * destination_groups_q + int'(channel_group_q);
              request_buffer_q <= ABI2_BUFFER_ACT_SRC;
            end else begin
              request_addr_q <= resadd_spatial_addr_q;
              request_buffer_q <= (resadd_branch_q == 2'd0) ?
                  cmd_q.descriptor.src_sel : ABI2_BUFFER_ACT_SRC;
            end
            state_q <= ST_RESADD_RSP;
          end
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
            if (stream_gap_c)
              for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
                if (lane_mask_c[lane])
                  gap_work_q[int'(channel_group_q)*SPAD_BANK_COUNT + lane] <= accumulator_q[lane];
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
                if (stream_gap_c) begin
                  for (channel = 0; channel < DESC_COUT_MAX; channel = channel + 1)
                    if (channel < int'(cmd_q.descriptor.cout)) begin
                      if ((channel / SPAD_BANK_COUNT) == int'(channel_group_q))
                        gap_sum_q[channel] <= accumulator_q[channel % SPAD_BANK_COUNT];
                      else
                        gap_sum_q[channel] <= gap_work_q[channel];
                    end
                  gap_valid_q <= 1'b1;
                  gap_generation_q <= stream_context_q.generation;
                  gap_channels_q <= cmd_q.descriptor.cout;
                end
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
