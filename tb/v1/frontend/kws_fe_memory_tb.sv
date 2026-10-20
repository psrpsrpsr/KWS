`timescale 1ns/1ps
module kws_fe_memory_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,req=0,ready,write=0,rsp,consume=0,error;
  logic [2:0] addr=0;logic [15:0] data=0,q;logic [31:0] tag=0,rtag;
  integer checks=0;
  kws_fe_sram_sp #(.DATA_W(16),.ADDR_W(3),.DEPTH(7)) dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(req),.req_ready_o(ready),
    .write_i(write),.addr_i(addr),.wdata_i(data),.tag_i(tag),
    .rsp_valid_o(rsp),.rsp_ready_i(consume),.rdata_o(q),.error_o(error),.tag_o(rtag));
  task automatic access_mem(input bit w,input integer a,input logic[15:0] d,input bit e,input logic[15:0] expected);
    begin
      @(negedge clk);req=1;write=w;addr=a;data=d;tag++;
      @(posedge clk);if(!ready) $fatal(1,"request not ready");
      @(negedge clk);req=0;
      if(!rsp || error!==e || rtag!==tag || q!==expected) $fatal(1,"memory response mismatch");
      repeat(4) begin @(negedge clk);if(!rsp||ready||rtag!==tag||q!==expected||error!==e) $fatal(1,"held memory response");end
      consume=1;@(negedge clk);consume=0;if(rsp) $fatal(1,"memory response did not retire");checks++;
    end
  endtask
  initial begin
    repeat(3) @(negedge clk);rst_n=1;
    for(integer i=0;i<7;i++) access_mem(1,i,16'h8100+i,0,0);
    for(integer i=0;i<7;i++) access_mem(0,i,0,0,16'h8100+i);
    access_mem(1,7,16'hffff,1,0);access_mem(0,7,0,1,0);
    // Cancellation drops response, but never rolls back a committed write.
    for(integer mode=0;mode<2;mode++) begin
      @(negedge clk);req=1;write=1;addr=3;data=16'h9100+mode;tag++;
      @(posedge clk);if(!ready) $fatal(1,"cancel setup");
      @(negedge clk);req=0;if(!rsp) $fatal(1,"missing write ack before cancel");
      if(mode==0) flush=1;else rst_n=0;
      @(negedge clk);flush=0;rst_n=1;if(rsp) $fatal(1,"stale SRAM response");
      access_mem(0,3,0,0,16'h9100+mode);
    end
    $display("FE_MEMORY_PASS checks=%0d flush=1 reset=1 pending=0",checks);$finish;
  end
  initial begin #1000000;$fatal(1,"memory watchdog");end
endmodule
