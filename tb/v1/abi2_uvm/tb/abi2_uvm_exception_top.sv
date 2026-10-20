`timescale 1ns/1ps
module abi2_uvm_exception_top;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  import abi2_uvm_csr_pkg::*;
  import abi2_uvm_memory_pkg::*;
  import abi2_uvm_w2_pkg::*;
  import abi2_uvm_w2_csr_pkg::*;
  import abi2_uvm_w2b_pkg::*;
  import abi2_uvm_w3_pkg::*;
  import abi2_uvm_busy_config_pkg::*;
  import abi2_uvm_address_edge_pkg::*;
  import abi2_uvm_commit_reject_pkg::*;
  import abi2_uvm_config_flush_pkg::*;
  import abi2_uvm_configreset_pkg::*;
  import abi2_uvm_completion_abort_pkg::*;
  import abi2_uvm_compute_abort_pkg::*;
  import abi2_uvm_late_abort_pkg::*;
  import abi2_uvm_write_abort_pkg::*;
  import abi2_uvm_missing_last_pkg::*;
  import abi2_uvm_missing_flush_pkg::*;
  import abi2_uvm_d11_fault_pkg::*;
  import abi2_uvm_d11_flush_pkg::*;
  import abi2_uvm_write_error_pkg::*;
  import abi2_uvm_dual_fault_pkg::*;
  import abi2_uvm_d10_fault_pkg::*;
  import abi2_uvm_d12_fault_pkg::*;
  import abi2_uvm_paramfault_pkg::*;
  import abi2_uvm_preflight_pkg::*;
  import abi2_uvm_readmatrix_pkg::*;
  import abi2_uvm_writematrix_pkg::*;
  import abi2_uvm_resetmatrix_pkg::*;
  import abi2_uvm_ar_abort_pkg::*;
  import abi2_uvm_lastmatrix_pkg::*;
  import abi2_uvm_prefreset_pkg::*;
  import abi2_uvm_bp_pkg::*;
  import abi2_uvm_bp_w3_pkg::*;
  import abi2_uvm_bp_recovery_pkg::*;
  import abi2_uvm_coverage_pkg::*;
  abi2_uvm_w3_top harness();
  // Independent completion ordering witness for the normal randomized jobs.
  int unsigned bp_aw=0,bp_b=0,bp_w=0,bp_last_w=0,bp_done=0;
  bit bp_previous_done=0;
  always @(posedge harness.clk_i) if($test$plusargs("COVERAGE_BP_NORMAL")) begin
    if(!harness.axi.rst_n) begin
      bp_aw=0;bp_b=0;bp_w=0;bp_last_w=0;bp_previous_done=0;
    end else begin
      if(harness.dut.u_csr.done_sticky_q && !bp_previous_done) begin
        if(bp_w-bp_last_w!=2 || bp_aw!=bp_b || bp_b==0)
          $fatal(1,"BP_COMPLETION: DONE before two W and final accepted B");
        bp_last_w=bp_w;bp_done++;
      end
      bp_previous_done=harness.dut.u_csr.done_sticky_q;
      if(harness.axi.awvalid && harness.axi.awready) bp_aw++;
      if(harness.axi.wvalid && harness.axi.wready) bp_w++;
      if(harness.axi.bvalid && harness.axi.bready) bp_b++;
    end
  end
  final if($test$plusargs("COVERAGE_BP_NORMAL")) $display("ABI2_BP_COMPLETION done=%0d",bp_done);
  abi2_uvm_prefreset_if prefreset_witness(harness.clk_i);
  assign prefreset_witness.descriptor_pending=harness.dut.u_core.preflight_desc_rsp_valid && harness.dut.u_core.preflight_desc_rsp_ready;
  assign prefreset_witness.parameter_pending=harness.dut.u_core.preflight_param_rsp_valid && harness.dut.u_core.preflight_param_rsp_ready;
  initial uvm_config_db#(virtual abi2_uvm_prefreset_if)::set(null,"uvm_test_top","prefreset_witness",prefreset_witness);
  // Same read-only timing witnesses as the individual D07/D08 harnesses.
  abi2_uvm_config_flush_if witness(harness.clk_i);
  assign witness.commit_request=harness.dut.desc_commit_valid && harness.dut.desc_commit_ready;
  assign witness.commit_response=harness.dut.desc_commit_rsp_valid;
  assign witness.commit_error=harness.dut.desc_commit_rsp_error;
  assign witness.metadata_request=harness.dut.cfg_req_valid && harness.dut.cfg_req_ready &&
      harness.dut.cfg_req_write && harness.dut.cfg_req_addr==12'h808;
  initial uvm_config_db#(virtual abi2_uvm_config_flush_if)::set(null,"uvm_test_top","witness",witness);
  longint unsigned cycle=0;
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
