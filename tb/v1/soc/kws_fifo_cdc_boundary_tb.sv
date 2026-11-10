`timescale 1ns/1ps
module kws_fifo_cdc_boundary_tb;
  logic rst=0,src=0,dst=0,src_run=1,dst_run=1;
  always #7 if(src_run)src=~src;
  always #11 if(dst_run)dst=~dst;
  logic sv=0,sr,dv,dr=0,empty,attached;
  logic [64:0] sd=0,dd;
  logic [64:0] expected[$];
  logic [64:0] taken;
  integer sent=0,received=0,epoch=0;
  bit drive=0,consume=0,stalled=0;
  logic [64:0] stalled_data;
  kws_i2s_async_fifo #(.ADDR_BITS(3)) dut(.rst_ni(rst),.src_clk_i(src),.dst_clk_i(dst),
    .src_data_i(sd),.src_valid_i(sv),.src_ready_o(sr),.dst_data_o(dd),
    .dst_valid_o(dv),.dst_ready_i(dr),.dst_empty_o(empty),.attached_o(attached));
  always @(negedge src)begin sv=rst&&drive;sd={1'b0,32'(epoch),32'(sent)};end
  always @(negedge dst)dr=rst&&consume;
  always @(posedge src)if(rst&&sv&&sr)begin expected.push_back(sd);sent++;end
  always @(posedge dst)begin
    if(!rst)stalled=0;
    else begin
      if(stalled && (!dv || dd!==stalled_data))$fatal(1,"stalled payload changed");
      if(dv&&dr)begin
        if(expected.size()==0)$fatal(1,"read before accepted write");
        taken=expected.pop_front();if(dd!==taken)$fatal(1,"FIFO data/order mismatch");received++;
      end
      stalled=dv&&!dr;stalled_data=dd;
    end
  end
  initial begin
    #41;rst=1;drive=1;
    wait(sent==8);repeat(8)@(negedge src);
    if(sr||expected.size()!=8)$fatal(1,"full boundary");
    @(negedge src);src_run=0;drive=0;consume=1;
    wait(received==8);repeat(8)@(negedge dst);
    if(!empty||dv)$fatal(1,"drain with source clock stopped");
    src_run=1;drive=1;wait(received>=50);
    @(negedge dst);dst_run=0;consume=0;
    wait(!sr);repeat(8)@(negedge src);
    // A system reset while destination clock is absent starts a new epoch.
    rst=0;drive=0;sv=0;expected.delete();sent=0;received=0;epoch++;
    repeat(5)@(negedge src);rst=1;
    repeat(5)@(negedge src);dst_run=1;drive=1;consume=1;
    wait(received>=100);@(negedge src);drive=0;sv=0;
    wait(expected.size()==0);repeat(8)@(negedge dst);
    if(!empty||dv||received!=sent)$fatal(1,"final drain");
    $display("FIFO_CDC_BOUNDARY_PASS sent=%0d received=%0d",sent,received);$finish;
  end
  initial begin #100000;$fatal(1,"FIFO boundary watchdog");end
endmodule
