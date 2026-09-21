`timescale 1ns/1ps
module abi2_uvm_w2_csr_top;
  import abi2_uvm_w2_csr_pkg::*;
  // Reuse the actual W1 DUT/Macro/AXIL wiring without modifying it.
  // +UVM_TESTNAME selects the derived test via standard UVM run_test policy.
  abi2_uvm_csr_top harness();
endmodule
