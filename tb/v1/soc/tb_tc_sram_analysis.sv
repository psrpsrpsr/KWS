`timescale 1ns/1ps
module tb_tc_sram_analysis #(parameter LATENCY=1);
 logic clk=0, rst=0, req=0, we=0;
 logic [5:0] addr=0;
 logic [31:0] wd=0;
 logic [3:0] be=0;
 wire [31:0] actual, reference;
 always #5 clk=~clk;
 tc_sram #(.NumWords(64),.DataWidth(32),.NumPorts(1),.Latency(LATENCY)) dut
 (.clk_i(clk),.rst_ni(rst),.req_i(req),.we_i(we),.addr_i(addr),.wdata_i(wd),.be_i(be),.rdata_o(actual));
 tc_sram_reference #(.NumWords(64),.DataWidth(32),.NumPorts(1),.Latency(LATENCY)) golden
 (.clk_i(clk),.rst_ni(rst),.req_i(req),.we_i(we),.addr_i(addr),.wdata_i(wd),.be_i(be),.rdata_o(reference));
 task step(input bit r,input bit w,input logic[5:0] a,input logic[31:0] d,input logic[3:0] b);
  @(negedge clk);req=r;we=w;addr=a;wd=d;be=b;
  @(posedge clk);#1;
  if(actual !== reference) $fatal(1,"mismatch a=%h actual=%h reference=%h",a,actual,reference);
 endtask
 initial begin
  #2;rst=1;#1;rst=0;#4;rst=1;
  for(int i=0;i<64;i++) begin
    if (dut.sram[i] !== 32'bx || golden.sram[i] !== 32'bx)
      $fatal(1,"uninitialized memory was sanitized");
  end
  repeat(4) step(1,0,9,0,0);
  if(actual !== 32'bx) $fatal(1,"uninitialized read was sanitized");
  for(int i=0;i<64;i++) step(1,1,i,32'h10203040+i,15);
  for(int i=0;i<64;i++) step(1,0,i,0,0);
  for(int b=0;b<16;b++) begin
   step(1,0,7,0,0);step(1,1,7,32'hAABBCCDD,b);step(0,0,0,0,0);step(1,0,7,0,0);
  end
  for(int i=0;i<10000;i++) begin
   step($urandom_range(0,1),$urandom_range(0,1),$urandom_range(0,63),$urandom,$urandom_range(0,15));
   if(i%97==0) begin
    #1;rst=0;#1;if(actual !== reference)$fatal(1,"reset changed data");
    repeat(2) step(1,1,7,32'hDEADBEEF,15);
    @(negedge clk);rst=1;
   end
  end
  $display("TC_SRAM_ANALYSIS_PASS randomized=10000 masks=16 reset_tests=104");$finish;
 end
endmodule
