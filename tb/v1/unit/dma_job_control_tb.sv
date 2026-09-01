`timescale 1ns/1ps

module dma_job_control_tb;
  import kws_npu_pkg::*;

  logic clk, rst_n, flush, abort_req;
  logic job_cmd_valid, job_cmd_ready;
  npu_dma_cmd_t job_cmd;
  logic job_rsp_valid, job_rsp_ready;
  npu_dma_rsp_t job_rsp;
  logic dma_cmd_valid, dma_cmd_ready;
  npu_dma_cmd_t dma_cmd;
  logic dma_rsp_valid, dma_rsp_ready;
  npu_dma_rsp_t dma_rsp;
  logic in_cfg_valid, in_cfg_ready;
  logic [63:0] in_addr;
  logic in_done_valid, in_done_ready, in_done_error;
  logic out_cfg_valid, out_cfg_ready;
  logic [63:0] out_addr;
  npu_buffer_e out_buffer;
  logic out_done_valid, out_done_ready, out_done_error;
  logic busy;

  dma_job_control dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .abort_i(abort_req),
    .job_cmd_valid_i(job_cmd_valid), .job_cmd_ready_o(job_cmd_ready),
    .job_cmd_i(job_cmd), .job_rsp_valid_o(job_rsp_valid),
    .job_rsp_ready_i(job_rsp_ready), .job_rsp_o(job_rsp),
    .dma_cmd_valid_o(dma_cmd_valid), .dma_cmd_ready_i(dma_cmd_ready),
    .dma_cmd_o(dma_cmd), .dma_rsp_valid_i(dma_rsp_valid),
    .dma_rsp_ready_o(dma_rsp_ready), .dma_rsp_i(dma_rsp),
    .input_cfg_valid_o(in_cfg_valid), .input_cfg_ready_i(in_cfg_ready),
    .input_address_o(in_addr), .input_done_valid_i(in_done_valid),
    .input_done_ready_o(in_done_ready), .input_done_error_i(in_done_error),
    .output_cfg_valid_o(out_cfg_valid), .output_cfg_ready_i(out_cfg_ready),
    .output_address_o(out_addr), .output_buffer_o(out_buffer),
    .output_done_valid_i(out_done_valid),
    .output_done_ready_o(out_done_ready),
    .output_done_error_i(out_done_error), .busy_o(busy)
  );

  always #5 clk = ~clk;

  task automatic submit(input npu_dma_kind_e kind, input logic [15:0] id);
    begin
      @(negedge clk);
      job_cmd = '0;
      job_cmd.job_id = id;
      job_cmd.kind = kind;
      job_cmd.address = kind ? 64'h2000 : 64'h1000;
      job_cmd.byte_count = kind ? OUTPUT_BYTES : INPUT_BYTES;
      job_cmd_valid = 1'b1;
      while (!job_cmd_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      job_cmd_valid = 1'b0;
    end
  endtask

  task automatic accept_cfg_and_dma(input npu_dma_kind_e kind);
    begin
      if (kind == DMA_JOB_INPUT) in_cfg_ready = 1'b1;
      else out_cfg_ready = 1'b1;
      @(posedge clk);
      #1;
      in_cfg_ready = 1'b0;
      out_cfg_ready = 1'b0;
      while (!dma_cmd_valid) @(negedge clk);
      if (dma_cmd !== job_cmd) $fatal(1, "raw DMA command mismatch");
      dma_cmd_ready = 1'b1;
      @(posedge clk);
      #1 dma_cmd_ready = 1'b0;
    end
  endtask

  initial begin
    npu_dma_rsp_t held;
    clk=0; rst_n=0; flush=0; abort_req=0;
    job_cmd_valid=0; job_cmd='0; job_rsp_ready=0;
    dma_cmd_ready=0; dma_rsp_valid=0; dma_rsp='0;
    in_cfg_ready=0; in_done_valid=0; in_done_error=0;
    out_cfg_ready=0; out_done_valid=0; out_done_error=0;
    repeat (4) @(posedge clk);
    rst_n=1;

    // INPUT: AXI completion alone must not escape before final SPAD commit.
    submit(DMA_JOB_INPUT, 16'h10);
    accept_cfg_and_dma(DMA_JOB_INPUT);
    dma_rsp = '0; dma_rsp.job_id=16'h10; dma_rsp.kind=DMA_JOB_INPUT;
    dma_rsp.status=NPU_ERR_NONE; dma_rsp_valid=1;
    @(posedge clk); #1 dma_rsp_valid=0;
    if (job_rsp_valid || !busy) $fatal(1, "input response escaped before loader");
    repeat (3) @(posedge clk);
    in_done_valid=1;
    @(posedge clk); #1 in_done_valid=0;
    if (!job_rsp_valid || (job_rsp.status != NPU_ERR_NONE))
      $fatal(1, "input coupled completion missing");
    held=job_rsp;
    repeat (2) begin
      @(posedge clk); #1;
      if (!job_rsp_valid || (job_rsp !== held))
        $fatal(1, "job response changed under backpressure");
    end
    job_rsp_ready=1; @(posedge clk); #1 job_rsp_ready=0;

    // OUTPUT: writer may finish first, but success waits for final OKAY B rsp.
    submit(DMA_JOB_OUTPUT, 16'h20);
    accept_cfg_and_dma(DMA_JOB_OUTPUT);
    if (out_buffer != BUF_ACT_SRC) $fatal(1, "wrong logical logit buffer");
    out_done_valid=1; @(posedge clk); #1 out_done_valid=0;
    if (job_rsp_valid) $fatal(1, "output response escaped before AXI B");
    dma_rsp = '0; dma_rsp.job_id=16'h20; dma_rsp.kind=DMA_JOB_OUTPUT;
    dma_rsp.status=NPU_ERR_NONE; dma_rsp_valid=1;
    @(posedge clk); #1 dma_rsp_valid=0;
    if (!job_rsp_valid || (job_rsp.status != NPU_ERR_NONE))
      $fatal(1, "output coupled completion missing");
    job_rsp_ready=1; @(posedge clk); #1 job_rsp_ready=0;

    // An accepted input DMA is allowed to finish physically after abort, but
    // the cancelled frontend is no longer a completion prerequisite.
    submit(DMA_JOB_INPUT, 16'h28);
    accept_cfg_and_dma(DMA_JOB_INPUT);
    abort_req=1;
    dma_rsp = '0; dma_rsp.job_id=16'h28; dma_rsp.kind=DMA_JOB_INPUT;
    dma_rsp.status=NPU_ERR_NONE; dma_rsp_valid=1;
    @(posedge clk); #1 dma_rsp_valid=0;
    if (!job_rsp_valid || (job_rsp.status != NPU_ERR_ABORTED))
      $fatal(1, "accepted DMA abort did not return after raw response");
    job_rsp_ready=1; @(posedge clk); #1 job_rsp_ready=0; abort_req=0;

    // A raw read error also cancels the frontend wait and preserves the exact
    // raw-DMA status instead of deadlocking in ST_WAIT_BOTH.
    submit(DMA_JOB_INPUT, 16'h29);
    accept_cfg_and_dma(DMA_JOB_INPUT);
    dma_rsp = '0; dma_rsp.job_id=16'h29; dma_rsp.kind=DMA_JOB_INPUT;
    dma_rsp.status=NPU_ERR_AXI_READ; dma_rsp.detail=8'h55;
    dma_rsp.error_address=64'h1234; dma_rsp_valid=1;
    @(posedge clk); #1 dma_rsp_valid=0;
    if (!job_rsp_valid || (job_rsp.status != NPU_ERR_AXI_READ) ||
        (job_rsp.detail != 8'h55) || (job_rsp.error_address != 64'h1234))
      $fatal(1, "raw DMA error remained coupled to cancelled frontend");
    job_rsp_ready=1; @(posedge clk); #1 job_rsp_ready=0;

    // A frontend configuration failure before AW suppresses the raw DMA.
    submit(DMA_JOB_OUTPUT, 16'h30);
    out_cfg_ready=1; @(posedge clk); #1 out_cfg_ready=0;
    out_done_error=1; out_done_valid=1;
    @(posedge clk); #1 out_done_valid=0; out_done_error=0;
    if (dma_cmd_valid || !job_rsp_valid ||
        (job_rsp.status != NPU_ERR_INTERNAL)) begin
      $fatal(1, "pre-DMA frontend error was not contained");
    end
    job_rsp_ready=1; @(posedge clk); #1 job_rsp_ready=0;

    $display("dma_job_control_tb PASS");
    $finish;
  end

endmodule
