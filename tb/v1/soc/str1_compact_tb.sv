`timescale 1ns/1ps
// Real writer + AXI transfer. Memory is byte-enabled and responds only after
// explicit AW/W/B and AR/R handshakes; producer/records are never forced.
module str1_compact_tb;
  import kws_soc_pkg::*;
  logic clk=0,rst=0;
  always #5 clk=~clk;
  integer checks=0,sessions=0,cycles=0;
  task automatic check(input logic ok,input string why);
    if(ok!==1'b1)$fatal(1,"COMPACT %s state=%0d error=%h producer=%0d",why,u_writer.state_q,error,producer);
    checks++;
  endtask
  localparam logic [63:0] MEM_BASE=64'h1c010000,CTRL=64'h1c010080;
  logic [63:0] ring_base=64'h1c011fe0;
  logic [31:0] slots=8,seq=1,generation=7,producer,error,external_error=0;
  logic bvld=0,bready,finish=0,abort_req=0,running,stop_req,idle,done,dready=0;
  logic lv=0,lr,last=0,startup=0;
  logic [63:0] ld=0;
  logic [31:0] frame=0;
  logic qv,qr,qw,rv,rr,transfer_idle,published,pressure;
  logic [63:0] qa;logic [4:0] qb;logic [1023:0] qd,rd;logic [127:0] qs;logic [1:0] rp;
  logic [63:0] awa,ara,wd,rdata;
  logic [7:0] awlen,arlen,wstrb;
  logic awv,arv,wv,wl,br,rready,awr,arr,wr,bvalid=0,rvalid=0,rlast=0;
  logic [1:0] bresp=0;
  logic aw_active=0,ar_active=0,hold_b=0;
  logic [63:0] wa,ra;
  integer wi=0,wn=0,ri=0,rn=0,bdelay=0;
  integer record_aw=0,record_b=0,producer_b=0,notifications=0,control_aw=0;
  integer inject_kind=0,write_kind=0;
  logic [63:0] memory[0:65535];
  function automatic integer mi(input logic [63:0] address);
    return int'((address-MEM_BASE)>>3);
  endfunction
  function automatic logic [127:0] expected(input logic [31:0] f,input logic st,input logic [31:0] key);
    return {st,f[30:0],(32'h80ff007f^key),(64'hff807f0100fe0280^{32'b0,key})};
  endfunction
  kws_stream_result_writer #(.FIFO_BITS(3),.POLL_CYCLES(1000)) u_writer(
    .clk_i(clk),.rst_ni(rst),.begin_valid_i(bvld),.begin_ready_o(bready),
    .ring_addr_i(ring_base),.control_addr_i(CTRL),.ring_slots_i(slots),.generation_i(generation),.task_seq_i(seq),
    .finish_i(finish),.abort_i(abort_req),.terminal_error_i(external_error),
    .i2s_seq_i(32'hffffffff),.samples_i(64'h123456780000002a),.retired_slots_i(64'habcdef0100000054),
    .running_o(running),.stop_o(stop_req),.idle_o(idle),.done_valid_o(done),.done_ready_i(dready),
    .result_published_o(published),.result_pressure_o(pressure),.error_o(error),.producer_o(producer),
    .logits_valid_i(lv),.logits_ready_o(lr),.logits_data_i(ld),.logits_last_i(last),.window_end_i(frame),.startup_i(startup),
    .req_valid_o(qv),.req_ready_i(qr),.req_write_o(qw),.req_addr_o(qa),.req_beats_o(qb),.req_data_o(qd),.req_strb_o(qs),
    .rsp_valid_i(rv),.rsp_ready_o(rr),.rsp_data_i(rd),.rsp_resp_i(rp));
  kws_soc_axi_transfer u_transfer(
    .clk_i(clk),.rst_ni(rst),.req_valid_i(qv),.req_ready_o(qr),.req_write_i(qw),.req_addr_i(qa),
    .req_beats_i(qb),.req_data_i(qd),.req_strb_i(qs),.rsp_valid_o(rv),.rsp_ready_i(rr),
    .rsp_data_o(rd),.rsp_resp_o(rp),.idle_o(transfer_idle),.awaddr_o(awa),.araddr_o(ara),
    .wdata_o(wd),.awlen_o(awlen),.arlen_o(arlen),.wstrb_o(wstrb),.awvalid_o(awv),.arvalid_o(arv),
    .wvalid_o(wv),.wlast_o(wl),.bready_o(br),.rready_o(rready),.awready_i(awr),.arready_i(arr),
    .wready_i(wr),.bvalid_i(bvalid),.rvalid_i(rvalid),.rlast_i(rlast),.bid_i(1'b0),.rid_i(1'b0),
    .bresp_i(bresp),.rresp_i(2'b00),.rdata_i(rdata));
  assign awr=rst&&!aw_active&&!bvalid&&bdelay==0&&cycles%3==0;
  assign wr=rst&&aw_active&&cycles%5!=0;
  assign arr=rst&&!ar_active&&!rvalid&&cycles%4==0;
  always @(posedge clk)if(rst)begin
    cycles<=cycles+1;
    if(qv&&qr&&qw)begin
      if(qa==CTRL+16)begin
        check(qb==1||qb==4,"producer/control beats");
        if(qb==4)check(qs==128'hffffffff,"control remains 32 bytes");
      end else begin
        check(qb==2&&qs==128'hffff&&qd[1023:128]==0,"exact compact request bytes");
      end
    end
    if(awv&&awr)begin
      check(awa>=MEM_BASE&&awa+8*(awlen+1)<=64'h1c090000,"bounded AW");
      check((awa&4095)+8*(awlen+1)<=4096,"no 4K crossing");
      aw_active<=1;wa<=awa;wi<=0;wn<=awlen+1;
      if(awa==CTRL+16)begin
        control_aw++;
        write_kind<=awlen==0?2:3;
        if(awlen==0)check(record_b>producer_b,"record B precedes producer AW");
        else check(awlen==3,"four-beat control snapshot");
      end else begin
        check(awa>=ring_base&&awa<ring_base+16*slots&&awlen==1,"two-beat bounded ring AW");
        record_aw++;write_kind<=1;
      end
    end
    if(wv&&wr)begin
      check(wstrb==8'hff&&wl==(wi==wn-1),"full strobes and exact WLAST");
      memory[mi(wa)+wi]<=wd;
      if(wl)begin
        aw_active<=0;bdelay<=7;bresp<=inject_kind==write_kind?2'b10:2'b00;
      end else wi<=wi+1;
    end
    if(bdelay>0&&!(bdelay==1&&hold_b))begin
      bdelay<=bdelay-1;if(bdelay==1)bvalid<=1;
    end
    if(bvalid&&br)begin
      bvalid<=0;
      if(write_kind==1&&bresp==0)record_b++;
      if(write_kind==2&&bresp==0)producer_b++;
    end
    if(published)begin
      notifications++;
      check(notifications==producer_b,"notification only after successful producer B");
      check(memory[18][31:0]==producer+1,"published producer visible");
    end
    if(pressure)check(published,"pressure only on publication");
    if(arv&&arr)begin ar_active<=1;ra<=ara;ri<=0;rn<=arlen+1;end
    if(ar_active&&!rvalid&&cycles%3!=0)begin
      rvalid<=1;rdata<=memory[mi(ra)+ri];rlast<=ri==rn-1;
    end
    if(rvalid&&rready)begin rvalid<=0;if(rlast)ar_active<=0;else ri<=ri+1;end
  end
  task automatic begin_job;
    @(negedge clk);
    check(idle&&transfer_idle,"restart has no outstanding transfer");
    finish=0;abort_req=0;external_error=0;inject_kind=0;hold_b=0;
    memory[16]={seq,generation};memory[17]=0;
    // Retain ring contents deliberately: a new session must replace stale data.
    memory[18]=64'hdeadbeefdeadbeef;
    record_aw=0;record_b=0;producer_b=0;notifications=0;control_aw=0;
    bvld=1;do @(posedge clk);while(!bready);
    @(negedge clk);bvld=0;wait(running||done);
    check(running&&producer==0&&memory[18]=={STATUS_RUNNING,32'd0},"fresh producer publication");
    sessions++;
  endtask
  task automatic send_record(input logic [31:0] f,input logic st,input logic [31:0] key);
    @(negedge clk);frame=f;startup=st;last=0;lv=1;ld=64'hff807f0100fe0280^{32'b0,key};
    do @(posedge clk);while(!lr);
    @(negedge clk);last=1;ld={32'b0,(32'h80ff007f^key)};
    do @(posedge clk);while(!lr);
    @(negedge clk);lv=0;
  endtask
  task automatic check_slot(input integer slot,input logic [127:0] want);
    check({memory[mi(ring_base)+2*slot+1],memory[mi(ring_base)+2*slot]}===want,"slot bytes/meta/logits");
  endtask
  task automatic finish_job(input logic [31:0] want_error);
    @(negedge clk);finish=1;wait(done);@(negedge clk);
    check(error==want_error,"terminal cause");
    check(memory[18]=={(want_error==0?STATUS_STOPPED:STATUS_FAILED),producer},"final producer/status");
    check(memory[20]==64'h0000005412345678&&memory[21]=={want_error,32'habcdef01},"four-beat 64bit counters/error");
    check(memory[19]==64'hffffffff0000002a,"samples and source sequence");
    check(notifications==producer,"one notification per successful publication");
    dready=1;@(negedge clk);dready=0;
    check(idle&&transfer_idle,"completed transfer retired");seq++;
  endtask

  logic [1023:0] descriptor=0;
  logic [63:0] decoded_ring,decoded_control;
  logic [31:0] desc_error,decoded_slots,decoded_limit,decoded_clk;
  logic decoded_high,decoded_channel;
  kws_soc_descriptor_decode u_desc(.descriptor_i(descriptor),.descriptor_addr_i(MEM_BASE),.generation_i(generation),
    .error_o(desc_error),.ring_addr_o(decoded_ring),.control_addr_o(decoded_control),.ring_slots_o(decoded_slots),
    .sample_limit_o(decoded_limit),.i2s_clkcfg_o(decoded_clk),.pcm_high_o(decoded_high),.channel_o(decoded_channel));
  task automatic expect_desc(input logic [31:0] want);
    #1;check(desc_error==want,"descriptor ABI/extent/alignment");
  endtask
  logic [127:0] held0,held1;
  initial begin
    for(integer i=0;i<65536;i++)memory[i]=64'h5aa5c33c96696996;
    check(ABI_VERSION==32'h00010002&&STR1_SESSION_ABI_VERSION==ABI_VERSION,"ABI 1.2 identity");
    check(RECORD_BYTES==16&&RECORD_LOGITS==0&&RECORD_META==12&&RECORD_FRAME_MASK==32'h7fffffff&&RECORD_STARTUP_MASK==32'h80000000,"generated compact layout");
    descriptor[DESC_W_MAGIC*32+:32]=DESC_MAGIC;descriptor[DESC_W_VERSION*32+:32]=STR1_SESSION_ABI_VERSION;
    descriptor[DESC_W_BYTES*32+:32]=DESC_BYTES;descriptor[DESC_W_MODEL*32+:32]=MODEL_ID;
    descriptor[DESC_W_PROGRAM*32+:32]=PROGRAM_ID;descriptor[DESC_W_GENERATION*32+:32]=generation;
    descriptor[DESC_W_SAMPLE_RATE*32+:32]=SAMPLE_RATE;
    descriptor[DESC_W_RING_LO*32+:32]=32'h1c08ffe0;descriptor[DESC_W_RING_SLOTS*32+:32]=2;
    descriptor[DESC_W_CONTROL_LO*32+:32]=CTRL[31:0];expect_desc(ERR_NONE);
    descriptor[DESC_W_VERSION*32+:32]=32'h00010001;expect_desc(ERR_DESCRIPTOR);
    descriptor[DESC_W_VERSION*32+:32]=STR1_SESSION_ABI_VERSION;
    descriptor[DESC_W_RING_SLOTS*32+:32]=4;expect_desc(ERR_ADDRESS);
    descriptor[DESC_W_RING_SLOTS*32+:32]=2;descriptor[DESC_W_RING_LO*32+:32]=32'h1c010fe0;
    descriptor[DESC_W_CONTROL_LO*32+:32]=32'h1c011000;expect_desc(ERR_NONE);
    descriptor[DESC_W_RING_LO*32+:32]=32'h1c011010;expect_desc(ERR_ADDRESS);
    descriptor[DESC_W_RING_LO*32+:32]=32'h1c011000;expect_desc(ERR_ADDRESS);
    repeat(4)@(negedge clk);rst=1;
    // Last two slots in one 4K page, then a slot in the next page.
    begin_job();
    send_record(0,1,0);send_record(1000,0,1);send_record(32'h7fffffff,1,2);
    wait(producer==3);@(negedge clk);
    check_slot(0,expected(0,1,0));check_slot(1,expected(1000,0,1));check_slot(2,expected(32'h7fffffff,1,2));
    check($signed(memory[mi(ring_base)][7:0])==-128,"signed A8 retained");
    check(memory[mi(ring_base)-1]==64'h5aa5c33c96696996&&memory[mi(ring_base)+6]==64'h5aa5c33c96696996,"exact 16B stride and neighbour canaries");
    finish_job(ERR_NONE);
    // Confirmed full ring never overwrites the two unread slots.
    slots=2;begin_job();send_record(100,1,3);send_record(101,0,4);wait(producer==2);@(negedge clk);
    held0=expected(100,1,3);held1=expected(101,0,4);send_record(102,0,5);wait(error!=0);
    check(error==ERR_RING_FULL&&record_aw==2&&producer==2,"confirmed full preserves committed producer");
    check_slot(0,held0);check_slot(1,held1);finish_job(ERR_RING_FULL);
    // Cached consumer is stale: refresh before declaring full, then reuse only
    // the slot whose ownership software has released.
    begin_job();send_record(200,1,6);send_record(201,0,7);wait(producer==2);@(negedge clk);
    check(u_writer.consumer_q==0,"exercise conservative stale consumer");
    memory[17][31:0]=1;send_record(202,0,8);wait(producer==3);@(negedge clk);
    check(error==0,"consumer refresh avoids false full");check_slot(0,expected(202,0,8));check_slot(1,expected(201,0,7));
    memory[17][31:0]=3;finish_job(ERR_NONE);
    // Rejected data and producer B responses must not advance or notify.
    slots=8;begin_job();inject_kind=1;send_record(300,0,9);wait(error!=0);
    check(error==ERR_AXI&&producer==0&&notifications==0,"data B error not published");finish_job(ERR_AXI);
    begin_job();inject_kind=2;send_record(301,1,10);wait(error!=0);
    check(error==ERR_AXI&&producer==0&&notifications==0,"producer B error not published");finish_job(ERR_AXI);
    // Restart without reset or ring clearing, with different metadata/payload.
    begin_job();send_record(4000,0,11);wait(producer==1);@(negedge clk);
    check_slot(0,expected(4000,0,11));finish_job(ERR_NONE);
    // Out-of-range metadata is rejected before any record AW.
    begin_job();send_record(32'h80000000,1,12);wait(error!=0);
    check(error==ERR_PROTOCOL&&record_aw==0&&producer==0,"frame MSB rejected before DMA");finish_job(ERR_PROTOCOL);
    // An already offered legal record still retires; the later invalid frame
    // must neither corrupt its payload nor synthesize another publication.
    begin_job();hold_b=1;send_record(5000,1,13);wait(record_aw==1);
    send_record(32'hffffffff,0,14);wait(error!=0);hold_b=0;
    wait(producer==1);@(negedge clk);check_slot(0,expected(5000,1,13));
    check(record_aw==1,"invalid frame never gets a ring request");finish_job(ERR_PROTOCOL);
    // Preserve the existing external terminal cause over a simultaneous range fault.
    begin_job();external_error=ERR_PCM;send_record(32'h80000000,0,15);wait(error!=0);
    check(error==ERR_PCM&&record_aw==0,"earlier cause has priority over frame range");finish_job(ERR_PCM);
    $display("STR1_COMPACT_PASS checks=%0d sessions=%0d abi=%h record_bytes=%0d",checks,sessions,ABI_VERSION,RECORD_BYTES);$finish;
  end
  initial begin #2000000;$fatal(1,"COMPACT watchdog state=%0d error=%h producer=%0d",u_writer.state_q,error,producer);end
endmodule
