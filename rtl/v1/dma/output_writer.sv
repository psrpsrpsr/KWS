`timescale 1ns/1ps

module output_writer (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              cfg_valid_i,
  output logic                              cfg_ready_o,
  input  logic [63:0]                       output_address_i,
  input  kws_npu_pkg::npu_buffer_e          logit_buffer_i,
  output logic                              busy_o,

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

  output logic                              dma_write_valid_o,
  input  logic                              dma_write_ready_i,
  output logic [63:0]                       dma_write_data_o,
  output logic [7:0]                        dma_write_strb_o,
  output logic                              dma_write_last_o,

  output logic                              done_valid_o,
  input  logic                              done_ready_i,
  output logic                              done_error_o,
  output logic                              error_valid_o,
  input  logic                              error_ready_i,
  output kws_npu_pkg::npu_error_event_t     error_event_o
);
  import kws_npu_pkg::*;

  localparam int unsigned OUTPUT_BEATS = OUTPUT_ELEMENTS / 2;

  localparam logic [7:0] DETAIL_BAD_BUFFER   = 8'h11;
  localparam logic [7:0] DETAIL_SPAD_BOUNDS  = 8'h12;
  localparam logic [7:0] DETAIL_LANE_MISMATCH = 8'h13;

  typedef enum logic [2:0] {
    WRITER_IDLE,
    WRITER_ISSUE_READ,
    WRITER_WAIT_READ,
    WRITER_SEND_BEAT,
    WRITER_FINISH
  } writer_state_e;

  writer_state_e state_q;
  logic [63:0] output_address_q;
  npu_buffer_e logit_buffer_q;
  logic [3:0]  class_index_q;
  logic [63:0] packed_data_q;

  logic             done_pending_q;
  logic             done_error_q;
  logic             error_pending_q;
  npu_error_event_t error_event_q;

  logic [4:0] next_class;
  logic [1:0] class_bank0;
  logic [1:0] class_bank1;
  logic [12:0] class_row0;
  logic [12:0] class_row1;
  logic [3:0] requested_lanes;
  logic [3:0][12:0] requested_rows;
  logic final_beat;

  wire cfg_fire      = cfg_valid_i && cfg_ready_o;
  wire spad_req_fire = spad_rd_req_valid_o && spad_rd_req_ready_i;
  wire spad_rsp_fire = spad_rd_rsp_valid_i && spad_rd_rsp_ready_o;
  wire dma_write_fire = dma_write_valid_o && dma_write_ready_i;

  initial begin
    if ((OUTPUT_ELEMENTS % 2) != 0) begin
      $fatal(1, "output_writer requires an even output element count");
    end
  end

  always_comb begin
    next_class = {1'b0, class_index_q} + 1'b1;
    class_bank0 = class_index_q[1:0];
    class_bank1 = next_class[1:0];
    class_row0  = class_index_q >> 2;
    class_row1  = next_class >> 2;
    requested_lanes = 4'b0;
    requested_rows  = '0;
    requested_lanes[class_bank0] = 1'b1;
    requested_lanes[class_bank1] = 1'b1;
    requested_rows[class_bank0]  = class_row0;
    requested_rows[class_bank1]  = class_row1;
  end

  assign final_beat = (class_index_q == (OUTPUT_ELEMENTS - 2));

  assign cfg_ready_o = rst_ni && !flush_i && (state_q == WRITER_IDLE) &&
                       !done_pending_q && !error_pending_q;
  assign busy_o      = rst_ni && !flush_i && ((state_q != WRITER_IDLE) ||
                                  done_pending_q || error_pending_q);

  assign spad_rd_req_valid_o  = rst_ni && !flush_i &&
                                (state_q == WRITER_ISSUE_READ);
  assign spad_rd_buffer_o     = logit_buffer_q;
  assign spad_rd_lane_valid_o = requested_lanes;
  assign spad_rd_addr_o       = requested_rows;
  assign spad_rd_rsp_ready_o  = rst_ni && !flush_i &&
                                (state_q == WRITER_WAIT_READ);

  assign dma_write_valid_o = rst_ni && !flush_i &&
                             (state_q == WRITER_SEND_BEAT);
  assign dma_write_data_o  = packed_data_q;
  assign dma_write_strb_o  = 8'hff;
  assign dma_write_last_o  = dma_write_valid_o && final_beat;

  assign done_valid_o  = rst_ni && !flush_i && done_pending_q;
  assign done_error_o  = done_error_q;
  assign error_valid_o = rst_ni && !flush_i && error_pending_q;
  assign error_event_o = error_event_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q          <= WRITER_IDLE;
      output_address_q <= 64'b0;
      logit_buffer_q   <= BUF_ACT_SRC;
      class_index_q    <= 4'b0;
      packed_data_q    <= 64'b0;
      done_pending_q   <= 1'b0;
      done_error_q     <= 1'b0;
      error_pending_q  <= 1'b0;
      error_event_q    <= '0;
    end else if (flush_i) begin
      state_q          <= WRITER_IDLE;
      output_address_q <= 64'b0;
      logit_buffer_q   <= BUF_ACT_SRC;
      class_index_q    <= 4'b0;
      packed_data_q    <= 64'b0;
      done_pending_q   <= 1'b0;
      done_error_q     <= 1'b0;
      error_pending_q  <= 1'b0;
      error_event_q    <= '0;
    end else begin
      if (done_pending_q && done_ready_i) begin
        done_pending_q <= 1'b0;
      end
      if (error_pending_q && error_ready_i) begin
        error_pending_q <= 1'b0;
      end

      unique case (state_q)
        WRITER_IDLE: begin
          if (cfg_fire) begin
            output_address_q <= output_address_i;
            logit_buffer_q   <= logit_buffer_i;
            class_index_q    <= 4'b0;
            done_error_q     <= 1'b0;
            error_event_q    <= '0;
            if ((logit_buffer_i != BUF_ACT_SRC) &&
                (logit_buffer_i != BUF_ACT_DST)) begin
              done_pending_q              <= 1'b1;
              done_error_q                <= 1'b1;
              error_pending_q             <= 1'b1;
              error_event_q.code          <= NPU_ERR_BAD_JOB_CFG;
              error_event_q.desc_index    <= 7'b0;
              error_event_q.controller_state <= CTRL_OUTPUT_DMA;
              error_event_q.detail        <= DETAIL_BAD_BUFFER;
              error_event_q.address       <= output_address_i;
              state_q                     <= WRITER_FINISH;
            end else begin
              state_q <= WRITER_ISSUE_READ;
            end
          end
        end

        WRITER_ISSUE_READ: begin
          if (spad_req_fire) begin
            state_q <= WRITER_WAIT_READ;
          end
        end

        WRITER_WAIT_READ: begin
          if (spad_rsp_fire) begin
            if (spad_rd_rsp_bounds_error_i) begin
              done_pending_q              <= 1'b1;
              done_error_q                <= 1'b1;
              error_pending_q             <= 1'b1;
              error_event_q.code          <= NPU_ERR_SPAD_BOUNDS;
              error_event_q.desc_index    <= 7'b0;
              error_event_q.controller_state <= CTRL_OUTPUT_DMA;
              error_event_q.detail        <= DETAIL_SPAD_BOUNDS;
              error_event_q.address       <= output_address_q +
                  {{58{1'b0}}, class_index_q, 2'b00};
              state_q                     <= WRITER_FINISH;
            end else if (spad_rd_rsp_lane_valid_i != requested_lanes) begin
              done_pending_q              <= 1'b1;
              done_error_q                <= 1'b1;
              error_pending_q             <= 1'b1;
              error_event_q.code          <= NPU_ERR_INTERNAL;
              error_event_q.desc_index    <= 7'b0;
              error_event_q.controller_state <= CTRL_OUTPUT_DMA;
              error_event_q.detail        <= DETAIL_LANE_MISMATCH;
              error_event_q.address       <= output_address_q +
                  {{58{1'b0}}, class_index_q, 2'b00};
              state_q                     <= WRITER_FINISH;
            end else begin
              packed_data_q[31:0] <= {
                  {8{spad_rd_rsp_data_i[class_bank0][23]}},
                  spad_rd_rsp_data_i[class_bank0]
              };
              packed_data_q[63:32] <= {
                  {8{spad_rd_rsp_data_i[class_bank1][23]}},
                  spad_rd_rsp_data_i[class_bank1]
              };
              state_q <= WRITER_SEND_BEAT;
            end
          end
        end

        WRITER_SEND_BEAT: begin
          if (dma_write_fire) begin
            if (final_beat) begin
              done_pending_q <= 1'b1;
              done_error_q   <= 1'b0;
              state_q        <= WRITER_FINISH;
            end else begin
              class_index_q <= class_index_q + 2;
              state_q       <= WRITER_ISSUE_READ;
            end
          end
        end

        WRITER_FINISH: begin
          if ((!done_pending_q || done_ready_i) &&
              (!error_pending_q || error_ready_i)) begin
            state_q <= WRITER_IDLE;
          end
        end

        default: begin
          done_pending_q              <= 1'b1;
          done_error_q                <= 1'b1;
          error_pending_q             <= 1'b1;
          error_event_q.code          <= NPU_ERR_INTERNAL;
          error_event_q.desc_index    <= 7'b0;
          error_event_q.controller_state <= CTRL_OUTPUT_DMA;
          error_event_q.detail        <= 8'hff;
          error_event_q.address       <= output_address_q;
          state_q                     <= WRITER_FINISH;
        end
      endcase
    end
  end

endmodule
