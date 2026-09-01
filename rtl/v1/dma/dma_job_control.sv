`timescale 1ns/1ps

// Couples the AXI DMA transaction with its SPAD-side frontend transaction.
// A sequencer-visible INPUT response is delayed until the final loader SPAD
// commit; an OUTPUT response is delayed until both writer completion and the
// final AXI B response.  Frontend configuration is always accepted before the
// AXI command is launched.
module dma_job_control (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              abort_i,

  input  logic                              job_cmd_valid_i,
  output logic                              job_cmd_ready_o,
  input  kws_npu_pkg::npu_dma_cmd_t         job_cmd_i,
  output logic                              job_rsp_valid_o,
  input  logic                              job_rsp_ready_i,
  output kws_npu_pkg::npu_dma_rsp_t         job_rsp_o,

  output logic                              dma_cmd_valid_o,
  input  logic                              dma_cmd_ready_i,
  output kws_npu_pkg::npu_dma_cmd_t         dma_cmd_o,
  input  logic                              dma_rsp_valid_i,
  output logic                              dma_rsp_ready_o,
  input  kws_npu_pkg::npu_dma_rsp_t         dma_rsp_i,

  output logic                              input_cfg_valid_o,
  input  logic                              input_cfg_ready_i,
  output logic [63:0]                       input_address_o,
  input  logic                              input_done_valid_i,
  output logic                              input_done_ready_o,
  input  logic                              input_done_error_i,

  output logic                              output_cfg_valid_o,
  input  logic                              output_cfg_ready_i,
  output logic [63:0]                       output_address_o,
  output kws_npu_pkg::npu_buffer_e          output_buffer_o,
  input  logic                              output_done_valid_i,
  output logic                              output_done_ready_o,
  input  logic                              output_done_error_i,

  output logic                              busy_o
);
  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_FRONTEND_ERROR = 8'he5;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_CONFIGURE,
    ST_ISSUE_DMA,
    ST_WAIT_BOTH,
    ST_RETURN
  } state_e;

  state_e       state_q;
  npu_dma_cmd_t cmd_q;
  npu_dma_rsp_t rsp_q;
  npu_dma_rsp_t dma_rsp_q;
  logic         dma_rsp_seen_q;
  logic         frontend_done_seen_q;
  logic         frontend_error_q;

  logic selected_cfg_ready;
  logic selected_done_valid;
  logic selected_done_error;
  logic selected_done_fire;
  logic dma_rsp_fire;

  always_comb begin
    selected_cfg_ready  = (cmd_q.kind == DMA_JOB_INPUT) ?
                          input_cfg_ready_i : output_cfg_ready_i;
    selected_done_valid = (cmd_q.kind == DMA_JOB_INPUT) ?
                          input_done_valid_i : output_done_valid_i;
    selected_done_error = (cmd_q.kind == DMA_JOB_INPUT) ?
                          input_done_error_i : output_done_error_i;

    job_cmd_ready_o = rst_ni && !flush_i && !abort_i &&
                      (state_q == ST_IDLE);
    job_rsp_valid_o = rst_ni && !flush_i && (state_q == ST_RETURN);
    job_rsp_o       = rsp_q;

    input_cfg_valid_o  = rst_ni && !flush_i && !abort_i &&
                         (state_q == ST_CONFIGURE) &&
                         (cmd_q.kind == DMA_JOB_INPUT);
    output_cfg_valid_o = rst_ni && !flush_i && !abort_i &&
                         (state_q == ST_CONFIGURE) &&
                         (cmd_q.kind == DMA_JOB_OUTPUT);
    input_address_o    = cmd_q.address;
    output_address_o   = cmd_q.address;
    // The classifier descriptor ends with barrier+swap, so its architectural
    // output is always the current logical ACT_SRC regardless of physical A/B.
    output_buffer_o    = BUF_ACT_SRC;

    dma_cmd_valid_o = rst_ni && !flush_i && !abort_i &&
                      (state_q == ST_ISSUE_DMA) &&
                      !(selected_done_valid && selected_done_error);
    dma_cmd_o       = cmd_q;
    dma_rsp_ready_o = rst_ni && !flush_i && (state_q == ST_WAIT_BOTH) &&
                      !dma_rsp_seen_q;

    input_done_ready_o  = 1'b0;
    output_done_ready_o = 1'b0;
    if (rst_ni && !flush_i &&
        ((state_q == ST_ISSUE_DMA) || (state_q == ST_WAIT_BOTH)) &&
        !frontend_done_seen_q) begin
      if (cmd_q.kind == DMA_JOB_INPUT) begin
        input_done_ready_o = 1'b1;
      end else begin
        output_done_ready_o = 1'b1;
      end
    end

    selected_done_fire = selected_done_valid &&
                         ((cmd_q.kind == DMA_JOB_INPUT) ?
                          input_done_ready_o : output_done_ready_o);
    dma_rsp_fire = dma_rsp_valid_i && dma_rsp_ready_o;
    busy_o = state_q != ST_IDLE;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic have_dma_rsp;
    logic have_frontend_done;
    logic frontend_failed;
    npu_dma_rsp_t selected_dma_rsp;
    if (!rst_ni) begin
      state_q               <= ST_IDLE;
      cmd_q                 <= '0;
      rsp_q                 <= '0;
      dma_rsp_q             <= '0;
      dma_rsp_seen_q        <= 1'b0;
      frontend_done_seen_q  <= 1'b0;
      frontend_error_q      <= 1'b0;
    end else if (flush_i) begin
      state_q               <= ST_IDLE;
      dma_rsp_seen_q        <= 1'b0;
      frontend_done_seen_q  <= 1'b0;
      frontend_error_q      <= 1'b0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (job_cmd_valid_i && job_cmd_ready_o) begin
            cmd_q                <= job_cmd_i;
            dma_rsp_seen_q       <= 1'b0;
            frontend_done_seen_q <= 1'b0;
            frontend_error_q     <= 1'b0;
            state_q              <= ST_CONFIGURE;
          end
        end

        ST_CONFIGURE: begin
          if (abort_i) begin
            rsp_q.job_id        <= cmd_q.job_id;
            rsp_q.kind          <= cmd_q.kind;
            rsp_q.status        <= NPU_ERR_ABORTED;
            rsp_q.detail        <= 8'b0;
            rsp_q.error_address <= cmd_q.address;
            state_q             <= ST_RETURN;
          end else if (((cmd_q.kind == DMA_JOB_INPUT) && input_cfg_valid_o &&
               input_cfg_ready_i) ||
              ((cmd_q.kind == DMA_JOB_OUTPUT) && output_cfg_valid_o &&
               output_cfg_ready_i)) begin
            state_q <= ST_ISSUE_DMA;
          end
        end

        ST_ISSUE_DMA: begin
          // An output frontend can reject its buffer before any AW is issued.
          // In that case return a synthetic failure and never start AXI.
          if (abort_i) begin
            rsp_q.job_id        <= cmd_q.job_id;
            rsp_q.kind          <= cmd_q.kind;
            rsp_q.status        <= NPU_ERR_ABORTED;
            rsp_q.detail        <= 8'b0;
            rsp_q.error_address <= cmd_q.address;
            state_q             <= ST_RETURN;
          end else if (selected_done_fire && selected_done_error) begin
            rsp_q.job_id        <= cmd_q.job_id;
            rsp_q.kind          <= cmd_q.kind;
            rsp_q.status        <= NPU_ERR_INTERNAL;
            rsp_q.detail        <= DETAIL_FRONTEND_ERROR;
            rsp_q.error_address <= cmd_q.address;
            state_q             <= ST_RETURN;
          end else begin
            if (selected_done_fire) begin
              frontend_done_seen_q <= 1'b1;
              frontend_error_q     <= selected_done_error;
            end
            if (dma_cmd_valid_o && dma_cmd_ready_i) begin
              state_q <= ST_WAIT_BOTH;
            end
          end
        end

        ST_WAIT_BOTH: begin
          if (dma_rsp_fire) begin
            dma_rsp_q      <= dma_rsp_i;
            dma_rsp_seen_q <= 1'b1;
          end
          if (selected_done_fire) begin
            frontend_done_seen_q <= 1'b1;
            frontend_error_q     <= selected_done_error;
          end

          have_dma_rsp       = dma_rsp_seen_q || dma_rsp_fire;
          // Once an accepted AXI command is being drained, abort or a raw-DMA
          // error cancels the local frontend obligation.  The raw response is
          // still consumed before the job response is returned.
          have_frontend_done = frontend_done_seen_q || selected_done_fire ||
                               abort_i ||
                               (dma_rsp_fire &&
                                (dma_rsp_i.status != NPU_ERR_NONE));
          frontend_failed    = frontend_error_q ||
                               (selected_done_fire && selected_done_error);
          selected_dma_rsp   = dma_rsp_fire ? dma_rsp_i : dma_rsp_q;
          if (have_dma_rsp && have_frontend_done) begin
            rsp_q <= selected_dma_rsp;
            if (abort_i) begin
              rsp_q.status        <= NPU_ERR_ABORTED;
              rsp_q.detail        <= 8'b0;
              rsp_q.error_address <= cmd_q.address;
            end else if ((selected_dma_rsp.status == NPU_ERR_NONE) &&
                frontend_failed) begin
              rsp_q.status        <= NPU_ERR_INTERNAL;
              rsp_q.detail        <= DETAIL_FRONTEND_ERROR;
              rsp_q.error_address <= cmd_q.address;
            end
            state_q <= ST_RETURN;
          end
        end

        ST_RETURN: begin
          if (job_rsp_valid_o && job_rsp_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: begin
          rsp_q.job_id        <= cmd_q.job_id;
          rsp_q.kind          <= cmd_q.kind;
          rsp_q.status        <= NPU_ERR_INTERNAL;
          rsp_q.detail        <= 8'hff;
          rsp_q.error_address <= cmd_q.address;
          state_q             <= ST_RETURN;
        end
      endcase
    end
  end

endmodule
