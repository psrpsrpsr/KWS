`timescale 1ns/1ps

module input_loader #(
  // External input tensors use the architectural WHC order.  The production
  // KWS image is W=101, H=40, C=1; tests that intentionally inject an
  // intermediate tensor may override these elaboration-time constants.  The
  // frontend derives its transfer size from the elaborated W/H/C product; the
  // production defaults retain the 4,040-element DMA contract.
  parameter int unsigned INPUT_WIDTH_P    = 101,
  parameter int unsigned INPUT_HEIGHT_P   = 40,
  parameter int unsigned INPUT_CHANNELS_P = 1
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              cfg_valid_i,
  output logic                              cfg_ready_o,
  input  logic [63:0]                       input_address_i,
  output logic                              busy_o,

  input  logic                              dma_read_valid_i,
  output logic                              dma_read_ready_o,
  input  logic [63:0]                       dma_read_data_i,
  input  logic                              dma_read_last_i,

  output logic                              spad_wr_valid_o,
  input  logic                              spad_wr_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_wr_buffer_o,
  output logic [3:0]                        spad_wr_lane_valid_o,
  output logic [3:0][12:0]                  spad_wr_addr_o,
  output logic [3:0][23:0]                  spad_wr_data_o,
  input  logic                              spad_wr_commit_i,
  input  logic                              spad_bounds_error_i,

  output logic                              done_valid_o,
  input  logic                              done_ready_i,
  output logic                              done_error_o,
  output logic                              error_valid_o,
  input  logic                              error_ready_i,
  output kws_npu_pkg::npu_error_event_t     error_event_o
);
  import kws_npu_pkg::*;

  // Safe constants keep deliberately illegal zero-valued parameterizations
  // compilable so that the explicit elaboration checks below can diagnose
  // them instead of triggering a tool-dependent divide-by-zero error.
  localparam int unsigned INPUT_CHANNELS_SAFE =
      (INPUT_CHANNELS_P == 0) ? 1 : INPUT_CHANNELS_P;
  localparam int unsigned CHANNEL_GROUPS =
      (INPUT_CHANNELS_SAFE + ACT_BANKS - 1) / ACT_BANKS;
  localparam int unsigned INPUT_ELEMENTS_CFG =
      INPUT_WIDTH_P * INPUT_HEIGHT_P * INPUT_CHANNELS_P;
  localparam int unsigned INPUT_BEATS = INPUT_ELEMENTS_CFG / 2;
  localparam int unsigned INPUT_BEAT_INDEX_W =
      (INPUT_BEATS <= 1) ? 1 : $clog2(INPUT_BEATS);

  localparam logic [7:0] DETAIL_SIGN_EXT_LO = 8'h01;
  localparam logic [7:0] DETAIL_SIGN_EXT_HI = 8'h02;
  localparam logic [7:0] DETAIL_STREAM_LAST = 8'h03;
  localparam logic [7:0] DETAIL_SPAD_BOUNDS = 8'h04;

  typedef enum logic [2:0] {
    LOADER_IDLE,
    LOADER_WAIT_BEAT,
    LOADER_ISSUE_WRITE,
    LOADER_WAIT_COMMIT,
    LOADER_FINISH
  } loader_state_e;

  loader_state_e state_q;
  logic [63:0] input_address_q;
  logic [INPUT_BEAT_INDEX_W-1:0] beat_index_q;

  logic [3:0]       wr_lane_valid_q;
  logic [3:0][12:0] wr_addr_q;
  logic [3:0][23:0] wr_data_q;
  logic             second_write_pending_q;
  logic             current_write_high_q;
  logic [1:0]       second_bank_q;
  logic [12:0]      second_addr_q;
  logic [23:0]      second_data_q;

  logic             done_pending_q;
  logic             done_error_q;
  logic             error_pending_q;
  npu_error_event_t error_event_q;

  logic [1:0]       map_bank0;
  logic [1:0]       map_bank1;
  logic [12:0]      map_row0;
  logic [12:0]      map_row1;
  logic [3:0]       map_lane_valid;
  logic [3:0][12:0] map_addr;
  logic [3:0][23:0] map_data;
  logic             map_collision;
  logic             low_sign_valid;
  logic             high_sign_valid;
  logic             expected_last;

  int unsigned      map_element0_c;
  int unsigned      map_element1_c;
  int unsigned      map_channel0_c;
  int unsigned      map_channel1_c;
  int unsigned      map_spatial0_c;
  int unsigned      map_spatial1_c;

  wire cfg_fire      = cfg_valid_i && cfg_ready_o;
  wire dma_read_fire = dma_read_valid_i && dma_read_ready_o;
  wire spad_wr_fire  = spad_wr_valid_o && spad_wr_ready_i;

  initial begin
    if ((INPUT_WIDTH_P == 0) || (INPUT_HEIGHT_P == 0) ||
        (INPUT_CHANNELS_P == 0)) begin
      $fatal(1, "input_loader requires nonzero W/H/C parameters");
    end
    if (CHANNEL_GROUPS * INPUT_WIDTH_P * INPUT_HEIGHT_P > ACT_BANK_DEPTH) begin
      $fatal(1, "input_loader tensor exceeds one activation-SPAD bank");
    end
    if ((INPUT_ELEMENTS_CFG % 2) != 0) begin
      $fatal(1, "input_loader requires an even input element count");
    end
  end

  always_comb begin
    // Convert the two flat WHC element indices in this AXI beat into the
    // bank-striped SPAD layout:
    //   bank = c mod 4
    //   row  = (w*H + h)*ceil(C/4) + floor(c/4)
    // Divisors are elaboration constants, so synthesis can specialize this
    // mapping for either the production C=1 input or a test-only C=40 image.
    map_element0_c = int'(beat_index_q) * 2;
    map_element1_c = map_element0_c + 1;
    map_channel0_c = map_element0_c % INPUT_CHANNELS_SAFE;
    map_channel1_c = map_element1_c % INPUT_CHANNELS_SAFE;
    map_spatial0_c = map_element0_c / INPUT_CHANNELS_SAFE;
    map_spatial1_c = map_element1_c / INPUT_CHANNELS_SAFE;

    map_bank0     = map_channel0_c[1:0];
    map_bank1     = map_channel1_c[1:0];
    map_row0      = map_spatial0_c * CHANNEL_GROUPS +
                    (map_channel0_c / ACT_BANKS);
    map_row1      = map_spatial1_c * CHANNEL_GROUPS +
                    (map_channel1_c / ACT_BANKS);
    map_collision = (map_bank0 == map_bank1);

    map_lane_valid = 4'b0;
    map_addr        = '0;
    map_data        = '0;
    map_lane_valid[map_bank0] = 1'b1;
    map_addr[map_bank0]       = map_row0;
    map_data[map_bank0]       = dma_read_data_i[23:0];
    if (!map_collision) begin
      map_lane_valid[map_bank1] = 1'b1;
      map_addr[map_bank1]       = map_row1;
      map_data[map_bank1]       = dma_read_data_i[55:32];
    end
  end

  assign low_sign_valid  =
      (dma_read_data_i[31:24] == {8{dma_read_data_i[23]}});
  assign high_sign_valid =
      (dma_read_data_i[63:56] == {8{dma_read_data_i[55]}});
  assign expected_last = (beat_index_q == (INPUT_BEATS - 1));

  assign cfg_ready_o = rst_ni && !flush_i && (state_q == LOADER_IDLE) &&
                       !done_pending_q && !error_pending_q;
  assign busy_o      = rst_ni && !flush_i && ((state_q != LOADER_IDLE) ||
                                  done_pending_q || error_pending_q);

  assign dma_read_ready_o = rst_ni && !flush_i &&
                            (state_q == LOADER_WAIT_BEAT);

  assign spad_wr_valid_o      = rst_ni && !flush_i &&
                                (state_q == LOADER_ISSUE_WRITE);
  assign spad_wr_buffer_o     = BUF_ACT_SRC;
  assign spad_wr_lane_valid_o = wr_lane_valid_q;
  assign spad_wr_addr_o       = wr_addr_q;
  assign spad_wr_data_o       = wr_data_q;

  assign done_valid_o  = rst_ni && !flush_i && done_pending_q;
  assign done_error_o  = done_error_q;
  assign error_valid_o = rst_ni && !flush_i && error_pending_q;
  assign error_event_o = error_event_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                  <= LOADER_IDLE;
      input_address_q          <= 64'b0;
      beat_index_q             <= '0;
      wr_lane_valid_q          <= 4'b0;
      wr_addr_q                <= '0;
      wr_data_q                <= '0;
      second_write_pending_q   <= 1'b0;
      current_write_high_q     <= 1'b0;
      second_bank_q            <= 2'b0;
      second_addr_q            <= 13'b0;
      second_data_q            <= 24'b0;
      done_pending_q           <= 1'b0;
      done_error_q             <= 1'b0;
      error_pending_q          <= 1'b0;
      error_event_q            <= '0;
    end else if (flush_i) begin
      state_q                  <= LOADER_IDLE;
      input_address_q          <= 64'b0;
      beat_index_q             <= '0;
      wr_lane_valid_q          <= 4'b0;
      wr_addr_q                <= '0;
      wr_data_q                <= '0;
      second_write_pending_q   <= 1'b0;
      current_write_high_q     <= 1'b0;
      second_bank_q            <= 2'b0;
      second_addr_q            <= 13'b0;
      second_data_q            <= 24'b0;
      done_pending_q           <= 1'b0;
      done_error_q             <= 1'b0;
      error_pending_q          <= 1'b0;
      error_event_q            <= '0;
    end else begin
      if (done_pending_q && done_ready_i) begin
        done_pending_q <= 1'b0;
      end
      if (error_pending_q && error_ready_i) begin
        error_pending_q <= 1'b0;
      end

      unique case (state_q)
        LOADER_IDLE: begin
          if (cfg_fire) begin
            input_address_q        <= input_address_i;
            beat_index_q           <= '0;
            second_write_pending_q <= 1'b0;
            current_write_high_q   <= 1'b0;
            done_error_q           <= 1'b0;
            error_event_q          <= '0;
            state_q                <= LOADER_WAIT_BEAT;
          end
        end

        LOADER_WAIT_BEAT: begin
          if (dma_read_fire) begin
            if (!low_sign_valid || !high_sign_valid) begin
              done_pending_q              <= 1'b1;
              done_error_q                <= 1'b1;
              error_pending_q             <= 1'b1;
              error_event_q.code          <= NPU_ERR_BAD_JOB_CFG;
              error_event_q.desc_index    <= 7'b0;
              error_event_q.controller_state <= CTRL_INPUT_DMA;
              error_event_q.detail        <= !low_sign_valid ?
                                              DETAIL_SIGN_EXT_LO :
                                              DETAIL_SIGN_EXT_HI;
              error_event_q.address       <= input_address_q +
                  ({{(64-INPUT_BEAT_INDEX_W){1'b0}}, beat_index_q} << 3) +
                  (low_sign_valid ? 64'd4 : 64'd0);
              state_q                     <= LOADER_FINISH;
            end else if (dma_read_last_i != expected_last) begin
              done_pending_q              <= 1'b1;
              done_error_q                <= 1'b1;
              error_pending_q             <= 1'b1;
              error_event_q.code          <= NPU_ERR_AXI_PROTOCOL;
              error_event_q.desc_index    <= 7'b0;
              error_event_q.controller_state <= CTRL_INPUT_DMA;
              error_event_q.detail        <= DETAIL_STREAM_LAST;
              error_event_q.address       <= input_address_q +
                  ({{(64-INPUT_BEAT_INDEX_W){1'b0}}, beat_index_q} << 3);
              state_q                     <= LOADER_FINISH;
            end else begin
              wr_lane_valid_q <= map_lane_valid;
              wr_addr_q       <= map_addr;
              wr_data_q       <= map_data;
              second_write_pending_q <= map_collision;
              current_write_high_q <= 1'b0;
              second_bank_q   <= map_bank1;
              second_addr_q   <= map_row1;
              second_data_q   <= dma_read_data_i[55:32];
              state_q         <= LOADER_ISSUE_WRITE;
            end
          end
        end

        LOADER_ISSUE_WRITE: begin
          if (spad_wr_fire) begin
            state_q <= LOADER_WAIT_COMMIT;
          end
        end

        LOADER_WAIT_COMMIT: begin
          if (spad_bounds_error_i) begin
            done_pending_q              <= 1'b1;
            done_error_q                <= 1'b1;
            error_pending_q             <= 1'b1;
            error_event_q.code          <= NPU_ERR_SPAD_BOUNDS;
            error_event_q.desc_index    <= 7'b0;
            error_event_q.controller_state <= CTRL_INPUT_DMA;
            error_event_q.detail        <= DETAIL_SPAD_BOUNDS;
            error_event_q.address       <= input_address_q +
                ({{(64-INPUT_BEAT_INDEX_W){1'b0}}, beat_index_q} << 3) +
                (current_write_high_q ? 64'd4 : 64'd0);
            state_q                     <= LOADER_FINISH;
          end else if (spad_wr_commit_i) begin
            if (second_write_pending_q) begin
              wr_lane_valid_q <= 4'b0001 << second_bank_q;
              // Replication avoids an overlapping whole-array/selected-lane
              // assignment; lane_valid selects the sole architectural write.
              wr_addr_q       <= {4{second_addr_q}};
              wr_data_q       <= {4{second_data_q}};
              second_write_pending_q   <= 1'b0;
              current_write_high_q     <= 1'b1;
              state_q                  <= LOADER_ISSUE_WRITE;
            end else if (expected_last) begin
              done_pending_q <= 1'b1;
              done_error_q   <= 1'b0;
              state_q        <= LOADER_FINISH;
            end else begin
              beat_index_q <= beat_index_q + 1'b1;
              state_q <= LOADER_WAIT_BEAT;
            end
          end
        end

        LOADER_FINISH: begin
          if ((!done_pending_q || done_ready_i) &&
              (!error_pending_q || error_ready_i)) begin
            state_q <= LOADER_IDLE;
          end
        end

        default: begin
          done_pending_q              <= 1'b1;
          done_error_q                <= 1'b1;
          error_pending_q             <= 1'b1;
          error_event_q.code          <= NPU_ERR_INTERNAL;
          error_event_q.desc_index    <= 7'b0;
          error_event_q.controller_state <= CTRL_INPUT_DMA;
          error_event_q.detail        <= 8'hff;
          error_event_q.address       <= input_address_q;
          state_q                     <= LOADER_FINISH;
        end
      endcase
    end
  end

endmodule
