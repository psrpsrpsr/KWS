`timescale 1ns/1ps
package abi2_uvm_bp_pkg;
  import uvm_pkg::*;
  import abi2_uvm_memory_pkg::*;
  `include "uvm_macros.svh"
  `include "../agents/memory/abi2_uvm_backpressure.svh"
  `include "../tests/memory/abi2_uvm_bp_selftest.svh"
endpackage
