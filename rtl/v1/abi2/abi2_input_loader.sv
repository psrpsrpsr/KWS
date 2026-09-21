`timescale 1ns/1ps

// Fixed-profile KWS input stream to packed-A8 SPAD loader.
//
// The external DMA supplies one framed 64-bit byte stream.  Accepted bytes are
// in normative WHC order and are assembled into atomic C4 SPAD writes.  The
// production profile is exactly W101/H40/C1 = 4,040 signed A8 samples.  Once a
// malformed frame or SPAD fault is observed, all side effects stop and the
// remainder of that frame is drained through LAST before error completion.
module abi2_input_loader (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  // Synchronous common-domain cancellation. Unlike soft flush_i, no LAST is
  // awaited: the stream source and SPAD transaction state are cancelled too.
  input  logic                                      hard_flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_job_id_t            cmd_job_id_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        cmd_op_tag_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        cmd_descriptor_index_i,
  input  logic                                      cmd_src_role_is_b_i,
  input  kws_npu_abi2_pkg::abi2_buffer_e            cmd_target_sel_i,
  input  abi2_runtime_pkg::abi2_spad_addr_t         cmd_base_i,
  input  abi2_runtime_pkg::abi2_width_t             cmd_width_i,
  input  abi2_runtime_pkg::abi2_height_t            cmd_height_i,
  input  abi2_runtime_pkg::abi2_channel_t           cmd_channels_i,

  input  logic                                      stream_valid_i,
  output logic                                      stream_ready_o,
  input  logic [63:0]                               stream_data_i,
  input  logic [7:0]                                stream_keep_i,
  input  logic                                      stream_last_i,

  output logic                                      spad_src_role_is_b_o,
  output logic                                      spad_wr_valid_o,
  input  logic                                      spad_wr_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_wr_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_wr_lane_valid_o,
  output abi2_runtime_pkg::abi2_spad_addr_t
             [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] spad_wr_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_wr_data_o,
  input  logic                                      spad_wr_commit_i,
  input  logic                                      spad_wr_bounds_error_i,

  output logic                                      done_valid_o,
  input  logic                                      done_ready_i,
  output abi2_runtime_pkg::abi2_engine_completion_t done_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned STREAM_BYTES = $bits(stream_keep_i);
  localparam int unsigned KWS_INPUT_CHANNELS = DESC_CIN_MIN;
  localparam int unsigned KWS_INPUT_WIDTH = DESC_WIDTH_MAX;
  localparam int unsigned KWS_INPUT_HEIGHT =
      INPUT_ELEMENTS / (KWS_INPUT_WIDTH * KWS_INPUT_CHANNELS);

  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_BAD_PROFILE = 8'h01;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_BAD_KEEP    = 8'h02;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_EARLY_LAST = 8'h03;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_LATE_LAST  = 8'h04;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_SPAD_BOUNDS = 8'h05;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_SPAD_PROTOCOL = 8'h06;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_INTERNAL = 8'h07;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_WAIT_BEAT,
    ST_CONSUME,
    ST_WRITE_REQ,
    ST_WRITE_WAIT,
    ST_DRAIN,
    ST_DONE
  } state_e;

  state_e                  state_q;
  abi2_job_id_t            job_id_q;
  abi2_desc_index_t        op_tag_q;
  abi2_desc_index_t        descriptor_index_q;
  logic                    src_role_is_b_q;
  abi2_buffer_e            target_sel_q;
  abi2_spad_addr_t         base_q;
  abi2_width_t             width_q;
  abi2_height_t            height_q;
  abi2_channel_t           channels_q;

  logic [63:0]             beat_data_q;
  logic                    beat_last_q;
  logic [$clog2(STREAM_BYTES)-1:0] byte_index_q;
  abi2_output_count_t      received_count_q;
  abi2_output_count_t      committed_count_q;
  abi2_width_t             w_q;
  abi2_height_t            h_q;
  abi2_channel_t           channel_q;

  logic [SPAD_BANK_COUNT-1:0]      assembly_lane_valid_q;
  logic [SPAD_BANK_COUNT-1:0][7:0] assembly_data_q;
  logic [SPAD_BANK_COUNT-1:0]      pending_lane_valid_q;
  logic [SPAD_BANK_COUNT-1:0][7:0] pending_data_q;
  abi2_spad_addr_t                  pending_addr_q;
  logic                             pending_beat_done_q;
  logic                             pending_frame_done_q;

  abi2_runtime_error_class_e error_class_q;
  logic [ABI2_ERROR_DETAIL_WIDTH-1:0] error_detail_q;
  logic drain_report_q;

  logic [3:0]  beat_byte_count_c;
  logic [ABI2_OUTPUT_COUNT_WIDTH:0] received_after_c;
  logic        keep_contiguous_c;
  logic [8:0]  keep_extended_c;
  logic [2:0]  current_lane_c;
  logic [7:0]  current_byte_c;
  logic [ABI2_WHC_C4_ENTRY_WIDTH-1:0] current_entry_c;
  logic        current_entry_valid_c;
  logic        current_group_done_c;
  logic        current_beat_done_c;
  logic [SPAD_BANK_COUNT-1:0]      assembly_lane_valid_next_c;
  logic [SPAD_BANK_COUNT-1:0][7:0] assembly_data_next_c;
  logic [31:0] cmd_positions_c;
  logic [31:0] cmd_groups_c;
  logic [31:0] cmd_end_c;
  logic        cmd_profile_valid_c;
  logic        cmd_bounds_valid_c;

  function automatic logic [3:0] popcount8(input logic [7:0] value);
    logic [3:0] result;
    begin
      result = '0;
      for (int unsigned bit_index = 0; bit_index < STREAM_BYTES;
           bit_index = bit_index + 1)
        result = result + value[bit_index];
      popcount8 = result;
    end
  endfunction

  function automatic logic [2:0] popcount_lanes(
    input logic [SPAD_BANK_COUNT-1:0] value
  );
    logic [2:0] result;
    begin
      result = '0;
      for (int unsigned lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
        result = result + value[lane];
      popcount_lanes = result;
    end
  endfunction

  always_comb begin
    beat_byte_count_c = popcount8(stream_keep_i);
    keep_extended_c = {1'b0, stream_keep_i};
    keep_contiguous_c = (stream_keep_i != 0) &&
                        ((keep_extended_c & (keep_extended_c + 1'b1)) == 0);
    received_after_c = {1'b0, received_count_q} + beat_byte_count_c;

    cmd_positions_c = int'(cmd_width_i) * int'(cmd_height_i);
    cmd_groups_c = (int'(cmd_channels_i) + SPAD_BANK_COUNT - 1) /
                   SPAD_BANK_COUNT;
    cmd_end_c = int'(cmd_base_i) + cmd_positions_c * cmd_groups_c;
    cmd_profile_valid_c =
        (cmd_target_sel_i == ABI2_BUFFER_ACT_SRC) &&
        (int'(cmd_width_i) == KWS_INPUT_WIDTH) &&
        (int'(cmd_height_i) == KWS_INPUT_HEIGHT) &&
        (int'(cmd_channels_i) == KWS_INPUT_CHANNELS) &&
        ((KWS_INPUT_WIDTH * KWS_INPUT_HEIGHT * KWS_INPUT_CHANNELS) ==
         INPUT_ELEMENTS);
    cmd_bounds_valid_c = cmd_end_c <= ACTIVATION_ENTRIES_PER_BANK;

    current_lane_c = int'(channel_q) % SPAD_BANK_COUNT;
    current_byte_c = beat_data_q[(int'(byte_index_q) * 8) +: 8];
    current_entry_c = abi2_whc_c4_entry(
        base_q, w_q, h_q, height_q, channels_q, channel_q);
    current_entry_valid_c =
        (current_entry_c < ACTIVATION_ENTRIES_PER_BANK) &&
        ((current_entry_c >> ABI2_SPAD_ADDR_WIDTH) == 0);
    current_group_done_c =
        (current_lane_c == (SPAD_BANK_COUNT - 1)) ||
        ((int'(channel_q) + 1) == int'(channels_q));
    current_beat_done_c = byte_index_q == (STREAM_BYTES - 1);

    assembly_lane_valid_next_c = assembly_lane_valid_q;
    assembly_data_next_c = assembly_data_q;
    assembly_lane_valid_next_c[current_lane_c] = 1'b1;
    assembly_data_next_c[current_lane_c] = current_byte_c;

    cmd_ready_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_IDLE);
    stream_ready_o = rst_ni && !flush_i && !hard_flush_i &&
                     ((state_q == ST_WAIT_BEAT) || (state_q == ST_DRAIN));
    spad_src_role_is_b_o = src_role_is_b_q;
    spad_wr_valid_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_WRITE_REQ);
    spad_wr_buffer_o = target_sel_q;
    spad_wr_lane_valid_o = pending_lane_valid_q;
    spad_wr_data_o = pending_data_q;
    for (int unsigned lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      spad_wr_addr_o[lane] = pending_addr_q;

    done_valid_o = rst_ni && !flush_i && !hard_flush_i && (state_q == ST_DONE);
    done_o = '0;
    done_o.job_id = job_id_q;
    done_o.op_tag = op_tag_q;
    done_o.descriptor_index = descriptor_index_q;
    done_o.error_class = error_class_q;
    done_o.error_detail = error_detail_q;
    done_o.produced_count = committed_count_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q               <= ST_IDLE;
      job_id_q              <= '0;
      op_tag_q              <= '0;
      descriptor_index_q    <= '0;
      src_role_is_b_q       <= 1'b0;
      target_sel_q          <= ABI2_BUFFER_ACT_SRC;
      base_q                <= '0;
      width_q               <= '0;
      height_q              <= '0;
      channels_q            <= '0;
      beat_data_q           <= '0;
      beat_last_q           <= 1'b0;
      byte_index_q          <= '0;
      received_count_q      <= '0;
      committed_count_q     <= '0;
      w_q                   <= '0;
      h_q                   <= '0;
      channel_q             <= '0;
      assembly_lane_valid_q <= '0;
      assembly_data_q       <= '0;
      pending_lane_valid_q  <= '0;
      pending_data_q        <= '0;
      pending_addr_q        <= '0;
      pending_beat_done_q   <= 1'b0;
      pending_frame_done_q  <= 1'b0;
      error_class_q         <= ABI2_RUNTIME_ERROR_NONE;
      error_detail_q        <= '0;
      drain_report_q        <= 1'b0;
    end else if (flush_i || hard_flush_i) begin
      // A soft flush preserves stream ownership and drains to LAST. Common
      // hard flush cancels both ends; waiting for that cancelled LAST would
      // strand the loader in ST_DRAIN and keep the whole core busy forever.
      if (hard_flush_i || (state_q == ST_IDLE) || (state_q == ST_DONE) ||
          (((state_q == ST_CONSUME) || (state_q == ST_WRITE_REQ) ||
            (state_q == ST_WRITE_WAIT)) && beat_last_q))
        state_q <= ST_IDLE;
      else
        state_q <= ST_DRAIN;
      beat_data_q           <= '0;
      beat_last_q           <= 1'b0;
      byte_index_q          <= '0;
      assembly_lane_valid_q <= '0;
      assembly_data_q       <= '0;
      pending_lane_valid_q  <= '0;
      pending_data_q        <= '0;
      pending_addr_q        <= '0;
      pending_beat_done_q   <= 1'b0;
      pending_frame_done_q  <= 1'b0;
      error_class_q         <= ABI2_RUNTIME_ERROR_NONE;
      error_detail_q        <= '0;
      drain_report_q        <= 1'b0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            job_id_q              <= cmd_job_id_i;
            op_tag_q              <= cmd_op_tag_i;
            descriptor_index_q    <= cmd_descriptor_index_i;
            src_role_is_b_q       <= cmd_src_role_is_b_i;
            target_sel_q          <= cmd_target_sel_i;
            base_q                <= cmd_base_i;
            width_q               <= cmd_width_i;
            height_q              <= cmd_height_i;
            channels_q            <= cmd_channels_i;
            beat_data_q           <= '0;
            beat_last_q           <= 1'b0;
            byte_index_q          <= '0;
            received_count_q      <= '0;
            committed_count_q     <= '0;
            w_q                   <= '0;
            h_q                   <= '0;
            channel_q             <= '0;
            assembly_lane_valid_q <= '0;
            assembly_data_q       <= '0;
            pending_lane_valid_q  <= '0;
            pending_data_q        <= '0;
            pending_addr_q        <= '0;
            pending_beat_done_q   <= 1'b0;
            pending_frame_done_q  <= 1'b0;
            error_class_q         <= ABI2_RUNTIME_ERROR_NONE;
            error_detail_q        <= '0;
            drain_report_q        <= 1'b0;
            if (!cmd_profile_valid_c) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_BAD_JOB;
              error_detail_q <= DETAIL_BAD_PROFILE;
              state_q        <= ST_DONE;
            end else if (!cmd_bounds_valid_c) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
              error_detail_q <= DETAIL_SPAD_BOUNDS;
              state_q        <= ST_DONE;
            end else begin
              state_q <= ST_WAIT_BEAT;
            end
          end
        end

        ST_WAIT_BEAT: begin
          if (stream_valid_i && stream_ready_o) begin
            if (!keep_contiguous_c ||
                (!stream_last_i && (stream_keep_i != {STREAM_BYTES{1'b1}}))) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_PROTOCOL;
              error_detail_q <= DETAIL_BAD_KEEP;
              drain_report_q <= !stream_last_i;
              state_q        <= stream_last_i ? ST_DONE : ST_DRAIN;
            end else if (received_after_c > INPUT_ELEMENTS) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_PROTOCOL;
              error_detail_q <= DETAIL_LATE_LAST;
              drain_report_q <= !stream_last_i;
              state_q        <= stream_last_i ? ST_DONE : ST_DRAIN;
            end else if (stream_last_i &&
                         (received_after_c != INPUT_ELEMENTS)) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_PROTOCOL;
              error_detail_q <= DETAIL_EARLY_LAST;
              drain_report_q <= 1'b0;
              state_q        <= ST_DONE;
            end else if (!stream_last_i &&
                         (received_after_c >= INPUT_ELEMENTS)) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_PROTOCOL;
              error_detail_q <= DETAIL_LATE_LAST;
              drain_report_q <= 1'b1;
              state_q        <= ST_DRAIN;
            end else begin
              beat_data_q      <= stream_data_i;
              beat_last_q      <= stream_last_i;
              byte_index_q     <= '0;
              received_count_q <= received_after_c[ABI2_OUTPUT_COUNT_WIDTH-1:0];
              state_q          <= ST_CONSUME;
            end
          end
        end

        ST_CONSUME: begin
          if (!current_entry_valid_c) begin
            error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
            error_detail_q <= DETAIL_SPAD_BOUNDS;
            drain_report_q <= !beat_last_q;
            state_q        <= beat_last_q ? ST_DONE : ST_DRAIN;
          end else begin
            // Advance the WHC coordinate exactly once for this consumed byte.
            if ((int'(channel_q) + 1) < int'(channels_q)) begin
              channel_q <= channel_q + 1'b1;
            end else begin
              channel_q <= '0;
              if ((int'(h_q) + 1) < int'(height_q)) begin
                h_q <= h_q + 1'b1;
              end else begin
                h_q <= '0;
                w_q <= w_q + 1'b1;
              end
            end

            if (current_group_done_c) begin
              pending_lane_valid_q <= assembly_lane_valid_next_c;
              pending_data_q       <= assembly_data_next_c;
              pending_addr_q       <=
                  current_entry_c[ABI2_SPAD_ADDR_WIDTH-1:0];
              pending_beat_done_q  <= current_beat_done_c;
              pending_frame_done_q <= current_beat_done_c && beat_last_q;
              assembly_lane_valid_q <= '0;
              assembly_data_q       <= '0;
              byte_index_q <= current_beat_done_c ? '0 : byte_index_q + 1'b1;
              state_q <= ST_WRITE_REQ;
            end else begin
              assembly_lane_valid_q <= assembly_lane_valid_next_c;
              assembly_data_q       <= assembly_data_next_c;
              if (current_beat_done_c) begin
                byte_index_q <= '0;
                if (beat_last_q) begin
                  error_class_q  <= ABI2_RUNTIME_ERROR_INTERNAL;
                  error_detail_q <= DETAIL_INTERNAL;
                  state_q        <= ST_DONE;
                end else begin
                  state_q <= ST_WAIT_BEAT;
                end
              end else begin
                byte_index_q <= byte_index_q + 1'b1;
              end
            end
          end
        end

        ST_WRITE_REQ: begin
          if (spad_wr_valid_o && spad_wr_ready_i)
            state_q <= ST_WRITE_WAIT;
        end

        ST_WRITE_WAIT: begin
          if (spad_wr_bounds_error_i) begin
            error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
            error_detail_q <= DETAIL_SPAD_BOUNDS;
            drain_report_q <= !beat_last_q;
            state_q        <= beat_last_q ? ST_DONE : ST_DRAIN;
          end else if (spad_wr_commit_i) begin
            committed_count_q <= committed_count_q +
                                 popcount_lanes(pending_lane_valid_q);
            if (pending_frame_done_q) begin
              state_q <= ST_DONE;
            end else if (pending_beat_done_q) begin
              state_q <= ST_WAIT_BEAT;
            end else begin
              state_q <= ST_CONSUME;
            end
          end
        end

        ST_DRAIN: begin
          if (stream_valid_i && stream_ready_o && stream_last_i) begin
            if (drain_report_q)
              state_q <= ST_DONE;
            else
              state_q <= ST_IDLE;
          end
        end

        ST_DONE: begin
          if (done_valid_o && done_ready_i) begin
            error_class_q  <= ABI2_RUNTIME_ERROR_NONE;
            error_detail_q <= '0;
            state_q        <= ST_IDLE;
          end
        end

        default: begin
          error_class_q  <= ABI2_RUNTIME_ERROR_INTERNAL;
          error_detail_q <= DETAIL_INTERNAL;
          state_q        <= ST_DONE;
        end
      endcase
    end
  end

endmodule
