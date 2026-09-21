`timescale 1ns/1ps
// Read-only scheduling witnesses; never numerical oracle data or DUT drivers.
interface abi2_uvm_config_flush_if(input logic clk);
  logic commit_request,commit_response,commit_error,metadata_request;
endinterface
