`timescale 1ns/1ps

module cim_linear_engine (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              cmd_valid_i,
  output logic                              cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t              cmd_i,
  input  logic signed [15:0]                cim_pre_mult_i,
  input  logic [5:0]                        cim_pre_shift_i,
  input  kws_npu_pkg::npu_round_e           cim_pre_round_i,

  output logic                              result_valid_o,
  input  logic                              result_ready_i,
  output kws_npu_pkg::eng_result_t          result_o,

  output logic                              engine_rsp_valid_o,
  input  logic                              engine_rsp_ready_i,
  output kws_npu_pkg::engine_rsp_t          engine_rsp_o,

  output logic                              error_valid_o,
  input  logic                              error_ready_i,
  output kws_npu_pkg::npu_error_event_t     error_o,
  output logic                              busy_o,
  output logic [31:0]                       precision_sat_count_o,

  // Logical activation-line service.  The top adapter returns
  // A[position][64*k_tile+lane] for up to sixty-four consecutive channels and
  // zero-fills lanes above spad_line_valid_count_o.
  output logic                              spad_line_req_valid_o,
  input  logic                              spad_line_req_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_line_buffer_o,
  output logic [12:0]                       spad_line_position_o,
  output logic [10:0]                       spad_line_channel_base_o,
  output logic [12:0]                       spad_line_row_base_o,
  output logic [6:0]                        spad_line_valid_count_o,
  output logic                              spad_line_spatial_o,
  output kws_npu_pkg::op_cmd_t              spad_line_cmd_o,
  output logic [6:0]                        spad_line_output_w_o,
  output logic [5:0]                        spad_line_output_h_o,
  output logic [10:0]                       spad_line_k_base_o,
  input  logic                              spad_line_rsp_valid_i,
  output logic                              spad_line_rsp_ready_o,
  input  logic [kws_npu_pkg::CIM_N-1:0][23:0] spad_line_rsp_data_i,
  input  logic                              spad_line_rsp_fast_a8_i,
  input  logic [kws_npu_pkg::CIM_XIN_W-1:0] spad_line_rsp_xin_i,
  input  logic [31:0]                       spad_line_fast_sat_count_i,
  input  logic                              spad_line_rsp_error_i,
  input  kws_npu_pkg::npu_error_event_t     spad_line_rsp_error_event_i,

  // Logical M8 weight-line service.  It returns
  // W[8*oc_group+oc_lane][64*k_tile+k] from the row-major matrix rooted at
  // line_base.  A top shim may use multiple physical 128-bit SRAM reads to
  // assemble the two (possibly unaligned/straddling) 16-byte logical lines.
  output logic                              weight_line_req_valid_o,
  input  logic                              weight_line_req_ready_i,
  output logic [12:0]                       weight_line_base_o,
  output logic [3:0]                        weight_line_oc_group_o,
  output logic [4:0]                        weight_line_k_tile_o,
  output logic [6:0]                        weight_line_valid_count_o,
  output logic [10:0]                       weight_line_k_total_o,
  output logic [5:0]                        weight_line_cout_o,
  input  logic                              weight_line_rsp_valid_i,
  output logic                              weight_line_rsp_ready_o,
  input  logic [kws_npu_pkg::CIM_M-1:0]
               [kws_npu_pkg::CIM_N-1:0][7:0] weight_line_rsp_data_i,
  input  logic                              weight_line_rsp_error_i,

  // Upper contract of cim_macro_adapter; the top connects these ports to the
  // single shared adapter instance and then to behavior/real Macro wrapper.
  output logic                              adapter_flush_o,
  output logic                              adapter_prog_req_valid_o,
  input  logic                              adapter_prog_req_ready_i,
  output logic [kws_npu_pkg::CIM_GLOBAL_ADDR_W-1:0] adapter_prog_addr_o,
  output logic [kws_npu_pkg::CIM_PROG_W-1:0] adapter_prog_data_o,
  output logic [kws_npu_pkg::CIM_PROG_BE_W-1:0] adapter_prog_bwen_o,
  input  logic                              adapter_prog_rsp_valid_i,
  output logic                              adapter_prog_rsp_ready_o,
  input  kws_npu_pkg::npu_error_e           adapter_prog_rsp_status_i,
  input  logic [3:0]                        adapter_prog_rsp_macro_code_i,

  output logic                              adapter_compute_cmd_valid_o,
  input  logic                              adapter_compute_cmd_ready_i,
  output logic [4:0]                        adapter_compute_row_o,
  output logic [7:0]                        adapter_compute_reuse_count_o,
  output logic [4:0]                        adapter_compute_expected_results_o,
  output logic                              adapter_xin_valid_o,
  input  logic                              adapter_xin_ready_i,
  output logic [kws_npu_pkg::CIM_XIN_W-1:0] adapter_xin_o,

  input  logic                              adapter_result_valid_i,
  output logic                              adapter_result_ready_o,
  input  logic [kws_npu_pkg::CIM_M-1:0][39:0] adapter_result_data_i,
  input  logic [4:0]                        adapter_result_index_i,
  input  logic                              adapter_result_last_i,
  input  logic                              adapter_compute_rsp_valid_i,
  output logic                              adapter_compute_rsp_ready_o,
  input  kws_npu_pkg::npu_error_e           adapter_compute_rsp_status_i,
  input  logic [3:0]                        adapter_compute_rsp_macro_code_i,
  input  logic [4:0]                        adapter_compute_rsp_result_count_i,
  input  logic                              adapter_busy_i
);
  import kws_npu_pkg::*;

  typedef enum logic [4:0] {
    CE_IDLE,
    CE_VALIDATE,
    CE_PAIR_CLEAR,
    CE_WEIGHT_REQ,
    CE_WEIGHT_WAIT,
    CE_PROG_REQ,
    CE_PROG_WAIT,
    CE_COMPUTE_CMD,
    CE_ACT_REQ,
    CE_ACT_WAIT,
    CE_BRIDGE_REQ,
    CE_BRIDGE_WAIT,
    CE_XIN_SEND,
    CE_RESULT_COLLECT,
    CE_COMPUTE_WAIT,
    CE_EMIT,
    CE_SUCCESS_RSP,
    CE_ERROR
  } engine_state_e;

  engine_state_e state_q;
  op_cmd_t       cmd_q;

  logic signed [15:0] pre_mult_q;
  logic [5:0]         pre_shift_q;
  npu_round_e         pre_round_q;

  logic [12:0] position_count_q;
  logic [3:0]  oc_pair_count_q;
  logic [4:0]  k_tile_count_q;
  logic [10:0] k_total_q;
  logic [4:0]  pairs_per_page_q;
  logic [3:0]  page_first_pair_q;
  logic [3:0]  page_pair_count_q;
  logic [4:0]  cin_group4_q;
  logic [12:0] tile_base_q;
  logic [6:0]  tile_w_q;
  logic [5:0]  tile_h_q;
  logic [6:0]  input_w_q;
  logic [5:0]  input_h_q;
  logic [6:0]  next_tile_w_q;
  logic [5:0]  next_tile_h_q;
  logic [4:0]  position_tile_count_q;
  logic [3:0]  oc_pair_q;
  logic [4:0]  k_tile_q;
  logic [5:0]  program_icp_q;
  logic [4:0]  input_position_q;
  logic [4:0]  received_result_count_q;
  logic [4:0]  emit_position_q;
  logic [3:0]  emit_pair_q;
  logic        emit_half_q;
  logic [31:0] produced_count_q;

  logic [CIM_M-1:0][CIM_N-1:0][7:0] weight_tile_q;
  logic [CIM_N-1:0][23:0]            activation_line_q;
  logic [CIM_XIN_W-1:0]              converted_xin_q;
  // One resident M8 output group across a sixteen-position reuse tile.
  acc40_t                 psum_q [0:CIM_POSITION_TILE-1][0:CIM_M-1];
  // Header K=25 uses one K64 tile.  Cache it for all sixteen positions so the
  // second M8 output group replays activations without touching SPAD again.
  logic [CIM_XIN_W-1:0]   header_tile_cache_q [0:CIM_POSITION_TILE-1];
  logic [CIM_POSITION_TILE-1:0] header_tile_valid_q;
  logic                    header_fast_profile_q;

  logic             bridge_clear_count_q;
  logic             bridge_req_valid;
  logic             bridge_req_ready;
  logic             bridge_rsp_valid;
  logic             bridge_rsp_ready;
  logic [CIM_XIN_W-1:0] bridge_xin;
  logic [CIM_N-1:0] bridge_sat_lane;
  logic             bridge_param_error;
  logic [31:0]      bridge_sat_count;

  logic             engine_rsp_valid_q;
  engine_rsp_t      engine_rsp_q;
  logic             error_valid_q;
  npu_error_event_t error_q;
  logic             adapter_flush_q;
  logic             resident_valid_q;

  logic [6:0] current_k_valid_count;
  logic [10:0] current_k_base;
  logic [5:0] current_oc0;
  logic [12:0] absolute_input_position;
  logic [12:0] absolute_emit_position;
  eng_result_t emit_packet;

  cim_precision_bridge u_precision_bridge (
    .clk_i              (clk_i),
    .rst_ni             (rst_ni),
    .clear_sat_count_i  (bridge_clear_count_q),
    .req_valid_i        (bridge_req_valid),
    .req_ready_o        (bridge_req_ready),
    .act_i              (activation_line_q),
    .pre_mult_i         (pre_mult_q),
    .pre_shift_i        (pre_shift_q),
    .pre_round_i        (pre_round_q),
    .rsp_valid_o        (bridge_rsp_valid),
    .rsp_ready_i        (bridge_rsp_ready),
    .xin_o              (bridge_xin),
    .saturated_lane_o   (bridge_sat_lane),
    .param_error_o      (bridge_param_error),
    .saturation_count_o (bridge_sat_count)
  );

  function automatic logic [4:0] min16_remaining(
    input logic [12:0] total,
    input logic [12:0] base
  );
    logic [12:0] remaining;
    begin
      remaining = total - base;
      if (remaining > 13'd16) begin
        return 5'd16;
      end
      return remaining[4:0];
    end
  endfunction

  task automatic latch_error(
    input npu_error_e status,
    input logic [7:0] detail
  );
    begin
      error_q.code             <= status;
      error_q.desc_index       <= cmd_q.desc_index;
      error_q.controller_state <= CTRL_RUN;
      error_q.detail           <= detail;
      error_q.address          <= 64'd0;
      error_valid_q            <= 1'b1;

      engine_rsp_q.job_id         <= cmd_q.job_id;
      engine_rsp_q.op_tag         <= cmd_q.op_tag;
      engine_rsp_q.desc_index     <= cmd_q.desc_index;
      engine_rsp_q.status         <= status;
      engine_rsp_q.produced_count <= produced_count_q;
      engine_rsp_valid_q          <= 1'b1;

      adapter_flush_q  <= 1'b1;
      resident_valid_q <= 1'b0;
      state_q          <= CE_ERROR;
    end
  endtask

  task automatic latch_line_error(
    input npu_error_event_t line_error
  );
    npu_error_e status;
    begin
      status = (line_error.code == NPU_ERR_NONE) ?
               NPU_ERR_CIM : line_error.code;
      error_q                  <= line_error;
      error_q.code             <= status;
      error_q.desc_index       <= cmd_q.desc_index;
      error_q.controller_state <= CTRL_RUN;
      error_valid_q            <= 1'b1;

      engine_rsp_q.job_id         <= cmd_q.job_id;
      engine_rsp_q.op_tag         <= cmd_q.op_tag;
      engine_rsp_q.desc_index     <= cmd_q.desc_index;
      engine_rsp_q.status         <= status;
      engine_rsp_q.produced_count <= produced_count_q;
      engine_rsp_valid_q          <= 1'b1;

      adapter_flush_q  <= 1'b1;
      resident_valid_q <= 1'b0;
      state_q          <= CE_ERROR;
    end
  endtask

  always_comb begin : p_current_indices
    logic [11:0] k_remaining;
    current_oc0 = {oc_pair_q, 3'b000};
    current_k_base = {k_tile_q, 6'b000000};
    if (k_total_q > current_k_base) begin
      k_remaining = k_total_q - current_k_base;
      current_k_valid_count = (k_remaining > CIM_N) ? 7'd64 :
                              k_remaining[6:0];
    end else begin
      current_k_valid_count = '0;
    end
    absolute_input_position = tile_base_q + input_position_q;
    absolute_emit_position  = tile_base_q + emit_position_q;
  end

  // Logical line-service requests.
  assign weight_line_req_valid_o   = !flush_i &&
                                     (state_q == CE_WEIGHT_REQ);
  assign weight_line_base_o        = cmd_q.desc.weight_base;
  assign weight_line_oc_group_o    = oc_pair_q;
  assign weight_line_k_tile_o      = k_tile_q;
  assign weight_line_valid_count_o = current_k_valid_count;
  assign weight_line_k_total_o     = k_total_q;
  assign weight_line_cout_o        = cmd_q.desc.cout;
  assign weight_line_rsp_ready_o   = (state_q == CE_WEIGHT_WAIT) || flush_i;

  assign spad_line_req_valid_o     = !flush_i && (state_q == CE_ACT_REQ);
  assign spad_line_buffer_o        = cmd_q.desc.src_sel;
  assign spad_line_position_o      = absolute_input_position;
  assign spad_line_channel_base_o  = current_k_base;
  assign spad_line_row_base_o      = cmd_q.desc.src_base +
      absolute_input_position * cin_group4_q + (current_k_base >> 2);
  assign spad_line_valid_count_o   = current_k_valid_count;
  assign spad_line_spatial_o       = (cmd_q.desc.opcode == OP_CONV2D);
  assign spad_line_cmd_o           = cmd_q;
  assign spad_line_output_w_o      = input_w_q;
  assign spad_line_output_h_o      = input_h_q;
  assign spad_line_k_base_o        = current_k_base;
  assign spad_line_rsp_ready_o     = (state_q == CE_ACT_WAIT) || flush_i;

  // Precision bridge is a one-entry elastic stage.
  assign bridge_req_valid = !flush_i && (state_q == CE_BRIDGE_REQ);
  assign bridge_rsp_ready = (state_q == CE_BRIDGE_WAIT) ||
                            (state_q == CE_IDLE) || flush_i;
  assign precision_sat_count_o = header_fast_profile_q ?
      spad_line_fast_sat_count_i : bridge_sat_count;

  // Adapter programming request.  The engine guards both tail-K and tail-OC
  // bytes even if the logical line service already zero-filled them.
  always_comb begin : p_program_pack
    integer oc_lane;
    integer byte_index;
    integer k_index;
    adapter_prog_data_o = '0;
    for (oc_lane = 0; oc_lane < CIM_M; oc_lane = oc_lane + 1) begin
      for (byte_index = 0; byte_index < 2; byte_index = byte_index + 1) begin
        k_index = 2*program_icp_q + byte_index;
        if ((k_index < current_k_valid_count) &&
            ((current_oc0 + oc_lane) < cmd_q.desc.cout)) begin
          adapter_prog_data_o[(2*oc_lane+byte_index)*8 +: 8] =
              weight_tile_q[oc_lane][k_index];
        end
      end
    end
  end

  assign adapter_prog_req_valid_o = !flush_i && (state_q == CE_PROG_REQ);
  assign adapter_prog_addr_o      = program_icp_q*18 +
      (oc_pair_q-page_first_pair_q)*k_tile_count_q + k_tile_q;
  assign adapter_prog_bwen_o      = '0;
  assign adapter_prog_rsp_ready_o = (state_q == CE_PROG_WAIT);

  assign adapter_compute_cmd_valid_o = !flush_i &&
                                       (state_q == CE_COMPUTE_CMD);
  assign adapter_compute_row_o       =
      (oc_pair_q-page_first_pair_q)*k_tile_count_q + k_tile_q;
  assign adapter_compute_reuse_count_o =
      {3'd0, position_tile_count_q - 1'b1};
  assign adapter_compute_expected_results_o = position_tile_count_q;
  assign adapter_xin_valid_o = !flush_i && (state_q == CE_XIN_SEND);
  assign adapter_xin_o       = converted_xin_q;
  assign adapter_result_ready_o = (state_q == CE_RESULT_COLLECT);
  assign adapter_compute_rsp_ready_o = (state_q == CE_COMPUTE_WAIT) ||
      ((state_q == CE_RESULT_COLLECT) && adapter_compute_rsp_valid_i &&
       (adapter_compute_rsp_status_i != NPU_ERR_NONE));
  assign adapter_flush_o = flush_i || adapter_flush_q;

  // The Macro produces M8, while the architectural result fabric and SPAD
  // remain four-lane.  Each position is therefore drained as one or two
  // consecutive four-lane packets; a Cout tail never emits an empty packet.
  always_comb begin : p_emit_packet
    integer lane;
    integer psum_lane;
    logic [12:0] dst_row;
    logic [6:0] emit_oc_base;
    logic       final_half;
    emit_packet = '0;
    emit_oc_base = {emit_pair_q, 3'b000} +
                   (emit_half_q ? 7'd4 : 7'd0);
    dst_row = cmd_q.desc.dst_base +
              absolute_emit_position * ((cmd_q.desc.cout + 3) >> 2) +
              (emit_oc_base >> 2);

    emit_packet.job_id     = cmd_q.job_id;
    emit_packet.op_tag     = cmd_q.op_tag;
    emit_packet.desc_index = cmd_q.desc_index;
    for (lane = 0; lane < 4; lane = lane + 1) begin
      psum_lane = (emit_half_q ? 4 : 0) + lane;
      if ((emit_oc_base + lane) < cmd_q.desc.cout) begin
        emit_packet.lane_valid[lane] = 1'b1;
        emit_packet.lane_data[lane]  =
            psum_q[emit_position_q][psum_lane];
        emit_packet.dst_addr[lane]   = dst_row;
        emit_packet.param_index[lane] =
            cmd_q.desc.param_base + emit_oc_base + lane;
      end
    end
    final_half = emit_half_q || ((emit_oc_base + 4) >= cmd_q.desc.cout);
    emit_packet.last_elem =
        (absolute_emit_position + 1'b1 == position_count_q) &&
        (emit_pair_q + 1'b1 == oc_pair_count_q) && final_half;
  end

  assign result_valid_o = !flush_i && (state_q == CE_EMIT);
  assign result_o       = emit_packet;
  assign engine_rsp_valid_o = !flush_i && engine_rsp_valid_q;
  assign engine_rsp_o       = engine_rsp_q;
  assign error_valid_o      = !flush_i && error_valid_q;
  assign error_o            = error_q;
  assign cmd_ready_o = rst_ni && !flush_i && (state_q == CE_IDLE) &&
                       !engine_rsp_valid_q && !error_valid_q;
  assign busy_o = (state_q != CE_IDLE) || engine_rsp_valid_q ||
                  error_valid_q || adapter_busy_i ||
                  weight_line_rsp_valid_i || spad_line_rsp_valid_i ||
                  bridge_rsp_valid;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_engine
    integer pos;
    integer oc_lane;
    integer pos_count_calc;
    integer expected_calc;
    integer k_total_calc;
    integer ktiles_calc;
    integer pairs_calc;
    integer pairs_per_page_calc;
    logic [2:0] emitted_lanes;
    logic [31:0] produced_after_emit;
    if (!rst_ni) begin
      state_q                   <= CE_IDLE;
      cmd_q                     <= '0;
      pre_mult_q                <= '0;
      pre_shift_q               <= '0;
      pre_round_q               <= ROUND_ARSHIFT;
      position_count_q          <= '0;
      oc_pair_count_q           <= '0;
      k_tile_count_q            <= '0;
      k_total_q                 <= '0;
      pairs_per_page_q          <= '0;
      page_first_pair_q         <= '0;
      page_pair_count_q         <= '0;
      cin_group4_q              <= '0;
      tile_base_q               <= '0;
      tile_w_q                  <= '0;
      tile_h_q                  <= '0;
      input_w_q                 <= '0;
      input_h_q                 <= '0;
      next_tile_w_q             <= '0;
      next_tile_h_q             <= '0;
      position_tile_count_q     <= '0;
      oc_pair_q                 <= '0;
      k_tile_q                  <= '0;
      program_icp_q             <= '0;
      input_position_q          <= '0;
      received_result_count_q   <= '0;
      emit_position_q           <= '0;
      emit_pair_q               <= '0;
      emit_half_q               <= 1'b0;
      produced_count_q          <= '0;
      weight_tile_q             <= '0;
      activation_line_q         <= '0;
      converted_xin_q           <= '0;
      bridge_clear_count_q      <= 1'b0;
      engine_rsp_valid_q        <= 1'b0;
      engine_rsp_q              <= '0;
      error_valid_q             <= 1'b0;
      error_q                   <= '0;
      adapter_flush_q           <= 1'b0;
      resident_valid_q          <= 1'b0;
      header_tile_valid_q       <= '0;
      header_fast_profile_q     <= 1'b0;
    end else if (flush_i) begin
      state_q                <= CE_IDLE;
      engine_rsp_valid_q     <= 1'b0;
      error_valid_q          <= 1'b0;
      adapter_flush_q        <= 1'b0;
      bridge_clear_count_q   <= 1'b0;
      resident_valid_q       <= 1'b0;
      produced_count_q       <= '0;
      emit_half_q            <= 1'b0;
      header_tile_valid_q    <= '0;
      header_fast_profile_q  <= 1'b0;
    end else begin
      bridge_clear_count_q <= 1'b0;
      adapter_flush_q      <= 1'b0;

      unique case (state_q)
        CE_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            cmd_q         <= cmd_i;
            pre_mult_q    <= cim_pre_mult_i;
            pre_shift_q   <= cim_pre_shift_i;
            pre_round_q   <= cim_pre_round_i;
            produced_count_q      <= '0;
            bridge_clear_count_q  <= 1'b1;
            resident_valid_q      <= 1'b0;
            emit_half_q           <= 1'b0;
            header_tile_valid_q   <= '0;
            header_fast_profile_q <= 1'b0;
            state_q               <= CE_VALIDATE;
          end
        end

        CE_VALIDATE: begin
          pos_count_calc = (cmd_q.desc.opcode == OP_FC) ? 1 :
                           (int'(cmd_q.desc.width) *
                            int'(cmd_q.desc.hout));
          expected_calc = pos_count_calc * int'(cmd_q.desc.cout);
          k_total_calc = (cmd_q.desc.opcode == OP_CONV2D) ?
              (int'(cmd_q.desc.kernel_h) *
               int'(cmd_q.desc.kernel_w) *
               int'(cmd_q.desc.cin)) : int'(cmd_q.desc.cin);
          ktiles_calc = (k_total_calc + CIM_N - 1) / CIM_N;
          pairs_calc  = (cmd_q.desc.cout + CIM_M - 1) / CIM_M;
          pairs_per_page_calc = (ktiles_calc == 0) ? 0 :
                                (18 / ktiles_calc);
          if ((cmd_q.desc.engine != ENG_CIM) ||
              ((cmd_q.desc.opcode != OP_PWCONV) &&
               (cmd_q.desc.opcode != OP_FC) &&
               (cmd_q.desc.opcode != OP_CONV2D))) begin
            latch_error(NPU_ERR_CIM, 8'h01);
          end else if ((cmd_q.desc.cin == 0) || (cmd_q.desc.cout == 0) ||
                       (pos_count_calc == 0) || (k_total_calc == 0) ||
                       (ktiles_calc > 18) ||
                       (expected_calc != cmd_q.expected_output_count)) begin
            latch_error(NPU_ERR_CIM, 8'h02);
          end else begin
            position_count_q      <= pos_count_calc[12:0];
            oc_pair_count_q       <= pairs_calc[3:0];
            k_tile_count_q        <= ktiles_calc[4:0];
            k_total_q             <= k_total_calc[10:0];
            pairs_per_page_q      <= pairs_per_page_calc[4:0];
            page_first_pair_q     <= '0;
            page_pair_count_q     <=
                (pairs_calc > pairs_per_page_calc) ?
                pairs_per_page_calc[3:0] : pairs_calc[3:0];
            cin_group4_q          <= (cmd_q.desc.cin + 3) >> 2;
            tile_base_q           <= '0;
            tile_w_q              <= '0;
            tile_h_q              <= '0;
            input_w_q             <= '0;
            input_h_q             <= '0;
            next_tile_w_q         <= '0;
            next_tile_h_q         <= '0;
            position_tile_count_q <=
                (pos_count_calc > 16) ? 5'd16 : pos_count_calc[4:0];
            oc_pair_q             <= '0;
            k_tile_q              <= '0;
            header_fast_profile_q <=
                (cmd_q.desc.opcode == OP_CONV2D) &&
                (cmd_q.desc.cin == 6'd1) &&
                (cmd_q.desc.kernel_h == 3'd5) &&
                (cmd_q.desc.kernel_w == 3'd5) &&
                (cmd_q.desc.dilation_log2 == 2'd0) &&
                (cmd_q.desc.pad_mode == PAD_SAME_ZERO) &&
                cmd_q.desc.stride_h_2 && !cmd_q.desc.stride_w_2 &&
                (cmd_q.desc.hin != 0) &&
                (cmd_q.desc.hin <= 6'd40) &&
                (cmd_q.desc.hout == ((cmd_q.desc.hin + 1'b1) >> 1)) &&
                (cmd_q.desc.width <= 7'd101) &&
                (ktiles_calc == 1);
            state_q               <= CE_WEIGHT_REQ;
          end
        end

        CE_PAIR_CLEAR: begin
          for (pos = 0; pos < 16; pos = pos + 1) begin
            for (oc_lane = 0; oc_lane < CIM_M; oc_lane = oc_lane + 1) begin
              psum_q[pos][oc_lane] <= '0;
            end
          end
          k_tile_q <= '0;
          state_q  <= CE_COMPUTE_CMD;
        end

        CE_WEIGHT_REQ: begin
          if (weight_line_req_valid_o && weight_line_req_ready_i) begin
            state_q <= CE_WEIGHT_WAIT;
          end
        end

        CE_WEIGHT_WAIT: begin
          if (weight_line_rsp_valid_i && weight_line_rsp_ready_o) begin
            if (weight_line_rsp_error_i) begin
              latch_error(NPU_ERR_CIM, 8'h10);
            end else begin
              weight_tile_q <= weight_line_rsp_data_i;
              program_icp_q <= '0;
              state_q       <= CE_PROG_REQ;
            end
          end
        end

        CE_PROG_REQ: begin
          if (adapter_prog_req_valid_o && adapter_prog_req_ready_i) begin
            state_q <= CE_PROG_WAIT;
          end
        end

        CE_PROG_WAIT: begin
          if (adapter_prog_rsp_valid_i && adapter_prog_rsp_ready_o) begin
            if (adapter_prog_rsp_status_i != NPU_ERR_NONE) begin
              latch_error(adapter_prog_rsp_status_i,
                          {4'h2, adapter_prog_rsp_macro_code_i});
            end else if (program_icp_q < CIM_ICP_N-1) begin
              program_icp_q <= program_icp_q + 1'b1;
              state_q       <= CE_PROG_REQ;
            end else if (k_tile_q + 1'b1 < k_tile_count_q) begin
              k_tile_q <= k_tile_q + 1'b1;
              state_q  <= CE_WEIGHT_REQ;
            end else if (oc_pair_q + 1'b1 <
                         page_first_pair_q + page_pair_count_q) begin
              oc_pair_q <= oc_pair_q + 1'b1;
              k_tile_q  <= '0;
              state_q   <= CE_WEIGHT_REQ;
            end else begin
              resident_valid_q <= 1'b1;
              oc_pair_q        <= page_first_pair_q;
              k_tile_q         <= '0;
              state_q          <= CE_PAIR_CLEAR;
            end
          end
        end

        CE_COMPUTE_CMD: begin
          if (adapter_compute_cmd_valid_o &&
              adapter_compute_cmd_ready_i) begin
            input_position_q        <= '0;
            input_w_q               <= tile_w_q;
            input_h_q               <= tile_h_q;
            received_result_count_q <= '0;
            if (header_fast_profile_q &&
                (oc_pair_q != page_first_pair_q) &&
                header_tile_valid_q[0]) begin
              converted_xin_q <= header_tile_cache_q[0];
              state_q         <= CE_XIN_SEND;
            end else begin
              state_q <= CE_ACT_REQ;
            end
          end
        end

        CE_ACT_REQ: begin
          if (spad_line_req_valid_o && spad_line_req_ready_i) begin
            state_q <= CE_ACT_WAIT;
          end
        end

        CE_ACT_WAIT: begin
          if (spad_line_rsp_valid_i && spad_line_rsp_ready_o) begin
            if (spad_line_rsp_error_i) begin
              latch_line_error(spad_line_rsp_error_event_i);
            end else if (spad_line_rsp_fast_a8_i) begin
              converted_xin_q <= spad_line_rsp_xin_i;
              if (header_fast_profile_q) begin
                header_tile_cache_q[input_position_q] <=
                    spad_line_rsp_xin_i;
                header_tile_valid_q[input_position_q] <= 1'b1;
              end
              state_q <= CE_XIN_SEND;
            end else begin
              activation_line_q <= spad_line_rsp_data_i;
              state_q           <= CE_BRIDGE_REQ;
            end
          end
        end

        CE_BRIDGE_REQ: begin
          if (bridge_req_valid && bridge_req_ready) begin
            state_q <= CE_BRIDGE_WAIT;
          end
        end

        CE_BRIDGE_WAIT: begin
          if (bridge_rsp_valid && bridge_rsp_ready) begin
            if (bridge_param_error) begin
              latch_error(NPU_ERR_CIM, 8'h31);
            end else begin
              converted_xin_q <= bridge_xin;
              if (header_fast_profile_q) begin
                header_tile_cache_q[input_position_q] <= bridge_xin;
                header_tile_valid_q[input_position_q] <= 1'b1;
              end
              state_q         <= CE_XIN_SEND;
            end
          end
        end

        CE_XIN_SEND: begin
          if (adapter_xin_valid_o && adapter_xin_ready_i) begin
            // ACT/DST use H-fast spatial order: flat_position=w*H+h.
            // Maintain explicit cursors so the spatial gather never needs a
            // run-time divide to recover output coordinates.
            if (input_h_q + 1'b1 < cmd_q.desc.hout) begin
              input_h_q <= input_h_q + 1'b1;
              if (input_position_q + 1'b1 == position_tile_count_q) begin
                next_tile_w_q <= input_w_q;
                next_tile_h_q <= input_h_q + 1'b1;
              end
            end else begin
              input_w_q <= input_w_q + 1'b1;
              input_h_q <= '0;
              if (input_position_q + 1'b1 == position_tile_count_q) begin
                next_tile_w_q <= input_w_q + 1'b1;
                next_tile_h_q <= '0;
              end
            end
            if (input_position_q + 1'b1 < position_tile_count_q) begin
              input_position_q <= input_position_q + 1'b1;
              if (header_fast_profile_q &&
                  (oc_pair_q != page_first_pair_q) &&
                  header_tile_valid_q[input_position_q + 1'b1]) begin
                converted_xin_q <=
                    header_tile_cache_q[input_position_q + 1'b1];
                state_q <= CE_XIN_SEND;
              end else begin
                state_q <= CE_ACT_REQ;
              end
            end else begin
              state_q <= CE_RESULT_COLLECT;
            end
          end
        end

        CE_RESULT_COLLECT: begin
          // An errored compute may terminate before the expected acc_valid
          // count.  Observe that response here instead of waiting forever for
          // result packets that the adapter has explicitly declared missing.
          if (adapter_compute_rsp_valid_i &&
              (adapter_compute_rsp_status_i != NPU_ERR_NONE)) begin
            latch_error(adapter_compute_rsp_status_i,
                        {4'h4, adapter_compute_rsp_macro_code_i});
          end else if (adapter_result_valid_i && adapter_result_ready_o) begin
            if ((adapter_result_index_i >= position_tile_count_q) ||
                (adapter_result_index_i != received_result_count_q) ||
                (adapter_result_last_i !=
                 (received_result_count_q + 1'b1 ==
                  position_tile_count_q))) begin
              latch_error(NPU_ERR_CIM, 8'h40);
            end else begin
              for (oc_lane = 0; oc_lane < CIM_M; oc_lane = oc_lane + 1) begin
                if ((current_oc0 + oc_lane) < cmd_q.desc.cout) begin
                  psum_q[adapter_result_index_i][oc_lane] <=
                      psum_q[adapter_result_index_i][oc_lane] +
                      $signed(adapter_result_data_i[oc_lane]);
                end
              end
              if (received_result_count_q + 1'b1 ==
                  position_tile_count_q) begin
                state_q <= CE_COMPUTE_WAIT;
              end
              received_result_count_q <= received_result_count_q + 1'b1;
            end
          end
        end

        CE_COMPUTE_WAIT: begin
          if (adapter_compute_rsp_valid_i &&
              adapter_compute_rsp_ready_o) begin
            if ((adapter_compute_rsp_status_i != NPU_ERR_NONE) ||
                (adapter_compute_rsp_result_count_i !=
                 position_tile_count_q)) begin
              latch_error((adapter_compute_rsp_status_i == NPU_ERR_NONE) ?
                          NPU_ERR_CIM : adapter_compute_rsp_status_i,
                          {4'h4, adapter_compute_rsp_macro_code_i});
            end else if (k_tile_q + 1'b1 < k_tile_count_q) begin
              k_tile_q <= k_tile_q + 1'b1;
              state_q  <= CE_COMPUTE_CMD;
            end else begin
              emit_position_q <= '0;
              emit_pair_q     <= oc_pair_q;
              emit_half_q     <= 1'b0;
              state_q         <= CE_EMIT;
            end
          end
        end

        CE_EMIT: begin
          if (result_valid_o && result_ready_i) begin
            emitted_lanes = popcount4(emit_packet.lane_valid);
            produced_after_emit = produced_count_q + emitted_lanes;
            produced_count_q <= produced_after_emit;
            if (emit_packet.last_elem) begin
              engine_rsp_q.job_id         <= cmd_q.job_id;
              engine_rsp_q.op_tag         <= cmd_q.op_tag;
              engine_rsp_q.desc_index     <= cmd_q.desc_index;
              engine_rsp_q.status         <= NPU_ERR_NONE;
              engine_rsp_q.produced_count <= produced_after_emit;
              engine_rsp_valid_q          <= 1'b1;
              state_q                     <= CE_SUCCESS_RSP;
            end else if (!emit_half_q &&
                         (({emit_pair_q, 3'b000} + 7'd4) <
                          cmd_q.desc.cout)) begin
              // Drain OC[4:7] for this M8 result before advancing position.
              emit_half_q <= 1'b1;
            end else begin
              emit_half_q <= 1'b0;
              if (emit_position_q + 1'b1 < position_tile_count_q) begin
                emit_position_q <= emit_position_q + 1'b1;
              end else if (oc_pair_q + 1'b1 <
                           page_first_pair_q + page_pair_count_q) begin
                // Position-tile outer / OC-group inner order.  Header reuses
                // the sixteen cached K64 vectors for the next M8 group.
                oc_pair_q       <= oc_pair_q + 1'b1;
                emit_position_q <= '0;
                k_tile_q        <= '0;
                state_q         <= CE_PAIR_CLEAR;
              end else if (tile_base_q + position_tile_count_q <
                           position_count_q) begin
                tile_base_q <= tile_base_q + position_tile_count_q;
                tile_w_q    <= next_tile_w_q;
                tile_h_q    <= next_tile_h_q;
                position_tile_count_q <= min16_remaining(
                    position_count_q,
                    tile_base_q + position_tile_count_q);
                oc_pair_q          <= page_first_pair_q;
                emit_position_q    <= '0;
                k_tile_q           <= '0;
                header_tile_valid_q <= '0;
                state_q            <= CE_PAIR_CLEAR;
              end else if (page_first_pair_q + page_pair_count_q <
                           oc_pair_count_q) begin
                page_first_pair_q <= page_first_pair_q + page_pair_count_q;
                if (oc_pair_count_q -
                    (page_first_pair_q + page_pair_count_q) >
                    pairs_per_page_q) begin
                  page_pair_count_q <= pairs_per_page_q[3:0];
                end else begin
                  page_pair_count_q <= oc_pair_count_q -
                      (page_first_pair_q + page_pair_count_q);
                end
                oc_pair_q <= page_first_pair_q + page_pair_count_q;
                tile_base_q <= '0;
                tile_w_q <= '0;
                tile_h_q <= '0;
                position_tile_count_q <=
                    (position_count_q > 16) ? 5'd16 :
                    position_count_q[4:0];
                emit_position_q <= '0;
                k_tile_q        <= '0;
                header_tile_valid_q <= '0;
                resident_valid_q <= 1'b0;
                state_q         <= CE_WEIGHT_REQ;
              end else begin
                // The global-final packet is handled by last_elem above.
                latch_error(NPU_ERR_INTERNAL, 8'h51);
              end
            end
          end
        end

        CE_SUCCESS_RSP: begin
          if (engine_rsp_valid_q && engine_rsp_ready_i) begin
            engine_rsp_valid_q <= 1'b0;
            state_q            <= CE_IDLE;
          end
        end

        CE_ERROR: begin
          if (error_valid_q && error_ready_i) begin
            error_valid_q <= 1'b0;
          end
          if (engine_rsp_valid_q && engine_rsp_ready_i) begin
            engine_rsp_valid_q <= 1'b0;
          end
          if ((!error_valid_q || error_ready_i) &&
              (!engine_rsp_valid_q || engine_rsp_ready_i) &&
              !adapter_busy_i) begin
            state_q <= CE_IDLE;
          end
        end

        default: begin
          latch_error(NPU_ERR_INTERNAL, 8'hff);
        end
      endcase
    end
  end

  // bridge_sat_lane is intentionally observable in waveforms; the aggregate
  // counter is the architectural debug output used by this engine revision.
  logic [CIM_N-1:0] unused_bridge_sat_lane;
  assign unused_bridge_sat_lane = bridge_sat_lane;
  logic unused_resident_valid;
  assign unused_resident_valid = resident_valid_q;

endmodule
