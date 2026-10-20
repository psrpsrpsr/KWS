`timescale 1ns/1ps
// Controller-only protocol qualification; NOT a numerical FE reference model.
// The core model has offered/accepted ownership, an explicitly released local
// cleanup certificate, and a registered, held terminal. It never infers cleanup
// from DUT busy, a fixed delay, or a DMA result acknowledgement.
// CASE_ID=0 is the acceptance matrix; individual IDs are debugging only.
module kws_fe_axi_stream_job_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,invalidate=0,jv=0,jr,pgood=1;
  logic busy,dv,dr=0,published,outstanding,poison;
  logic [63:0] in_base=64'h2000,out_base=64'h12000,job_in,job_out,error_addr;
  logic [15:0] epoch=16'h4567,job_epoch,done_epoch;
  logic [1:0] status; logic [7:0] detail;
  logic bv,br,discard,primed,service_fault; logic [15:0] be;
  logic [10:0] raw_free;
  logic pv,pr; logic [13:0] pa; logic [15:0] pd;
  logic cv,cr,ca,cd=0,cdr,cfv=0; logic [1:0] cs=0;
  logic [15:0] ce=0; logic [8:0] retired=0;
  logic fq,fr,fv=0,fa,fe=0; logic [11:0] faddr,ftag=0; logic [7:0] fd=0;
  logic m_axi_arid,m_axi_arlock,m_axi_arvalid,m_axi_arready;
  logic [63:0] m_axi_araddr; logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize,m_axi_arprot;
  logic [1:0] m_axi_arburst; logic [3:0] m_axi_arcache,m_axi_arqos;
  logic m_axi_rid=0,m_axi_rlast=0,m_axi_rvalid=0,m_axi_rready;
  logic [63:0] m_axi_rdata=0; logic [1:0] m_axi_rresp=0;
  logic m_axi_awid,m_axi_awlock,m_axi_awvalid,m_axi_awready;
  logic [63:0] m_axi_awaddr; logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize,m_axi_awprot;
  logic [1:0] m_axi_awburst; logic [3:0] m_axi_awcache,m_axi_awqos;
  logic [63:0] m_axi_wdata; logic [7:0] m_axi_wstrb;
  logic m_axi_wlast,m_axi_wvalid,m_axi_wready;
  logic m_axi_bid=0,m_axi_bvalid=0,m_axi_bready; logic [1:0] m_axi_bresp=0;

  kws_fe_axi_stream_job dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),.invalidate_i(invalidate),
    .job_valid_i(jv),.job_ready_o(jr),.preflight_ok_i(pgood),
    .pcm_base_i(in_base),.feature_base_i(out_base),.epoch_i(epoch),
    .busy_o(busy),.done_valid_o(dv),.done_ready_i(dr),.status_o(status),.detail_o(detail),
    .error_address_o(error_addr),.epoch_o(done_epoch),.feature_valid_o(published),
    .axi_outstanding_o(outstanding),.poisoned_o(poison),
    .pcm_valid_o(pv),.pcm_ready_i(pr),.pcm_addr_o(pa),.pcm_data_o(pd),
    .core_valid_o(cv),.core_ready_i(cr),.core_abort_o(ca),.core_done_i(cd),.core_done_ready_o(cdr),
    .core_status_i(cs),.core_epoch_i(ce),.core_retired_i(retired),.core_feature_valid_i(cfv),
    .feature_req_o(fq),.feature_ready_i(fr),.feature_addr_o(faddr),
    .feature_rsp_i(fv),.feature_rsp_ready_o(fa),.feature_data_i(fd),.feature_error_i(fe),.feature_tag_i(ftag),
    .stream_begin_valid_o(bv),.stream_begin_ready_i(br),.stream_begin_epoch_o(be),
    .stream_discard_o(discard),.pcm_raw_free_i(raw_free),.stream_primed_i(primed),.stream_service_fault_i(service_fault),
    .m_axi_arid,.m_axi_araddr,.m_axi_arlen,.m_axi_arsize,.m_axi_arburst,.m_axi_arlock,
    .m_axi_arcache,.m_axi_arprot,.m_axi_arqos,.m_axi_arvalid,.m_axi_arready,
    .m_axi_rid,.m_axi_rdata,.m_axi_rresp,.m_axi_rlast,.m_axi_rvalid,.m_axi_rready,
    .m_axi_awid,.m_axi_awaddr,.m_axi_awlen,.m_axi_awsize,.m_axi_awburst,.m_axi_awlock,
    .m_axi_awcache,.m_axi_awprot,.m_axi_awqos,.m_axi_awvalid,.m_axi_awready,
    .m_axi_wdata,.m_axi_wstrb,.m_axi_wlast,.m_axi_wvalid,.m_axi_wready,
    .m_axi_bid,.m_axi_bresp,.m_axi_bvalid,.m_axi_bready);

  logic [15:0] pcm[0:191999];
  logic [7:0] features[0:48479],written[0:4039];
  logic [31:0] counts[0:2],rng=1;
  integer seed=1,selected=0,negative=0,wave=8,ticks=0,case_id=0,sub_id=0;
  integer checks=0,cases_run=0,successes=0,cancels=0,errors=0,bad_configs=0,resets=0,flushes=0,permutations=0;
  integer aligned_drains=0,ack_tail_hits=0,triple_hits=0,late_service_hits=0,final_service_hits=0,abort_held_edges=0;
  bit late_service_seen=0;
  integer ar_count=0,ar_words=0,r_count=0,pcm_count=0,aw_count=0,aw_words=0,w_count=0,b_count=0;
  integer begins=0,starts=0,terminals=0,cleanup_certificates=0,feature_count=0,feature_responses=0;
  integer normal_loaded=0,retain_floor=0,mock_frame=0,discard_count=0,zero_w=0,bytes_written=0;
  integer result_reports=0,result_acks=0,r_fault_hits=0,b_fault_hits=0,f_fault_hits=0;
  integer foreign_r=0,owned_r_tail=0,foreign_b=0,owned_b_tail=0;
  integer ar_stalls=0,pcm_stalls=0,begin_stalls=0,core_stalls=0,aw_stalls=0,w_stalls=0;
  integer full_blocks=0,final_b_holds=0,early_starts=0,discard_no_credit=0,terminal_holds=0;
  integer local_final_holds=0,r_word_index=0,r_len=0,w_index=0,w_len=0,b_delay=0;
  integer r_mode=0,r_fault_word=271,r_extra_resp=0,b_mode=0,b_fault_burst=1,f_mode=0,f_fault_byte=0;
  integer core_mode=0,r_manual=0,b_manual=0;
  bit hold_begin=0,hold_core=0,hold_terminal=0,hold_pcm=0,hold_ar=0,hold_r=0;
  bit hold_freq=0,hold_frsp=0,hold_aw=0,hold_w=0,hold_b=0,hold_final_b=0;
  bit freeze_credit=0,auto_success=1,terminal_go=0,stalls=1;
  bit ring_fault=0,mul_fault=0,generation=0,core_owned=0,core_local_owner=0;
  bit fpending=0,r_open=0,r_pause=0,w_open=0,b_pending=0,b_pause=0;
  bit r_injected=0,b_injected=0,r_manual_token=0,b_manual_token=0;
  bit seen_report=0,seen_core_offer=0;
  logic [63:0] r_address=0,w_address=0,observed_r_error_addr=0,observed_b_error_addr=0;
  logic [15:0] accepted_core_epoch=0; logic [11:0] feature_saved=0;
  logic [89:0] result_saved=0;
  wire active=rst_n&&!flush;
  wire req_gate=!stalls||rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=!stalls||rng[2]||rng[5]||ticks%8==0;
  assign raw_free=11'(1024-(normal_loaded-retain_floor));
  assign primed=generation&&normal_loaded>=257;
  assign service_fault=ring_fault||mul_fault;
  assign br=active&&!hold_begin&&!core_owned&&!fpending&&!fv&&!pv;
  assign cr=active&&!hold_core&&!core_owned&&!cd;
  assign pr=active&&!hold_pcm&&(discard||raw_free!=0)&&req_gate;
  assign fr=active&&!hold_freq&&!fpending&&!fv&&req_gate;
  assign m_axi_arready=active&&!hold_ar&&!r_open&&!w_open&&req_gate;
  assign m_axi_awready=active&&!hold_aw&&!r_open&&!w_open&&req_gate;
  assign m_axi_wready=active&&!hold_w&&w_open&&!b_pending&&req_gate;

  // These are specification-derived mock FRAME release frontiers, not DUT
  // private state. They exercise occupancy/credit; no mock numerical work is
  // represented. freeze_credit deliberately prevents all such releases.
  function automatic integer frame_need(input integer f);
    if(f==0) frame_need=257;
    else if(f>=99) frame_need=16000;
    else frame_need=160*f+224;
  endfunction
  function automatic integer frame_floor(input integer f);
    if(f==0) frame_floor=0;
    else if(f==100) frame_floor=16000;
    else frame_floor=160*(f+1)-256;
  endfunction
  always @(negedge clk) begin
    ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
  end

  // All signals offered to DUT are registered with NBA at posedge, or are
  // combinational from controls changed only at negedge. Scoreboard counters
  // have a single writer here (except quiescent per-job initialization).
  always @(posedge clk) begin: services
    integer base,room,expected_len,absolute_word;
    bit bad_other_bytes;
    if(!rst_n||flush) begin
      generation<=0;normal_loaded<=0;retain_floor<=0;mock_frame<=0;ring_fault<=0;mul_fault<=0;
      core_owned<=0;core_local_owner<=0;cd<=0;fpending<=0;fv<=0;
      r_open<=0;r_pause<=0;w_open<=0;b_pending<=0;b_pause<=0;
      m_axi_rvalid<=0;m_axi_bvalid<=0;r_manual=0;b_manual=0;
    end else begin
      if(bv&&br) begin
        if(r_open||w_open||core_owned||cd||fpending||fv||pv||be!==job_epoch)
          $fatal(1,"STREAM_BEGIN ownership/epoch case=%0d sub=%0d",case_id,sub_id);
        generation<=1;normal_loaded<=0;retain_floor<=0;mock_frame<=0;ring_fault<=0;begins++;
        // mul_fault intentionally DOES NOT clear on BEGIN.
      end
      if(pv&&pr) begin
        if(!generation||pa!==14'(pcm_count)||pd!==pcm[wave*16000+pcm_count])
          $fatal(1,"STREAM_PCM address/data case=%0d sample=%0d addr=%0d",case_id,pcm_count,pa);
        pcm_count++;
        if(discard) begin discard_count++;if(raw_free==0) discard_no_credit++;end
        else begin
          if(raw_free==0||pa!==14'(normal_loaded)) $fatal(1,"STREAM_PCM overwrite/sequence");
          normal_loaded<=normal_loaded+1;
        end
      end
      if(core_owned&&!ca&&!discard&&!freeze_credit&&mock_frame<=100&&normal_loaded>=frame_need(mock_frame)) begin
        retain_floor<=frame_floor(mock_frame);mock_frame<=mock_frame+1;
      end
      if(cv) seen_core_offer=1;
      if(cv&&cr) begin
        if(!generation||!primed||core_owned||cd||starts!=0)
          $fatal(1,"STREAM_CORE START resource/generation/duplicate");
        core_owned<=1;core_local_owner<=1;accepted_core_epoch<=job_epoch;starts++;
        if(pcm_count<16000) early_starts++;
      end
      if(core_owned&&core_local_owner&&!hold_terminal&&
         (terminal_go||ca||(auto_success&&pcm_count==16000&&mock_frame==101))) begin
        // The test explicitly releases its last abstract local owner. The
        // terminal is registered only on a later edge observing it empty.
        core_local_owner<=0;cleanup_certificates++;
      end
      if(core_owned&&!core_local_owner&&!cd) begin
        cd<=1;cs<=core_mode==1?2'd2:core_mode==2?2'd3:core_mode==6?2'd1:(ca?2'd1:2'd0);
        ce<=accepted_core_epoch^(core_mode==3?16'd1:16'd0);
        retired<=core_mode==4?9'd504:9'd505;cfv<=core_mode!=5;
      end
      if(cd&&cdr) begin
        if(!core_owned||core_local_owner||cleanup_certificates!=starts)
          $fatal(1,"STREAM_CORE terminal without cleanup certificate");
        cd<=0;core_owned<=0;terminals++;
      end
      if(fq&&fr) begin
        if(faddr!==12'(feature_count)||feature_count>=4040||pcm_count!=16000||r_open||terminals!=1)
          $fatal(1,"STREAM_FEATURE premature/nonsequential request");
        fpending<=1;feature_saved<=faddr;feature_count++;
      end
      if(fpending&&!fv&&!hold_frsp&&rsp_gate) begin
        fv<=1;
        // Rejected payload must remain harmless even when all eight data
        // bits are unknown; do not let a valid fixture byte hide a leak.
        fd<=(f_mode!=0&&feature_saved==f_fault_byte)?8'hxx:features[wave*4040+feature_saved];
        fe<=f_mode==1&&feature_saved==f_fault_byte;
        ftag<=feature_saved^((f_mode==2&&feature_saved==f_fault_byte)?12'd1:12'd0);
      end
      if(fv&&fa) begin
        if(!fpending) $fatal(1,"STREAM_FEATURE unexpected response");
        if(fe||ftag!=feature_saved) begin
          if(f_mode==0||feature_saved!=f_fault_byte) $fatal(1,"STREAM_FEATURE unintended injection");
          if(fd!==8'hxx) $fatal(1,"STREAM_FEATURE rejected response was not poisoned");
          f_fault_hits++;
        end
        fv<=0;fpending<=0;feature_responses++;
      end
      if(m_axi_arvalid&&m_axi_arready) begin
        room=(4096-integer'(m_axi_araddr[11:0]))/8;expected_len=4000-ar_words;
        if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
        if(!generation||r_open||w_open||pv||m_axi_arid!==0||
           m_axi_araddr!==job_in+64'(8*ar_words)||m_axi_arlen+1!=expected_len||
           m_axi_arsize!==3||m_axi_arburst!==1||m_axi_arlock!==0||m_axi_arcache!==3||m_axi_arprot!==0||m_axi_arqos!==0)
          $fatal(1,"STREAM_AR geometry/owner case=%0d",case_id);
        // Check the actual offer as well as the handshake in the passive block.
        r_open<=1;r_address<=m_axi_araddr;r_len<=m_axi_arlen+1;r_word_index<=0;
        ar_words+=m_axi_arlen+1;ar_count++;
      end
      if(m_axi_rvalid&&m_axi_rready) begin
        if(!r_open) $fatal(1,"STREAM_R owner missing");
        m_axi_rvalid<=0;
        if(r_manual_token) begin
          if(m_axi_rid) foreign_r++;else owned_r_tail++;
        end else begin
          r_count++;
          if(m_axi_rid!=0||m_axi_rlast!=(r_word_index==r_len-1)||m_axi_rresp!=0) begin
            if(!r_injected||r_mode==0) $fatal(1,"STREAM_R unplanned protocol error");
            if((r_mode==1&&(m_axi_rid!=0||m_axi_rresp!=2||m_axi_rlast!=(r_word_index==r_len-1)))||
               (r_mode==2&&(m_axi_rid!=1||!m_axi_rlast||m_axi_rresp!=2'(r_extra_resp)))||
               (r_mode==3&&(m_axi_rid!=0||m_axi_rlast||r_word_index!=r_len-1||m_axi_rresp!=2'(r_extra_resp))))
              $fatal(1,"STREAM_R wrong injected cause");
            r_fault_hits++;observed_r_error_addr=r_address+64'(8*r_word_index);
          end
        end
        if(m_axi_rid==0&&m_axi_rlast) begin r_open<=0;r_pause<=0;end
        else if(r_manual_token||m_axi_rid!=0||m_axi_rresp!=0||r_word_index==r_len-1) r_pause<=1;
        else r_word_index<=r_word_index+1;
      end
      if(r_open&&!m_axi_rvalid&&!hold_r&&rsp_gate) begin
        if(!r_pause) begin
          base=integer'((r_address-job_in)/2)+4*r_word_index;
          absolute_word=integer'((r_address-job_in)/8)+r_word_index;
          for(integer k=0;k<4;k++) m_axi_rdata[16*k+:16]<=pcm[wave*16000+base+k];
          m_axi_rid<=0;m_axi_rresp<=0;m_axi_rlast<=r_word_index==r_len-1;r_manual_token<=0;
          if(!r_injected&&r_mode!=0&&absolute_word==r_fault_word) begin
            r_injected=1;
            case(r_mode)
              1:m_axi_rresp<=2;
              2:begin m_axi_rid<=1;m_axi_rlast<=1;m_axi_rresp<=2'(r_extra_resp);end
              3:begin
                if(r_word_index!=r_len-1) $fatal(1,"STREAM_R missing-LAST injection not at tail");
                m_axi_rlast<=0;m_axi_rresp<=2'(r_extra_resp);
              end
            endcase
          end
          m_axi_rvalid<=1;
        end else if(r_manual!=0) begin
          r_manual_token<=1;m_axi_rid<=r_manual==1;m_axi_rlast<=1;m_axi_rresp<=3;
          m_axi_rdata<=0;m_axi_rvalid<=1;r_manual=0;
        end
      end
      if(m_axi_awvalid&&m_axi_awready) begin
        room=(4096-integer'(m_axi_awaddr[11:0]))/8;expected_len=505-aw_words;
        if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
        if(r_open||w_open||terminals!=1||pcm_count!=16000||r_count!=4000||
           m_axi_awid!==0||m_axi_awaddr!==job_out+64'(8*aw_words)||m_axi_awlen+1!=expected_len||
           m_axi_awsize!==3||m_axi_awburst!==1||m_axi_awlock!==0||m_axi_awcache!==3||m_axi_awprot!==0||m_axi_awqos!==0)
          $fatal(1,"STREAM_AW geometry/owner/frontier");
        w_open<=1;w_address<=m_axi_awaddr;w_len<=m_axi_awlen+1;w_index<=0;
        aw_words+=m_axi_awlen+1;aw_count++;
      end
      if(m_axi_wvalid&&m_axi_wready) begin
        if(!w_open||m_axi_wlast!==(w_index==w_len-1)||!(m_axi_wstrb==0||m_axi_wstrb==255))
          $fatal(1,"STREAM_W geometry/strobe");
        base=integer'(w_address-job_out)+8*w_index;
        if(base<0||base+7>=4040) $fatal(1,"STREAM_W outside output");
        bad_other_bytes=0;
        for(integer k=1;k<8;k++) if(m_axi_wstrb[k]&&m_axi_wdata[8*k+:8]!==features[wave*4040+base+k]) bad_other_bytes=1;
        for(integer k=0;k<8;k++) if(m_axi_wstrb[k]) begin
          // Only the checker shadow of case1/wave8/byte0 is corrupted. The
          // feature producer and all protocol/identity expectations are intact.
          if(m_axi_wdata[8*k+:8]!==(features[wave*4040+base+k]^((negative!=0&&case_id==1&&sub_id==0&&base+k==0)?8'd1:8'd0))) begin
            if(negative!=0&&case_id==1&&sub_id==0&&wave==8&&base+k==0&&!bad_other_bytes&&
               m_axi_wstrb==255&&m_axi_wdata[7:0]===features[8*4040])
              $fatal(1,"FE_AXI_STREAM_CHECKER_FAIL BAD_EXPECT case=1 sub=0 wave=8 byte=0");
            $fatal(1,"STREAM_W oracle case=%0d sub=%0d byte=%0d",case_id,sub_id,base+k);
          end
          written[base+k]=m_axi_wdata[8*k+:8];bytes_written++;
        end
        if(m_axi_wstrb==0) zero_w++;
        w_count++;w_index<=w_index+1;
        if(m_axi_wlast) begin b_pending<=1;b_delay<=base==4032?12:2;end
      end
      if(b_pending&&b_delay>0) b_delay<=b_delay-1;
      if(b_pending&&w_address+64'(8*w_len)==job_out+4040&&!m_axi_bvalid) begin
        final_b_holds++;local_final_holds++;
        if(published||dv) $fatal(1,"STREAM final B publication before response");
      end
      if(b_pending&&!m_axi_bvalid&&!hold_b&&b_delay==0&&rsp_gate&&
         !(hold_final_b&&w_address+64'(8*w_len)==job_out+4040)) begin
        if(!b_pause) begin
          m_axi_bid<=0;m_axi_bresp<=0;b_manual_token<=0;
          if(!b_injected&&b_mode!=0&&aw_count==b_fault_burst) begin
            b_injected=1;m_axi_bid<=b_mode==2;m_axi_bresp<=b_mode==1?2'd2:2'd0;
          end
          m_axi_bvalid<=1;
        end else if(b_manual!=0) begin
          b_manual_token<=1;m_axi_bid<=b_manual==1;m_axi_bresp<=3;
          m_axi_bvalid<=1;b_manual=0;
        end
      end
      if(m_axi_bvalid&&m_axi_bready) begin
        if(!w_open||!b_pending||w_index!=w_len) $fatal(1,"STREAM_B owner/length");
        m_axi_bvalid<=0;
        if(b_manual_token) begin if(m_axi_bid) foreign_b++;else owned_b_tail++;end
        else begin
          b_count++;
          if(m_axi_bid||m_axi_bresp!=0) begin
            if(!b_injected||b_mode==0||(b_mode==1&&(m_axi_bid||m_axi_bresp!=2))||
               (b_mode==2&&(!m_axi_bid||m_axi_bresp!=0))) $fatal(1,"STREAM_B wrong injected cause");
            b_fault_hits++;observed_b_error_addr=w_address;
          end
        end
        if(!m_axi_bid) begin w_open<=0;b_pending<=0;b_pause<=0;end
        else b_pause<=1;
      end
      if(dv&&!seen_report) begin
        seen_report=1;result_reports++;result_saved={status,detail,error_addr,done_epoch};
      end
      if(seen_report&&busy&&{status,detail,error_addr,done_epoch}!==result_saved)
        $fatal(1,"STREAM first result payload changed after report");
      if(dv&&dr) begin
        result_acks++;
        if(result_acks!=1) $fatal(1,"STREAM duplicate result acknowledgement");
      end
    end
  end

  bit hb=0,hc=0,hp=0,hfq=0,har=0,haw=0,hw=0,hr=0,hbr=0,hfr=0,hcd=0;
  logic [15:0] sb=0,sc=0;logic [29:0] sp=0;logic [11:0] sfq=0;
  logic [89:0] sar=0,saw=0;logic [72:0] sw=0;
  logic [67:0] sr=0;logic [2:0] sbr=0;logic [20:0] sfr=0;logic [27:0] scd=0;
  always @(posedge clk) begin: passive_protocol
    if(!rst_n||flush) begin hb=0;hc=0;hp=0;hfq=0;har=0;haw=0;hw=0;hr=0;hbr=0;hfr=0;hcd=0;end
    else begin
      if(hb&&(!bv||be!==sb)) $fatal(1,"STREAM held BEGIN changed");
      if(hc&&(!cv||done_epoch!==sc)) $fatal(1,"STREAM held START changed");
      if(hp&&(!pv||{pa,pd}!==sp)) $fatal(1,"STREAM held PCM changed");
      if(hfq&&(!fq||faddr!==sfq)) $fatal(1,"STREAM held feature request changed");
      if(har&&(!m_axi_arvalid||{m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos}!==sar)) $fatal(1,"STREAM held AR changed");
      if(haw&&(!m_axi_awvalid||{m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos}!==saw)) $fatal(1,"STREAM held AW changed");
      if(hw&&(!m_axi_wvalid||{m_axi_wdata,m_axi_wstrb,m_axi_wlast}!==sw)) $fatal(1,"STREAM held W changed");
      // Check offered drain data on every cycle, including W backpressure.
      if(m_axi_wvalid&&(m_axi_wstrb===8'h00)&&(m_axi_wdata!==64'd0))
        $fatal(1,"STREAM zero-strobe W exposed nonzero or unknown data");
      if(hr&&(!m_axi_rvalid||{m_axi_rid,m_axi_rdata,m_axi_rresp,m_axi_rlast}!==sr)) $fatal(1,"STREAM testbench held R changed");
      if(hbr&&(!m_axi_bvalid||{m_axi_bid,m_axi_bresp}!==sbr)) $fatal(1,"STREAM testbench held B changed");
      if(hfr&&(!fv||{fd,fe,ftag}!==sfr)) $fatal(1,"STREAM testbench held feature response changed");
      if(hcd&&(!cd||{cs,ce,retired,cfv}!==scd)) $fatal(1,"STREAM testbench held core terminal changed");
      if(busy&&jr) $fatal(1,"STREAM busy exposed ready");
      // Passive acceptance witnesses, independent of the stimulus task's
      // intent. The old PCM valid is held across a real prior ABORT edge.
      if(case_id==21&&sub_id==1) begin
        if(service_fault&&!late_service_seen) begin
          if(abort_held_edges<1||!pv||pr||dv) $fatal(1,"STREAM late service missed pre-cancel owner barrier");
          late_service_seen=1;late_service_hits++;
        end
        if(abort_job&&pv&&!pr) abort_held_edges++;
      end
      if(case_id==31&&sub_id==1&&m_axi_bvalid&&m_axi_bready) begin
        if(w_count==505) begin
          if(m_axi_bid||m_axi_bresp!=0||!service_fault||abort_job) $fatal(1,"STREAM final OKAY B/service coincidence absent");
          final_service_hits++;
        end
      end
      if(case_id==23&&sub_id!=0&&dv&&dr&&m_axi_rvalid&&m_axi_rready&&!m_axi_rid&&m_axi_rlast) begin
        if(sub_id==1) begin
          if(!core_owned||cd) $fatal(1,"STREAM pair drain did not retain core owner");
          ack_tail_hits++;
        end else begin
          if(!cd||!cdr||core_local_owner) $fatal(1,"STREAM triple drain lacked real terminal certificate");
          triple_hits++;
        end
      end
      if(outstanding!==(r_open||w_open)) $fatal(1,"STREAM outstanding disagrees with accepted AXI owner");
      if((r_open||pv)&&m_axi_arlen!==8'(r_len-1))
        $fatal(1,"STREAM current burst length changed before final PCM lane");
      if(cdr&&!core_owned) $fatal(1,"STREAM terminal ready without accepted START owner");
      if(cv&&(!generation||!primed||begins!=1)) $fatal(1,"STREAM START offered before BEGIN/priming");
      if(m_axi_arvalid&&(!generation||begins!=1)) $fatal(1,"STREAM AR offered before BEGIN");
      if(!busy&&(bv||cv||pv||fq||m_axi_arvalid||m_axi_awvalid||m_axi_wvalid||outstanding||core_owned||cd||r_open||w_open||fpending||fv))
        $fatal(1,"STREAM IDLE bypassed owner");
      // Publication may legitimately remain high in IDLE from the preceding
      // job while the test initializes counters for the next command.
      if(published&&busy&&(r_open||w_open||core_owned||cd||fpending||fv||pcm_count!=16000||w_count!=505||bytes_written!=4040||terminals!=1))
        $fatal(1,"STREAM premature FEATURE_VALID");
      if(dv&&status==2&&detail=='h30&&(r_count!=4000||pcm_count!=16000||core_owned||cd))
        $fatal(1,"STREAM tentative service/core fault published before validation/cleanup");
      if(dv&&status==1&&(r_open||w_open||core_owned||cd||fpending||fv||bv||cv||pv||fq))
        $fatal(1,"STREAM ordinary cancellation published before drain");
      if(dv&&status==2&&detail=='h31&&(w_open||fpending||fv))
        $fatal(1,"STREAM feature fault published before owed write drain");
      if(normal_loaded<retain_floor||normal_loaded-retain_floor>1024) $fatal(1,"STREAM mock credit invariant");
      if(m_axi_arvalid&&!har&&!discard&&raw_free<4*(integer'(m_axi_arlen)+1))
        $fatal(1,"STREAM AR offered without whole-burst credit");
      if(begins==1&&!discard&&raw_free==0&&!r_open&&!pv&&!m_axi_arvalid&&busy) full_blocks++;
      hb=bv&&!br;hc=cv&&!cr;hp=pv&&!pr;hfq=fq&&!fr;
      har=m_axi_arvalid&&!m_axi_arready;haw=m_axi_awvalid&&!m_axi_awready;hw=m_axi_wvalid&&!m_axi_wready;
      hr=m_axi_rvalid&&!m_axi_rready;hbr=m_axi_bvalid&&!m_axi_bready;hfr=fv&&!fa;hcd=cd&&!cdr;
      sb=be;sc=done_epoch;sp={pa,pd};sfq=faddr;
      sar={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};
      saw={m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos};
      sw={m_axi_wdata,m_axi_wstrb,m_axi_wlast};sr={m_axi_rid,m_axi_rdata,m_axi_rresp,m_axi_rlast};
      sbr={m_axi_bid,m_axi_bresp};sfr={fd,fe,ftag};scd={cs,ce,retired,cfv};
      if(hb) begin_stalls++;if(hc) core_stalls++;if(hp) pcm_stalls++;if(har) ar_stalls++;
      if(haw) aw_stalls++;if(hw) w_stalls++;if(hcd) terminal_holds++;
    end
  end

  task automatic step(input integer n=1); repeat(n) @(negedge clk); endtask
  task automatic defaults;
    begin
      if(busy||dv||r_open||w_open||core_owned||cd||fpending||fv) $fatal(1,"STREAM test reconfigure while owned");
      abort_job=0;invalidate=0;jv=0;dr=0;pgood=1;wave=8;
      hold_begin=0;hold_core=0;hold_terminal=0;hold_pcm=0;hold_ar=0;hold_r=0;
      hold_freq=0;hold_frsp=0;hold_aw=0;hold_w=0;hold_b=0;hold_final_b=0;
      freeze_credit=0;auto_success=1;terminal_go=0;stalls=1;
      r_mode=0;r_fault_word=271;r_extra_resp=0;b_mode=0;b_fault_burst=1;f_mode=0;f_fault_byte=0;core_mode=0;
      r_manual=0;b_manual=0;ring_fault=0; // mul_fault clears only by common reset/flush.
    end
  endtask
  task automatic start_job(input logic [63:0] src=64'h2000,dst=64'h12000);
    integer watchdog;
    begin
      if(busy||dv||r_open||w_open||core_owned||cd||fpending||fv) $fatal(1,"STREAM start while owned");
      ar_count=0;ar_words=0;r_count=0;pcm_count=0;aw_count=0;aw_words=0;w_count=0;b_count=0;
      begins=0;starts=0;terminals=0;cleanup_certificates=0;feature_count=0;feature_responses=0;
      discard_count=0;zero_w=0;bytes_written=0;result_reports=0;result_acks=0;
      r_fault_hits=0;b_fault_hits=0;f_fault_hits=0;foreign_r=0;owned_r_tail=0;foreign_b=0;owned_b_tail=0;
      seen_report=0;seen_core_offer=0;r_injected=0;b_injected=0;local_final_holds=0;
      observed_r_error_addr=0;observed_b_error_addr=0;
      for(integer k=0;k<4040;k++) written[k]=8'hx;
      job_in=src;job_out=dst;job_epoch=epoch;in_base=src;out_base=dst;
      step();jv=1;watchdog=0;
      do begin @(posedge clk);watchdog++;if(watchdog>1000) $fatal(1,"STREAM job ready timeout");end while(!jr);
      step();jv=0;
    end
  endtask
  localparam integer E_BEGIN=1,E_CORE=2,E_AR=3,E_PCM=4,E_FREQ=5,E_F_PENDING=6,
      E_F_RSP=7,E_AW=8,E_W=9,E_B_PENDING=10,E_B_RSP=11,E_FULL=12,E_LAST_PCM=13,
      E_ALL_PCM=14,E_CORE_OWNED=15,E_CORE_DONE=16,E_R_PAUSE=17,E_B_PAUSE=18,E_FINAL_B=19,
      E_RESULT=20,E_FIRST_BURST_LANES=21,E_CREDIT60=22,E_BEGIN_ACCEPTED=23,E_TERMINAL_OFFER=24,E_READ_OWNER=25,
      E_LOCAL_EMPTY=26,E_OWN_TAIL=27;
  function automatic bit reached(input integer e);
    case(e)
      E_BEGIN:reached=bv;
      E_CORE:reached=cv;
      E_AR:reached=m_axi_arvalid;
      E_PCM:reached=pv;
      E_FREQ:reached=fq;
      E_F_PENDING:reached=fpending;
      E_F_RSP:reached=fv&&fa;
      E_AW:reached=m_axi_awvalid;
      E_W:reached=m_axi_wvalid;
      E_B_PENDING:reached=b_pending;
      E_B_RSP:reached=m_axi_bvalid&&m_axi_bready;
      // Generation metadata deliberately survives until the next BEGIN. A
      // preceding discarded job can leave a full old ring during CHECK.
      E_FULL:reached=begins==1&&pcm_count==1024&&normal_loaded==1024&&raw_free==0&&!r_open&&!pv;
      E_LAST_PCM:reached=pv&&pa==15999;
      E_ALL_PCM:reached=pcm_count==16000&&!r_open&&!pv;
      E_CORE_OWNED:reached=core_owned;
      E_CORE_DONE:reached=terminals==1;
      E_R_PAUSE:reached=r_pause&&!m_axi_rvalid;
      E_B_PAUSE:reached=b_pause&&!m_axi_bvalid;
      E_FINAL_B:reached=b_pending&&w_count==505;
      E_RESULT:reached=dv;
      E_FIRST_BURST_LANES:reached=pv&&pa==0&&!r_open;
      E_CREDIT60:reached=begins==1&&pcm_count==964&&normal_loaded==964&&!r_open&&!pv;
      E_BEGIN_ACCEPTED:reached=begins==1;
      E_TERMINAL_OFFER:reached=cd;
      E_READ_OWNER:reached=r_open;
      E_LOCAL_EMPTY:reached=core_owned&&!core_local_owner&&!cd;
      E_OWN_TAIL:reached=m_axi_rvalid&&m_axi_rready&&!m_axi_rid&&m_axi_rlast;
      default:reached=0;
    endcase
  endfunction
  task automatic reach(input integer e);
    integer watchdog;
    begin watchdog=0;while(!reached(e)) begin step();watchdog++;if(watchdog>300000)
      $fatal(1,"STREAM reach timeout case=%0d sub=%0d event=%0d R=%0d PCM=%0d W=%0d core=%0d",case_id,sub_id,e,r_count,pcm_count,w_count,core_owned);end end
  endtask
  task automatic assert_busy(input integer cycles=6);
    begin repeat(cycles) begin step();if(!busy||jr) $fatal(1,"STREAM ownership released early case=%0d",case_id);end end
  endtask
  task automatic result_is(input integer code,why,input logic [63:0] addr);
    begin
      reach(E_RESULT);
      if(status!==2'(code)||detail!==8'(why)||error_addr!==addr||done_epoch!==job_epoch||published!==(code==0))
        $fatal(1,"STREAM result case=%0d sub=%0d got=%0d/%h/%h epoch=%h pub=%b expected=%0d/%h/%h",case_id,sub_id,status,detail,error_addr,done_epoch,published,code,why,addr);
      step(6);
      if(!dv||result_reports!=1||result_acks!=0) $fatal(1,"STREAM held result/report multiplicity");
    end
  endtask
  task automatic ack_result;
    begin if(!dv) $fatal(1,"STREAM ACK without result");dr=1;step();dr=0;step();if(dv||result_acks!=1) $fatal(1,"STREAM ACK not persistent");end
  endtask
  task automatic idle_check;
    integer watchdog;
    begin
      watchdog=0;while(busy) begin step();watchdog++;if(watchdog>1000) $fatal(1,"STREAM final owner drain timeout");end
      step(3);
      if(dv||outstanding||poison||r_open||w_open||core_owned||core_local_owner||cd||fpending||fv||
         m_axi_rvalid||m_axi_bvalid||bv||cv||pv||fq||m_axi_arvalid||m_axi_awvalid||m_axi_wvalid||!jr)
        $fatal(1,"STREAM pending after completion");
      if(starts!=terminals||terminals!=cleanup_certificates||feature_count!=feature_responses)
        $fatal(1,"STREAM completion certificate/feature balance");
    end
  endtask
  task automatic emit_case(input integer code,why,input logic [63:0] addr);
    begin
      checks++;
      case(code) 0:successes++;1:cancels++;2:errors++;3:bad_configs++;4:begin end default:$fatal(1,"STREAM bad expected status");endcase
      $display("FE_AXI_STREAM_CASE case=%0d sub=%0d status=%0d detail=%02h address=%016h wave=%0d begins=%0d starts=%0d terminals=%0d certificates=%0d AR=%0d R=%0d PCM=%0d discard=%0d AW=%0d W=%0d B=%0d features=%0d bytes=%0d zeroW=%0d reports=%0d acks=%0d r_faults=%0d b_faults=%0d f_faults=%0d foreignR=%0d ownR=%0d foreignB=%0d ownB=%0d pending=0",
        case_id,sub_id,code,8'(why),addr,wave,begins,starts,terminals,cleanup_certificates,ar_count,r_count,pcm_count,discard_count,
        aw_count,w_count,b_count,feature_count,bytes_written,zero_w,result_reports,result_acks,r_fault_hits,b_fault_hits,f_fault_hits,foreign_r,owned_r_tail,foreign_b,owned_b_tail);
    end
  endtask
  task automatic finish_job(input integer code,why=0,input logic [63:0] addr=0,input bit full_dma=0);
    begin
      result_is(code,why,addr);abort_job=0;ack_result();idle_check();
      if(result_reports!=1||result_acks!=1) $fatal(1,"STREAM result totals");
      if(full_dma&&(r_count!=4000||pcm_count!=16000||ar_words!=4000)) $fatal(1,"STREAM full DMA validation incomplete");
      if(code==0) begin
        if(r_count!=4000||pcm_count!=16000||ar_words!=4000||aw_words!=505||w_count!=505||b_count!=aw_count||
           feature_count!=4040||bytes_written!=4040||zero_w!=0||begins!=1||starts!=1||terminals!=1||discard_count!=0||local_final_holds<8)
          $fatal(1,"STREAM success exact count mismatch");
        for(integer k=0;k<4040;k++) if(written[k]!==features[wave*4040+k]) $fatal(1,"STREAM output readback byte=%0d",k);
      end
      emit_case(code,why,addr);
    end
  endtask
  task automatic send_r_tail(input bit foreign_id);
    integer before_count,watchdog;
    begin
      reach(E_R_PAUSE);before_count=foreign_id?foreign_r:owned_r_tail;r_manual=foreign_id?1:2;watchdog=0;
      while((foreign_id?foreign_r:owned_r_tail)==before_count) begin step();watchdog++;if(watchdog>1000) $fatal(1,"STREAM manual R tail timeout");end
      step();
      if(foreign_id&&(!r_open||!outstanding||!busy||!poison)) $fatal(1,"STREAM foreign RLAST released owner");
      if(!foreign_id&&(r_open||outstanding||poison)) $fatal(1,"STREAM matching RLAST did not close read owner");
    end
  endtask
  task automatic send_b_tail(input bit foreign_id);
    integer before_count,watchdog;
    begin
      reach(E_B_PAUSE);before_count=foreign_id?foreign_b:owned_b_tail;b_manual=foreign_id?1:2;watchdog=0;
      while((foreign_id?foreign_b:owned_b_tail)==before_count) begin step();watchdog++;if(watchdog>1000) $fatal(1,"STREAM manual B tail timeout");end
      step();if(foreign_id&&(!w_open||!outstanding||!busy||!poison)) $fatal(1,"STREAM foreign BID released owner");
      if(!foreign_id&&(w_open||outstanding||poison)) $fatal(1,"STREAM matching BID did not close write owner");
    end
  endtask
  task automatic common_clear(input bit reset_instead);
    begin
      if(reset_instead) begin rst_n=0;resets++;end else begin flush=1;flushes++;end
      step(2);rst_n=1;flush=0;abort_job=0;jv=0;dr=0;step(3);
      if(busy||dv||published||outstanding||poison||r_open||w_open||core_owned||core_local_owner||cd||fv||fpending||
         bv||cv||pv||fq||m_axi_arvalid||m_axi_awvalid||m_axi_wvalid||m_axi_rvalid||m_axi_bvalid||mul_fault||ring_fault)
        $fatal(1,"STREAM common clear left ownership");
    end
  endtask
  task automatic early_terminal(input integer mode);
    begin
      freeze_credit=1;auto_success=0;hold_terminal=1;core_mode=mode;
      start_job();reach(E_FULL);
      if(starts!=1||terminals!=0||dv||ar_words!=256||r_count!=256||pcm_count!=1024) $fatal(1,"STREAM early-terminal anchor not full");
      assert_busy();terminal_go=1;hold_terminal=0;reach(E_CORE_DONE);step(2);
      if(!discard||dv||raw_free!=0) $fatal(1,"STREAM tentative terminal did not preserve frontier/discard");
    end
  endtask
  task automatic poison_permutation(input integer permutation);
    integer action;
    begin
      hold_terminal=1;auto_success=0;r_mode=3;r_fault_word=79;
      start_job();result_is(2,'h12,64'h2000+79*8);
      if(starts!=1||!core_owned||!ca||!r_open||!poison||r_fault_hits!=1) $fatal(1,"STREAM poison anchor");
      send_r_tail(1);assert_busy();
      for(integer slot=0;slot<3;slot++) begin
        // Independent explicit permutation table: 0=ACK,1=owned RLAST,2=core terminal.
        case(permutation)
          0:case(slot) 0:action=0;1:action=1;2:action=2;endcase
          1:case(slot) 0:action=0;1:action=2;2:action=1;endcase
          2:case(slot) 0:action=1;1:action=0;2:action=2;endcase
          3:case(slot) 0:action=1;1:action=2;2:action=0;endcase
          4:case(slot) 0:action=2;1:action=0;2:action=1;endcase
          5:case(slot) 0:action=2;1:action=1;2:action=0;endcase
          default:$fatal(1,"STREAM invalid permutation");
        endcase
        case(action)
          0:begin ack_result();abort_job=0;end
          1:send_r_tail(0);
          2:begin hold_terminal=0;terminal_go=1;reach(E_CORE_DONE);step();end
        endcase
        if(slot<2) begin
          assert_busy();
          if(core_owned&&!ca) $fatal(1,"STREAM result ACK cleared core_abort");
          if(r_open) send_r_tail(1);
        end
      end
      idle_check();
      if(result_reports!=1||result_acks!=1||r_fault_hits!=1||owned_r_tail!=1||foreign_r<1||terminals!=1||cs!=1)
        $fatal(1,"STREAM poison permutation accounting");
      permutations++;emit_case(2,'h12,64'h2000+79*8);
    end
  endtask

  task automatic poison_aligned(input bit triple);
    begin
      defaults();hold_terminal=1;auto_success=0;r_mode=3;r_fault_word=79;
      start_job();result_is(2,'h12,64'h2000+79*8);send_r_tail(1);assert_busy();
      if(triple) begin
        // A real certificate is created only after the last mock local owner
        // is retired. Register RVALID and terminal VALID on the following edge
        // together; no force, withdrawn token, or fake terminal is used.
        stalls=0;terminal_go=1;hold_terminal=0;reach(E_LOCAL_EMPTY);
      end
      r_manual=2;reach(E_OWN_TAIL);
      if(triple&&(!cd||!cdr)) $fatal(1,"STREAM aligned terminal was not offered with tail");
      dr=1;@(posedge clk);
      if(!(dv&&dr&&m_axi_rvalid&&m_axi_rready&&!m_axi_rid&&m_axi_rlast)||
         (triple&&!(cd&&cdr))) $fatal(1,"STREAM intended coincident accept did not occur");
      step();dr=0;step();
      if(result_acks!=1||owned_r_tail!=1||r_open||outstanding||poison) $fatal(1,"STREAM aligned ACK/tail ownership");
      if(!triple) begin
        assert_busy();if(!core_owned||!ca||dv) $fatal(1,"STREAM paired ACK/tail lost pending core");
        terminal_go=1;hold_terminal=0;reach(E_CORE_DONE);
      end
      idle_check();
      if((triple?triple_hits:ack_tail_hits)!=1||foreign_r!=1||r_fault_hits!=1||terminals!=1||cs!=1)
        $fatal(1,"STREAM aligned poison witness/counts");
      aligned_drains++;emit_case(2,'h12,64'h2000+79*8);
    end
  endtask

  task automatic run_case(input integer id);
    integer saved,mode,lane_guard;
    begin
      case_id=id;sub_id=0;defaults();cases_run++;
      case(id)
        1:begin start_job();finish_job(0);if(ar_count!=250||aw_count!=32) $fatal(1,"STREAM aligned burst count");end
        2:begin
          wave=9;start_job(64'h1000001ff8,64'h2000012ff8);finish_job(0);
          if(ar_count!=251||aw_count!=33) $fatal(1,"STREAM page/high-address burst count");
        end
        3:begin
          // First RLAST closes AXI after one word; its four PCM lanes still
          // reserve the entire burst and must prevent the next AR.
          hold_pcm=1;freeze_credit=1;start_job(64'h1ff8,64'h12ff8);reach(E_FIRST_BURST_LANES);
          saved=ar_count;repeat(8) begin step();if(ar_count!=saved||m_axi_arvalid||outstanding) $fatal(1,"STREAM last-word reservation released before lanes");end
          hold_pcm=0;
          // Sample one falling edge at a time so lane 1 is stopped before
          // its first acceptance, independently of the seeded ready gate.
          lane_guard=0;
          while(pcm_count!==1) begin
            step();lane_guard++;
            if(pcm_count>1||lane_guard>1000) $fatal(1,"STREAM first-word lane 1 wait missed target");
          end
          hold_pcm=1;
          if(pv!==1'b1||pa!==14'd1||m_axi_arlen!==8'd0||
             r_count!=1||ar_count!=1||outstanding!==1'b0||m_axi_arvalid!==1'b0)
            $fatal(1,"STREAM first-word lane 1 boundary mismatch");
          repeat(8) begin
            step();
            if(pcm_count!==1||pv!==1'b1||pa!==14'd1||m_axi_arlen!==8'd0||
               r_count!=1||ar_count!=1||outstanding!==1'b0||m_axi_arvalid!==1'b0)
              $fatal(1,"STREAM first-word lane 1 hold changed reservation");
          end
          hold_pcm=0;
          // This 4KB shape reaches 964, not 1024: a 64-sample next burst has
          // only 60 slots. It is a full-burst credit block, not ring overflow.
          reach(E_CREDIT60);saved=ar_count;
          repeat(8) begin step();if(ar_count!=saved||m_axi_arvalid||raw_free!=60) $fatal(1,"STREAM insufficient burst credit admitted AR");end
          freeze_credit=0;finish_job(0);
        end
        4:begin
          hold_begin=1;start_job();reach(E_BEGIN);abort_job=1;assert_busy();abort_job=0;assert_busy();
          if(!bv||begins||ar_count||starts||dv) $fatal(1,"STREAM held BEGIN cancel semantics");
          hold_begin=0;finish_job(1);if(begins!=1||ar_count||starts) $fatal(1,"STREAM canceled BEGIN side effect");
        end
        5:begin
          hold_core=1;hold_terminal=1;start_job();reach(E_CORE);reach(E_FULL);
          abort_job=1;assert_busy();abort_job=0;assert_busy();
          if(!cv||!ca||starts||dv) $fatal(1,"STREAM offered START withdrawn by abort");
          hold_core=0;reach(E_CORE_OWNED);assert_busy();if(!ca||dv) $fatal(1,"STREAM accepted START owner lost");
          hold_terminal=0;finish_job(1);
          if(starts!=1||cs!=1||ar_count!=16||r_count!=256||pcm_count!=1024||discard_count)
            $fatal(1,"STREAM START cancel terminal/counts");
        end
        6:begin hold_ar=1;start_job();reach(E_AR);abort_job=1;assert_busy();abort_job=0;hold_ar=0;finish_job(1);if(ar_count!=1||r_count!=16||pcm_count||starts) $fatal(1,"STREAM AR cancel counts");end
        7:begin hold_pcm=1;start_job();reach(E_PCM);abort_job=1;assert_busy();abort_job=0;hold_pcm=0;finish_job(1);if(pcm_count!=1||r_count!=16||starts) $fatal(1,"STREAM PCM cancel counts");end
        8:begin hold_freq=1;start_job();reach(E_FREQ);abort_job=1;assert_busy();abort_job=0;hold_freq=0;finish_job(1,0,0,1);if(feature_count!=1||aw_count) $fatal(1,"STREAM feature request cancel counts");end
        9,10,11,12,13:begin
          early_terminal(id-8);finish_job(2,'h30,0,1);
          if(discard_count!=14976||aw_count||r_fault_hits) $fatal(1,"STREAM early core discard accounting");
        end
        14:begin
          hold_begin=1;start_job();reach(E_BEGIN);hold_begin=0;
          reach(E_BEGIN_ACCEPTED);ring_fault=1;finish_job(2,'h30,0,1);
          if(starts||discard_count!=16000||aw_count) $fatal(1,"STREAM pre-START service accounting");
        end
        15:begin
          hold_core=1;hold_terminal=1;start_job();reach(E_CORE);reach(E_FULL);ring_fault=1;assert_busy();
          if(!cv||!ca||starts) $fatal(1,"STREAM service retracted offered START");
          hold_core=0;reach(E_CORE_OWNED);assert_busy();hold_terminal=0;finish_job(2,'h30,0,1);
          if(starts!=1||cs!=1||aw_count||discard_count!=14976) $fatal(1,"STREAM service cleanup certificate");
        end
        16:begin ring_fault=1;start_job();finish_job(0);if(ring_fault) $fatal(1,"STREAM old ring fault not cleared by BEGIN");end
        17:begin
          mul_fault=1;start_job();finish_job(2,'h30,0,1);
          if(starts||!mul_fault||discard_count!=16000) $fatal(1,"STREAM persistent mul fault lost by arming");
          common_clear(0);sub_id=1;defaults();start_job();finish_job(0);
        end
        18,19,20:begin
          r_mode=id-17;r_fault_word=id==19?256:271;r_extra_resp=id==18?0:3;early_terminal(1);
          if(id==18) finish_job(2,'h13,64'h2000+271*8);
          else begin
            result_is(2,id==19?'h11:'h12,64'h2000+64'(8*r_fault_word));
            send_r_tail(1);ack_result();assert_busy();send_r_tail(0);idle_check();
            emit_case(2,id==19?'h11:'h12,64'h2000+64'(8*r_fault_word));
          end
          if(r_fault_hits!=1||observed_r_error_addr!=64'h2000+64'(8*r_fault_word)||aw_count) $fatal(1,"STREAM DMA priority injection mismatch");
        end
        21:begin
          for(mode=0;mode<2;mode++) begin
            sub_id=mode;defaults();early_terminal(1);reach(E_LAST_PCM);hold_pcm=1;step(3);abort_job=1;
            if(mode==1) begin
              step(2);if(dv||!pv||pr||abort_held_edges<1) $fatal(1,"STREAM late-service barrier anchor");
              ring_fault=1;step(2);if(dv||late_service_hits!=1) $fatal(1,"STREAM late-service premature publication");
            end
            hold_pcm=0;reach(E_ALL_PCM);abort_job=0;finish_job(1,0,0,1);
            if(aw_count) $fatal(1,"STREAM last-lane abort wrote features");
          end
        end
        22:begin
          for(mode=0;mode<2;mode++) begin
            sub_id=mode;defaults();auto_success=0;hold_terminal=1;core_mode=mode==0?1:0;
            start_job();reach(E_ALL_PCM);step(2);
            if(mode==0) begin terminal_go=1;hold_terminal=0;reach(E_TERMINAL_OFFER);abort_job=1;end
            else begin ring_fault=1;abort_job=1;hold_terminal=0;end
            finish_job(2,'h30,0,1);if(aw_count) $fatal(1,"STREAM post-frontier error wrote features");
          end
        end
        23:begin poison_permutation(0);sub_id=1;poison_aligned(0);sub_id=2;poison_aligned(1);end
        24,25,26,27,28:poison_permutation(id-23);
        29:begin
          hold_terminal=1;auto_success=0;r_mode=3;r_fault_word=79;start_job();result_is(2,'h12,64'h2000+79*8);
          ack_result();hold_terminal=0;reach(E_CORE_DONE);send_r_tail(1);assert_busy(32);
          if(!r_open||!outstanding||!poison||dv) $fatal(1,"STREAM missing RLAST silently recovered");
          common_clear(0);emit_case(2,'h12,64'h2000+79*8);
          sub_id=1;defaults();start_job();finish_job(0);
        end
        30:begin
          hold_terminal=1;freeze_credit=1;start_job();reach(E_FULL);hold_r=1;freeze_credit=0;
          reach(E_READ_OWNER);assert_busy();
          if(!core_owned||!r_open||ar_count!=17||r_count!=256||pcm_count!=1024||dv||published||result_reports||terminals||cleanup_certificates)
            $fatal(1,"STREAM reset anchor owners/counts missing");
          // Marker status=4 is a TB-only RESET observation sentinel. No such
          // value exists on the two-bit DUT status port, and no result is due.
          common_clear(1);emit_case(4,0,0);
          sub_id=1;defaults();wave=9;start_job();finish_job(0);
        end
        31:begin
          for(mode=0;mode<2;mode++) begin
            sub_id=mode;defaults();hold_final_b=1;start_job();reach(E_FINAL_B);assert_busy();hold_final_b=0;reach(E_B_RSP);
            if(mode==0) abort_job=1;else ring_fault=1;
            finish_job(mode==0?1:2,mode==0?0:'h30,0,1);
            if(w_count!=505||bytes_written!=4040||(mode==1&&final_service_hits!=1)) $fatal(1,"STREAM final B boundary not hit");
          end
        end
        32:begin
          hold_b=1;b_mode=1;start_job();reach(E_B_PENDING);hold_b=0;reach(E_B_RSP);abort_job=1;
          finish_job(2,'h25,64'h12000,1);if(b_fault_hits!=1||observed_b_error_addr!=64'h12000) $fatal(1,"STREAM B error not observed");
        end
        33,34:begin
          hold_b=1;start_job();reach(E_B_PENDING);
          if(id==34) begin ring_fault=1;step(3);if(status!=2||detail!='h30||error_addr!=0||dv) $fatal(1,"STREAM prior 30 not locked before foreign BID");end
          b_mode=2;hold_b=0;result_is(2,id==33?'h24:'h30,id==33?64'h12000:64'd0);
          if(!poison||!outstanding||b_fault_hits!=1) $fatal(1,"STREAM B poison not observed");
          send_b_tail(1);ack_result();assert_busy();send_b_tail(0);idle_check();
          emit_case(2,id==33?'h24:'h30,id==33?64'h12000:64'd0);
        end
        35:begin
          for(mode=1;mode<=2;mode++) begin
            sub_id=mode-1;defaults();hold_frsp=1;f_mode=mode;start_job();reach(E_F_PENDING);
            hold_frsp=0;reach(E_F_RSP);ring_fault=1;
            finish_job(2,'h31,0,1);if(f_fault_hits!=1||aw_count||feature_count!=1) $fatal(1,"STREAM service/feature same-edge priority not hit");
          end
        end
        36,37:begin
          hold_b=1;b_mode=id==36?1:2;start_job();reach(E_B_PENDING);hold_b=0;reach(E_B_RSP);ring_fault=1;
          if(id==36) finish_job(2,'h25,64'h12000,1);
          else begin result_is(2,'h24,64'h12000);ack_result();assert_busy();send_b_tail(0);idle_check();emit_case(2,'h24,64'h12000);end
          if(b_fault_hits!=1||observed_b_error_addr!=64'h12000) $fatal(1,"STREAM service/B same-edge cause not hit");
        end
        38:begin
          for(mode=0;mode<2;mode++) begin
            sub_id=mode;defaults();f_mode=1;f_fault_byte=mode==0?8:15;
            start_job();finish_job(2,'h31,64'(f_fault_byte),1);
            if(f_fault_hits!=1||aw_count!=1||aw_words!=16||w_count!=16||zero_w!=15||bytes_written!=8||feature_count!=f_fault_byte+1)
              $fatal(1,"STREAM feature failure after AW drain counts");
          end
        end
        39:begin
          hold_w=1;start_job();reach(E_W);abort_job=1;assert_busy();abort_job=0;hold_w=0;finish_job(1,0,0,1);
          if(aw_count!=1||w_count!=16||zero_w!=15||bytes_written!=8||feature_count!=8) $fatal(1,"STREAM held W cancel drain counts");
        end
        40:begin
          hold_aw=1;start_job();reach(E_AW);abort_job=1;assert_busy();abort_job=0;hold_aw=0;finish_job(1,0,0,1);
          if(aw_count!=1||w_count!=16||zero_w!=16||bytes_written!=0||feature_count!=8) $fatal(1,"STREAM held AW cancel drain counts");
        end
        41:begin
          for(mode=0;mode<8;mode++) begin
            sub_id=mode;defaults();
            case(mode)
              0:start_job(0,64'h12000);
              1:start_job(64'h2001,64'h12000);
              2:start_job(64'h2000,0);
              3:start_job(64'h2000,64'h12001);
              4:start_job(64'hffffffffffff8300,64'h12000);
              5:start_job(64'h2000,64'hfffffffffffff038);
              6:start_job(64'h2000,64'h2008);
              7:begin pgood=0;start_job();abort_job=1;end
            endcase
            finish_job(3,1);if(begins||ar_count||aw_count||starts||seen_core_offer) $fatal(1,"STREAM preflight side effect");
          end
        end
        42:begin
          for(mode=0;mode<2;mode++) begin
            sub_id=mode;defaults();if(mode==1) begin r_mode=1;r_fault_word=271;end
            early_terminal(6);
            if(mode==0) finish_job(1,0,0,1);else finish_job(2,'h13,64'h2000+271*8);
            if(aw_count||cs!=1||(mode==1&&r_fault_hits!=1)||(mode==0&&discard_count!=14976)) $fatal(1,"STREAM early status1 classification");
          end
        end
        default:$fatal(1,"STREAM unsupported case ID");
      endcase
      $display("FE_AXI_STREAM_GROUP case=%0d completed=1",id);
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("CASE_ID=%d",selected)) begin end
    if($value$plusargs("BAD_EXPECT=%d",negative)) begin end
    if(seed<=0||selected<0||selected>42||negative<0||negative>1||(negative!=0&&selected!=0&&selected!=1))
      $fatal(1,"STREAM invalid test selection/seed");
    rng=32'(seed);$readmemh("job_counts.mem",counts);
    if(counts[0]!==12||counts[1]!==101||counts[2]!==4040) $fatal(1,"STREAM fixture counts");
    $readmemh("pcm.mem",pcm);$readmemh("job_features.mem",features);
    step(4);rst_n=1;step(3);
    for(integer id=1;id<=42;id++) if(selected==0||selected==id) run_case(id);
    if(negative!=0) $fatal(1,"STREAM checker negative escaped");
    if(selected==0) begin
      if(cases_run!=42||checks!=60||successes!=7||cancels!=11||errors!=33||bad_configs!=8||flushes!=2||resets!=1||permutations!=6||
         aligned_drains!=2||late_service_hits!=1||final_service_hits!=1||ack_tail_hits!=1||triple_hits!=1)
        $fatal(1,"STREAM matrix totals cases=%0d checks=%0d success=%0d cancel=%0d errors=%0d bad=%0d flush=%0d reset=%0d permutations=%0d",cases_run,checks,successes,cancels,errors,bad_configs,flushes,resets,permutations);
      if(begin_stalls==0||core_stalls==0||ar_stalls==0||pcm_stalls==0||aw_stalls==0||w_stalls==0||full_blocks==0||early_starts==0||discard_no_credit==0||final_b_holds==0)
        $fatal(1,"STREAM empty directed/backpressure coverage");
    end
    $display("FE_AXI_STREAM_BOUNDARY pre_cancel_service=%0d final_b_service=%0d ack_tail=%0d ack_tail_terminal=%0d",
      late_service_hits,final_service_hits,ack_tail_hits,triple_hits);
    $display("FE_AXI_STREAM_COVER seed=%0d begin_stalls=%0d core_stalls=%0d ar_stalls=%0d pcm_stalls=%0d aw_stalls=%0d w_stalls=%0d full_blocks=%0d early_starts=%0d discard_no_credit=%0d final_b_holds=%0d permutations=%0d aligned_drains=%0d",
      seed,begin_stalls,core_stalls,ar_stalls,pcm_stalls,aw_stalls,w_stalls,full_blocks,early_starts,discard_no_credit,final_b_holds,permutations,aligned_drains);
    $display("FE_AXI_STREAM_PASS selected=%0d cases=%0d checks=%0d successes=%0d cancels=%0d errors=%0d bad_configs=%0d flushes=%0d resets=%0d permutations=%0d aligned_drains=%0d pending=0",
      selected,cases_run,checks,successes,cancels,errors,bad_configs,flushes,resets,permutations,aligned_drains);$finish;
  end
  initial begin #1200000000;$fatal(1,"STREAM global timeout case=%0d sub=%0d",case_id,sub_id);end
endmodule
