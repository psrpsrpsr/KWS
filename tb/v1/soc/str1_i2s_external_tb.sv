`timescale 1ns/1ps
module str1_i2s_external_tb;
  logic clk=0,rst=0;
  always #20 clk=~clk;
  logic managed=1,stop_req=0,valid=0,rwn=0;
  logic [4:0]addr=0;logic[31:0]wdata=0,rdata;logic ready,error;
  logic stream_clk,stream_valid,channel,active,stream_fault,idle,supported,stop_ack,fault;
  logic [31:0]data,seq;
  logic [63:0]words,count;
  integer checks=0;
  logic [31:0]low_word,high_word,seq_word;
  str1_i2s_device #(.EXTERNAL_CLOCK(1),.EXT_TIMEOUT(256)) u_device(.sys_clk_i(clk),.rst_ni(rst),.managed_i(managed),.stop_req_i(stop_req),
    .cfg_valid_i(valid),.cfg_rwn_i(rwn),.cfg_addr_i(addr),.cfg_data_i(wdata),.cfg_be_i(4'hf),
    .cfg_ready_o(ready),.cfg_error_o(error),.cfg_data_o(rdata),.stream_available_i(1'b1),.stream_ready_i(1'b1),
    .stream_clk_o(stream_clk),.stream_data_o(data),.stream_seq_o(seq),.stream_valid_o(stream_valid),
    .stream_channel_o(channel),.stream_active_o(active),.stream_fault_o(stream_fault),
    .idle_o(idle),.supported_o(supported),.stop_ack_o(stop_ack),.fault_o(fault),
    .serial_word_count_o(words),.source_count_o(count));
  task automatic check(input logic ok,input string why);
    if(ok!==1'b1)$fatal(1,"I2S device: %s",why);
    checks++;
  endtask
  task automatic write_cfg(input logic[6:0]offset,input logic[31:0]value);
    @(negedge clk);addr=offset[6:2];wdata=value;rwn=0;valid=1;
    do @(posedge clk);while(!ready);
    check(!error,$sformatf("legal configuration write offset=%h",offset));
    @(negedge clk);valid=0;
  endtask
  task automatic read_cfg(input logic[6:0]offset,output logic[31:0]value);
    @(negedge clk);addr=offset[6:2];rwn=1;valid=1;
    do @(posedge clk);while(!ready);
    check(!error,"legal configuration read");value=rdata;
    @(negedge clk);valid=0;
  endtask
  initial begin
    repeat(8)@(negedge clk);rst=1;wait(idle);
    write_cfg('h28,32'h00001f00);write_cfg('h2c,0);write_cfg('h30,0);write_cfg('h34,0);
    write_cfg('h20,32'h30000000);write_cfg('h24,32'h80001f00);wait(supported&&idle);
    write_cfg('h50,1);wait(words>=4);
    check(!u_device.bclk_oe&&!u_device.ws_oe,"external mode never drives clock pads");
    @(negedge u_device.periph_clk);u_device.periph_enable=0;
    wait(words>=32);write_cfg('h48,1);wait(idle&&!active);
    read_cfg('h58,low_word);read_cfg('h60,high_word);read_cfg('h5c,seq_word);
    check(words>=32&&count==words&&{high_word,low_word}==count&&!fault&&!stream_fault,"STOP retires every real serial word");
    check(seq_word==1,"first serial session sequence");
    write_cfg('h50,1);wait(words>=8);@(negedge clk);stop_req=1;
    wait(stop_ack&&idle&&!active);read_cfg('h58,low_word);read_cfg('h60,high_word);read_cfg('h5c,seq_word);
    check(words>=8&&count==words&&{high_word,low_word}==count&&!fault&&!stream_fault,"external reclaim retires real source");
    check(seq_word==2,"restart serial session sequence");
    @(negedge clk);stop_req=0;
    write_cfg('h50,1);wait(words>=8);
    @(negedge u_device.ext_clk);u_device.external_enable=0;
    wait(stream_fault);repeat(300)@(negedge clk);
    check(active&&!idle&&!stop_ack&&fault,"lost BCLK reports fault and retains isolation");
    stop_req=1;repeat(20)@(negedge clk);
    check(!stop_ack,"lost BCLK must not fabricate reclaim ACK");
    u_device.external_enable=1;
    wait(stop_ack&&idle&&!active);
    check(stream_fault,"fault remains visible after real drain");
    @(negedge clk);stop_req=0;write_cfg('h50,1);wait(words>=8);
    check(!stream_fault,"new explicit session clears old fault after recovery");
    write_cfg('h48,1);wait(idle&&!active);
    write_cfg('h50,1);wait(words>=8);
    @(posedge u_device.ext_clk);u_device.external_enable=0;
    wait(stream_fault);
    check(active&&!idle,"stuck-high BCLK also retains isolation");
    @(negedge clk);rst=0;u_device.periph_enable=1;
    repeat(8)@(negedge clk);rst=1;
    wait(idle&&!active);
    check(!fault&&!stream_fault,"system reset recovers without external BCLK");
    $display("str1_i2s_external_tb PASS checks=%0d",checks);$finish;
  end
  initial begin #10000000;$fatal(1,"external I2S watchdog");end
endmodule
