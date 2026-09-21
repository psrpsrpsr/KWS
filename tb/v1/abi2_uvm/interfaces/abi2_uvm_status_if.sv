`timescale 1ns/1ps

// Passive, public top-level status observations; not a UVM component.
interface abi2_uvm_status_if(input logic clk_i);
  logic busy, irq;
  logic [3:0] phase;
  logic arvalid, awvalid, wvalid;
  int unsigned active_cycles = 0;
  int unsigned payload_valid_cycles = 0;
  int unsigned compute_valid_cycles = 0;
endinterface

