`timescale 1ns/1ps

// Direct-W8A8 dense engine for the generated N32/M4 or N64/M8 boundary.
//
// This production slice supports one K tile up to the selected profile's N.
// Every dense layer in the frozen 69-op KWS program has K<=32 (the header is
// K=25), so no activation precision conversion or partial-sum truncation is
// present.  A later throughput revision may use more Macro rows and position
// reuse without changing this command/result contract.
module abi2_cim_dense_engine #(
  parameter bit STREAM_SUPPORT = 1'b0,
  parameter bit K_PRUNE_PROG   = 1'b0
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
  // gathering a K vector; padding taps issue no memory transaction.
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

  // Profile-selected N/M/R18/ACC24 Macro-CIM functional pins. The top level may
  // bind these to a verification model, delivered physical wrapper or macro
  // black box; the dense engine itself never substitutes a digital DOT path.
  output logic                                      macro_cim_en_o,
  output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0]                                macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0]                                macro_global_row_addr_o,
  output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0]                              macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,
  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i
);
  import kws_npu_abi2_pkg::*;
  logic cancel_c;
  assign cancel_c = flush_i || hard_flush_i;
  import abi2_runtime_pkg::*;

  import kws_macro_profile_pkg::*;
  initial begin
    if(!PROFILE_SELECTION_VALID)$fatal(1,"Conflicting Macro build profiles");
  end
  localparam int unsigned CIM_ICP = CIM_N / 2;
  localparam logic [7:0] DETAIL_BAD_COMMAND = 8'h01;
  localparam logic [7:0] DETAIL_K_GT_PROFILE = 8'h02;
  localparam logic [7:0] DETAIL_WEIGHT = 8'h03;
  localparam logic [7:0] DETAIL_SPAD = 8'h04;
  localparam logic [7:0] DETAIL_MACRO = 8'h05;
  localparam logic [7:0] DETAIL_COUNT = 8'h06;

  typedef enum logic [4:0] {
    ST_IDLE,
    ST_GEOMETRY,
    ST_VALIDATE,
    ST_GROUP_SETUP,
    ST_WEIGHT_REQ,
    ST_WEIGHT_RSP,
    ST_WEIGHT_SCATTER,
    ST_PROG_FETCH,
    ST_PROG_READY,
    ST_PROG_PULSE,
    ST_PROG_DONE,
    ST_X_CLEAR,
    ST_X_NEXT,
    ST_X_COORD,
    ST_X_ROW,
    ST_X_OFFSET,
    ST_X_ADDR,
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
  abi2_stream_context_t stream_context_q;
  logic stream_c;
  assign stream_c = STREAM_SUPPORT && stream_context_q.enable;
  abi2_engine_completion_t completion_q;

  logic [K_COUNT_W-1:0]  k_total_q;
  logic [5:0]  kernel_area_q;
  logic [4:0]  input_groups_q,output_groups_q;
  logic [6:0]  pad_h_q,pad_w_q;
  logic [12:0] position_count_q;
  logic [12:0] position_index_q;
  logic [6:0]  position_w_q;
  logic [5:0]  position_h_q;
  logic [5:0]  oc_base_q;
  logic [5:0]  valid_outputs_q;
  logic [8:0]  weight_line_q;
  logic [127:0] weight_shift_q;
  logic [3:0]  weight_byte_q,weight_skip_q;
  logic [9:0]  weight_remaining_q;
  logic [OC_INDEX_W-1:0]  weight_oc_q;
  logic [K_INDEX_W-1:0]  weight_k_q;
  logic [ICP_INDEX_W:0]  program_icp_q;
  logic [ICP_INDEX_W:0]  prog_icp_limit_c;
  logic [GLOBAL_ADDR_W-1:0]  program_row_q;
  logic [GLOBAL_DATA_W-1:0] program_data_q;

  logic [K_COUNT_W-1:0]  gather_k_q;
  logic [5:0]  gather_ic_q;
  logic [2:0]  gather_tap_h_q;
  logic [2:0]  gather_tap_w_q;
  logic [XIN_WIDTH-1:0] xin_q;
  logic [ACC_OUT_WIDTH-1:0] macro_acc_q;
  logic [31:0] produced_count_q;
  logic [31:0] macro_program_count_q;
  logic [31:0] macro_compute_count_q;
  logic signed [9:0] gather_input_h_q,gather_input_w_q;
  logic [12:0] gather_column_q,gather_position_q,gather_base_q;
  logic [17:0] gather_offset_q;
  logic [12:0] gather_spad_addr_q,dst_position_base_q;
  logic [3:0] gather_lane_q;
  logic   gather_is_padding_c;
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

  // Coordinate arithmetic is bounded by encoded dimensions: signed 10 bits
  // cover 2*127 + 7*8, including negative SAME padding. Only in-range values
  // reach row arithmetic, whose 7x6 and 13x5 products have separate registers.
  assign gather_is_padding_c = (gather_input_h_q < 0) ||
      (gather_input_h_q >= $signed({4'd0,cmd_q.descriptor.hin})) ||
      (stream_c ? stream_context_q.time_zero[gather_tap_w_q] :
       ((gather_input_w_q < 0) ||
        (gather_input_w_q >= $signed({3'd0,cmd_q.descriptor.width}))));

  // One byte is scattered per cycle into OC/even-odd banks. Every Macro read
  // has one fixed port in each bank and a shared 5-bit row, rather than sixteen
  // arbitrary reads of a 512-byte register array. Payload storage is unreset;
  // invalid OC/K tails are explicitly zeroed at the synchronous read boundary.
  for (genvar bank = 0; bank < 2*CIM_M; bank = bank + 1) begin : g_weight_bank
    (* ram_style = "distributed" *) logic [7:0] mem [0:CIM_ICP-1];
    always_ff @(posedge clk_i) begin
      if (rst_ni && !cancel_c && !macro_err_valid_i &&
          state_q == ST_WEIGHT_SCATTER && weight_skip_q == 0 &&
          weight_remaining_q != 0 && {weight_oc_q,weight_k_q[0]} == (OC_INDEX_W+1)'(bank))
        mem[weight_k_q[K_INDEX_W-1:1]] <= weight_shift_q[7:0];
      if (rst_ni && !cancel_c && state_q == ST_PROG_FETCH) begin
        if (6'(bank/2) < valid_outputs_q &&
            ((int'(program_icp_q)*2) + (bank%2)) < int'(k_total_q))
          program_data_q[bank*8+:8] <= mem[program_icp_q[ICP_INDEX_W-1:0]];
        else program_data_q[bank*8+:8] <= 8'd0;
      end
    end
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
    upper_half = (CIM_M == 8) && (state_q == ST_EMIT_HI);
    dst_row = int'(dst_position_base_q) + int'(oc_base_q[5:2]) +
              (upper_half ? 1 : 0);
    for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      oc = int'(oc_base_q) + (upper_half ? 4 : 0) + lane;
      if (((upper_half ? 4 : 0) + lane) < int'(valid_outputs_q)) begin
        packet_o.lane_valid[lane] = 1'b1;
        packet_o.lane_data[lane] =
            {{8{macro_acc_q[(((upper_half ? 4 : 0) + lane)%CIM_M)*24 + 23]}},
              macro_acc_q[(((upper_half ? 4 : 0) + lane)%CIM_M)*24 +: 24]};
        packet_o.dst_addr[lane] = dst_row[ABI2_SPAD_ADDR_WIDTH-1:0];
        packet_o.param_index[lane] =
            cmd_q.descriptor.param_base + 1'b1 + oc;
        packet_o.oc[lane] = oc[ABI2_CHANNEL_WIDTH-1:0];
      end
    end
    emit_has_hi_c = (CIM_M == 8) && (valid_outputs_q > 4);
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

  assign macro_global_wdata_o = program_data_q;
  assign prog_icp_limit_c     = K_PRUNE_PROG ?
                                (ICP_INDEX_W+1)'((k_total_q + K_COUNT_W'(1)) >> 1) :
                                (ICP_INDEX_W+1)'(CIM_ICP);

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
  assign spad_rd_buffer_o = stream_c ? ABI2_BUFFER_ACT_SRC : cmd_q.descriptor.src_sel;
  assign spad_rd_lane_valid_o = gather_lane_q;
  always_comb begin : p_spad_addresses
    spad_rd_addr_o = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      spad_rd_addr_o[lane] = gather_spad_addr_q;
    end
  end
  assign spad_rd_rsp_ready_o = rst_ni && !hard_flush_i &&
      (((state_q == ST_X_RSP) && !cancel_c) ||
       (state_q == ST_ABORT_SPAD) ||
       (cancel_c && (state_q == ST_X_RSP)));

  // compute_ready is a launch qualification, not an indication that may be
  // sampled one cycle before cim_en.  Qualifying the pulse in the same cycle
  // is required when the Macro temporarily removes its compute window.
  assign macro_cim_en_o = !cancel_c && !macro_err_valid_i &&
                          (state_q == ST_COMPUTE_READY) &&
                          macro_compute_ready_i;
  assign macro_cim_row_addr_o = 5'd0;
  assign macro_xin_o = xin_q;
  assign macro_wsignd_cfg_o = 1'b1;
  // The launch cycle itself produces the sole result; there are no reuse
  // cycles in this correctness-first engine.
  assign macro_reuse_count_cfg_o = 8'd0;
  assign macro_global_rw_en_o = !cancel_c && !macro_err_valid_i &&
                                (state_q == ST_PROG_PULSE);
  assign macro_global_rw_mode_o = 1'b1;
  assign macro_global_row_addr_o = program_row_q;
  // Macro byte write enables are active-low.  Programming all bytes also
  // clears K/output tails, preventing residue from the prior output group.
  assign macro_global_bwen_o = '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_engine
    integer k_calc;
    integer expected_calc;
    integer group_valid_calc;
    integer group_base_calc;
    integer group_end_calc;
    integer produced_after;
    if (!rst_ni) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      stream_context_q        <= '0;
      completion_q            <= '0;
      k_total_q               <= '0;
      kernel_area_q           <= '0;
      input_groups_q          <= '0;
      output_groups_q         <= '0;
      pad_h_q                 <= '0;
      pad_w_q                 <= '0;
      position_count_q        <= '0;
      position_index_q        <= '0;
      position_w_q            <= '0;
      position_h_q            <= '0;
      oc_base_q               <= '0;
      valid_outputs_q         <= '0;
      weight_line_q           <= '0;
      weight_byte_q           <= '0;
      weight_skip_q           <= '0;
      weight_remaining_q      <= '0;
      weight_oc_q             <= '0;
      weight_k_q              <= '0;
      program_icp_q           <= '0;
      program_row_q           <= '0;
      gather_k_q              <= '0;
      gather_ic_q             <= '0;
      gather_tap_h_q          <= '0;
      gather_tap_w_q          <= '0;
      gather_input_h_q        <= '0;
      gather_input_w_q        <= '0;
      gather_column_q         <= '0;
      gather_position_q       <= '0;
      gather_base_q           <= '0;
      gather_offset_q         <= '0;
      gather_spad_addr_q      <= '0;
      gather_lane_q           <= '0;
      dst_position_base_q     <= '0;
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
              stream_context_q      <= STREAM_SUPPORT ? stream_context_i : '0;
              completion_q          <= '0;
              produced_count_q      <= '0;
              macro_program_count_q <= '0;
              macro_compute_count_q <= '0;
              state_q               <= ST_GEOMETRY;
            end
          end

          ST_GEOMETRY: begin
            // Separate the descriptor products used by validation, and cache
            // all command-invariant geometry before entering the gather loop.
            kernel_area_q <= cmd_q.descriptor.kernel_h * cmd_q.descriptor.kernel_w;
            position_count_q <= cmd_q.descriptor.width * cmd_q.descriptor.hout;
            input_groups_q <= {1'b0,cmd_q.descriptor.cin[5:2]} +
                              5'(cmd_q.descriptor.cin[1:0] != 0);
            output_groups_q <= {1'b0,cmd_q.descriptor.cout[5:2]} +
                               5'(cmd_q.descriptor.cout[1:0] != 0);
            pad_h_q <= (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) ?
              ((({4'd0,cmd_q.descriptor.kernel_h}-7'd1) << cmd_q.descriptor.dilation_log2) >> 1) : 7'd0;
            pad_w_q <= cmd_q.descriptor.causal_w ?
              (({4'd0,cmd_q.descriptor.kernel_w}-7'd1) << cmd_q.descriptor.dilation_log2) :
              ((cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) ||
                        (cmd_q.descriptor.pad_mode == ABI2_PAD_MODE_VALID_H_SAME_W)) ?
              ((({4'd0,cmd_q.descriptor.kernel_w}-7'd1) << cmd_q.descriptor.dilation_log2) >> 1) : 7'd0;
            state_q <= ST_VALIDATE;
          end

          ST_VALIDATE: begin
            k_calc = int'(kernel_area_q) * int'(cmd_q.descriptor.cin);
            expected_calc = int'(position_count_q) * int'(cmd_q.descriptor.cout);
            if ((stream_c && !abi2_stream_context_legal(cmd_q, stream_context_q)) ||
                (cmd_q.descriptor.engine != ABI2_ENGINE_CIM) ||
                !abi2_dense_opcode(cmd_q.descriptor.opcode) ||
                (cmd_q.descriptor.kernel_h == 0) ||
                (cmd_q.descriptor.kernel_w == 0) ||
                (position_count_q == 0) ||
                (expected_calc !=
                 int'(cmd_q.descriptor.expected_output_count))) begin
              fail_command(DETAIL_BAD_COMMAND);
            end else if ((k_calc == 0) || (k_calc > CIM_N)) begin
              fail_command(DETAIL_K_GT_PROFILE);
            end else begin
              k_total_q        <= K_COUNT_W'(k_calc);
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
              weight_line_q       <= (group_base_calc >> 4);
              weight_skip_q       <= group_base_calc[3:0];
              weight_remaining_q  <= 10'(group_valid_calc * int'(k_total_q));
              weight_oc_q         <= '0;
              weight_k_q          <= '0;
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
                weight_shift_q <= weight_rsp_data_i;
                weight_byte_q <= '0;
                state_q <= ST_WEIGHT_SCATTER;
              end
            end
          end

          ST_WEIGHT_SCATTER: begin
            weight_shift_q <= {8'd0,weight_shift_q[127:8]};
            if (weight_skip_q != 0) weight_skip_q <= weight_skip_q - 1'b1;
            else begin
              // Sequential OC-major W8 input becomes fixed OC/parity banks.
              // Each K/output tail is ignored by ST_PROG_FETCH, not reused.
              weight_remaining_q <= weight_remaining_q - 1'b1;
              if ({1'b0,weight_k_q} + 7'd1 == k_total_q) begin
                weight_k_q <= '0;
                weight_oc_q <= weight_oc_q + 1'b1;
              end else weight_k_q <= weight_k_q + 1'b1;
            end
            if (weight_skip_q == 0 && weight_remaining_q == 1) begin
              program_icp_q <= '0;
              program_row_q <= '0;
              state_q <= ST_PROG_FETCH;
            end else if (weight_byte_q == 4'd15) begin
              weight_line_q <= weight_line_q + 1'b1;
              state_q <= ST_WEIGHT_REQ;
            end else weight_byte_q <= weight_byte_q + 1'b1;
          end

          // The bank read is clocked in g_weight_bank. The ready/pulse states
          // see a complete, held row even if Macro backpressures programming.
          ST_PROG_FETCH: state_q <= ST_PROG_READY;

          ST_PROG_READY: begin
            if (macro_global_ready_i) state_q <= ST_PROG_PULSE;
          end

          ST_PROG_PULSE: begin
            macro_program_count_q <= macro_program_count_q + 1'b1;
            state_q <= ST_PROG_DONE;
          end

          ST_PROG_DONE: begin
            if (macro_global_done_i) begin
              if (program_icp_q + 1'b1 == prog_icp_limit_c) begin
                position_index_q <= '0;
                position_w_q     <= '0;
                position_h_q     <= '0;
                dst_position_base_q <= cmd_q.descriptor.dst_base;
                state_q          <= ST_X_CLEAR;
              end else begin
                program_icp_q <= program_icp_q + 1'b1;
                program_row_q <= program_row_q + GLOBAL_ADDR_W'(CIM_R);
                state_q       <= ST_PROG_FETCH;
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
            gather_input_h_q <=
                ($signed({4'd0,position_h_q}) <<< cmd_q.descriptor.stride_h_2) +
                ($signed({7'd0,gather_tap_h_q}) <<< cmd_q.descriptor.dilation_log2) -
                $signed({3'd0,pad_h_q});
            gather_input_w_q <=
                ($signed({3'd0,position_w_q}) <<< cmd_q.descriptor.stride_w_2) +
                ($signed({7'd0,gather_tap_w_q}) <<< cmd_q.descriptor.dilation_log2) -
                $signed({3'd0,pad_w_q});
            state_q <= ST_X_COORD;
          end

          ST_X_COORD: begin
            if (gather_is_padding_c) begin
              if (gather_k_q + 1'b1 == k_total_q)
                state_q <= ST_COMPUTE_READY;
              else begin
                advance_gather_index();
                state_q <= ST_X_NEXT;
              end
            end else begin
              // The legacy time-column multiply is independent of C4 groups;
              // stream mode already has the time column's physical ring base.
              gather_column_q <= stream_c ? 13'd0 :
                  gather_input_w_q[6:0] * cmd_q.descriptor.hin;
              gather_base_q <= stream_c ?
                  stream_context_q.time_base[gather_tap_w_q] : cmd_q.descriptor.src_base;
              gather_lane_q <= 4'b0001 << gather_ic_q[1:0];
              state_q <= ST_X_ROW;
            end
          end

          ST_X_ROW: begin
            gather_position_q <= gather_column_q + {7'd0,gather_input_h_q[5:0]};
            state_q <= ST_X_OFFSET;
          end

          ST_X_OFFSET: begin
            gather_offset_q <= gather_position_q * input_groups_q;
            state_q <= ST_X_ADDR;
          end

          ST_X_ADDR: begin
            gather_spad_addr_q <= gather_base_q + gather_offset_q[12:0] +
                                  {9'd0,gather_ic_q[5:2]};
            state_q <= ST_X_REQ;
          end

          ST_X_REQ: begin
            if (spad_rd_req_valid_o && spad_rd_req_ready_i)
              state_q <= ST_X_RSP;
          end

          ST_X_RSP: begin
            if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
              if (spad_rd_rsp_bounds_error_i ||
                  ((spad_rd_rsp_lane_valid_i & gather_lane_q) != gather_lane_q)) begin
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
                dst_position_base_q <= dst_position_base_q + {8'd0,output_groups_q};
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
