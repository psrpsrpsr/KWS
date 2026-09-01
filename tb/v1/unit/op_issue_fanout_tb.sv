`timescale 1ns/1ps

module op_issue_fanout_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic cmd_valid;
  logic cmd_ready;
  op_cmd_t cmd;
  logic engine_valid;
  logic engine_ready;
  op_cmd_t engine_cmd;
  logic postop_valid;
  logic postop_ready;
  op_cmd_t postop_cmd;
  logic commit_valid;
  logic commit_ready;
  op_cmd_t commit_cmd;
  logic busy;

  integer engine_count;
  integer postop_count;
  integer commit_count;

  op_issue_fanout dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .engine_cmd_valid_o(engine_valid),
    .engine_cmd_ready_i(engine_ready), .engine_cmd_o(engine_cmd),
    .postop_cfg_valid_o(postop_valid),
    .postop_cfg_ready_i(postop_ready), .postop_cfg_o(postop_cmd),
    .commit_cfg_valid_o(commit_valid),
    .commit_cfg_ready_i(commit_ready), .commit_cfg_o(commit_cmd),
    .busy_o(busy)
  );

  always #5 clk = ~clk;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      engine_count <= 0;
      postop_count <= 0;
      commit_count <= 0;
    end else begin
      if (engine_valid && engine_ready) engine_count <= engine_count + 1;
      if (postop_valid && postop_ready) postop_count <= postop_count + 1;
      if (commit_valid && commit_ready) commit_count <= commit_count + 1;
    end
  end

  task automatic send(input op_cmd_t value);
    begin
      @(negedge clk);
      cmd = value;
      cmd_valid = 1'b1;
      while (!cmd_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;
    end
  endtask

  initial begin
    op_cmd_t frozen;
    clk = 1'b0;
    rst_n = 1'b0;
    flush = 1'b0;
    cmd_valid = 1'b0;
    cmd = '0;
    engine_ready = 1'b0;
    postop_ready = 1'b0;
    commit_ready = 1'b0;

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    frozen = '0;
    frozen.job_id = 16'h1234;
    frozen.op_tag = 7'd9;
    frozen.desc_index = 7'd9;
    frozen.desc.engine = ENG_NFU;
    frozen.expected_output_count = 17'd7;
    send(frozen);

    if (!busy || cmd_ready || engine_valid || !postop_valid ||
        !commit_valid) $fatal(1, "fanout did not retain all branches");

    // Accept the three destinations on unrelated cycles and mutate the input
    // bus meanwhile; every branch must retain the captured packet.
    cmd = '1;
    repeat (2) @(posedge clk);
    postop_ready = 1'b1;
    @(posedge clk);
    #1 postop_ready = 1'b0;
    if (postop_valid || !commit_valid || engine_valid ||
        (commit_cmd !== frozen)) begin
      $fatal(1, "postop branch did not retire exactly once");
    end

    commit_ready = 1'b1;
    @(posedge clk);
    #1 commit_ready = 1'b0;
    if (!busy || !engine_valid || cmd_ready ||
        (postop_count != 1) || (commit_count != 1)) begin
      $fatal(1, "engine launched before both configs retired");
    end
    engine_ready = 1'b1;
    @(posedge clk);
    #1 engine_ready = 1'b0;
    if (busy || !cmd_ready || (engine_count != 1))
      $fatal(1, "fanout did not complete after engine launch");

    frozen = '0;
    frozen.job_id = 16'h5678;
    frozen.op_tag = 7'd10;
    frozen.desc.engine = ENG_CTRL;
    frozen.desc.opcode = OP_NOP;
    frozen.expected_output_count = 0;
    send(frozen);
    if (!engine_valid || postop_valid || commit_valid) begin
      $fatal(1, "CTRL/NOP incorrectly configured result consumers");
    end
    engine_ready = 1'b1;
    @(posedge clk);
    #1 engine_ready = 1'b0;
    if (busy || (engine_count != 2) ||
        (postop_count != 1) || (commit_count != 1)) begin
      $fatal(1, "CTRL/NOP fanout accounting mismatch");
    end

    // Flush must discard an unlaunched packet without a side effect.
    frozen.expected_output_count = 17'd4;
    send(frozen);
    flush = 1'b1;
    @(posedge clk);
    #1 flush = 1'b0;
    if (busy || engine_valid || postop_valid || commit_valid) begin
      $fatal(1, "flush did not clear fanout");
    end

    $display("op_issue_fanout_tb PASS");
    $finish;
  end

endmodule
