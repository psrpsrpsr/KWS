`timescale 1ns/1ps

module foundation_misc_tb;
  import kws_npu_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  always #5 clk_i = ~clk_i;

  logic core_rst_ni;
  logic cmd_valid;
  logic cmd_ready;
  op_cmd_t cmd;
  logic rsp_valid;
  logic rsp_ready;
  engine_rsp_t rsp;
  logic busy;

  kws_npu_abi_checks u_abi_checks();
  npu_reset_sync u_reset_sync (
    .clk_i,
    .rst_ni,
    .core_rst_ni_o (core_rst_ni)
  );
  ctrl_engine u_ctrl_engine (
    .clk_i,
    .rst_ni       (core_rst_ni),
    .cmd_valid_i  (cmd_valid),
    .cmd_ready_o  (cmd_ready),
    .cmd_i        (cmd),
    .rsp_valid_o  (rsp_valid),
    .rsp_ready_i  (rsp_ready),
    .rsp_o        (rsp),
    .busy_o       (busy)
  );

  task automatic tick;
    @(posedge clk_i);
    #1;
  endtask

  task automatic check(input logic condition, input string message);
    if (!condition) $fatal(1, "foundation_misc_tb: %s", message);
  endtask

  initial begin
    cmd_valid = 1'b0;
    cmd = '0;
    rsp_ready = 1'b0;

    repeat (2) tick();
    rst_ni = 1'b1;
    tick();
    check(!core_rst_ni, "reset released in fewer than two synchronizer stages");
    tick();
    check(core_rst_ni, "reset did not release synchronously");

    cmd.job_id = 16'h1234;
    cmd.op_tag = 7'd5;
    cmd.desc_index = 7'd5;
    cmd.desc.engine = ENG_CTRL;
    cmd.desc.opcode = OP_NOP;
    cmd.expected_output_count = 0;
    cmd_valid = 1'b1;
    check(cmd_ready, "CTRL engine not ready when empty");
    tick();
    cmd_valid = 1'b0;
    check(rsp_valid && busy, "CTRL response not produced");
    check((rsp.status == NPU_ERR_NONE) && (rsp.job_id == 16'h1234),
          "legal NOP response mismatch");

    repeat (3) begin
      check(rsp_valid, "response valid dropped under backpressure");
      check(rsp.job_id == 16'h1234, "response payload changed under backpressure");
      tick();
    end
    rsp_ready = 1'b1;
    tick();
    rsp_ready = 1'b0;
    check(!rsp_valid && !busy, "response did not retire");

    cmd = '0;
    cmd.job_id = 16'habcd;
    cmd.desc.engine = ENG_CTRL;
    cmd.desc.opcode = OP_COPY;
    cmd_valid = 1'b1;
    tick();
    cmd_valid = 1'b0;
    check(rsp_valid && (rsp.status == NPU_ERR_DISPATCH),
          "illegal CTRL command did not report DISPATCH");
    rsp_ready = 1'b1;
    tick();
    rsp_ready = 1'b0;

    // Asynchronous assertion must be visible without another rising edge.
    #2 rst_ni = 1'b0;
    #1 check(!core_rst_ni, "reset did not assert asynchronously");

    $display("foundation_misc_tb PASS");
    $finish;
  end

endmodule
