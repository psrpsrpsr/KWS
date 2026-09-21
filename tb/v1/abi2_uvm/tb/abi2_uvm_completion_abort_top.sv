`timescale 1ns/1ps
module abi2_uvm_completion_abort_top;
  import abi2_uvm_completion_abort_pkg::*;
  import abi2_uvm_compute_abort_pkg::*;
  import abi2_uvm_late_abort_pkg::*;
  abi2_uvm_w3_top harness();
  longint unsigned cycle=0;
  // Read-only control timing witnesses. Never feed DUT numerical data to an
  // oracle, force internal state, or drive the CSR/core interface here.
  always @(posedge harness.clk_i) begin
    cycle++;
    if(harness.dut.csr_soft_abort)
      $display("ABI2_ABORT_RACE_PULSE cycle=%0d core_done=%0b",cycle,harness.dut.core_completion_valid);
    if(harness.dut.cfg_req_valid && harness.dut.cfg_req_ready &&
       harness.dut.cfg_req_write && harness.dut.cfg_req_addr==12'h004 &&
       harness.dut.cfg_req_wdata==32'h2) begin
      $display("ABI2_ABORT_RACE_CSR cycle=%0d core_done_before=%0b",cycle,harness.dut.core_completion_valid);
      #1ps;
      $display("ABI2_ABORT_RACE_AFTER cycle=%0d core_done_after=%0b abort_pulse=%0b",
               cycle,harness.dut.core_completion_valid,harness.dut.csr_soft_abort);
    end
  end
endmodule
