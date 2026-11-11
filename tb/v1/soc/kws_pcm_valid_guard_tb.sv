`timescale 1ns/1ps
module kws_pcm_valid_guard_tb;
 logic clk=0,rst=0,valid=0,ready,pv,pr=0,fault,idle;
 logic [64:0] data='x;
 logic [15:0] pcm;
 logic [63:0] slots,samples;
 always #5 clk=~clk;
 kws_pcm_format_adapter dut(.clk_i(clk),.rst_ni(rst),.begin_i(1'b0),.drain_i(1'b0),
   .expected_seq_i(32'd44),.channel_i(1'b0),.high_half_i(1'b0),
   .valid_i(valid),.ready_o(ready),.data_i(data),.pcm_valid_o(pv),.pcm_ready_i(pr),
   .pcm_o(pcm),.fault_o(fault),.slots_o(slots),.samples_o(samples),.idle_o(idle));
 initial begin
  #23;rst=1;
  repeat(20)begin
   @(posedge clk);#1;
   if(slots!==0||samples!==0||fault!==0||pv!==0)$fatal(1,"INVALID_FIFO_WORD_CONSUMED");
  end
  @(negedge clk);valid=1;data={32'd44,1'b0,32'h00001234};
  @(posedge clk);#1;
  if(!pv||pcm!==16'h1234||slots!==1||samples!==0||fault)$fatal(1,"VALID_WORD_NOT_CAPTURED");
  @(negedge clk);valid=0;data='x;
  repeat(20)begin
   @(posedge clk);#1;
   if(!pv||pcm!==16'h1234||slots!==1||samples!==0||fault)$fatal(1,"PCM_STALL_CHANGED");
  end
  @(negedge clk);valid=1;data={32'd44,1'b1,32'habcd9876};pr=1;
  @(posedge clk);#1;
  if(pv||slots!==2||samples!==1||fault)$fatal(1,"RIGHT_SLOT_OR_RETIRE_ERROR");
  @(negedge clk);valid=0;data='x;
  repeat(20)begin
   @(posedge clk);#1;
   if(pv||slots!==2||samples!==1||fault)$fatal(1,"INVALID_FIFO_WORD_CONSUMED");
  end
  $display("PCM_VALID_GUARD_PASS");$finish;
 end
 initial begin #10000;$fatal(1,"watchdog");end
endmodule
