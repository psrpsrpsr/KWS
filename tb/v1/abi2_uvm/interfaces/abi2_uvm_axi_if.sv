`timescale 1ns/1ps
// HDL interface: fixed ABI2 AXI4 profile, not a UVM component.
interface abi2_uvm_axi_if(input logic clk);
  logic rst_n;
  logic [0:0] arid, rid, awid, bid;
  logic [63:0] araddr, rdata, awaddr, wdata;
  logic [7:0] arlen, awlen, wstrb;
  logic [2:0] arsize, awsize, arprot, awprot;
  logic [1:0] arburst, awburst, rresp, bresp;
  logic arlock, awlock;
  logic [3:0] arcache, awcache, arqos, awqos;
  logic arvalid, arready, rvalid, rready, rlast;
  logic awvalid, awready, wvalid, wready, wlast, bvalid, bready;

  // Test-only coordination; no connection to production DUT ports.
  bit selftest_start = 0;
  bit selftest_done = 0;
  int unsigned selftest_checks = 0;

  // Both components observe the values that actually handshook at the edge.
  clocking mon_cb @(posedge clk);
    default input #1step;
    input rst_n;
    input arid, araddr, arlen, arsize, arburst, arlock, arcache, arprot, arqos;
    input arvalid, arready, rid, rdata, rresp, rlast, rvalid, rready;
    input awid, awaddr, awlen, awsize, awburst, awlock, awcache, awprot, awqos;
    input awvalid, awready, wdata, wstrb, wlast, wvalid, wready;
    input bid, bresp, bvalid, bready;
  endclocking
endinterface
