`timescale 1ns/1ps
module abi2_uvm_audio_top;
  import abi2_uvm_audio_pkg::*;
  // Reuse the existing real AXI DUT harness and its passive DONE witness.
  abi2_uvm_bp_top harness();
endmodule
