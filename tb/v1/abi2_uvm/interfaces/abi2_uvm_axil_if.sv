`timescale 1ns/1ps

// ABI2 host-side AXI4-Lite: 12-bit byte addresses, 32-bit data.
// The driver changes master signals on falling edges. Passive sampling uses
// pre-edge clocking values, so monitor observations are independent of NBA order.
interface abi2_uvm_axil_if(input logic clk_i);
  logic rst_ni;
  logic flush_i;
  logic [11:0] awaddr;
  logic [2:0] awprot;
  logic awvalid, awready;
  logic [31:0] wdata;
  logic [3:0] wstrb;
  logic wvalid, wready;
  logic [1:0] bresp;
  logic bvalid, bready;
  logic [11:0] araddr;
  logic [2:0] arprot;
  logic arvalid, arready;
  logic [31:0] rdata;
  logic [1:0] rresp;
  logic rvalid, rready;

  clocking monitor_cb @(posedge clk_i);
    default input #1step;
    input rst_ni, flush_i;
    input awaddr, awprot, awvalid, awready;
    input wdata, wstrb, wvalid, wready;
    input bresp, bvalid, bready;
    input araddr, arprot, arvalid, arready;
    input rdata, rresp, rvalid, rready;
  endclocking
endinterface
