`timescale 1ns/1ps
module abi2_uvm_abort_selftest_top;
  import uvm_pkg::*;
  import abi2_uvm_abort_selftest_pkg::*;
  initial run_test("abi2_uvm_compute_abort_selftest");
endmodule
