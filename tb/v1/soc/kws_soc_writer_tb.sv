`timescale 1ns/1ps
module kws_soc_writer_tb;
  import kws_soc_pkg::*;
  logic clk=0,rst=0;
  always #5 clk=~clk;
  logic begin_valid=0,begin_ready,finish=0,abort_req=0,running,stop_req,idle,done,done_ready=0;
  logic [31:0] error,producer,slots=8,seq=12,generation=7;
  logic lv=0,lr,last=0,startup=0;
  logic [63:0] ld=0;logic [31:0] window_id=0;
  logic qv,qr,qw,rv,rr;
  logic [63:0] qa;logic [4:0] qb;logic [1023:0] qd,rd;logic [127:0] qs;logic [1:0] rp;
  logic [63:0] awa,ara,wd,read_data;
  logic [7:0] awl,arl,ws;
  logic awv,arv,wv,wl,br,rrdy,awr,arr,wr,bv=0,rvalid=0,rlast=0;
  logic transfer_idle,aw_active=0,ar_active=0;
  logic [31:0] wa_q,ra_q;
  integer wi=0,ri=0,wn=0,rn=0,delay_b=0,cycles=0,records_written=0;
  integer b_acks=0,record_b_acks=0,index_b_acks=0,send_index=0;
  logic [63:0] memory [0:1023];
  logic [1:0] bresp=0,rresp=0;
  logic inject_b_error=0;
  logic result_published,result_pressure;
  integer pressure_events=0;
  integer publication_events=0;
  logic [63:0] record_base=64'h1c011000,ctrl_base=64'h1c010080;
  kws_stream_result_writer #(.FIFO_BITS(3),.POLL_CYCLES(40)) u_writer(
    .clk_i(clk),.rst_ni(rst),.begin_valid_i(begin_valid),.begin_ready_o(begin_ready),
    .ring_addr_i(record_base),.control_addr_i(ctrl_base),.ring_slots_i(slots),.generation_i(generation),.task_seq_i(seq),
    .finish_i(finish),.abort_i(abort_req),.terminal_error_i(32'd0),
    .samples_i(64'd18000),.retired_slots_i(64'd36000),.i2s_seq_i(32'd2),
    .running_o(running),.stop_o(stop_req),.idle_o(idle),.done_valid_o(done),.done_ready_i(done_ready),
    .error_o(error),.producer_o(producer),.result_published_o(result_published),.result_pressure_o(result_pressure),.logits_valid_i(lv),.logits_ready_o(lr),
    .logits_data_i(ld),.logits_last_i(last),.window_end_i(window_id),.startup_i(startup),
    .req_valid_o(qv),.req_ready_i(qr),.req_write_o(qw),.req_addr_o(qa),.req_beats_o(qb),
    .req_data_o(qd),.req_strb_o(qs),.rsp_valid_i(rv),.rsp_ready_o(rr),.rsp_data_i(rd),.rsp_resp_i(rp));
  kws_soc_axi_transfer u_bus(
    .clk_i(clk),.rst_ni(rst),.req_valid_i(qv),.req_ready_o(qr),.req_write_i(qw),.req_addr_i(qa),
    .req_beats_i(qb),.req_data_i(qd),.req_strb_i(qs),.rsp_valid_o(rv),.rsp_ready_i(rr),
    .rsp_data_o(rd),.rsp_resp_o(rp),.idle_o(transfer_idle),
    .awaddr_o(awa),.araddr_o(ara),.wdata_o(wd),.awlen_o(awl),.arlen_o(arl),.wstrb_o(ws),
    .awvalid_o(awv),.arvalid_o(arv),.wvalid_o(wv),.wlast_o(wl),.bready_o(br),.rready_o(rrdy),
    .awready_i(awr),.arready_i(arr),.wready_i(wr),.bvalid_i(bv),.rvalid_i(rvalid),
    .rlast_i(rlast),.bid_i(1'b0),.rid_i(1'b0),.bresp_i(bresp),.rresp_i(rresp),.rdata_i(read_data));
  assign awr=rst&&!aw_active&&!bv&&delay_b==0&&cycles%3==0;
  assign wr=rst&&aw_active&&cycles%5!=0;
  assign arr=rst&&!ar_active&&!rvalid&&cycles%4==0;
  always @(posedge clk) if(rst) begin
    if(result_pressure)begin
      pressure_events++;
      if(!result_published)$fatal(1,"pressure without successful publication");
    end
    if(result_published)begin
      publication_events++;
      if(index_b_acks!=publication_events || memory[18][31:0]!=producer+1)
        $fatal(1,"IRQ before successful producer write retirement");
    end
    cycles<=cycles+1;
    if(awv&&awr) begin
      if(awa[63:32]!=0||awa<ctrl_base||awa+64'(8*(awl+1))>record_base+256||awa[2:0]!=0)
        $fatal(1,"illegal writer AW %h",awa);
      aw_active<=1;wa_q<=awa[31:0];wi<=0;wn<=awl+1;
      if(awa==ctrl_base+16&&awl==0&&record_b_acks<=index_b_acks)
        $fatal(1,"producer offered before record B retirement");
    end
    if(wv&&wr) begin
      for(integer b=0;b<8;b++)if(ws[b])memory[((wa_q-32'h1c010000)>>3)+wi][8*b+:8]<=wd[8*b+:8];
      if(wl!=(wi==wn-1))$fatal(1,"bad WLAST");
      if(wl)begin aw_active<=0;delay_b<=7;bresp<=inject_b_error?2'b10:0;end
      else wi<=wi+1;
    end
    if(delay_b>0)begin delay_b<=delay_b-1;if(delay_b==1)bv<=1;end
    if(bv&&br)begin
      bv<=0;b_acks<=b_acks+1;
      if(wa_q>=record_base)record_b_acks<=record_b_acks+1;
      if(wa_q==ctrl_base+16&&wn==1)index_b_acks<=index_b_acks+1;
    end
    if(arv&&arr)begin ar_active<=1;ra_q<=ara[31:0];ri<=0;rn<=arl+1;end
    if(ar_active&&!rvalid&&cycles%3!=0)begin
      rvalid<=1;read_data<=memory[((ra_q-32'h1c010000)>>3)+ri];rlast<=ri==rn-1;
    end
    if(rvalid&&rrdy)begin rvalid<=0;if(rlast)ar_active<=0;else ri<=ri+1;end
  end
  task automatic begin_job;
    @(negedge clk);finish=0;abort_req=0;begin_valid=1;
    memory[16]={seq,generation};memory[17]=0;memory[18]=0;memory[19]=0;
    do @(posedge clk);while(!begin_ready);
    @(negedge clk);begin_valid=0;
    wait(running||done);if(done)$fatal(1,"init failed error=%h",error);
  endtask
  task automatic send_record(input integer n);
    @(negedge clk);lv=1;last=0;ld=64'h0706050403020100+64'(n);window_id=100+n;startup=n<3;
    do @(posedge clk);while(!lr);
    @(negedge clk);last=1;ld=64'h000000000b0a0908;
    do @(posedge clk);while(!lr);
    @(negedge clk);lv=0;
  endtask
  task automatic ack;
    @(negedge clk);done_ready=1;@(negedge clk);done_ready=0;
    if(!idle||!transfer_idle)$fatal(1,"completion did not retire bus");
  endtask
  initial begin
    for(integer i=0;i<1024;i++)memory[i]=0;
    repeat(4)@(negedge clk);rst=1;begin_job();
    for(integer i=0;i<5;i++)send_record(i);
    wait(producer==5);@(negedge clk);
    for(integer i=0;i<5;i++)begin
      if(memory[512+4*i]!=={generation,seq}||memory[513+4*i]!=={31'b0,1'(i<3),32'(100+i)}||
         memory[514+4*i]!==64'h0706050403020100+64'(i)||memory[515+4*i]!==64'h000000000b0a0908)
        $fatal(1,"record content %0d",i);
    end
    memory[17]={32'd1,32'd5};wait(stop_req);@(negedge clk);finish=1;
    wait(done);if(error!=0||memory[18]!=={STATUS_STOPPED,32'd5})$fatal(1,"normal stop publication");ack();
    // Full ring: preserve the two committed records and fail, never overwrite.
    seq=13;slots=2;begin_job();send_record(0);send_record(1);wait(producer==2);send_record(2);
    wait(error!=0);if(error!=ERR_RING_FULL)$fatal(1,"expected ring full");
    @(negedge clk);finish=1;wait(done);if(producer!=2)$fatal(1,"full ring overwritten");ack();
    // A rejected record write cannot advance the public producer index.
    seq=14;slots=8;begin_job();@(negedge clk);inject_b_error=1;send_record(0);
    wait(error!=0);@(negedge clk);inject_b_error=0;finish=1;
    wait(done);if(error!=ERR_AXI||producer!=0)$fatal(1,"AXI error publication");ack();
    // Record may have reached memory, but a rejected producer publication
    // must not notify software that it has a newly committed record.
    seq=15;begin_job();send_record(0);
    wait(qv&&qw&&qa==ctrl_base+16&&qb==1);
    @(negedge clk);inject_b_error=1;
    wait(error!=0);@(negedge clk);inject_b_error=0;finish=1;
    wait(done);if(error!=ERR_AXI||producer!=0)$fatal(1,"producer B error advanced index");ack();
    if(pressure_events!=4)$fatal(1,"expected two near-full notifications and two tiny-ring notifications, got %0d",pressure_events);
    if(publication_events!=7)$fatal(1,"missing/spurious publication IRQ events=%0d",publication_events);
    $display("kws_soc_writer_tb PASS record_B=%0d producer_B=%0d total_B=%0d irq_events=%0d",record_b_acks,index_b_acks,b_acks,publication_events);$finish;
  end
  initial begin #1000000;$fatal(1,"writer watchdog state=%0d error=%h producer=%d",u_writer.state_q,error,producer);end
endmodule
