`timescale 1ns/1ps

// Independent selftest slave, deliberately not the production AXI-Lite adapter.
// READY opens every fourth cycle to exercise stalled master payloads. WSTRB
// merges into ordinary memory; unaligned accesses return SLVERR with zero RDATA.
module abi2_uvm_axil_selftest_slave(abi2_uvm_axil_if bus);
  logic [31:0] memory[0:1023];
  logic aw_pending,w_pending;
  logic [11:0] held_address;
  logic [31:0] held_data;
  logic [3:0] held_strobe;
  logic [1:0] slot;
  assign bus.awready=bus.rst_ni && !bus.flush_i && !aw_pending && !bus.bvalid && slot==2'd3;
  assign bus.wready=bus.rst_ni && !bus.flush_i && !w_pending && !bus.bvalid && slot==2'd3;
  assign bus.arready=bus.rst_ni && !bus.flush_i && !bus.rvalid && slot==2'd3;
  always @(posedge bus.clk_i) begin
    if(!bus.rst_ni || bus.flush_i) begin
      slot<=0; aw_pending<=0; w_pending<=0;
      held_address<=0; held_data<=0; held_strobe<=0;
      bus.bvalid<=0; bus.bresp<=0; bus.rvalid<=0; bus.rresp<=0; bus.rdata<=0;
      for(int i=0;i<1024;i++) memory[i]<=0;
    end else begin
      slot<=slot+1'b1;
      if(bus.awvalid && bus.awready) begin aw_pending<=1; held_address<=bus.awaddr; end
      if(bus.wvalid && bus.wready) begin w_pending<=1; held_data<=bus.wdata; held_strobe<=bus.wstrb; end
      if(bus.bvalid && bus.bready) bus.bvalid<=0;
      if(aw_pending && w_pending && !bus.bvalid) begin
        if(held_address[1:0]==0) begin
          for(int i=0;i<4;i++)
            if(held_strobe[i]) memory[held_address>>2][i*8+:8]<=held_data[i*8+:8];
          bus.bresp<=0;
        end else bus.bresp<=2'b10;
        bus.bvalid<=1; aw_pending<=0; w_pending<=0;
      end
      if(bus.rvalid && bus.rready) bus.rvalid<=0;
      if(bus.arvalid && bus.arready) begin
        bus.rvalid<=1;
        bus.rresp<=(bus.araddr[1:0]==0) ? 2'b00 : 2'b10;
        bus.rdata<=(bus.araddr[1:0]==0) ? memory[bus.araddr>>2] : 32'b0;
      end
    end
  end
endmodule

module abi2_uvm_axil_selftest_top;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  `include "uvm_macros.svh"
  logic clk=0;
  always #5 clk=~clk;
  abi2_uvm_axil_if bus(clk);
  abi2_uvm_axil_selftest_slave slave(bus);
  initial begin
    bus.rst_ni=0; bus.flush_i=0;
    repeat(4) @(negedge clk);
    bus.rst_ni=1;
  end
  initial begin
    uvm_config_db#(virtual abi2_uvm_axil_if)::set(null,"uvm_test_top","vif",bus);
    run_test("abi2_uvm_axil_selftest");
  end
  // Verification harness timeout, not a new hardware watchdog requirement.
  initial begin
    #100000;
    `uvm_fatal("AXIL_TB_TIMEOUT", "Selftest did not account for all transfers before 100 us")
  end
endmodule
