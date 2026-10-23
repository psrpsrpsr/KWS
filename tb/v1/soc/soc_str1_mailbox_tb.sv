`timescale 1ns/1ps
module soc_str1_mailbox_tb;
  import kws_soc_pkg::*;
  logic clk_i = 0;
  always #5 clk_i = ~clk_i;
  logic rst_ni = 0;
  logic cfg_valid_i = 0, cfg_write_i = 0;
  logic [7:0] cfg_addr_i = 0;
  logic [31:0] cfg_wdata_i = 0;
  logic [3:0] cfg_be_i = 4'hf;
  wire cfg_ready_o, cfg_error_o;
  wire [31:0] cfg_rdata_o;
  logic backend_ready_i = 0;
  logic [2:0] backend_cap_i = 3'b101;
  logic backend_audio_ready_i = 1;
  logic [31:0] backend_audio_cap_i = AUDIO_CAP_STREAM;
  logic [15:0] supported_resources_i = 16'h0011, offered_resources_i = 16'h0011;
  logic [31:0] model_generation_i = 7;
  logic drain_done_i = 1, resources_released_i = 1;
  logic external_fault_i = 0, quiesce_req_i = 0;
  logic [63:0] external_fault_addr_i = 0;
  wire quiesce_ack_o, task_active_o, config_protect_o, irq_o, task_valid_o;
  logic task_ready_i = 0;
  wire [31:0] task_seq_o, task_id_o, task_input_bytes_o, task_output_capacity_o;
  wire [31:0] task_resource_mask_o, task_flags_o, task_generation_o;
  wire [63:0] task_input_addr_o, task_output_addr_o, task_audio_desc_addr_o;
  wire task_audio_valid_o, abort_req_o;
  wire [31:0] task_audio_desc_bytes_o;
  logic abort_ack_i = 0, result_valid_i = 0;
  wire result_ready_o;
  logic [31:0] result_seq_i = 0, result_id_i = 0, result_error_i = 0, result_bytes_i = 0;
  logic [63:0] result_fault_addr_i = 0;
  integer accepted = 0, rejected = 0;

  soc_task_mailbox #(.NPU_AUDIO_TASK_ENABLE(1'b1)) dut (.*);

  task automatic write_reg(input logic [7:0] addr, input logic [31:0] data,
                           input bit expect_error = 0);
    @(negedge clk_i);
    cfg_valid_i = 1; cfg_write_i = 1; cfg_addr_i = addr; cfg_wdata_i = data;
    #1;
    if (!cfg_ready_o || cfg_error_o !== expect_error)
      $fatal(1, "write addr=%h data=%h error=%b expected=%b", addr, data, cfg_error_o, expect_error);
    @(negedge clk_i);
    cfg_valid_i = 0; cfg_write_i = 0;
  endtask

  task automatic expect_reg(input logic [7:0] addr, input logic [31:0] expected);
    @(negedge clk_i);
    cfg_valid_i = 1; cfg_write_i = 0; cfg_addr_i = addr;
    #1;
    if (cfg_error_o || cfg_rdata_o !== expected)
      $fatal(1, "read addr=%h got=%h expected=%h", addr, cfg_rdata_o, expected);
    @(negedge clk_i); cfg_valid_i = 0;
  endtask

  task automatic reject_start(input logic [31:0] error_code);
    write_reg(8'h0c, 1, 1);
    expect_reg(8'h5c, (error_code << 16) | 2);
    expect_reg(8'h38, accepted);
    if (task_active_o || task_valid_o) $fatal(1, "rejected START had execution side effects");
    rejected = rejected + 1;
  endtask

  task automatic start_task;
    task_ready_i = 0;
    write_reg(8'h0c, 1);
    accepted = accepted + 1;
    expect_reg(8'h5c, 1);
    expect_reg(8'h38, accepted);
    if (!task_valid_o || !task_active_o || task_seq_o !== accepted ||
        task_generation_o != 7 || task_id_o != 32'hcafe)
      $fatal(1, "task snapshot/identity mismatch");
    @(negedge clk_i); task_ready_i = 1;
    @(negedge clk_i); task_ready_i = 0;
    if (task_valid_o) $fatal(1, "task dispatched more than once");
  endtask

  task automatic return_result(input logic [31:0] bytes_count,
                               input logic [31:0] error_code = 0,
                               input bit stale = 0);
    @(negedge clk_i);
    if (!result_ready_o) $fatal(1, "result sink was not ready");
    result_seq_i = stale ? task_seq_o + 1 : task_seq_o;
    result_id_i = task_id_o; result_bytes_i = bytes_count; result_error_i = error_code;
    result_valid_i = 1;
    @(negedge clk_i); result_valid_i = 0;
  endtask

  task automatic check_complete(input logic [31:0] bytes_count,
                                input logic [31:0] error_code);
    repeat (3) @(negedge clk_i);
    if (task_active_o) $fatal(1, "completion failed to retire active task");
    expect_reg(8'h34, error_code == 0 ? 2 : 6);
    expect_reg(8'h3c, accepted);
    expect_reg(8'h40, 32'hcafe);
    expect_reg(8'h44, bytes_count);
    expect_reg(8'h48, error_code);
    write_reg(8'h60, accepted);
    write_reg(8'h0c, 4);
  endtask

  initial begin
    repeat (3) @(negedge clk_i); rst_ni = 1;
    write_reg(8'h08, 1);
    write_reg(8'h28, 32'hcafe);
    write_reg(8'h30, TASK_FLAG_STREAM);
    write_reg(8'h2c, I2S_RESOURCE_MASK);
    write_reg(8'h68, 32'h1c014000);
    write_reg(8'h70, DESC_BYTES);
    expect_reg(8'h00, 32'h00010001);
    expect_reg(8'h7c, ABI_VERSION);
    expect_reg(8'h74, AUDIO_CAP_STREAM);
    expect_reg(8'h64, MB_DIAG_AUDIO_READY);
    reject_start(6); // audio_valid is mandatory even when STR1 capability exists.
    write_reg(8'h78, 1);
    backend_audio_ready_i = 0; reject_start(7); backend_audio_ready_i = 1;
    backend_audio_cap_i = 1; reject_start(7); backend_audio_cap_i = AUDIO_CAP_STREAM;
    write_reg(8'h20, 4040); reject_start(4); write_reg(8'h20, 0);
    write_reg(8'h24, 16); reject_start(4); write_reg(8'h24, 0);
    write_reg(8'h70, 64); reject_start(4); write_reg(8'h70, DESC_BYTES);
    write_reg(8'h10, 32'h1c010000); reject_start(5); write_reg(8'h10, 0);
    write_reg(8'h18, 32'h1c012000); reject_start(5); write_reg(8'h18, 0);
    write_reg(8'h2c, 32'h11); reject_start(6); write_reg(8'h2c, I2S_RESOURCE_MASK);
    offered_resources_i = 1; reject_start(6); offered_resources_i = 16'h11;
    write_reg(8'h68, 32'h1c014008); reject_start(5);
    write_reg(8'h68, 32'h1c014ff0); reject_start(5);
    write_reg(8'h68, 32'h1c090000); reject_start(5);
    write_reg(8'h68, 32'h1c014000);
    write_reg(8'h6c, 1); reject_start(5); write_reg(8'h6c, 0);
    // Audio readiness alone permits STR1; finite readiness remains low.
    start_task();
    if (task_flags_o != TASK_FLAG_STREAM || !task_audio_valid_o ||
        task_audio_desc_bytes_o != DESC_BYTES || task_resource_mask_o != I2S_RESOURCE_MASK ||
        task_input_bytes_o != 0 || task_output_capacity_o != 0)
      $fatal(1, "STR1 snapshot contract mismatch");
    resources_released_i = 0; drain_done_i = 0;
    return_result(0);
    repeat (8) @(negedge clk_i);
    if (!task_active_o || result_ready_o) $fatal(1, "result published before physical drain");
    expect_reg(8'h34, 9);
    drain_done_i = 1;
    repeat (4) @(negedge clk_i);
    if (!task_active_o) $fatal(1, "result published while resources were still owned");
    resources_released_i = 1;
    check_complete(0, 0);
    start_task(); return_result(16); check_complete(0, 14);

    // Finite feature jobs retain their previous length, readiness and payload contracts.
    write_reg(8'h30, 0); write_reg(8'h78, 0);
    write_reg(8'h68, 0); write_reg(8'h70, 0); write_reg(8'h2c, 0);
    write_reg(8'h10, 32'h1c010000); write_reg(8'h18, 32'h1c012000);
    write_reg(8'h20, 4040); write_reg(8'h24, 16);
    reject_start(7); backend_ready_i = 1;
    write_reg(8'h30, 2); reject_start(6); write_reg(8'h30, 0);
    start_task(); return_result(0); check_complete(0, 14);
    start_task(); return_result(16, 0, 1);
    repeat (4) @(negedge clk_i);
    if (!task_active_o) $fatal(1, "stale result completed current task");
    return_result(16); check_complete(16, 0);

    // Preserve legacy finite audio admission only when backend explicitly advertises bit0.
    write_reg(8'h78, 1); write_reg(8'h2c, 32'h11);
    write_reg(8'h68, 32'h1c014000); write_reg(8'h70, DESC_BYTES);
    reject_start(7); backend_audio_cap_i = 1;
    start_task(); return_result(16); check_complete(16, 0);
    $display("soc_str1_mailbox_tb PASS accepted=%0d rejected=%0d", accepted, rejected);
    $finish;
  end
  initial begin #100000; $fatal(1, "mailbox test timeout"); end
endmodule
