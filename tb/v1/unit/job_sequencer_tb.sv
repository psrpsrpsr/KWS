`timescale 1ns/1ps

module job_sequencer_tb;
  import kws_npu_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  always #5 clk_i = ~clk_i;

  logic start_pulse_i;
  job_cfg_t job_cfg_i;
  logic soft_abort_pulse_i;
  logic dma_cmd_valid_o;
  logic dma_cmd_ready_i;
  npu_dma_cmd_t dma_cmd_o;
  logic dma_rsp_valid_i;
  logic dma_rsp_ready_o;
  npu_dma_rsp_t dma_rsp_i;
  logic fetch_valid_o;
  logic fetch_ready_i;
  logic [15:0] fetch_job_id_o;
  logic [6:0] fetch_desc_index_o;
  logic fetch_desc_bank_o;
  logic fetch_src_role_is_b_o;
  logic [6:0] fetch_desc_count_o;
  logic decoded_op_valid_i;
  logic decoded_op_ready_o;
  op_cmd_t decoded_op_i;
  logic decode_error_valid_i;
  logic decode_error_ready_o;
  npu_error_event_t decode_error_i;
  logic dispatch_valid_o;
  logic dispatch_ready_i;
  op_cmd_t dispatch_cmd_o;
  logic engine_rsp_valid_i;
  logic engine_rsp_ready_o;
  engine_rsp_t engine_rsp_i;
  logic commit_rsp_valid_i;
  logic commit_rsp_ready_o;
  commit_rsp_t commit_rsp_i;
  logic runtime_error_valid_i;
  logic runtime_error_ready_o;
  npu_error_event_t runtime_error_i;
  logic barrier_ok_i;
  logic drain_ok_i;
  logic stall_any_i;
  logic dma_active_i;
  logic nfu_active_i;
  logic cim_active_i;
  logic postop_active_i;
  logic busy_o;
  logic aborting_o;
  logic fatal_o;
  npu_ctrl_state_e state_o;
  logic [6:0] current_desc_index_o;
  logic src_role_is_b_o;
  logic role_swap_pulse_o;
  logic completion_valid_o;
  logic completion_error_o;
  logic error_event_valid_o;
  npu_error_event_t error_event_o;
  logic [31:0] total_cycles_o;
  logic [31:0] op_cycles_o;
  logic [31:0] stall_cycles_o;
  logic [31:0] dma_cycles_o;
  logic [31:0] nfu_cycles_o;
  logic [31:0] cim_cycles_o;
  logic [31:0] postop_cycles_o;

  job_sequencer dut (.*);

  task automatic tick;
    @(posedge clk_i);
    #1;
  endtask

  task automatic fail(input string message);
    $fatal(1, "job_sequencer_tb: %s", message);
  endtask

  task automatic wait_state(input npu_ctrl_state_e expected);
    int unsigned timeout;
    begin
      timeout = 0;
      while ((state_o != expected) && (timeout < 50)) begin
        tick();
        timeout++;
      end
      if (state_o != expected) begin
        fail($sformatf("state timeout expected=%0d actual=%0d", expected, state_o));
      end
    end
  endtask

  task automatic pulse_start(
    input logic [15:0] job_id,
    input logic [31:0] watchdog,
    input logic [31:0] drain_limit
  );
    begin
      job_cfg_i = '0;
      job_cfg_i.job_id = job_id;
      job_cfg_i.input_addr = 64'h0000_0000_0000_1000;
      job_cfg_i.output_addr = 64'h0000_0000_0000_8000;
      job_cfg_i.watchdog_limit = watchdog;
      job_cfg_i.drain_limit = drain_limit;
      job_cfg_i.desc_bank = 1'b1;
      job_cfg_i.desc_count = 7'd1;
      job_cfg_i.program_generation = 32'd9;
      job_cfg_i.program_id = 32'h1234_5678;
      start_pulse_i = 1'b1;
      tick();
      start_pulse_i = 1'b0;
    end
  endtask

  task automatic complete_dma(input npu_dma_kind_e kind);
    begin
      wait (dma_cmd_valid_o === 1'b1);
      #1;
      if (dma_cmd_o.kind != kind) fail("wrong DMA kind");
      if ((kind == DMA_JOB_INPUT) &&
          (dma_cmd_o.byte_count != INPUT_BYTES)) fail("wrong input byte count");
      if ((kind == DMA_JOB_OUTPUT) &&
          (dma_cmd_o.byte_count != OUTPUT_BYTES)) fail("wrong output byte count");
      dma_cmd_ready_i = 1'b1;
      tick();
      dma_cmd_ready_i = 1'b0;

      dma_rsp_i = '0;
      dma_rsp_i.job_id = job_cfg_i.job_id;
      dma_rsp_i.kind = kind;
      dma_rsp_i.status = NPU_ERR_NONE;
      dma_rsp_valid_i = 1'b1;
      tick();
      dma_rsp_valid_i = 1'b0;
    end
  endtask

  task automatic send_last_op;
    begin
      decoded_op_i = '0;
      decoded_op_i.job_id = job_cfg_i.job_id;
      decoded_op_i.op_tag = 7'd0;
      decoded_op_i.desc_index = 7'd0;
      decoded_op_i.desc.opcode = OP_PWCONV;
      decoded_op_i.desc.engine = ENG_NFU;
      decoded_op_i.desc.last = 1'b1;
      decoded_op_i.desc.phase_barrier = 1'b1;
      decoded_op_i.desc.swap_on_done = 1'b1;
      decoded_op_i.expected_output_count = 17'd4;
      decoded_op_valid_i = 1'b1;
      if (!decoded_op_ready_o) fail("decoded op was not accepted");
      tick();
      decoded_op_valid_i = 1'b0;

      dispatch_ready_i = 1'b1;
      wait (dispatch_valid_o === 1'b1);
      tick();
      dispatch_ready_i = 1'b0;
    end
  endtask

  task automatic send_engine_and_commit;
    begin
      engine_rsp_i = '0;
      engine_rsp_i.job_id = job_cfg_i.job_id;
      engine_rsp_i.op_tag = 7'd0;
      engine_rsp_i.desc_index = 7'd0;
      engine_rsp_i.status = NPU_ERR_NONE;
      engine_rsp_i.produced_count = 32'd4;
      commit_rsp_i = '0;
      commit_rsp_i.job_id = job_cfg_i.job_id;
      commit_rsp_i.op_tag = 7'd0;
      commit_rsp_i.desc_index = 7'd0;
      commit_rsp_i.status = NPU_ERR_NONE;
      commit_rsp_i.committed_count = 32'd4;
      engine_rsp_valid_i = 1'b1;
      commit_rsp_valid_i = 1'b1;
      if (!engine_rsp_ready_o || !commit_rsp_ready_o) begin
        fail("engine/commit response was not accepted");
      end
      tick();
      engine_rsp_valid_i = 1'b0;
      commit_rsp_valid_i = 1'b0;
    end
  endtask

  initial begin
    start_pulse_i = 1'b0;
    job_cfg_i = '0;
    soft_abort_pulse_i = 1'b0;
    dma_cmd_ready_i = 1'b0;
    dma_rsp_valid_i = 1'b0;
    dma_rsp_i = '0;
    fetch_ready_i = 1'b1;
    decoded_op_valid_i = 1'b0;
    decoded_op_i = '0;
    decode_error_valid_i = 1'b0;
    decode_error_i = '0;
    dispatch_ready_i = 1'b0;
    engine_rsp_valid_i = 1'b0;
    engine_rsp_i = '0;
    commit_rsp_valid_i = 1'b0;
    commit_rsp_i = '0;
    runtime_error_valid_i = 1'b0;
    runtime_error_i = '0;
    barrier_ok_i = 1'b0;
    drain_ok_i = 1'b0;
    stall_any_i = 1'b0;
    dma_active_i = 1'b0;
    nfu_active_i = 1'b0;
    cim_active_i = 1'b0;
    postop_active_i = 1'b0;

    repeat (3) tick();
    rst_ni = 1'b1;
    tick();
    if (state_o != CTRL_IDLE) fail("reset did not reach IDLE");

    // Successful one-descriptor job.  Completion must follow output DMA rsp.
    pulse_start(16'h1234, 32'd1000, 32'd20);
    wait_state(CTRL_INPUT_DMA);
    complete_dma(DMA_JOB_INPUT);
    wait_state(CTRL_DECODE);
    if ((fetch_desc_index_o != 0) || (fetch_desc_count_o != 1) ||
        (fetch_desc_bank_o != 1'b1)) begin
      fail("fetch metadata mismatch");
    end
    send_last_op();
    wait_state(CTRL_RUN);
    send_engine_and_commit();
    wait_state(CTRL_BARRIER);
    barrier_ok_i = 1'b1;
    tick();
    barrier_ok_i = 1'b0;
    if (!role_swap_pulse_o || !src_role_is_b_o) fail("role swap missing");
    wait_state(CTRL_OUTPUT_DMA);
    if (completion_valid_o) fail("completion preceded output response");
    complete_dma(DMA_JOB_OUTPUT);
    if (!completion_valid_o || completion_error_o) fail("success completion missing");
    tick();
    if (state_o != CTRL_IDLE) fail("success did not retire to IDLE");

    // Decode failure enters DRAIN, preserves the first error, and completes once
    // every external owner reports idle.
    pulse_start(16'h5678, 32'd1000, 32'd20);
    complete_dma(DMA_JOB_INPUT);
    wait_state(CTRL_DECODE);
    decode_error_i = '0;
    decode_error_i.code = NPU_ERR_BAD_DESCRIPTOR;
    decode_error_i.desc_index = 7'd0;
    decode_error_i.controller_state = CTRL_DECODE;
    decode_error_i.detail = 8'h55;
    decode_error_valid_i = 1'b1;
    tick();
    decode_error_valid_i = 1'b0;
    if (!error_event_valid_o || (error_event_o.code != NPU_ERR_BAD_DESCRIPTOR)) begin
      fail("decode error was not captured");
    end
    wait_state(CTRL_DRAIN);
    drain_ok_i = 1'b1;
    tick();
    drain_ok_i = 1'b0;
    if (!completion_valid_o || !completion_error_o) fail("error completion missing");
    tick();
    if (state_o != CTRL_IDLE) fail("recoverable error did not return IDLE");

    // A semantic commit failure may legitimately report a partial count.  Its
    // precise downstream status must win over the generic count-mismatch
    // protocol classification.
    pulse_start(16'h7788, 32'd1000, 32'd20);
    complete_dma(DMA_JOB_INPUT);
    wait_state(CTRL_DECODE);
    send_last_op();
    wait_state(CTRL_RUN);
    commit_rsp_i = '0;
    commit_rsp_i.job_id = job_cfg_i.job_id;
    commit_rsp_i.op_tag = 7'd0;
    commit_rsp_i.desc_index = 7'd0;
    commit_rsp_i.status = NPU_ERR_SPAD_BOUNDS;
    commit_rsp_i.committed_count = 32'd0;
    commit_rsp_valid_i = 1'b1;
    if (!commit_rsp_ready_o) fail("faulting commit response was not accepted");
    tick();
    commit_rsp_valid_i = 1'b0;
    if (!error_event_valid_o ||
        (error_event_o.code != NPU_ERR_SPAD_BOUNDS)) begin
      fail("commit semantic status was overwritten by count mismatch");
    end
    wait_state(CTRL_DRAIN);
    drain_ok_i = 1'b1;
    tick();
    drain_ok_i = 1'b0;
    if (!completion_valid_o || !completion_error_o) begin
      fail("commit fault did not produce error completion");
    end
    tick();
    if (state_o != CTRL_IDLE) fail("commit fault did not return IDLE");

    // A drain that cannot empty escalates to FATAL at the programmed limit.
    pulse_start(16'h9abc, 32'd1000, 32'd2);
    complete_dma(DMA_JOB_INPUT);
    wait_state(CTRL_DECODE);
    soft_abort_pulse_i = 1'b1;
    tick();
    soft_abort_pulse_i = 1'b0;
    wait_state(CTRL_DRAIN);
    repeat (3) tick();
    if (!fatal_o || (state_o != CTRL_FATAL)) fail("drain timeout did not become FATAL");

    $display("job_sequencer_tb PASS");
    $finish;
  end

endmodule
