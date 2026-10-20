`timescale 1ns/1ps
interface abi2_uvm_w3_status_if(input logic clk_i);
  logic rst_n,busy,irq,core_done;
  logic [3:0] phase;
  logic descriptor_pending,parameter_pending,abort_pulse;
  int unsigned active_cycles=0,compute_valid_cycles=0;
  clocking cb @(posedge clk_i);
    default input #1step;
    input rst_n,busy,irq,core_done,phase;
    input descriptor_pending,parameter_pending,abort_pulse;
  endclocking
endinterface
