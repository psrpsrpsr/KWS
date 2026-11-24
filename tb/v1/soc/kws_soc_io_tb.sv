`timescale 1ns/1ps
module kws_soc_io_tb;
  import kws_soc_pkg::*;
  logic clk=0,src_clk=0,src_enable=0,rst=0;
  always #5 clk=~clk;
  always #7 if(src_enable) src_clk=~src_clk;
  logic [48:0] src_data,dst_data;
  logic src_valid=0,src_ready,dst_valid,dst_ready,empty,attached;
  logic begin_session=0,drain=0,channel=0,high=0,allow=0;
  localparam logic [31:0] PRE_WRAP_SEQ=32'h1234ffff;
  localparam logic [31:0] POST_WRAP_SEQ=32'h12350000;
  logic [31:0] seq=PRE_WRAP_SEQ;
  logic [63:0] slots,samples;
  logic pcm_valid,pcm_ready,fault,idle;
  logic [15:0] pcm;
  integer cycles=0,received=0,stalls=0,base_value=200;
  logic [1023:0] desc;
  logic [63:0] desc_addr=64'h1c010000,ring_addr,control_addr;
  logic [31:0] error,ring_slots,limit,clkcfg;
  logic pcm_high,selected_channel;
  kws_i2s_async_fifo #(.ADDR_BITS(3)) u_fifo(
    .rst_ni(rst),.src_clk_i(src_clk),.dst_clk_i(clk),.src_data_i(src_data),
    .src_valid_i(src_valid),.src_ready_o(src_ready),.dst_data_o(dst_data),
    .dst_valid_o(dst_valid),.dst_ready_i(dst_ready),.dst_empty_o(empty),.attached_o(attached));
  kws_pcm_format_adapter u_format(
    .clk_i(clk),.rst_ni(rst),.begin_i(begin_session),.drain_i(drain),
    .expected_seq_i(seq[15:0]),.channel_i(channel),.high_half_i(high),
    .valid_i(dst_valid),.ready_o(dst_ready),.data_i(dst_data),
    .pcm_valid_o(pcm_valid),.pcm_ready_i(pcm_ready),.pcm_o(pcm),
    .fault_o(fault),.slots_o(slots),.samples_o(samples),.idle_o(idle));
  kws_soc_descriptor_decode u_desc(.descriptor_i(desc),.descriptor_addr_i(desc_addr),
    .generation_i(32'd7),.error_o(error),.ring_addr_o(ring_addr),.control_addr_o(control_addr),
    .ring_slots_o(ring_slots),.sample_limit_o(limit),.i2s_clkcfg_o(clkcfg),
    .pcm_high_o(pcm_high),.channel_o(selected_channel));
  assign pcm_ready=allow&&(cycles%7!=0)&&(cycles%7!=1);
  always @(posedge clk) begin
    if(rst) begin
      cycles<=cycles+1;
      if(pcm_valid&&pcm_ready) begin
        if(pcm!==16'(base_value+received)) $fatal(1,"PCM order/data got=%h index=%0d",pcm,received);
        received<=received+1;
      end
    end
  end
  always @(posedge src_clk) if(rst&&src_valid&&!src_ready) stalls<=stalls+1;
  task automatic send(input integer i,input logic [31:0] session_seq);
    @(negedge src_clk);
    src_data={session_seq[15:0],1'(i%2),16'(500+i/2),16'(200+i/2)};src_valid=1;
    do @(posedge src_clk);while(!src_ready);
    @(negedge src_clk);src_valid=0;
  endtask
  task automatic check_error(input logic [31:0] expected);
    #1;if(error!==expected)$fatal(1,"descriptor error got=%h expected=%h",error,expected);
  endtask
  initial begin
    desc=0;
    desc[DESC_W_MAGIC*32+:32]=DESC_MAGIC;desc[DESC_W_VERSION*32+:32]=ABI_VERSION;
    desc[DESC_W_BYTES*32+:32]=DESC_BYTES;desc[DESC_W_MODEL*32+:32]=MODEL_ID;
    desc[DESC_W_PROGRAM*32+:32]=PROGRAM_ID;desc[DESC_W_GENERATION*32+:32]=7;
    desc[DESC_W_SAMPLE_RATE*32+:32]=SAMPLE_RATE;
    desc[DESC_W_RING_LO*32+:32]=32'h1c011000;desc[DESC_W_RING_SLOTS*32+:32]=32;
    desc[DESC_W_CONTROL_LO*32+:32]=32'h1c010080;
    check_error(ERR_NONE);
    desc[DESC_W_I2S_CLKCFG*32+:32]=32'h01000000;check_error(ERR_FORMAT);
    desc[DESC_W_I2S_CLKCFG*32+:32]=0;check_error(ERR_NONE);
    for(integer hi=0;hi<256;hi++) begin
      for(integer low=0;low<2;low++) begin
        desc[DESC_W_I2S_CLKCFG*32+:32]=(32'(hi)<<24)|32'(low);
        check_error((hi==0 || (hi==48 && low==0)) ? ERR_NONE : ERR_FORMAT);
      end
    end
    desc[DESC_W_I2S_CLKCFG*32+:32]=32'h30000000;
    for(integer bitnum=0;bitnum<24;bitnum++) begin
      desc[DESC_W_I2S_CLKCFG*32+:32]=32'h30000000|(32'd1<<bitnum);
      check_error(ERR_FORMAT);
    end
    begin
      logic [31:0] random_value;
      random_value=32'h20261105;
      for(integer n=0;n<100000;n++) begin
        random_value=random_value*32'd1664525+32'd1013904223;
        desc[DESC_W_I2S_CLKCFG*32+:32]=random_value;
        check_error((random_value[31:24]==0 || random_value==32'h30000000) ? ERR_NONE : ERR_FORMAT);
      end
    end
    desc[DESC_W_I2S_CLKCFG*32+:32]=32'h30000000;
    desc[DESC_W_VERSION*32+:32]=32'h00010000;check_error(ERR_DESCRIPTOR);
    desc[DESC_W_VERSION*32+:32]=32'h00010001;check_error(ERR_DESCRIPTOR);
    desc[DESC_W_VERSION*32+:32]=STR1_SESSION_ABI_VERSION;
    desc[DESC_W_I2S_CLKCFG*32+:32]=0;
    desc[DESC_W_RING_HI*32+:32]=1;check_error(ERR_ADDRESS);desc[DESC_W_RING_HI*32+:32]=0;
    desc[DESC_W_RING_SLOTS*32+:32]=32'h80000000;check_error(ERR_ADDRESS);
    desc[DESC_W_RING_SLOTS*32+:32]=3;check_error(ERR_ADDRESS);desc[DESC_W_RING_SLOTS*32+:32]=32;
    desc[DESC_W_CONTROL_LO*32+:32]=32'h1c011000;check_error(ERR_ADDRESS);
    desc[DESC_W_CONTROL_LO*32+:32]=32'h1c010080;
    desc[DESC_W_PCM_FORMAT*32+:32]=2;check_error(ERR_FORMAT);desc[DESC_W_PCM_FORMAT*32+:32]=0;
    desc[DESC_W_GENERATION*32+:32]=8;check_error(ERR_IDENTITY);desc[DESC_W_GENERATION*32+:32]=7;
    desc[31*32+:32]=1;check_error(ERR_DESCRIPTOR);desc[31*32+:32]=0;check_error(ERR_NONE);
    repeat(4)@(negedge clk);rst=1;
    repeat(6)@(negedge clk);
    if(!attached||src_ready)$fatal(1,"attached must not depend on a running source clock");
    begin_session=1;@(negedge clk);begin_session=0;src_enable=1;
    fork
      begin for(integer i=0;i<64;i++)send(i,PRE_WRAP_SEQ);end
      begin repeat(100)@(negedge clk);allow=1;end
    join
    // Empty alone may precede visibility of the final right-slot Gray pointer.
    wait(slots==64&&samples==32&&empty&&idle);@(negedge clk);
    if(fault||received!=32||slots!=64||stalls==0)$fatal(1,"FIFO/PCM coverage failed");
    @(negedge src_clk);src_enable=0;
    repeat(12)@(negedge clk);if(!attached||!empty)$fatal(1,"source stop drain failed");
    seq=POST_WRAP_SEQ;high=1;base_value=500;received=0;begin_session=1;
    @(negedge clk);begin_session=0;src_enable=1;
    for(integer i=0;i<16;i++)send(i,POST_WRAP_SEQ);
    wait(slots==16&&samples==8&&empty&&idle);@(negedge clk);
    if(fault||received!=8)$fatal(1,"wrapped tag or high-half extraction failed");
    send(0,PRE_WRAP_SEQ);wait(fault);@(negedge clk);
    if(samples!=8||pcm_valid)$fatal(1,"old session slot reached PCM");
    $display("FIFO_TAG_WRAP_PASS pre=%h post=%h old_session_rejected=1",PRE_WRAP_SEQ,POST_WRAP_SEQ);
    $display("kws_soc_io_tb PASS low_samples=32 high_samples=8 descriptor_checks=11 source_stalls=%0d",stalls);$finish;
  end
  initial begin #1000000;$fatal(1,"IO watchdog");end
endmodule
