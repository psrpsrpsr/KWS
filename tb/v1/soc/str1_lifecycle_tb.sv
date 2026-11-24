`timescale 1ns/1ps
module str1_lifecycle_tb;
  import kws_soc_pkg::*;
  logic clk=0,rst=0;
  always #5 clk=~clk;
  integer checks=0;
  task automatic check(input logic ok,input string why);
    if(ok!==1'b1)$fatal(1,"STR1 lifecycle: %s",why);
    checks++;
  endtask

  // Real serial receiver, accelerated only by depositing a near-wrap counter.
  logic sd=0,ws=1,arm=0,src_stop=0,src_ready=1;
  logic ack,stopped,src_fault,drain,drained,src_valid,src_channel;
  logic [31:0] src_data,src_seq;
  logic [63:0] produced;
  integer source_words=0;
  i2s_rx_lifecycle u_rx(.sck_i(clk),.rstn_i(rst),.sd_i(sd),.ws_i(ws),
    .arm_toggle_i(arm),.stop_i(src_stop),.fifo_empty_i(1'b1),.drain_ack_i(drain),
    .budget_i(32'd0),.continuous_i(1'b1),.seq_i(32'hffffffff),
    .channel_o(src_channel),.seq_o(src_seq),.arm_ack_o(ack),.stopped_o(stopped),
    .fault_o(src_fault),.drain_toggle_o(drain),.drained_o(drained),
    .produced_o(produced),.data_o(src_data),.valid_o(src_valid),.ready_i(src_ready));
  always @(posedge clk)if(rst&&src_valid&&src_ready)begin
    check(src_seq==32'hffffffff,"session token preserved at uint32 boundary");
    check(src_channel==1'(source_words%2),"left/right retirement order");
    case(source_words)
      0:check(src_data==32'h12345678,"serial word zero exact");
      1:check(src_data==32'h89abcdef,"serial word one exact");
      2:check(src_data==32'h76543210,"serial word two exact");
      default:check(0,"unexpected source word");
    endcase
    source_words++;
  end
  task automatic serial_word(input logic [31:0] word);
    for(integer bitno=31;bitno>=0;bitno--)begin
      @(negedge clk);sd=word[bitno];
      @(posedge clk);
    end
  endtask

  logic fmt_begin=0,fmt_valid=0,fmt_ready,pcm_valid,fmt_fault,fmt_idle;
  logic [48:0] fmt_data=0;
  logic [15:0] pcm;
  logic [63:0] slots,samples;
  kws_pcm_format_adapter u_fmt(.clk_i(clk),.rst_ni(rst),.begin_i(fmt_begin),.drain_i(1'b0),
    .expected_seq_i(16'hffff),.channel_i(1'b0),.high_half_i(1'b0),
    .valid_i(fmt_valid),.ready_o(fmt_ready),.data_i(fmt_data),.pcm_valid_o(pcm_valid),
    .pcm_ready_i(1'b1),.pcm_o(pcm),.fault_o(fmt_fault),.slots_o(slots),.samples_o(samples),.idle_o(fmt_idle));
  task automatic format_slot(input logic channel,input logic [31:0] word);
    @(negedge clk);fmt_valid=1;fmt_data={16'hffff,channel,word};
    do @(posedge clk);while(!fmt_ready);
    @(negedge clk);fmt_valid=0;
  endtask

  logic begin_valid=0,begin_ready,finish=0,abort_req=0,running,stop_req,idle,done,sealed,done_ready=0,final_failed;
  logic [31:0] external_error=0,error,producer,seq=9;
  logic [63:0] accepted_samples=64'h123456780000002a,retired_slots=64'habcdef0100000054;
  logic lv=0,lr,last=0;logic [63:0] ld=0;logic [31:0] window_id=100;
  logic qv,qr,qw,rv=0,rr,stall=0,pending=0;
  logic [63:0] qa;logic [4:0] qb;logic [1023:0] qd,rd=0;logic [127:0] qs;
  logic [1:0] rp=0;
  integer delay_q=0,final_writes=0,record_writes=0,producer_writes=0;
  logic inject_final_error=0;
  logic [31:0] consumer_response=0;
  logic [255:0] published_final=0,held_final=0;
  kws_stream_result_writer #(.POLL_CYCLES(50000)) u_writer(
    .clk_i(clk),.rst_ni(rst),.begin_valid_i(begin_valid),.begin_ready_o(begin_ready),
    .ring_addr_i(64'h1c011000),.control_addr_i(64'h1c010080),.ring_slots_i(32'd8),
    .generation_i(32'd7),.task_seq_i(seq),.finish_i(finish),.abort_i(abort_req),
    .terminal_error_i(external_error),.i2s_seq_i(32'hffffffff),.samples_i(accepted_samples),.retired_slots_i(retired_slots),
    .running_o(running),.stop_o(stop_req),.idle_o(idle),.done_valid_o(done),.terminal_sealed_o(sealed),.done_ready_i(done_ready),
    .final_write_failed_o(final_failed),
    .error_o(error),.producer_o(producer),.logits_valid_i(lv),.logits_ready_o(lr),.logits_data_i(ld),
    .logits_last_i(last),.window_end_i(window_id),.startup_i(1'b0),.req_valid_o(qv),.req_ready_i(qr),
    .req_write_o(qw),.req_addr_o(qa),.req_beats_o(qb),.req_data_o(qd),.req_strb_o(qs),
    .rsp_valid_i(rv),.rsp_ready_o(rr),.rsp_data_i(rd),.rsp_resp_i(rp));
  assign qr=rst&&!pending&&!rv&&!stall;
  always @(posedge clk)if(rst)begin
    if(qv&&qr)begin
      pending<=1;delay_q<=2;rd<=0;rp<=0;
      if(!qw)begin
        check(qa==64'h1c010080||qa==64'h1c010088,"expected control read");
        if(qa==64'h1c010080)rd[63:0]<={seq,32'd7};
        else rd[63:0]<={32'd0,consumer_response};
      end else if(qa==64'h1c010090)begin
        if(qb==1)begin producer_writes++;check(record_writes>=producer_writes,"record response before producer");end
        else begin
          check(qb==4&&qs[31:0]==32'hffffffff,"full NPU-owned 32-byte control write");
          if(qd[63:32]!=STATUS_RUNNING)begin
            check(qd[(CTRL_I2S_SEQ-CTRL_PRODUCER)*8+:32]===32'hffffffff,
                  "software control record preserves all 32 bits of I2S sequence");
            final_writes++;published_final<=qd[255:0];
            rp<=inject_final_error?2'b10:2'b00;
          end
        end
      end else begin
        check(qa>=64'h1c011000&&qa<64'h1c011080&&qb==2&&qs==128'hffff,"bounded compact record address/strobes");
        record_writes++;
      end
    end
    if(pending)begin
      if(delay_q!=0)delay_q<=delay_q-1;
      else begin pending<=0;rv<=1;end
    end
    if(rv&&rr)rv<=0;
  end
  task automatic begin_writer;
    @(negedge clk);finish=0;abort_req=0;external_error=0;stall=0;inject_final_error=0;begin_valid=1;
    do @(posedge clk);while(!begin_ready);
    @(negedge clk);begin_valid=0;
    wait(running||done);check(!done,"writer initialization");
  endtask
  task automatic ack_writer(input logic [31:0] want_error,input logic [31:0] want_status);
    wait(done);@(negedge clk);
    check(error==want_error,"terminal error");
    check(published_final[63:32]==want_status,"terminal status");
    if(!inject_final_error)check(published_final[255:224]==want_error,"published first terminal cause");
    done_ready=1;@(negedge clk);done_ready=0;check(idle,"writer retired");seq++;
  endtask
  task automatic logit_beat(input logic islast,input logic [63:0] word);
    @(negedge clk);lv=1;last=islast;ld=word;
    do @(posedge clk);while(!lr);
    @(negedge clk);lv=0;
  endtask
  initial begin
    repeat(4)@(negedge clk);rst=1;
    // 64-bit I2S source COUNT crosses the former 32-bit saturation point.
    @(negedge clk);arm=1;wait(ack==arm);
    @(negedge clk);force u_rx.produced=64'h00000000fffffffe;
    @(negedge clk);release u_rx.produced;ws=0;
    @(posedge clk);
    serial_word(32'h12345678);serial_word(32'h89abcdef);serial_word(32'h76543210);
    @(negedge clk);src_stop=1;wait(stopped&&drained);repeat(4)@(negedge clk);
    check(source_words==3&&produced==64'h0000000100000001&&!src_fault,"64-bit serial production rollover and drain");
    repeat(8)begin @(negedge clk);check(produced==64'h0000000100000001,"stopped count frozen");end
    // Retired source slots and selected PCM count have independent carry bits.
    fmt_begin=1;@(negedge clk);fmt_begin=0;
    force u_fmt.slots_o=64'h00000000ffffffff;force u_fmt.samples_o=64'h00000000ffffffff;
    @(negedge clk);release u_fmt.slots_o;release u_fmt.samples_o;
    format_slot(0,32'h1234abcd);format_slot(1,32'h5678ef01);repeat(2)@(negedge clk);
    check(slots==64'h0000000100000001&&samples==64'h0000000100000000&&!fmt_fault&&fmt_idle,"64-bit format accounting");
    // Terminal snapshot remains stable while its request is backpressured.
    begin_writer();@(negedge clk);stall=1;finish=1;wait(qv&&sealed);
    @(negedge clk);held_final=qd[255:0];accepted_samples=0;retired_slots=0;abort_req=1;
    repeat(5)begin @(negedge clk);check(qd[255:0]==held_final&&qv,"held final publication stable");end
    check(held_final[159:128]==32'h12345678&&held_final[95:64]==42&&held_final[223:192]==32'habcdef01&&held_final[191:160]==84,"64-bit published counts");
    stall=0;ack_writer(ERR_NONE,STATUS_STOPPED);
    begin_writer();@(negedge clk);external_error=ERR_PCM;
    wait(error==ERR_PCM);@(negedge clk);abort_req=1;finish=1;ack_writer(ERR_PCM,STATUS_FAILED);
    begin_writer();@(negedge clk);abort_req=1;
    wait(error==ERR_ABORTED);@(negedge clk);external_error=ERR_PCM;finish=1;ack_writer(ERR_ABORTED,STATUS_ABORTED);
    // A bad second beat that never ends the packet must not hang finish.
    begin_writer();logit_beat(0,64'h0102030405060708);logit_beat(0,64'h090a0b0c);
    @(negedge clk);finish=1;ack_writer(ERR_PROTOCOL,STATUS_FAILED);
    // A producer that drains after a single beat is a protocol failure too.
    begin_writer();logit_beat(0,64'h0102030405060708);
    @(negedge clk);finish=1;ack_writer(ERR_PROTOCOL,STATUS_FAILED);
    // Ring ownership uses modulo uint32 arithmetic, including index wrap.
    begin_writer();@(negedge clk);
    force u_writer.producer_o=32'hfffffffe;force u_writer.consumer_q=32'hfffffffe;
    @(negedge clk);release u_writer.producer_o;release u_writer.consumer_q;
    logit_beat(0,64'h0102030405060708);logit_beat(1,64'h00000000090a0b0c);
    logit_beat(0,64'h1112131415161718);logit_beat(1,64'h00000000191a1b1c);
    wait(producer==0);@(negedge clk);finish=1;ack_writer(ERR_NONE,STATUS_STOPPED);
    check(record_writes==2&&producer_writes==2,"ring producer wrapped without lost records");
    // A consumer rewind is invalid even when its distance still fits the ring.
    begin_writer();@(negedge clk);consumer_response=94;
    force u_writer.producer_o=32'd100;force u_writer.consumer_q=32'd95;force u_writer.poll_q=32'd49999;
    @(negedge clk);release u_writer.producer_o;release u_writer.consumer_q;release u_writer.poll_q;
    wait(error==ERR_PROTOCOL);@(negedge clk);finish=1;ack_writer(ERR_PROTOCOL,STATUS_FAILED);
    // Failed final bus write is visible in result; its memory copy is untrusted.
    begin_writer();@(negedge clk);inject_final_error=1;finish=1;ack_writer(ERR_AXI,STATUS_STOPPED);
    check(final_failed,"failed final publication is explicit");
    begin_writer();@(negedge clk);external_error=ERR_PCM;
    wait(error==ERR_PCM);@(negedge clk);inject_final_error=1;finish=1;ack_writer(ERR_AXI,STATUS_FAILED);
    check(final_failed&&published_final[255:224]==ERR_PCM,"final AXI failure visible after sealed PCM cause");
    begin_writer();@(negedge clk);abort_req=1;
    wait(error==ERR_ABORTED);@(negedge clk);inject_final_error=1;finish=1;ack_writer(ERR_AXI,STATUS_ABORTED);
    check(final_failed&&published_final[255:224]==ERR_ABORTED,"final AXI failure visible after sealed ABORT cause");
    check(final_writes==10,"one final publication per session");
    $display("str1_lifecycle_tb PASS checks=%0d source_count=%h terminal_sessions=%0d",checks,produced,final_writes);$finish;
  end
  initial begin #2000000;$fatal(1,"STR1 lifecycle watchdog writer=%0d produced=%h",u_writer.state_q,produced);end
endmodule
