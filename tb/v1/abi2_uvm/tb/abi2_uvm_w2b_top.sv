`timescale 1ns/1ps
// No DUT: authentic fixture + synthetic protocol observations + UVM components.
module abi2_uvm_w2b_top;
  import uvm_pkg::*;
  import abi2_uvm_w2b_pkg::*;
  initial run_test("abi2_uvm_w2b_selftest");
  initial begin #1000000; $fatal(1,"W2b testbench timeout"); end
endmodule
