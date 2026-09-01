`timescale 1ns/1ps

// Header-only FAST_A8 spatial frontend for the N64 CIM path.
//
// One accepted request names one output position.  The unit fetches any
// missing input columns through the native four-bank activation-SPAD port,
// converts each real A24 sample to A8 exactly once while that column remains
// resident, and returns a 64-byte XIN vector.  For Cin=1 the first 25 bytes are
// tap-major 5x5 values and bytes 25..63 are zero.
//
// Cache contents survive individual requests, but are invalidated by flush or
// by a change in the source/quantization key.  Unsupported geometry produces a
// normal response with rsp_unsupported_o asserted and has no SPAD side effect,
// allowing a caller to select the generic gather path as a fallback.
module cim_header_fast_a8_line_buffer (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              clear_sat_count_i,

  input  logic                              req_valid_i,
  output logic                              req_ready_o,
  input  kws_npu_pkg::op_cmd_t              req_cmd_i,
  input  logic [6:0]                        req_output_w_i,
  input  logic [5:0]                        req_output_h_i,
  input  logic signed [15:0]                req_pre_mult_i,
  input  logic [5:0]                        req_pre_shift_i,
  input  kws_npu_pkg::npu_round_e           req_pre_round_i,

  output logic                              rsp_valid_o,
  input  logic                              rsp_ready_i,
  output logic [511:0]                      rsp_xin_o,
  output logic [6:0]                        rsp_valid_count_o,
  output logic [63:0]                       rsp_padding_zero_o,
  output logic [6:0]                        rsp_output_w_o,
  output logic [5:0]                        rsp_output_h_o,
  output logic                              rsp_unsupported_o,
  output logic                              rsp_error_o,
  output kws_npu_pkg::npu_error_event_t     rsp_error_event_o,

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

  output logic [31:0]                       saturation_count_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  localparam int unsigned COLUMN_SLOTS = 6;
  localparam int unsigned MAX_HIN      = 40;

  localparam logic [7:0] DETAIL_BAD_REQUEST = 8'h60;
  localparam logic [7:0] DETAIL_SPAD_BOUNDS = 8'h61;
  localparam logic [7:0] DETAIL_SPAD_RSP    = 8'h62;
  localparam logic [7:0] DETAIL_CACHE       = 8'h64;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_FIND_COLUMN,
    ST_SPAD_REQ,
    ST_SPAD_RSP,
    ST_QUANTIZE,
    ST_BUILD,
    ST_OUT
  } state_e;

  state_e state_q;

  op_cmd_t             cmd_q;
  logic [6:0]          output_w_q;
  logic [5:0]          output_h_q;
  logic signed [15:0]  pre_mult_q;
  logic [5:0]          pre_shift_q;
  npu_round_e          pre_round_q;

  // Six scalar A8 columns are sufficient for a five-column active window plus
  // one replacement slot.  Data bits intentionally have no reset.
  logic signed [7:0] column_mem [0:COLUMN_SLOTS-1][0:MAX_HIN-1];
  logic [COLUMN_SLOTS-1:0] slot_valid_q;
  logic [6:0] slot_w_tag_q [0:COLUMN_SLOTS-1];
  logic [2:0] replace_hint_q;

  logic cache_key_valid_q;
  logic [15:0] cache_job_id_q;
  logic [6:0]  cache_op_tag_q;
  logic [6:0]  cache_desc_index_q;
  logic        cache_src_role_q;
  npu_buffer_e cache_src_sel_q;
  logic [12:0] cache_src_base_q;
  logic [5:0]  cache_hin_q;
  logic [6:0]  cache_width_q;
  logic signed [15:0] cache_pre_mult_q;
  logic [5:0]  cache_pre_shift_q;
  npu_round_e  cache_pre_round_q;

  logic [6:0] fill_w_q;
  logic [5:0] fill_h_q;
  logic [2:0] fill_slot_q;
  act24_t sample_q;

  logic rsp_valid_q;
  logic [511:0] rsp_xin_q;
  logic [63:0] rsp_padding_zero_q;
  logic [6:0] rsp_output_w_q;
  logic [5:0] rsp_output_h_q;
  logic rsp_unsupported_q;
  logic rsp_error_q;
  npu_error_event_t rsp_error_event_q;

  logic signed [7:0] quantized_sample_c;
  logic              quantized_saturated_c;
  logic [31:0]       saturation_count_q;

  logic profile_supported_c;
  logic request_legal_c;
  logic cache_key_hit_c;
  logic find_missing_c;
  logic [6:0] missing_w_c;
  logic victim_found_c;
  logic [2:0] victim_slot_c;
  logic window_missing_c;
  logic [511:0] window_xin_c;
  logic [63:0] window_padding_zero_c;

  always_comb begin : p_scalar_pre_quant
    logic signed [39:0] product40;
    wide56_t product56;
    wide56_t shifted;

    product40 = $signed(sample_q) * $signed(pre_mult_q);
    product56 = $signed({{16{product40[39]}}, product40});
    shifted = shift_round56(product56, pre_shift_q, pre_round_q);
    quantized_saturated_c = 1'b0;
    if (shifted > 56'sd127) begin
      quantized_sample_c = 8'sd127;
      quantized_saturated_c = 1'b1;
    end else if (shifted < -56'sd128) begin
      quantized_sample_c = 8'sh80;
      quantized_saturated_c = 1'b1;
    end else begin
      quantized_sample_c = shifted[7:0];
    end
  end

  function automatic logic column_required(
    input logic [6:0] tag,
    input logic [6:0] output_w,
    input logic [6:0] width
  );
    integer tap_w;
    integer input_w;
    begin
      column_required = 1'b0;
      for (tap_w = 0; tap_w < 5; tap_w = tap_w + 1) begin
        input_w = int'(output_w) + tap_w - 2;
        if ((input_w >= 0) && (input_w < int'(width)) &&
            (int'(tag) == input_w)) begin
          column_required = 1'b1;
        end
      end
    end
  endfunction

  function automatic logic [2:0] add_mod6(
    input logic [2:0] base,
    input integer unsigned offset
  );
    integer value;
    begin
      value = int'(base) + int'(offset);
      if (value >= COLUMN_SLOTS) value = value - COLUMN_SLOTS;
      return value[2:0];
    end
  endfunction

  always_comb begin : p_request_checks
    integer src_end;
    integer src_depth;

    profile_supported_c =
        (req_cmd_i.desc.opcode == OP_CONV2D) &&
        (req_cmd_i.desc.engine == ENG_CIM) &&
        (req_cmd_i.desc.cin == 6'd1) &&
        (req_cmd_i.desc.kernel_h == 3'd5) &&
        (req_cmd_i.desc.kernel_w == 3'd5) &&
        (req_cmd_i.desc.dilation_log2 == 2'd0) &&
        req_cmd_i.desc.stride_h_2 &&
        !req_cmd_i.desc.stride_w_2 &&
        (req_cmd_i.desc.pad_mode == PAD_SAME_ZERO) &&
        (req_cmd_i.desc.hin != 0) &&
        (req_cmd_i.desc.hin <= MAX_HIN) &&
        (req_cmd_i.desc.width != 0) &&
        (req_cmd_i.desc.width <= 7'd101) &&
        (req_cmd_i.desc.hout == ((req_cmd_i.desc.hin + 1'b1) >> 1));

    src_depth = int'(buffer_depth(req_cmd_i.desc.src_sel));
    src_end = int'(req_cmd_i.desc.src_base) +
              int'(req_cmd_i.desc.width) * int'(req_cmd_i.desc.hin);
    request_legal_c =
        (int'(req_output_w_i) < int'(req_cmd_i.desc.width)) &&
        (int'(req_output_h_i) < int'(req_cmd_i.desc.hout)) &&
        (req_pre_shift_i <= 6'd39) &&
        ((req_pre_round_i == ROUND_ARSHIFT) ||
         (req_pre_round_i == ROUND_TIES_AWAY)) &&
        (src_depth != 0) && (src_end <= src_depth);

    cache_key_hit_c = cache_key_valid_q &&
        (cache_job_id_q == req_cmd_i.job_id) &&
        (cache_op_tag_q == req_cmd_i.op_tag) &&
        (cache_desc_index_q == req_cmd_i.desc_index) &&
        (cache_src_role_q == req_cmd_i.src_role_is_b) &&
        (cache_src_sel_q == req_cmd_i.desc.src_sel) &&
        (cache_src_base_q == req_cmd_i.desc.src_base) &&
        (cache_hin_q == req_cmd_i.desc.hin) &&
        (cache_width_q == req_cmd_i.desc.width) &&
        (cache_pre_mult_q == req_pre_mult_i) &&
        (cache_pre_shift_q == req_pre_shift_i) &&
        (cache_pre_round_q == req_pre_round_i);
  end

  always_comb begin : p_cache_lookup
    integer tap_w;
    integer input_w;
    integer slot;
    integer offset;
    integer candidate;
    logic hit;

    find_missing_c = 1'b0;
    missing_w_c = '0;
    for (tap_w = 0; tap_w < 5; tap_w = tap_w + 1) begin
      input_w = int'(output_w_q) + tap_w - 2;
      if ((input_w >= 0) && (input_w < int'(cmd_q.desc.width))) begin
        hit = 1'b0;
        for (slot = 0; slot < COLUMN_SLOTS; slot = slot + 1) begin
          if (slot_valid_q[slot] &&
              (int'(slot_w_tag_q[slot]) == input_w)) begin
            hit = 1'b1;
          end
        end
        if (!hit && !find_missing_c) begin
          find_missing_c = 1'b1;
          missing_w_c = input_w[6:0];
        end
      end
    end

    victim_found_c = 1'b0;
    victim_slot_c = '0;
    for (offset = 0; offset < COLUMN_SLOTS; offset = offset + 1) begin
      candidate = int'(add_mod6(replace_hint_q, offset));
      if (!victim_found_c &&
          (!slot_valid_q[candidate] ||
           !column_required(slot_w_tag_q[candidate], output_w_q,
                            cmd_q.desc.width))) begin
        victim_found_c = 1'b1;
        victim_slot_c = candidate[2:0];
      end
    end
  end

  always_comb begin : p_window_build
    integer tap_h;
    integer tap_w;
    integer lane;
    integer input_h;
    integer input_w;
    integer slot;
    logic found;

    window_xin_c = '0;
    window_padding_zero_c = '0;
    window_missing_c = 1'b0;
    for (tap_h = 0; tap_h < 5; tap_h = tap_h + 1) begin
      for (tap_w = 0; tap_w < 5; tap_w = tap_w + 1) begin
        lane = tap_h * 5 + tap_w;
        input_h = (int'(output_h_q) << 1) + tap_h - 2;
        input_w = int'(output_w_q) + tap_w - 2;
        if ((input_h < 0) || (input_h >= int'(cmd_q.desc.hin)) ||
            (input_w < 0) || (input_w >= int'(cmd_q.desc.width))) begin
          window_xin_c[lane*8 +: 8] = 8'h00;
          window_padding_zero_c[lane] = 1'b1;
        end else begin
          found = 1'b0;
          for (slot = 0; slot < COLUMN_SLOTS; slot = slot + 1) begin
            if (slot_valid_q[slot] &&
                (int'(slot_w_tag_q[slot]) == input_w)) begin
              window_xin_c[lane*8 +: 8] = column_mem[slot][input_h];
              found = 1'b1;
            end
          end
          if (!found) window_missing_c = 1'b1;
        end
      end
    end
  end

  assign req_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign rsp_valid_o = rst_ni && !flush_i && rsp_valid_q;
  assign rsp_xin_o = rsp_xin_q;
  assign rsp_valid_count_o = (rsp_valid_q && !rsp_error_q &&
                              !rsp_unsupported_q) ? 7'd25 : 7'd0;
  assign rsp_padding_zero_o = rsp_padding_zero_q;
  assign rsp_output_w_o = rsp_output_w_q;
  assign rsp_output_h_o = rsp_output_h_q;
  assign rsp_unsupported_o = rsp_unsupported_q;
  assign rsp_error_o = rsp_error_q;
  assign rsp_error_event_o = rsp_error_event_q;
  assign busy_o = (state_q != ST_IDLE) || rsp_valid_q;
  assign saturation_count_o = saturation_count_q;

  assign spad_rd_req_valid_o = rst_ni && !flush_i &&
                               (state_q == ST_SPAD_REQ);
  assign spad_rd_buffer_o = cmd_q.desc.src_sel;
  assign spad_rd_lane_valid_o = (state_q == ST_SPAD_REQ) ? 4'b0001 : 4'b0000;
  always_comb begin : p_spad_address
    integer source_row;
    spad_rd_addr_o = '0;
    source_row = int'(cmd_q.desc.src_base) +
                 int'(fill_w_q) * int'(cmd_q.desc.hin) +
                 int'(fill_h_q);
    spad_rd_addr_o[0] = source_row[12:0];
  end
  assign spad_rd_rsp_ready_o = rst_ni &&
      ((state_q == ST_SPAD_RSP) || flush_i);

  // The payload memory is reset-free.  slot_valid_q is committed only after
  // the final row of a column is successfully converted.
  always_ff @(posedge clk_i) begin : p_column_memory
    if (!flush_i && (state_q == ST_QUANTIZE)) begin
      column_mem[fill_slot_q][fill_h_q] <= quantized_sample_c;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    integer slot;
    integer src_depth;
    integer src_end;
    if (!rst_ni) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      output_w_q              <= '0;
      output_h_q              <= '0;
      pre_mult_q              <= '0;
      pre_shift_q             <= '0;
      pre_round_q             <= ROUND_ARSHIFT;
      slot_valid_q            <= '0;
      for (slot = 0; slot < COLUMN_SLOTS; slot = slot + 1) begin
        slot_w_tag_q[slot] <= '0;
      end
      replace_hint_q           <= '0;
      cache_key_valid_q        <= 1'b0;
      cache_job_id_q           <= '0;
      cache_op_tag_q           <= '0;
      cache_desc_index_q       <= '0;
      cache_src_role_q         <= 1'b0;
      cache_src_sel_q          <= BUF_ACT_SRC;
      cache_src_base_q         <= '0;
      cache_hin_q              <= '0;
      cache_width_q            <= '0;
      cache_pre_mult_q         <= '0;
      cache_pre_shift_q        <= '0;
      cache_pre_round_q        <= ROUND_ARSHIFT;
      fill_w_q                 <= '0;
      fill_h_q                 <= '0;
      fill_slot_q              <= '0;
      sample_q                 <= '0;
      saturation_count_q       <= '0;
      rsp_valid_q              <= 1'b0;
      rsp_xin_q                <= '0;
      rsp_padding_zero_q       <= '0;
      rsp_output_w_q           <= '0;
      rsp_output_h_q           <= '0;
      rsp_unsupported_q        <= 1'b0;
      rsp_error_q              <= 1'b0;
      rsp_error_event_q        <= '0;
    end else if (flush_i) begin
      state_q                 <= ST_IDLE;
      cmd_q                   <= '0;
      output_w_q              <= '0;
      output_h_q              <= '0;
      pre_mult_q              <= '0;
      pre_shift_q             <= '0;
      pre_round_q             <= ROUND_ARSHIFT;
      slot_valid_q            <= '0;
      replace_hint_q          <= '0;
      cache_key_valid_q       <= 1'b0;
      fill_w_q                <= '0;
      fill_h_q                <= '0;
      fill_slot_q             <= '0;
      sample_q                <= '0;
      saturation_count_q      <= '0;
      rsp_valid_q             <= 1'b0;
      rsp_xin_q               <= '0;
      rsp_padding_zero_q      <= '0;
      rsp_output_w_q          <= '0;
      rsp_output_h_q          <= '0;
      rsp_unsupported_q       <= 1'b0;
      rsp_error_q             <= 1'b0;
      rsp_error_event_q       <= '0;
    end else begin
      if (clear_sat_count_i) begin
        saturation_count_q <= '0;
      end

      if (rsp_valid_q && rsp_ready_i) begin
        rsp_valid_q <= 1'b0;
        state_q     <= ST_IDLE;
      end

      unique case (state_q)
        ST_IDLE: begin
          if (req_valid_i && req_ready_o) begin
            cmd_q             <= req_cmd_i;
            output_w_q        <= req_output_w_i;
            output_h_q        <= req_output_h_i;
            pre_mult_q        <= req_pre_mult_i;
            pre_shift_q       <= req_pre_shift_i;
            pre_round_q       <= req_pre_round_i;
            rsp_output_w_q    <= req_output_w_i;
            rsp_output_h_q    <= req_output_h_i;
            rsp_xin_q         <= '0;
            rsp_padding_zero_q <= '0;
            rsp_unsupported_q <= 1'b0;
            rsp_error_q       <= 1'b0;
            rsp_error_event_q <= '0;

            if (!profile_supported_c) begin
              rsp_valid_q       <= 1'b1;
              rsp_unsupported_q <= 1'b1;
              state_q           <= ST_OUT;
            end else if (!request_legal_c) begin
              src_depth = int'(buffer_depth(req_cmd_i.desc.src_sel));
              src_end = int'(req_cmd_i.desc.src_base) +
                        int'(req_cmd_i.desc.width) *
                        int'(req_cmd_i.desc.hin);
              rsp_valid_q                         <= 1'b1;
              rsp_error_q                         <= 1'b1;
              rsp_error_event_q.code              <=
                  ((src_depth == 0) || (src_end > src_depth)) ?
                  NPU_ERR_SPAD_BOUNDS : NPU_ERR_CIM;
              rsp_error_event_q.desc_index        <= req_cmd_i.desc_index;
              rsp_error_event_q.controller_state  <= CTRL_RUN;
              rsp_error_event_q.detail            <= DETAIL_BAD_REQUEST;
              rsp_error_event_q.address           <=
                  ((src_depth == 0) || (src_end > src_depth)) ?
                  $unsigned(src_end) :
                  {51'd0, req_output_h_i, req_output_w_i};
              state_q                              <= ST_OUT;
            end else begin
              if (!cache_key_hit_c) begin
                slot_valid_q          <= '0;
                replace_hint_q        <= '0;
                cache_key_valid_q     <= 1'b1;
                cache_job_id_q        <= req_cmd_i.job_id;
                cache_op_tag_q        <= req_cmd_i.op_tag;
                cache_desc_index_q    <= req_cmd_i.desc_index;
                cache_src_role_q      <= req_cmd_i.src_role_is_b;
                cache_src_sel_q       <= req_cmd_i.desc.src_sel;
                cache_src_base_q      <= req_cmd_i.desc.src_base;
                cache_hin_q           <= req_cmd_i.desc.hin;
                cache_width_q         <= req_cmd_i.desc.width;
                cache_pre_mult_q      <= req_pre_mult_i;
                cache_pre_shift_q     <= req_pre_shift_i;
                cache_pre_round_q     <= req_pre_round_i;
              end
              state_q <= ST_FIND_COLUMN;
            end
          end
        end

        ST_FIND_COLUMN: begin
          if (!find_missing_c) begin
            state_q <= ST_BUILD;
          end else if (!victim_found_c) begin
            rsp_valid_q                        <= 1'b1;
            rsp_error_q                        <= 1'b1;
            rsp_error_event_q.code             <= NPU_ERR_INTERNAL;
            rsp_error_event_q.desc_index       <= cmd_q.desc_index;
            rsp_error_event_q.controller_state <= CTRL_RUN;
            rsp_error_event_q.detail           <= DETAIL_CACHE;
            rsp_error_event_q.address          <= {57'd0, missing_w_c};
            state_q                             <= ST_OUT;
          end else begin
            slot_valid_q[victim_slot_c] <= 1'b0;
            fill_w_q                    <= missing_w_c;
            fill_h_q                    <= '0;
            fill_slot_q                 <= victim_slot_c;
            state_q                     <= ST_SPAD_REQ;
          end
        end

        ST_SPAD_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            state_q <= ST_SPAD_RSP;
          end
        end

        ST_SPAD_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                (spad_rd_rsp_lane_valid_i != 4'b0001)) begin
              rsp_valid_q                         <= 1'b1;
              rsp_error_q                         <= 1'b1;
              rsp_error_event_q.code              <=
                  spad_rd_rsp_bounds_error_i ? NPU_ERR_SPAD_BOUNDS :
                                               NPU_ERR_CIM;
              rsp_error_event_q.desc_index        <= cmd_q.desc_index;
              rsp_error_event_q.controller_state  <= CTRL_RUN;
              rsp_error_event_q.detail            <=
                  spad_rd_rsp_bounds_error_i ? DETAIL_SPAD_BOUNDS :
                                               DETAIL_SPAD_RSP;
              rsp_error_event_q.address           <=
                  {51'd0, spad_rd_addr_o[0]};
              state_q                              <= ST_OUT;
            end else begin
              sample_q <= spad_rd_rsp_data_i[0];
              state_q  <= ST_QUANTIZE;
            end
          end
        end

        ST_QUANTIZE: begin
          if (quantized_saturated_c) begin
            if (clear_sat_count_i) begin
              saturation_count_q <= 32'd1;
            end else if (saturation_count_q != 32'hffff_ffff) begin
              saturation_count_q <= saturation_count_q + 1'b1;
            end
          end
          if (fill_h_q + 1'b1 < cmd_q.desc.hin) begin
            fill_h_q <= fill_h_q + 1'b1;
            state_q  <= ST_SPAD_REQ;
          end else begin
            slot_w_tag_q[fill_slot_q] <= fill_w_q;
            slot_valid_q[fill_slot_q] <= 1'b1;
            replace_hint_q <= (fill_slot_q == COLUMN_SLOTS-1) ?
                              3'd0 : fill_slot_q + 1'b1;
            state_q <= ST_FIND_COLUMN;
          end
        end

        ST_BUILD: begin
          if (window_missing_c) begin
            rsp_valid_q                         <= 1'b1;
            rsp_error_q                         <= 1'b1;
            rsp_error_event_q.code              <= NPU_ERR_INTERNAL;
            rsp_error_event_q.desc_index        <= cmd_q.desc_index;
            rsp_error_event_q.controller_state  <= CTRL_RUN;
            rsp_error_event_q.detail            <= DETAIL_CACHE;
            rsp_error_event_q.address           <=
                {51'd0, output_h_q, output_w_q};
          end else begin
            rsp_valid_q           <= 1'b1;
            rsp_xin_q             <= window_xin_c;
            rsp_padding_zero_q    <= window_padding_zero_c;
            rsp_unsupported_q     <= 1'b0;
            rsp_error_q           <= 1'b0;
          end
          state_q <= ST_OUT;
        end

        ST_OUT: begin
          // rsp_valid_q and every payload bit remain stable until consumed.
        end

        default: begin
          rsp_valid_q                         <= 1'b1;
          rsp_error_q                         <= 1'b1;
          rsp_error_event_q.code              <= NPU_ERR_INTERNAL;
          rsp_error_event_q.desc_index        <= cmd_q.desc_index;
          rsp_error_event_q.controller_state  <= CTRL_RUN;
          rsp_error_event_q.detail            <= DETAIL_CACHE;
          rsp_error_event_q.address           <= '0;
          state_q                              <= ST_OUT;
        end
      endcase
    end
  end

endmodule
