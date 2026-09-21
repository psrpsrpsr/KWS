`timescale 1ns/1ps
// Component-level contract selftest. No DUT/core or fake numerical NPU.
module abi2_uvm_w2_selftest_top;
  import uvm_pkg::*;
  import abi2_uvm_w2_pkg::*;
  initial run_test("abi2_uvm_w2_selftest");
  initial begin #1000000; $fatal(1,"W2 testbench timeout"); end
endmodule
