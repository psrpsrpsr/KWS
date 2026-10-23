`timescale 1ns/1ps
module soc_str1_release_race_tb;
  logic clk_i;
  logic rst_ni;
  logic psel_i;
  logic penable_i;
  logic pwrite_i;
  logic [11:0] paddr_i;
  logic [31:0] pwdata_i;
  logic [3:0] pstrb_i;
  wire [31:0] prdata_o;
  wire pready_o;
  wire pslverr_o;
  wire cpu_cmd_valid_o;
  logic cpu_cmd_ready_i;
  wire [1:0] cpu_cmd_op_o;
  wire [15:0] cpu_cmd_mask_o;
  wire npu_cmd_valid_o;
  logic npu_cmd_ready_i;
  logic npu_reclaim_i;
  wire npu_cmd_op_o;
  wire [15:0] npu_cmd_mask_o;
  logic [31:0] cpu_seq_i;
  logic [3:0] cpu_result_i;
  logic [31:0] npu_seq_i;
  logic [3:0] npu_result_i;
  logic [15:0] present_i;
  logic [15:0] supported_i;
  logic [15:0] authorized_i;
  logic [15:0] cpu_owned_i;
  logic [15:0] npu_owned_i;
  logic [15:0] reserved_i;
  logic [15:0] freeze_i;
  logic [15:0] periph_idle_i;
  logic [15:0] guard_busy_i;
  logic [15:0] event_pending_i;
  logic [15:0] fault_mask_i;
  logic fault_i;
  logic [31:0] fault_addr_i;
  logic [3:0] fault_source_i;
  logic [3:0] fault_reason_i;
  wire fault_irq_o;
  wire [7:0] event_index_o;
  wire [7:0] cpu_event_index_o;
  logic [31:0] event_status_i;
  logic [31:0] cpu_event_status_i;
  wire event_cmd_valid_o;
  wire [7:0] event_cmd_id_o;
  wire [2:0] event_cmd_op_o;
  logic event_cmd_error_i;
  wire cg_set_valid_o;
  wire cg_clr_valid_o;
  wire [31:0] cg_set_mask_o;
  wire [31:0] cg_clr_mask_o;
  logic [31:0] cg_value_i;
  logic [31:0] cg_ack_i;
  wire cfg_valid_o;
  wire cfg_write_o;
  wire [7:0] cfg_addr_o;
  wire [31:0] cfg_wdata_o;
  wire [3:0] cfg_wstrb_o;
  logic cfg_ready_i;
  logic [31:0] cfg_rdata_i;
  logic cfg_error_i;

  integer checks = 0;
  soc_resource_apb dut (.*);
  always #5 clk_i = ~clk_i;
  task automatic command(input logic [11:0] addr, input logic [31:0] mask,
                         input logic [3:0] strobe, input bit expected_error,
                         input bit expected_valid);
    @(negedge clk_i);
    psel_i = 1; penable_i = 1; pwrite_i = 1;
    paddr_i = addr; pwdata_i = mask; pstrb_i = strobe;
    #1;
    if (!pready_o || pslverr_o !== expected_error || npu_cmd_valid_o !== expected_valid)
      $fatal(1, "APB addr=%h mask=%h reclaim=%b ready=%b error=%b/%b valid=%b/%b",
        addr, mask, npu_reclaim_i, npu_cmd_ready_i,
        pslverr_o, expected_error, npu_cmd_valid_o, expected_valid);
    if (cpu_cmd_valid_o || event_cmd_valid_o)
      $fatal(1, "RELEASE transaction affected another command channel");
    @(negedge clk_i);
    psel_i = 0; penable_i = 0; pwrite_i = 0;
    checks = checks + 1;
  endtask
  initial begin
    clk_i = '0;
    rst_ni = '0;
    psel_i = '0;
    penable_i = '0;
    pwrite_i = '0;
    paddr_i = '0;
    pwdata_i = '0;
    pstrb_i = '0;
    cpu_cmd_ready_i = '0;
    npu_cmd_ready_i = '0;
    npu_reclaim_i = '0;
    cpu_seq_i = '0;
    cpu_result_i = '0;
    npu_seq_i = '0;
    npu_result_i = '0;
    present_i = '0;
    supported_i = '0;
    authorized_i = '0;
    cpu_owned_i = '0;
    npu_owned_i = '0;
    reserved_i = '0;
    freeze_i = '0;
    periph_idle_i = '0;
    guard_busy_i = '0;
    event_pending_i = '0;
    fault_mask_i = '0;
    fault_i = '0;
    fault_addr_i = '0;
    fault_source_i = '0;
    fault_reason_i = '0;
    event_status_i = '0;
    cpu_event_status_i = '0;
    event_cmd_error_i = '0;
    cg_value_i = '0;
    cg_ack_i = '0;
    cfg_ready_i = '0;
    cfg_rdata_i = '0;
    cfg_error_i = '0;
    present_i = 16'h11; supported_i = 16'h11;
    npu_owned_i = 16'h10; periph_idle_i = 16'h11;
    cpu_cmd_ready_i = 1; npu_cmd_ready_i = 1;
    cfg_ready_i = 1; pstrb_i = 4'hf;
    repeat (3) @(negedge clk_i); rst_ni = 1;
    command(12'h084, 32'h10, 4'hf, 0, 1); // Ordinary RELEASE retained.
    command(12'h080, 32'h10, 4'hf, 0, 1); // Ordinary CLAIM retained.
    npu_cmd_ready_i = 0; freeze_i = 16'h10;
    command(12'h084, 32'h10, 4'hf, 1, 1); // Busy without reclaim must still reject.
    npu_reclaim_i = 1;
    command(12'h084, 32'h10, 4'hf, 0, 0); // Presented RELEASE is retired by CPU reclaim.
    command(12'h084, 32'h0, 4'hf, 1, 1);  // Empty set is never a redundant release.
    command(12'h084, 32'h1, 4'hf, 1, 1);  // Foreign resource remains forbidden.
    command(12'h084, 32'h11, 4'hf, 1, 1); // Mixed owned/foreign set is not partially accepted.
    command(12'h084, 32'h10010, 4'hf, 1, 0);
    command(12'h084, 32'h10, 4'h3, 1, 0);
    command(12'h080, 32'h10, 4'hf, 1, 1); // Already owned: CLAIM cannot masquerade as unclaimed.
    freeze_i = 0; command(12'h084, 32'h10, 4'hf, 1, 1); freeze_i = 16'h10;
    npu_owned_i = 0; command(12'h084, 32'h10, 4'hf, 1, 1); npu_owned_i = 16'h10;
    fault_mask_i = 16'h10; command(12'h084, 32'h10, 4'hf, 1, 1); fault_mask_i = 0;
    supported_i = 1; command(12'h084, 32'h10, 4'hf, 1, 1); supported_i = 16'h11;
    present_i = 1; command(12'h084, 32'h10, 4'hf, 1, 1); present_i = 16'h11;
    npu_cmd_ready_i = 1;
    command(12'h084, 32'h10, 4'hf, 0, 1); // Available manager handles the real command.
    // Early CPU reclaim can also retire a CLAIM already presented by the NPU,
    // but only while the entire requested set is still reserved and unowned.
    npu_cmd_ready_i = 0; npu_owned_i = 0; reserved_i = 16'h10;
    command(12'h080, 32'h10, 4'hf, 0, 0);
    npu_reclaim_i = 0; command(12'h080, 32'h10, 4'hf, 1, 1); npu_reclaim_i = 1;
    reserved_i = 0; command(12'h080, 32'h10, 4'hf, 1, 1); reserved_i = 16'h10;
    freeze_i = 0; command(12'h080, 32'h10, 4'hf, 1, 1); freeze_i = 16'h10;
    npu_owned_i = 16'h10; command(12'h080, 32'h10, 4'hf, 1, 1); npu_owned_i = 0;
    command(12'h080, 32'h0, 4'hf, 1, 1);
    command(12'h080, 32'h11, 4'hf, 1, 1);
    command(12'h080, 32'h10010, 4'hf, 1, 0);
    command(12'h080, 32'h10, 4'h3, 1, 0);
    fault_mask_i = 16'h10; command(12'h080, 32'h10, 4'hf, 1, 1); fault_mask_i = 0;
    supported_i = 1; command(12'h080, 32'h10, 4'hf, 1, 1); supported_i = 16'h11;
    present_i = 1; command(12'h080, 32'h10, 4'hf, 1, 1); present_i = 16'h11;
    npu_cmd_ready_i = 1; command(12'h080, 32'h10, 4'hf, 0, 1);
    $display("soc_str1_release_race_tb PASS checks=%0d", checks);
    $finish;
  end
  initial begin #10000; $fatal(1, "release race test timeout"); end
endmodule
