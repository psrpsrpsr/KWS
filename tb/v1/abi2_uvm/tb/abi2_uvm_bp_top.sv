`timescale 1ns/1ps
module abi2_uvm_bp_top;
  import abi2_uvm_bp_pkg::*;
  import abi2_uvm_bp_w3_pkg::*;
  abi2_uvm_w3_top harness();
  // Read-only DONE witness: no stimulus and no numerical-oracle input.
  // Sample at the same pre-NBA edge as bus handshakes. Compare previous
  // accepted counts, so a premature same-edge DONE is not hidden by a B.
  int unsigned aw_count=0,b_count=0,w_count=0,last_done_w=0,done_rises=0;
  bit previous_done=0;
  always @(posedge harness.clk_i) begin
    if(!harness.axi.rst_n) begin
      aw_count=0; b_count=0; w_count=0; last_done_w=0; previous_done=0;
    end else begin
      if(harness.dut.u_csr.done_sticky_q && !previous_done) begin
        if(w_count-last_done_w!=2 || aw_count!=b_count || b_count==0)
          $fatal(1,"BP_COMPLETION: DONE before two W and final accepted B");
        last_done_w=w_count; done_rises++;
      end
      previous_done=harness.dut.u_csr.done_sticky_q;
      if(harness.axi.awvalid && harness.axi.awready) aw_count++;
      if(harness.axi.wvalid && harness.axi.wready) w_count++;
      if(harness.axi.bvalid && harness.axi.bready) b_count++;
    end
  end
  final $display("ABI2_BP_COMPLETION done=%0d",done_rises);
endmodule
module abi2_uvm_bp_selftest_top;
  import abi2_uvm_bp_pkg::*;
  abi2_uvm_memory_selftest_top harness();
endmodule
