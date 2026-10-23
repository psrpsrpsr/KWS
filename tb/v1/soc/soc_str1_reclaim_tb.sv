`timescale 1ns/1ps
module soc_str1_reclaim_tb;
  logic clk_i = 0;
  always #5 clk_i = ~clk_i;
  logic rst_ni = 0;
  logic [15:0] present_i = 16'h10, supported_i = 16'h10;
  logic [15:0] periph_idle_i = 16'h10, periph_fault_i = 0, clock_ready_i = 16'h10;
  logic [15:0] guard_busy_i = 0, event_pending_i = 0;
  logic task_active_i = 0, task_stop_ack_i = 0;
  logic cpu_cmd_valid_i = 0, npu_cmd_valid_i = 0, npu_cmd_op_i = 0;
  logic [1:0] cpu_cmd_op_i = 0;
  logic [15:0] cpu_cmd_mask_i = 16'h10, npu_cmd_mask_i = 16'h10;
  wire cpu_cmd_ready_o, npu_cmd_ready_o;
  wire [31:0] cpu_seq_o, npu_seq_o;
  wire [3:0] cpu_result_o, npu_result_o;
  wire [15:0] authorized_o, cpu_owned_o, npu_owned_o, reserved_o;
  wire [15:0] freeze_o, stop_req_o, fault_mask_o;
  wire npu_stop_req_o, fault_irq_o;
  soc_resource_mgr #(.TIMEOUT_CYCLES(16)) dut (.*);

  task automatic cpu_command(input logic [1:0] op);
    @(negedge clk_i);
    if (!cpu_cmd_ready_o) $fatal(1, "CPU command not ready");
    cpu_cmd_op_i = op; cpu_cmd_valid_i = 1;
    @(negedge clk_i); cpu_cmd_valid_i = 0;
  endtask
  task automatic acquire;
    cpu_command(0); // AUTHORIZE
    cpu_command(1); // OFFER, ownership moves only after drain
    repeat (3) @(negedge clk_i);
    if (cpu_owned_o != 0 || reserved_o != 16'h10 || freeze_o != 0 || cpu_result_o != 0)
      $fatal(1, "OFFER failed");
    npu_cmd_valid_i = 1; npu_cmd_op_i = 0;
    if (!npu_cmd_ready_o) $fatal(1, "NPU claim not ready");
    @(negedge clk_i); npu_cmd_valid_i = 0;
    if (npu_owned_o != 16'h10 || reserved_o != 0 || npu_result_o != 0)
      $fatal(1, "CLAIM failed");
    task_active_i = 1;
  endtask
  task automatic reset_manager;
    @(negedge clk_i); rst_ni = 0;
    task_active_i = 0; task_stop_ack_i = 0; periph_idle_i = 16'h10;
    guard_busy_i = 0; event_pending_i = 0;
    repeat (3) @(negedge clk_i); rst_ni = 1;
    repeat (3) @(negedge clk_i);
  endtask
  initial begin
    reset_manager(); acquire();
    periph_idle_i = 0;
    cpu_command(2); // CPU RECLAIM freezes the still-owned I2S resource.
    if (freeze_o != 16'h10 || npu_owned_o != 16'h10 || !npu_stop_req_o)
      $fatal(1, "RECLAIM did not request stop while retaining ownership");
    periph_idle_i = 16'h10;
    repeat (3) @(negedge clk_i);
    if (cpu_result_o != 1 || freeze_o != 16'h10 || npu_owned_o != 16'h10)
      $fatal(1, "RECLAIM retired before backend acknowledgement");
    // The backend ACK is intentionally raised before the manager withdraws its grant.
    task_stop_ack_i = 1; guard_busy_i = 16'h10;
    repeat (2) @(negedge clk_i);
    if (npu_owned_o != 16'h10) $fatal(1, "ownership changed with an outstanding guarded access");
    guard_busy_i = 0; event_pending_i = 16'h10;
    repeat (2) @(negedge clk_i);
    if (npu_owned_o != 16'h10) $fatal(1, "ownership changed with an unretired event");
    event_pending_i = 0;
    repeat (3) @(negedge clk_i);
    if (cpu_result_o != 0 || cpu_owned_o != 16'h10 || npu_owned_o != 0 || freeze_o != 0 || fault_mask_o != 0)
      $fatal(1, "RECLAIM failed to commit after complete drain");

    reset_manager(); acquire(); cpu_command(2);
    repeat (20) @(negedge clk_i);
    if (cpu_result_o != 6 || freeze_o != 16'h10 || npu_owned_o != 16'h10 ||
        fault_mask_o != 16'h10 || !fault_irq_o)
      $fatal(1, "timeout must retain ownership/freeze and report isolation fault");
    $display("soc_str1_reclaim_tb PASS reclaimed_before_grant_clear timeout_isolation=1");
    $finish;
  end
  initial begin #10000; $fatal(1, "reclaim test timeout"); end
endmodule
