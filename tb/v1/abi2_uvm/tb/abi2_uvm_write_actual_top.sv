`timescale 1ns/1ps
module abi2_uvm_write_actual_top;
  import uvm_pkg::*;
  import abi2_uvm_write_actual_test_pkg::*;
  initial run_test("abi2_uvm_write_actual_selftest");
  initial begin #1000000; $fatal(1,"actual collector selftest watchdog"); end
endmodule
