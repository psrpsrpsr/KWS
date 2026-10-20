`timescale 1ns/1ps
// Real streaming PCM -> FE -> AXI feature writeback, AXI-Lite tail races.
// Candidate wrapper only: the legacy control-tail stimulus/golden is preserved.
// Golden feature bytes are observers only. No force/mock/datapath shortcut.
module kws_fe_stream_control_tail_tb;
  logic clk=0;always #5 clk=~clk;logic rst_n=0,flush=0;
  logic [11:0] f_awaddr=0;
  logic [2:0] f_awprot=0;
  logic  f_awvalid=0;
  logic  f_awready;
  logic [31:0] f_wdata=0;
  logic [3:0] f_wstrb=0;
  logic  f_wvalid=0;
  logic  f_wready;
  logic [1:0] f_bresp;
  logic  f_bvalid;
  logic  f_bready=0;
  logic [11:0] f_araddr=0;
  logic [2:0] f_arprot=0;
  logic  f_arvalid=0;
  logic  f_arready;
  logic [31:0] f_rdata;
  logic [1:0] f_rresp;
  logic  f_rvalid;
  logic  f_rready=0;
  logic  m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize;
  logic [1:0] m_axi_arburst;
  logic  m_axi_arlock;
  logic [3:0] m_axi_arcache;
  logic [2:0] m_axi_arprot;
  logic [3:0] m_axi_arqos;
  logic  m_axi_arvalid;
  logic  m_axi_arready;
  logic  m_axi_rid=0;
  logic [63:0] m_axi_rdata=0;
  logic [1:0] m_axi_rresp=0;
  logic  m_axi_rlast=0;
  logic  m_axi_rvalid;
  logic  m_axi_rready;
  logic  m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize;
  logic [1:0] m_axi_awburst;
  logic  m_axi_awlock;
  logic [3:0] m_axi_awcache;
  logic [2:0] m_axi_awprot;
  logic [3:0] m_axi_awqos;
  logic  m_axi_awvalid;
  logic  m_axi_awready;
  logic [63:0] m_axi_wdata;
  logic [7:0] m_axi_wstrb;
  logic  m_axi_wlast;
  logic  m_axi_wvalid;
  logic  m_axi_wready;
  logic  m_axi_bid=0;
  logic [1:0] m_axi_bresp;
  logic  m_axi_bvalid;
  logic  m_axi_bready;
  logic fe_irq,fe_busy,published,poison,outstanding;

  localparam logic [63:0] PCM=64'h100000ff8,FEATURE=64'h100010ff8;
  localparam logic [63:0] LAST_AW=FEATURE+64'd3976;
  logic [7:0] pcm0[0:31999],pcm1[0:31999],gold0[0:4039],gold1[0:4039],written[0:4039];
  integer seed=1,test_case=-1,bad_expect=0,arg_found,active_case=0,sample=0,ticks=0,start_tick=0;
  integer jobs=0,results=0,aborts=0,faults=0,successes=0,aligned_hits=0,feature_checks=0,tail_holds=0;
  integer fe_reads=0,fe_writes=0,fe_b_seen=0,fe_r_seen=0,fe_aw_seen=0,fe_w_seen=0,fe_ar_seen=0;
  integer ar_count=0,ar_words=0,r_count=0,aw_count=0,aw_words=0,w_count=0,b_count=0,pcm_count=0,core_count=0;
  integer global_ar=0,global_r=0,global_aw=0,global_w=0,global_b=0;
  integer ri=0,rn=0,wi=0,wn=0,b_delay=0;
  integer ar_stalls=0,aw_stalls=0,w_stalls=0,r_stalls=0;
  logic [63:0] ra,wa;logic [31:0] rng=1;
  bit ropen=0,wopen=0,bpending=0,final_waiting=0,normal_bvalid=0,align_abort=0,release_final=0;
  bit arheld=0,awheld=0,wheld=0,fbheld=0,frheld=0;
  logic [89:0] ars,aws;logic [72:0] ws;logic [1:0] fb_saved;logic [33:0] fr_saved;
  logic [31:0] value;logic [15:0] current_epoch;
  // Independent streaming metadata. This is not a mirror of ring internals:
  // only accepted begin/PCM/FRAME retirement events advance this model.
  bit generation_live=0,primed_seen=0,ar_offer_seen=0,reserved=0,reservation_tail=0,pcm_held=0;
  logic [29:0] pcm_saved;
  integer loaded_end=0,retain_floor=0,reserve_end=0,begin_count=0,core_terminals=0;
  integer early_starts=0,primed_257=0,frame_releases=0,credit_checks=0,tail_reservations=0;
  integer credit_stalls=0,read_compute_overlap=0,local_read_overlap=0;
  integer local_requests=0,local_responses=0,mul_requests=0,mul_responses=0,feature_requests=0;
  integer global_begin=0,global_early=0,global_primed=0,global_releases=0,global_credit=0,global_tail=0;
  integer global_credit_stalls=0,global_read_overlap=0,global_local_overlap=0;
  integer global_local=0,global_mul=0,global_feature_requests=0;
  wire req_gate=rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=rng[2]||rng[5]||ticks%8==0;
  function automatic integer burst_samples(input integer accepted_words);
    integer n,page_words;logic [63:0] address;
    begin
      address=PCM+64'(8*accepted_words);page_words=(4096-integer'(address[11:0]))/8;
      n=4000-accepted_words;if(n>16)n=16;if(n>page_words)n=page_words;
      burst_samples=4*n;
    end
  endfunction
  // The memory responder observes the accepted CSR request edge only to align
  // stimulus; it never drives an internal DUT signal. ABORT was not pre-set.
  wire abort_request=align_abort&&dut.qv&&dut.qr&&dut.qw&&dut.qa==12'h904&&dut.qd==2;
  assign m_axi_arready=rst_n&&!flush&&!ropen&&!wopen&&req_gate;
  assign m_axi_awready=rst_n&&!flush&&!ropen&&!wopen&&req_gate;
  assign m_axi_wready=rst_n&&!flush&&wopen&&!bpending&&req_gate;
  assign m_axi_bvalid=normal_bvalid||(final_waiting&&(abort_request||release_final));
  assign m_axi_bresp=aw_words==505&&active_case==1?2'd2:2'd0;
  always @(negedge clk) begin ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  always @(posedge clk) begin: memory_and_monitor
    integer base,room,n,next_floor,live_count,mul_before;logic [7:0] expected_byte;
    if(!rst_n||flush) begin
      if(flush||jobs!=0||core_count!=0)$fatal(1,"stream tail forbidden reset/flush after work begins");
      ropen<=0;wopen<=0;bpending<=0;final_waiting<=0;normal_bvalid<=0;m_axi_rvalid<=0;
      arheld=0;awheld=0;wheld=0;fbheld=0;frheld=0;
    end else begin
      if(dut.core.pe||dut.core.stream_service_fault||dut.core.core.mul_error) $fatal(1,"stream tail PCM/service error");
      if(poison) $fatal(1,"tail unexpectedly poisoned");
      if(generation_live) begin
        live_count=loaded_end-retain_floor;
        if(live_count<0||live_count>1024||dut.core.pcm_raw_free!==11'(1024-live_count))
          $fatal(1,"stream tail raw credit mismatch");
        if(dut.core.stream_primed!==(loaded_end>=257))$fatal(1,"stream tail primed threshold mismatch");
        if(!primed_seen&&dut.core.stream_primed) begin
          if(loaded_end!=257)$fatal(1,"stream tail missed exact priming frontier");
          primed_seen=1;primed_257++;
        end
      end
      if(dut.core.stream_begin_valid&&dut.core.stream_begin_ready) begin
        if(begin_count!=0||reserved||ropen||wopen||dut.core.pv||dut.core.cv||dut.core.cb||
           dut.core.stream_begin_epoch!==current_epoch)
          $fatal(1,"stream tail generation replaced with live old owner");
        begin_count++;generation_live=1;loaded_end=0;retain_floor=0;primed_seen=0;
      end
      if(!m_axi_arvalid)ar_offer_seen=0;
      if(m_axi_arvalid&&!ar_offer_seen) begin
        n=burst_samples(ar_words);
        if(!generation_live||reserved||ropen||dut.core.pv||dut.core.stream_discard||
           4*(m_axi_arlen+1)!=n||dut.core.pcm_raw_free<n)
          $fatal(1,"stream tail AR offer without whole-burst reservation");
        reserve_end=pcm_count+n;reserved=1;reservation_tail=0;ar_offer_seen=1;credit_checks++;
      end
      if(generation_live&&!reserved&&!ropen&&ar_words<4000&&dut.core.pcm_raw_free<burst_samples(ar_words)) begin
        if(m_axi_arvalid)$fatal(1,"stream tail insufficient-credit AR");
        credit_stalls++;
      end
      if(dut.core.core.od&&dut.core.core.odready&&dut.core.core.opcode==1&&dut.core.core.rop==1&&
         dut.core.core.rs==0&&dut.core.core.re==current_epoch&&dut.core.core.rf==dut.core.core.frame&&
         !dut.core.core.oa&&!dut.core.stream_discard&&!dut.core.stream_service_fault) begin
        if(dut.core.core.frame!=frame_releases||dut.core.core.sq||dut.core.core.sv)
          $fatal(1,"stream tail unqualified FRAME release");
        next_floor=frame_releases==100?16000:(frame_releases==0?0:160*(frame_releases+1)-256);
        if(next_floor<retain_floor||next_floor>loaded_end)$fatal(1,"stream tail premature floor release");
        retain_floor=next_floor;frame_releases++;
      end
      mul_before=mul_requests-mul_responses;
      if(dut.core.core.mul_pending!==3'(mul_before))$fatal(1,"stream tail multiply conservation");
      for(integer c=0;c<4;c++) begin
        if(dut.core.core.mul_qv[c]&&dut.core.core.mul_qr[c])mul_requests++;
        if(dut.core.core.mul_rv[c]&&dut.core.core.mul_rr[c])mul_responses++;
      end
      if(dut.core.q&&dut.core.qr)begin
        local_requests++;if(r_count<4000)local_read_overlap++;
      end
      if(dut.core.rv&&dut.core.rr)begin
        if(dut.core.err)$fatal(1,"stream tail scratch response error");
        local_responses++;
      end
      if(pcm_held&&(!dut.core.pv||pcm_saved!=={dut.core.pa,dut.core.pd}))$fatal(1,"stream tail stalled PCM changed");
      pcm_held=dut.core.pv&&!dut.core.pr;pcm_saved={dut.core.pa,dut.core.pd};
      if(arheld&&(!m_axi_arvalid||{m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos}!==ars))
        $fatal(1,"tail AR payload unstable");
      if(awheld&&(!m_axi_awvalid||{m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos}!==aws))
        $fatal(1,"tail AW payload unstable");
      if(wheld&&(!m_axi_wvalid||{m_axi_wdata,m_axi_wstrb,m_axi_wlast}!==ws)) $fatal(1,"tail W payload unstable");
      arheld=m_axi_arvalid&&!m_axi_arready;awheld=m_axi_awvalid&&!m_axi_awready;wheld=m_axi_wvalid&&!m_axi_wready;
      ars={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};
      aws={m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos};
      ws={m_axi_wdata,m_axi_wstrb,m_axi_wlast};
      if(arheld) ar_stalls++;if(awheld) aw_stalls++;if(wheld) w_stalls++;
      if(m_axi_rvalid&&!m_axi_rready) r_stalls++;
      if(fbheld&&(!f_bvalid||f_bresp!==fb_saved)) $fatal(1,"tail AXIL B unstable");
      if(frheld&&(!f_rvalid||{f_rdata,f_rresp}!==fr_saved)) $fatal(1,"tail AXIL R unstable");
      fbheld=f_bvalid&&!f_bready;frheld=f_rvalid&&!f_rready;fb_saved=f_bresp;fr_saved={f_rdata,f_rresp};
      if(f_awvalid&&f_awready) fe_aw_seen++;
      if(f_wvalid&&f_wready) fe_w_seen++;
      if(f_arvalid&&f_arready) fe_ar_seen++;
      if(f_bvalid&&f_bready) fe_b_seen++;
      if(f_rvalid&&f_rready) fe_r_seen++;
      if(dut.core.pv&&dut.core.pr) begin
        base=2*pcm_count;
        if(!reserved||pcm_count>=16000||dut.core.pa!==14'(pcm_count)) $fatal(1,"tail PCM address/count");
        if(dut.core.pd!==(sample==0?{pcm0[base+1],pcm0[base]}:{pcm1[base+1],pcm1[base]})) $fatal(1,"tail PCM unpack");
        if(dut.core.core.sq&&dut.core.core.sr&&dut.core.core.pcm_addr<loaded_end)
          $fatal(1,"stream tail single-port PCM conflict");
        pcm_count++;loaded_end++;
        if(pcm_count==reserve_end)begin
          if(!reservation_tail||ropen)$fatal(1,"stream tail reservation released before final lane");
          reserved=0;reservation_tail=0;
        end
      end
      if(dut.core.cv&&dut.core.cr) begin
        if(begin_count!=1||core_count!=0||loaded_end<257||loaded_end>=16000||!dut.core.stream_primed)
          $fatal(1,"stream tail missing early qualified core START");
        core_count++;early_starts++;
      end
      if(dut.core.cd&&dut.core.cdr) begin
        if(core_terminals!=0||dut.core.cs!==0||dut.core.ce!==current_epoch||dut.core.retired!==505||
           local_requests!=1096355||local_responses!=1096355||mul_requests!=1134836||mul_responses!=1134836||
           dut.core.core.pending_q||dut.core.core.sample_pending_q||!dut.core.core.mul_drained)
          $fatal(1,"stream tail incomplete/undrained numeric program");
        core_terminals++;
      end
      if(dut.core.fq&&dut.core.fr) begin
        if(r_count!=4000||pcm_count!=16000||reserved||ropen||core_terminals!=1)
          $fatal(1,"stream tail feature request before verified DMA/core frontier");
        feature_requests++;
      end
      if(m_axi_arvalid&&m_axi_arready) begin
        room=(4096-integer'(m_axi_araddr[11:0]))/8;n=4000-ar_words;
        if(n>16)n=16;if(n>room)n=room;
        if(ropen||wopen||m_axi_araddr!==PCM+64'(8*ar_words)||m_axi_arlen+1!=n||
           m_axi_arid!==0||m_axi_arsize!==3||m_axi_arburst!==1||m_axi_arlock!==0||
           m_axi_arcache!==3||m_axi_arprot!==0||m_axi_arqos!==0) $fatal(1,"tail AR geometry");
        ropen<=1;ra=m_axi_araddr;rn=n;ri=0;ar_words+=n;ar_count++;global_ar++;
      end
      if(m_axi_rvalid&&m_axi_rready) begin
        if(!ropen||m_axi_rlast!==(ri==rn-1)) $fatal(1,"tail R ownership");
        if(dut.core.cb)read_compute_overlap++;
        r_count++;global_r++;m_axi_rvalid<=0;
        if(m_axi_rlast)begin
          if(!reserved||pcm_count!=reserve_end-4)$fatal(1,"stream tail RLAST lost PCM reservation");
          reservation_tail=1;tail_reservations++;ropen<=0;
        end else ri++;
      end
      if(ropen&&!m_axi_rvalid&&rsp_gate) begin
        base=integer'(ra-PCM)+8*ri;
        for(integer k=0;k<8;k++) m_axi_rdata[k*8+:8]<=sample==0?pcm0[base+k]:pcm1[base+k];
        m_axi_rid<=0;m_axi_rresp<=0;m_axi_rlast<=ri==rn-1;m_axi_rvalid<=1;
      end
      if(m_axi_awvalid&&m_axi_awready) begin
        room=(4096-integer'(m_axi_awaddr[11:0]))/8;n=505-aw_words;
        if(n>16)n=16;if(n>room)n=room;
        if(ropen||wopen||core_count!=1||core_terminals!=1||r_count!=4000||pcm_count!=16000||reserved||m_axi_awaddr!==FEATURE+64'(8*aw_words)||m_axi_awlen+1!=n||
           m_axi_awid!==0||m_axi_awsize!==3||m_axi_awburst!==1||m_axi_awlock!==0||
           m_axi_awcache!==3||m_axi_awprot!==0||m_axi_awqos!==0) $fatal(1,"tail AW geometry");
        wopen<=1;wa=m_axi_awaddr;wn=n;wi=0;aw_words+=n;aw_count++;global_aw++;
      end
      if(m_axi_wvalid&&m_axi_wready) begin
        if(!wopen||m_axi_wlast!==(wi==wn-1)||m_axi_wstrb!==8'hff) $fatal(1,"tail W geometry");
        base=integer'(wa-FEATURE)+8*wi;
        if(base<0||base+7>=4040) $fatal(1,"tail W range");
        for(integer k=0;k<8;k++) begin
          expected_byte=sample==0?gold0[base+k]:gold1[base+k];
          if(m_axi_wdata[k*8+:8]!==expected_byte)
            $fatal(1,"stream tail numerical feature mismatch case=%0d byte=%0d",active_case,base+k);
          // A negative is accepted only for this real, otherwise-correct byte.
          // Unrelated DUT errors cannot match the negative's unique fatal.
          if(bad_expect!=0&&jobs==0&&base+k==0) begin
            expected_byte=expected_byte^8'd1;
            if(m_axi_wdata[k*8+:8]!==expected_byte)$fatal(1,"FE_STREAM_TAIL_CHECKER_FAIL BAD_EXPECT");
          end
          written[base+k]=m_axi_wdata[k*8+:8];feature_checks++;
        end
        wi++;w_count++;global_w++;
        if(m_axi_wlast) begin
          bpending<=1;b_delay=3;
          if(w_count==505) begin
            if(wa!==LAST_AW||wn!=8) $fatal(1,"tail final burst geometry");
            final_waiting<=1;
          end
        end
      end
      if(final_waiting&&!m_axi_bvalid) begin
        tail_holds++;
        if(fe_irq||published||dut.dv||!fe_busy||!outstanding) $fatal(1,"tail completion before final B");
      end
      if(abort_request) begin
        if(!final_waiting||!m_axi_bvalid||!m_axi_bready||!dut.abort_job||dut.csr.cancel_q||
           dut.core.transport.host_cancel_q||dut.dv) $fatal(1,"tail abort/B not first accepted same-edge");
        aligned_hits++;
      end
      if(m_axi_bvalid&&m_axi_bready) begin
        if(!wopen||!bpending||m_axi_bid!==0) $fatal(1,"tail B ownership");
        if(final_waiting&&active_case!=2&&!abort_request) $fatal(1,"tail B lost abort alignment");
        wopen<=0;bpending<=0;final_waiting<=0;normal_bvalid<=0;b_count++;global_b++;
      end
      if(bpending&&!final_waiting&&!normal_bvalid) begin
        if(b_delay>0)b_delay--;else if(rsp_gate)normal_bvalid<=1;
      end
      if(dut.dv&&dut.dr) begin
        if(wopen||ropen||b_count!=33||w_count!=505||r_count!=4000) $fatal(1,"tail terminal before drain");
        results++;
      end
    end
  end
  kws_fe_axil_stream_top dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .s_axil_awaddr(f_awaddr),
    .s_axil_awprot(f_awprot),
    .s_axil_awvalid(f_awvalid),
    .s_axil_awready(f_awready),
    .s_axil_wdata(f_wdata),
    .s_axil_wstrb(f_wstrb),
    .s_axil_wvalid(f_wvalid),
    .s_axil_wready(f_wready),
    .s_axil_bresp(f_bresp),
    .s_axil_bvalid(f_bvalid),
    .s_axil_bready(f_bready),
    .s_axil_araddr(f_araddr),
    .s_axil_arprot(f_arprot),
    .s_axil_arvalid(f_arvalid),
    .s_axil_arready(f_arready),
    .s_axil_rdata(f_rdata),
    .s_axil_rresp(f_rresp),
    .s_axil_rvalid(f_rvalid),
    .s_axil_rready(f_rready),
    .irq_o(fe_irq),.busy_o(fe_busy),.feature_valid_o(published),.poisoned_o(poison),.axi_outstanding_o(outstanding),
    .m_axi_arid(m_axi_arid),
    .m_axi_araddr(m_axi_araddr),
    .m_axi_arlen(m_axi_arlen),
    .m_axi_arsize(m_axi_arsize),
    .m_axi_arburst(m_axi_arburst),
    .m_axi_arlock(m_axi_arlock),
    .m_axi_arcache(m_axi_arcache),
    .m_axi_arprot(m_axi_arprot),
    .m_axi_arqos(m_axi_arqos),
    .m_axi_arvalid(m_axi_arvalid),
    .m_axi_arready(m_axi_arready),
    .m_axi_rid(m_axi_rid),
    .m_axi_rdata(m_axi_rdata),
    .m_axi_rresp(m_axi_rresp),
    .m_axi_rlast(m_axi_rlast),
    .m_axi_rvalid(m_axi_rvalid),
    .m_axi_rready(m_axi_rready),
    .m_axi_awid(m_axi_awid),
    .m_axi_awaddr(m_axi_awaddr),
    .m_axi_awlen(m_axi_awlen),
    .m_axi_awsize(m_axi_awsize),
    .m_axi_awburst(m_axi_awburst),
    .m_axi_awlock(m_axi_awlock),
    .m_axi_awcache(m_axi_awcache),
    .m_axi_awprot(m_axi_awprot),
    .m_axi_awqos(m_axi_awqos),
    .m_axi_awvalid(m_axi_awvalid),
    .m_axi_awready(m_axi_awready),
    .m_axi_wdata(m_axi_wdata),
    .m_axi_wstrb(m_axi_wstrb),
    .m_axi_wlast(m_axi_wlast),
    .m_axi_wvalid(m_axi_wvalid),
    .m_axi_wready(m_axi_wready),
    .m_axi_bid(m_axi_bid),
    .m_axi_bresp(m_axi_bresp),
    .m_axi_bvalid(m_axi_bvalid),
    .m_axi_bready(m_axi_bready));
  task automatic fe_write(input logic [11:0] a,input logic [31:0] d,
                           input logic [3:0] strb=15,input logic [1:0] response=0,input integer skew=0);
    bit ad,wd;integer age,aw_delay,w_delay;
    aw_delay=skew<0?-skew:0;w_delay=skew>0?skew:0;ad=0;wd=0;age=0;
    @(negedge clk);f_awaddr=a;f_wdata=d;f_wstrb=strb;f_awvalid=aw_delay==0;f_wvalid=w_delay==0;
    while(!ad||!wd) begin
      @(posedge clk);if(f_awvalid&&f_awready) ad=1;if(f_wvalid&&f_wready) wd=1;
      @(negedge clk);age++;f_awvalid=!ad&&age>=aw_delay;f_wvalid=!wd&&age>=w_delay;
    end
    wait(f_bvalid===1);repeat(3) @(negedge clk);f_bready=1;
    @(posedge clk);if(f_bresp!==response) $fatal(1,"FE AXIL write %h rsp=%b expected=%b",a,f_bresp,response);
    @(negedge clk);f_bready=0;fe_writes++;
  endtask
  task automatic fe_read(input logic [11:0] a,output logic [31:0] value);
    @(negedge clk);f_araddr=a;f_arvalid=1;
    do @(posedge clk);while(!f_arready);
    @(negedge clk);f_arvalid=0;
    wait(f_rvalid===1);repeat(3) @(negedge clk);f_rready=1;
    @(posedge clk);if(f_rresp!==0) $fatal(1,"FE AXIL read rejected %h",a);
    value=f_rdata;@(negedge clk);f_rready=0;fe_reads++;
  endtask
  task automatic fe_expect(input logic [11:0] a,input logic [31:0] value);
    logic [31:0] actual;fe_read(a,actual);
    if(actual!==value) $fatal(1,"FE CSR %h value=%h expected=%h",a,actual,value);
  endtask



  task automatic setup_job(input integer mode);
    @(negedge clk);
    active_case=mode;sample=mode%2;current_epoch=16'(100+mode);
    ar_count=0;ar_words=0;r_count=0;aw_count=0;aw_words=0;w_count=0;b_count=0;pcm_count=0;core_count=0;
    begin_count=0;core_terminals=0;early_starts=0;primed_257=0;frame_releases=0;credit_checks=0;tail_reservations=0;
    credit_stalls=0;read_compute_overlap=0;local_read_overlap=0;
    local_requests=0;local_responses=0;mul_requests=0;mul_responses=0;feature_requests=0;
    align_abort=0;release_final=0;
    for(integer i=0;i<4040;i++)written[i]=8'ha5;
    fe_write('h918,PCM[31:0],15,0,seed%2==1?3:-3);fe_write('h91c,PCM[63:32],15,0,-3);
    fe_write('h920,FEATURE[31:0]);fe_write('h924,FEATURE[63:32]);fe_write('h928,{16'd0,current_epoch});fe_write('h910,1);
    start_tick=ticks;fe_write('h904,1);
  endtask
  task automatic check_result(input integer mode);
    logic [31:0] expected_status,expected_result;logic [63:0] expected_address;
    expected_status=mode==0?'h10a:mode==1?'h106:'h112;
    expected_result=mode==0?1:mode==1?'h2502:0;
    expected_address=mode==1?LAST_AW:0;
    wait(fe_irq);@(negedge clk);
    if(fe_busy||outstanding||poison||published!==(mode==2)) $fatal(1,"tail result sidebands");
    if(ar_words!=4000||ar_count!=251||r_count!=4000||pcm_count!=16000||core_count!=1||
       aw_words!=505||aw_count!=33||w_count!=505||b_count!=33||ropen||wopen||bpending||m_axi_rvalid||m_axi_bvalid)
      $fatal(1,"tail job conservation AR=%0d R=%0d AW=%0d W=%0d B=%0d",ar_count,r_count,aw_count,w_count,b_count);
    if(begin_count!=1||core_terminals!=1||early_starts!=1||primed_257!=1||frame_releases!=101||
       credit_checks!=251||tail_reservations!=251||reserved||loaded_end!=16000||retain_floor!=16000||
       local_requests!=1096355||local_responses!=1096355||mul_requests!=1134836||mul_responses!=1134836||
       feature_requests!=4040||credit_stalls==0||read_compute_overlap==0||local_read_overlap==0)
      $fatal(1,"stream tail derived lifecycle conservation");
    for(integer i=0;i<4040;i++)
      if(written[i]!==(sample==0?gold0[i]:gold1[i])) $fatal(1,"tail committed byte mismatch");
    fe_expect('h908,expected_status);fe_expect('h90c,expected_result);fe_expect('h92c,{16'd0,current_epoch});
    fe_expect('h930,expected_address[31:0]);fe_expect('h934,expected_address[63:32]);
    // Terminal publication makes ABORT too late for all three outcomes.
    fe_write('h904,2,15,2);fe_write('h904,1,15,2);
    fe_expect('h908,expected_status);fe_expect('h90c,expected_result);fe_expect('h92c,{16'd0,current_epoch});
    fe_write('h910,0);fe_expect('h914,1);if(fe_irq) $fatal(1,"tail IRQ mask");
    fe_write('h910,1);if(!fe_irq) $fatal(1,"tail pending IRQ lost through mask");
    repeat(8) begin
      @(negedge clk);
      if(!fe_irq||fe_busy||published!==(mode==2)) $fatal(1,"tail held result changed");
    end
    // Clearing result does not acknowledge IRQ or allow a new START.
    fe_write('h904,4);fe_expect('h908,'h100);fe_expect('h90c,0);
    if(!fe_irq||published) $fatal(1,"tail CLEAR/IRQ separation");
    fe_write('h904,1,15,2);fe_write('h914,1);fe_expect('h908,'h300);
    if(fe_irq||fe_busy||published||outstanding||poison) $fatal(1,"tail not ready after acknowledgment");
    jobs++;
    if(mode==0)aborts++;else if(mode==1)faults++;else successes++;
    global_begin+=begin_count;global_early+=early_starts;global_primed+=primed_257;global_releases+=frame_releases;
    global_credit+=credit_checks;global_tail+=tail_reservations;global_credit_stalls+=credit_stalls;
    global_read_overlap+=read_compute_overlap;global_local_overlap+=local_read_overlap;
    global_local+=local_requests;global_mul+=mul_requests;global_feature_requests+=feature_requests;
    $display("FE_STREAM_TAIL_JOB case=%0d sample=%0d epoch=%0d result=%h features=4040 frames=101 retired=505 AR=251 R=4000 AW=33 W=505 B=33 cycles=%0d pending=0",
      mode,sample,current_epoch,expected_result,ticks-start_tick);
  endtask
  initial begin
    arg_found=$value$plusargs("SEED=%d",seed);
    arg_found=$value$plusargs("TEST_CASE=%d",test_case);
    arg_found=$value$plusargs("BAD_EXPECT=%d",bad_expect);
    if(test_case< -1||test_case>2||seed<=0||bad_expect<0||bad_expect>1) $fatal(1,"tail invalid test selection");
    rng=32'(seed);
    $display("FE_STREAM_TAIL_SCOPE seed=%0d test_case=%0d initial_resets=1 jobs_without_reset=%0d",seed,test_case,test_case<0?3:1);
    $readmemh("pcm_0.mem",pcm0);$readmemh("pcm_1.mem",pcm1);
    $readmemh("features_0.mem",gold0);$readmemh("features_1.mem",gold1);
    // Preserve the frozen fixture; reject missing/short/X data independently
    // rather than allowing equal unknown values to satisfy case comparisons.
    for(integer i=0;i<32000;i++)
      if((^pcm0[i])===1'bx||(^pcm1[i])===1'bx)$fatal(1,"stream tail PCM fixture incomplete");
    for(integer i=0;i<4040;i++)
      if((^gold0[i])===1'bx||(^gold1[i])===1'bx)$fatal(1,"stream tail feature fixture incomplete");
    repeat(4) @(negedge clk);rst_n=1;wait(dut.init_done);@(negedge clk);
    fe_expect('h900,'h10000);fe_expect('h908,'h300);
    for(integer mode=0;mode<3;mode++) if(test_case<0||test_case==mode) begin
      setup_job(mode);
      wait(final_waiting&&m_axi_bready);
      repeat(32) @(negedge clk);
      if(dut.csr.cancel_q||dut.core.transport.host_cancel_q||dut.abort_job) $fatal(1,"tail abort was pre-set");
      if(mode==2) begin
        release_final=1;@(posedge clk);
        if(!m_axi_bvalid||!m_axi_bready) $fatal(1,"tail success B not accepted");
        @(negedge clk);release_final=0;
      end else begin
        align_abort=1;fe_write('h904,2);align_abort=0;
      end
      check_result(mode);
    end
    if(jobs!=(test_case<0?3:1)||results!=jobs||feature_checks!=4040*jobs||
       aligned_hits!=aborts+faults||global_ar!=251*jobs||global_r!=4000*jobs||
       global_aw!=33*jobs||global_w!=505*jobs||global_b!=33*jobs||
       tail_holds<32*jobs||ar_stalls==0||aw_stalls==0||w_stalls==0||r_stalls==0||
       fe_reads!=(test_case<0?38:14)||fe_writes!=(test_case<0?44:test_case==2?14:15)||
       fe_writes!=fe_b_seen||fe_writes!=fe_aw_seen||fe_writes!=fe_w_seen||
       fe_reads!=fe_r_seen||fe_reads!=fe_ar_seen||ropen||wopen||bpending||
       m_axi_rvalid||m_axi_bvalid||fe_irq||fe_busy||f_awvalid||f_wvalid||f_bvalid||f_arvalid||f_rvalid||
       global_begin!=jobs||global_early!=jobs||global_primed!=jobs||global_releases!=101*jobs||
       global_credit!=251*jobs||global_tail!=251*jobs||global_local!=1096355*jobs||global_mul!=1134836*jobs||
       global_feature_requests!=4040*jobs||bad_expect!=0)
      $fatal(1,"tail aggregate conservation jobs=%0d results=%0d writes=%0d B=%0d reads=%0d R=%0d",jobs,results,fe_writes,fe_b_seen,fe_reads,fe_r_seen);
    $display("FE_STREAM_TAIL_TRAFFIC reads=%0d writes=%0d R=%0d B=%0d AR=%0d AW=%0d W=%0d pending=0",
      fe_reads,fe_writes,fe_r_seen,fe_b_seen,fe_ar_seen,fe_aw_seen,fe_w_seen);
    $display("FE_STREAM_TAIL_STALL AR=%0d AW=%0d W=%0d R=%0d tail_holds=%0d",ar_stalls,aw_stalls,w_stalls,r_stalls,tail_holds);
    $display("FE_STREAM_TAIL_FLOW seed=%0d test_case=%0d begins=%0d early_starts=%0d primed_257=%0d releases=%0d credit_checks=%0d tail_reservations=%0d local_requests=%0d local_responses=%0d mul_requests=%0d mul_responses=%0d feature_requests=%0d credit_stalls=%0d read_compute_overlap=%0d local_read_overlap=%0d pending=0",
      seed,test_case,global_begin,global_early,global_primed,global_releases,global_credit,global_tail,
      global_local,global_local,global_mul,global_mul,global_feature_requests,global_credit_stalls,global_read_overlap,global_local_overlap);
    $display("FE_STREAM_CONTROL_TAIL_PASS jobs=%0d results=%0d aborts=%0d faults=%0d successes=%0d aligned=%0d feature_bytes=%0d pending=0",
      jobs,results,aborts,faults,successes,aligned_hits,feature_checks);
    $finish;
  end
  initial begin repeat(35000000) @(posedge clk);$fatal(1,"FE streaming control tail timeout");end
endmodule



