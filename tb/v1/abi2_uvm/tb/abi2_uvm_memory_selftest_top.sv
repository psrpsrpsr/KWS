`timescale 1ns/1ps
module abi2_uvm_memory_selftest_top;
  import uvm_pkg::*;
  import abi2_uvm_memory_pkg::*;
  logic clk=0;
  always #5 clk=~clk;
  abi2_uvm_axi_if bus(clk);

  initial begin
    uvm_config_db#(virtual abi2_uvm_axi_if)::set(null,"uvm_test_top","vif",bus);
    run_test("abi2_uvm_memory_selftest");
  end

  task automatic send_ar(input logic [63:0] addr,input int beats);
    @(negedge clk); bus.araddr=addr; bus.arlen=beats-1; bus.arvalid=1;
    do @(posedge clk); while (!(bus.arvalid && bus.arready));
    @(negedge clk); bus.arvalid=0;
  endtask

  task automatic read_burst(input logic [63:0] addr,input int beats);
    send_ar(addr,beats);
    for (int i=0;i<beats;i++) begin
      // Each beat, including the final beat, is deliberately stalled.
      wait(bus.rvalid===1'b1);
      repeat(2) @(posedge clk);
      @(negedge clk); bus.rready=1;
      do @(posedge clk); while (!(bus.rvalid && bus.rready));
      if (bus.rid!==0 || bus.rresp!==0 || bus.rlast!==(i==beats-1))
        $fatal(1,"HDL master read framing mismatch beat %0d",i);
      bus.selftest_checks++;
      @(negedge clk); bus.rready=0;
    end
  endtask

  task automatic write_burst(input logic [63:0] addr,input int beats);
    @(negedge clk); bus.awaddr=addr; bus.awlen=beats-1; bus.awvalid=1;
    do @(posedge clk); while (!(bus.awvalid && bus.awready));
    @(negedge clk); bus.awvalid=0;
    for (int i=0;i<beats;i++) begin
      bus.wdata=64'h8070605040302010+i;
      bus.wstrb=(i==1)?8'h0f:((i==2)?8'h00:8'hff);
      bus.wlast=(i==beats-1); bus.wvalid=1;
      do @(posedge clk); while (!(bus.wvalid && bus.wready));
      @(negedge clk); bus.wvalid=0;
    end
    wait(bus.bvalid===1'b1);
    repeat(3) @(posedge clk);
    @(negedge clk); bus.bready=1;
    do @(posedge clk); while (!(bus.bvalid && bus.bready));
    if (bus.bid!==0 || bus.bresp!==0) $fatal(1,"HDL master B response mismatch");
    @(negedge clk); bus.bready=0;
  endtask

  initial begin
    bus.rst_n=0;
    bus.arid=0; bus.araddr=0; bus.arlen=0; bus.arsize=3; bus.arburst=1;
    bus.arlock=0; bus.arcache=0; bus.arprot=0; bus.arqos=0; bus.arvalid=0; bus.rready=0;
    bus.awid=0; bus.awaddr=0; bus.awlen=0; bus.awsize=3; bus.awburst=1;
    bus.awlock=0; bus.awcache=0; bus.awprot=0; bus.awqos=0; bus.awvalid=0;
    bus.wdata=0; bus.wstrb=0; bus.wlast=0; bus.wvalid=0; bus.bready=0;
    wait(bus.selftest_start);
    repeat(4) @(posedge clk);
    // Reset changes off both sampling and driver edges.
    #1 bus.rst_n=1;
    read_burst(64'h0000_0001_0000_2000,16);
    read_burst(64'h0000_0000_0000_2000,1);
    read_burst(64'h0000_0002_0000_0ff8,1);
    read_burst(64'h0000_0002_0000_1000,1);
    write_burst(64'h0000_0003_0000_3000,16);
    read_burst(64'h0000_0003_0000_3000,16);
    write_burst(64'h0000_0000_0000_3000,1);
    read_burst(64'h0000_0000_0000_3000,1);
    // Interrupt an accepted read with RVALID stalled. No beat is accepted.
    send_ar(64'h0000_0001_0000_2000,16);
    wait(bus.rvalid===1'b1);
    repeat(3) @(posedge clk);
    #1 bus.rst_n=0;
    repeat(3) @(posedge clk);
    #1 bus.rst_n=1;
    read_burst(64'h0000_0001_0000_2000,1);
    @(negedge clk); bus.selftest_done=1;
  end
endmodule
