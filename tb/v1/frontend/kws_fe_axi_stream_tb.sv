`timescale 1ns/1ps
// Candidate streaming wrapper only. MODE=0: two complete different inputs;
// MODE=1: naturally future-stalled input canceled, then a complete different
// input. Each mode has ONE initial reset and no reset/flush between jobs.
// Frozen job fixture and numerical oracle are never rewritten by this TB.
module kws_fe_axi_stream_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cfgv=0,cfgr,cfge,jv=0,jr,busy,dv,dr=0,published,outstanding,poison;
  logic [2:0] cfgi=0;logic [127:0] cfgd=0,program_mem[0:4];
  logic [63:0] in_base=0,out_base=0,job_in=0,job_out=0,error_addr;
  localparam logic [15:0] SAME_EPOCH=16'h4567;
  logic [15:0] epoch=SAME_EPOCH,done_epoch;logic [1:0] status;logic [7:0] detail;
  logic m_axi_arid,m_axi_arlock,m_axi_arvalid,m_axi_arready;
  logic [63:0] m_axi_araddr;logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize,m_axi_arprot;logic [1:0] m_axi_arburst;
  logic [3:0] m_axi_arcache,m_axi_arqos;
  logic m_axi_rid=0,m_axi_rlast=0,m_axi_rvalid=0,m_axi_rready;
  logic [63:0] m_axi_rdata=0;logic [1:0] m_axi_rresp=0;
  logic m_axi_awid,m_axi_awlock,m_axi_awvalid,m_axi_awready;
  logic [63:0] m_axi_awaddr;logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize,m_axi_awprot;logic [1:0] m_axi_awburst;
  logic [3:0] m_axi_awcache,m_axi_awqos;
  logic [63:0] m_axi_wdata;logic [7:0] m_axi_wstrb;
  logic m_axi_wlast,m_axi_wvalid,m_axi_wready;
  logic m_axi_bid=0,m_axi_bvalid=0,m_axi_bready;logic [1:0] m_axi_bresp=0;
  kws_fe_axi_stream_top dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cfg_valid_i(cfgv),.cfg_ready_o(cfgr),.cfg_index_i(cfgi),.cfg_data_i(cfgd),.cfg_error_o(cfge),
    .job_valid_i(jv),.job_ready_o(jr),.pcm_base_i(in_base),.feature_base_i(out_base),.epoch_i(epoch),
    .descriptor_count_i(4'd5),.frame_count_i(8'd101),.multiplier_i(32'd1233805362),.shift_i(6'd47),
    .busy_o(busy),.done_valid_o(dv),.done_ready_i(dr),.status_o(status),.detail_o(detail),
    .error_address_o(error_addr),.epoch_o(done_epoch),.feature_valid_o(published),
    .axi_outstanding_o(outstanding),.poisoned_o(poison),.*);

  // This checker observes accepted SRAM requests and CONSUMED responses, with
  // its own physical shadow and independent FFT bit-insertion schedule. Its
  // shadow survives both jobs, including the partial canceled generation.
  kws_fe_inplace_lifetime_checker lifetime(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .start_valid_i(dut.cv),.start_ready_i(dut.cr),.epoch_i(done_epoch),
    .done_valid_i(dut.cd),.done_ready_i(dut.cdr),.status_i(dut.cs),
    .done_epoch_i(dut.ce),.retired_i(dut.retired),
    .req_valid_i(dut.q),.req_ready_i(dut.qr),.write_i(dut.w),.bank_i(dut.bank),
    .addr_i(dut.addr),.wdata_i(dut.data),.tag_i(dut.tag),
    .rsp_valid_i(dut.rv),.rsp_ready_i(dut.rr),.error_i(dut.err),.rdata_i(dut.rd),.rsp_tag_i(dut.rt));

  logic [15:0] pcm[0:191999];logic [7:0] ref_bytes[0:48479],written[0:4039];
  logic [31:0] counts[0:2],rng=1;
  bit [4039:0] written_mask='0;
  integer mode=0,seed=1,corrupt_feature=0,bad_lifetime=0,ticks=0,wave=8,job_index=0;
  integer jobs=0,successes=0,aborts=0,checks=0;
  integer ar_count=0,ar_words=0,r_words=0,pcm_samples=0,aw_count=0,aw_words=0,w_words=0,b_count=0;
  integer local_req=0,local_rsp=0,mul_req=0,mul_rsp=0,job_mul_peak=0;
  integer sample_real=0,sample_dummy=0,releases=0,retired_count=0,core_starts=0,core_results=0;
  integer begins=0,early_starts=0,primed_257=0,credit_checks=0,tail_reservations=0,final_b_events=0,final_b_holds=0;
  integer credit_stalls=0,read_compute_overlap=0,local_read_overlap=0;
  integer total_ar=0,total_r=0,total_pcm=0,total_aw=0,total_w=0,total_b=0,total_retired=0,total_releases=0;
  integer total_local=0,total_mul=0,total_real=0,total_dummy=0,total_credit=0,total_tail=0;
  integer total_early=0,total_primed=0,total_b_events=0,total_b_holds=0;
  integer total_credit_stalls=0,total_read_overlap=0,total_local_overlap=0;
  bit cancel_case=0,hold_future_r=0,cancel_guard=0,generation_live=0,primed_seen=0;
  bit r_open=0,w_open=0,b_pending=0,final_b=0;
  integer r_index=0,r_len=0,w_index=0,w_len=0,b_delay=0;
  logic [63:0] r_address,w_address;
  bit ar_held=0,aw_held=0,w_held=0,pcm_held=0,sample_held=0;
  logic [89:0] ar_saved,aw_saved;logic [72:0] w_saved;logic [29:0] pcm_saved;
  logic [64:0] sample_saved;
  bit ar_offer_seen=0,reserved=0,reservation_tail=0;
  integer reserve_end=0,loaded_end=0,retain_floor=0;
  bit sample_pending=0,sample_zero=0;
  integer sample_addr=0,sample_coefficient=0;logic [31:0] sample_tag;
  wire req_gate=rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=rng[2]||rng[5]||ticks%8==0;
  assign m_axi_arready=rst_n&&!flush&&!r_open&&!w_open&&req_gate;
  assign m_axi_awready=rst_n&&!flush&&!r_open&&!w_open&&req_gate;
  assign m_axi_wready=rst_n&&!flush&&w_open&&!b_pending&&req_gate;
  always @(negedge clk)if(rst_n)begin
    rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};ticks++;
  end

  function automatic integer burst_len(input logic [63:0] address,input integer left);
    integer page_left;
    begin page_left=(4096-integer'(address[11:0]))/8;
      burst_len=left<16?left:16;if(burst_len>page_left)burst_len=page_left;end
  endfunction
  function automatic integer reflected(input integer f,input integer n);
    integer j;
    begin j=160*f-256+n;reflected=j<0?-j:(j>=16000?31998-j:j);end
  endfunction

  // One passive monitor/BFM process avoids races among independent counters.
  // Values are sampled before NBA; all externally driven responses use NBA.
  always @(posedge clk)begin: monitor
    integer base,offset,expected_len,next_floor,actual_live,old_loaded,old_floor;
    integer mul_before,add_req,add_rsp;
    logic [63:0] next_rdata;
    logic [7:0] expected_byte;
    bit r_fire,ar_fire,pcm_fire,read_fire,read_response,release_fire;
    if(rst_n&&!flush)begin
      r_fire=m_axi_rvalid&&m_axi_rready;ar_fire=m_axi_arvalid&&m_axi_arready;
      pcm_fire=dut.pv&&dut.pr;read_fire=dut.core.sq&&dut.core.sr;
      read_response=dut.core.sv&&dut.core.sa;
      release_fire=dut.core.od&&dut.core.odready&&dut.core.opcode==1&&dut.core.rop==1&&
        dut.core.rs==0&&dut.core.re==SAME_EPOCH&&dut.core.rf==dut.core.frame&&
        !dut.core.oa&&!dut.stream_discard&&!dut.stream_service_fault;
      old_loaded=loaded_end;old_floor=retain_floor;
      if(dut.pe||dut.stream_service_fault||dut.core.mul_error||poison)
        $fatal(1,"FE_AXI_STREAM unexpected service/ownership fault");
      if(jv&&jr&&busy)$fatal(1,"FE_AXI_STREAM overlapping external job");
      if(generation_live)begin
        actual_live=old_loaded-old_floor;
        if(actual_live<0||actual_live>1024||dut.pcm_raw_free!==11'(1024-actual_live))
          $fatal(1,"FE_AXI_STREAM independent raw-credit mismatch loaded=%0d floor=%0d free=%0d",old_loaded,old_floor,dut.pcm_raw_free);
        if(dut.stream_primed!==(old_loaded>=257))$fatal(1,"FE_AXI_STREAM primed threshold");
        if(!primed_seen&&dut.stream_primed)begin
          if(old_loaded!=257)$fatal(1,"FE_AXI_STREAM skipped exact 257-sample frontier");
          primed_seen=1;primed_257++;
        end
      end
      if(dut.stream_begin_valid&&dut.stream_begin_ready)begin
        if(begins!=0||r_open||w_open||reserved||sample_pending||dut.q||dut.cv||dut.cb)
          $fatal(1,"FE_AXI_STREAM unsafe generation replacement");
        if(dut.stream_begin_epoch!==SAME_EPOCH)$fatal(1,"FE_AXI_STREAM begin epoch");
        begins++;generation_live=1;loaded_end=0;retain_floor=0;primed_seen=0;
      end
      if(ar_held&&(!m_axi_arvalid||ar_saved!=={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos}))
        $fatal(1,"FE_AXI_STREAM unstable AR offer");
      if(aw_held&&(!m_axi_awvalid||aw_saved!=={m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos}))
        $fatal(1,"FE_AXI_STREAM unstable AW offer");
      if(w_held&&(!m_axi_wvalid||w_saved!=={m_axi_wdata,m_axi_wstrb,m_axi_wlast}))
        $fatal(1,"FE_AXI_STREAM unstable W offer");
      if(pcm_held&&(!dut.pv||pcm_saved!=={dut.pa,dut.pd}))$fatal(1,"FE_AXI_STREAM unstable PCM offer");
      if(sample_held&&(!dut.core.sv||sample_saved!=={dut.core.pcm_data,dut.core.coeff_data,dut.core.srt,dut.core.se}))
        $fatal(1,"FE_AXI_STREAM unstable sample response");
      ar_held=m_axi_arvalid&&!m_axi_arready;
      ar_saved={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};
      aw_held=m_axi_awvalid&&!m_axi_awready;
      aw_saved={m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos};
      w_held=m_axi_wvalid&&!m_axi_wready;w_saved={m_axi_wdata,m_axi_wstrb,m_axi_wlast};
      pcm_held=dut.pv&&!dut.pr;pcm_saved={dut.pa,dut.pd};
      sample_held=dut.core.sv&&!dut.core.sa;sample_saved={dut.core.pcm_data,dut.core.coeff_data,dut.core.srt,dut.core.se};

      // Reserve at first OFFER, not at AR acceptance. RLAST does not release
      // a normal reservation: the last four PCM lanes must commit first.
      if(!m_axi_arvalid)ar_offer_seen=0;
      if(m_axi_arvalid&&!ar_offer_seen)begin
        expected_len=burst_len(job_in+8*ar_words,4000-ar_words);
        if(!generation_live||reserved||r_open||dut.pv||abort_job||dut.stream_discard||
           m_axi_arlen+1!=expected_len||dut.pcm_raw_free<4*expected_len)
          $fatal(1,"FE_AXI_STREAM whole-burst offer without credit");
        reserve_end=pcm_samples+4*expected_len;reserved=1;reservation_tail=0;
        ar_offer_seen=1;credit_checks++;
      end
      if(generation_live&&!cancel_guard&&!reserved&&!r_open&&ar_words<4000&&
         dut.pcm_raw_free<4*burst_len(job_in+8*ar_words,4000-ar_words))begin
        if(m_axi_arvalid)$fatal(1,"FE_AXI_STREAM insufficient-credit AR");
        credit_stalls++;
      end
      if(ar_fire)begin
        expected_len=burst_len(job_in+8*ar_words,4000-ar_words);
        if(r_open||w_open||m_axi_araddr!==job_in+8*ar_words||m_axi_arlen+1!=expected_len||
           m_axi_arid!==0||m_axi_arsize!==3||m_axi_arburst!==1||m_axi_arlock!==0||
           m_axi_arcache!==3||m_axi_arprot!==0||m_axi_arqos!==0)
          $fatal(1,"FE_AXI_STREAM AR geometry/identity");
        r_open=1;r_address=m_axi_araddr;r_len=expected_len;r_index=0;
        ar_words+=expected_len;ar_count++;
      end
      if(r_fire)begin
        if(!r_open||m_axi_rid!==0||m_axi_rresp!==0||m_axi_rlast!==(r_index==r_len-1))
          $fatal(1,"FE_AXI_STREAM BFM R ownership");
        if(dut.cb)read_compute_overlap++;
        r_words++;m_axi_rvalid<=0;
        if(m_axi_rlast)begin
          r_open=0;
          if(!cancel_guard)begin
            if(!reserved||pcm_samples!=reserve_end-4)$fatal(1,"FE_AXI_STREAM RLAST lost unpack reservation");
            reservation_tail=1;tail_reservations++;
          end else begin reserved=0;reservation_tail=0;end
        end else r_index++;
      end
      if(r_open&&!m_axi_rvalid&&rsp_gate&&!(hold_future_r&&r_words>=65))begin
        base=integer'((r_address-job_in)/2)+4*r_index;next_rdata=0;
        if(base<0||base+3>=16000)$fatal(1,"FE_AXI_STREAM BFM PCM address");
        for(integer k=0;k<4;k++)next_rdata[16*k+:16]=pcm[wave*16000+base+k];
        m_axi_rdata<=next_rdata;m_axi_rid<=0;m_axi_rresp<=0;
        m_axi_rlast<=r_index==r_len-1;m_axi_rvalid<=1;
      end
      if(pcm_fire)begin
        if(!reserved||dut.pa!==14'(pcm_samples)||pcm_samples>=16000||dut.pd!==pcm[wave*16000+pcm_samples]||cancel_guard)
          $fatal(1,"FE_AXI_STREAM PCM source/sequence mismatch");
        // Accepted resident sample reads and normal writes must not conflict
        // on the physical single port. No same-edge read forwarding is legal.
        if(read_fire&&dut.core.pcm_addr<old_loaded)$fatal(1,"FE_AXI_STREAM PCM RAM double access");
        pcm_samples++;loaded_end++;
        if(pcm_samples==reserve_end)begin
          if(!reservation_tail||r_open)$fatal(1,"FE_AXI_STREAM early burst reservation release");
          reserved=0;reservation_tail=0;
        end
      end
      if(dut.cv&&dut.cr)begin
        if(core_starts!=0||begins!=1||old_loaded<257||old_loaded>=16000||!dut.stream_primed)
          $fatal(1,"FE_AXI_STREAM missing early qualified core START");
        core_starts++;early_starts++;
      end
      if(read_fire)begin
        if(sample_pending||read_response||dut.core.coeff_addr>=480||dut.core.frame>100||
           dut.core.pcm_addr!==14'(reflected(dut.core.frame,dut.core.coeff_addr))||
           dut.core.st!=={SAME_EPOCH,dut.core.frame,dut.core.coeff_addr}||dut.core.pcm_addr<old_floor)
          $fatal(1,"FE_AXI_STREAM reflection/padding/sample request identity");
        sample_pending=1;sample_addr=dut.core.pcm_addr;sample_coefficient=dut.core.coeff_addr;sample_tag=dut.core.st;
        sample_zero=sample_addr>=old_loaded;
        if(sample_zero&&(!cancel_guard||!dut.ca))$fatal(1,"FE_AXI_STREAM fabricated future sample before close");
      end
      if(read_response)begin
        if(!sample_pending||dut.core.srt!==sample_tag||dut.core.se!==0)$fatal(1,"FE_AXI_STREAM sample response identity");
        if(sample_zero)begin
          if(dut.core.pcm_data!==0||dut.core.coeff_data!==0||!dut.ca||!cancel_guard)
            $fatal(1,"FE_AXI_STREAM future close not defined-zero abort drain");
          sample_dummy++;
        end else begin
          if(dut.core.pcm_data!==pcm[wave*16000+sample_addr])$fatal(1,"FE_AXI_STREAM stale/wrapped PCM data");
          sample_real++;
        end
        sample_pending=0;
      end
      if(release_fire)begin
        if(dut.core.frame!=releases||sample_pending||dut.core.sq||dut.core.sv)
          $fatal(1,"FE_AXI_STREAM unqualified FRAME release");
        next_floor=releases==100?16000:(releases==0?0:160*(releases+1)-256);
        if(next_floor<old_floor||next_floor>old_loaded)$fatal(1,"FE_AXI_STREAM release before sample ownership ends");
        retain_floor=next_floor;releases++;
      end
      if(dut.core.od&&dut.core.odready&&dut.core.rs==0&&!dut.core.oa)begin
        if(dut.core.re!==SAME_EPOCH||dut.core.rf!==dut.core.frame||dut.core.rop!==dut.core.opcode)
          $fatal(1,"FE_AXI_STREAM operator retirement identity");
        retired_count++;
      end
      mul_before=mul_req-mul_rsp;
      if(dut.core.mul_pending!==3'(mul_before))$fatal(1,"FE_AXI_STREAM shared multiply conservation");
      add_req=0;add_rsp=0;
      for(integer c=0;c<4;c++)begin
        if(dut.core.mul_qv[c]&&dut.core.mul_qr[c])add_req++;
        if(dut.core.mul_rv[c]&&dut.core.mul_rr[c])add_rsp++;
      end
      mul_req+=add_req;mul_rsp+=add_rsp;
      if(mul_req-mul_rsp>job_mul_peak)job_mul_peak=mul_req-mul_rsp;
      // The selected cancellation point has no prior arithmetic/SRAM offer.
      // Even a new stalled offer is therefore forbidden, not just a handshake.
      if(cancel_guard&&(dut.q||(|dut.core.mul_qv)||dut.core.window_op.rne_in_valid))
        $fatal(1,"FE_AXI_STREAM new arithmetic offer after future cancellation");
      if(dut.q&&dut.qr)begin local_req++;if(r_words<4000&&!cancel_guard)local_read_overlap++;end
      if(dut.rv&&dut.rr)begin if(dut.err)$fatal(1,"FE_AXI_STREAM scratch error");local_rsp++;end
      if(dut.cd&&dut.cdr)begin
        if(core_results!=0||local_req!=local_rsp||sample_pending||mul_req!=mul_rsp||!dut.core.mul_drained||
           dut.ce!==SAME_EPOCH||dut.cs!==(cancel_case?2'd1:2'd0)||dut.retired!==(cancel_case?9'd5:9'd505))
          $fatal(1,"FE_AXI_STREAM core terminal before real owner drain");
        core_results++;
      end

      if(m_axi_awvalid&&m_axi_awready)begin
        expected_len=burst_len(job_out+8*aw_words,505-aw_words);
        if(cancel_case||w_open||r_open||r_words!=4000||pcm_samples!=16000||core_results!=1||
           m_axi_awaddr!==job_out+8*aw_words||m_axi_awlen+1!=expected_len||
           m_axi_awid!==0||m_axi_awsize!==3||m_axi_awburst!==1||m_axi_awlock!==0||
           m_axi_awcache!==3||m_axi_awprot!==0||m_axi_awqos!==0)
          $fatal(1,"FE_AXI_STREAM AW geometry/commit frontier");
        w_open=1;w_address=m_axi_awaddr;w_len=expected_len;w_index=0;
        aw_words+=expected_len;aw_count++;
      end
      if(m_axi_wvalid&&m_axi_wready)begin
        if(!w_open||b_pending||m_axi_wstrb!==8'hff||m_axi_wlast!==(w_index==w_len-1))
          $fatal(1,"FE_AXI_STREAM W ownership/strobe");
        offset=integer'(w_address-job_out)+8*w_index;
        for(integer k=0;k<8;k++)begin
          if(offset+k<0||offset+k>=4040||written_mask[offset+k])$fatal(1,"FE_AXI_STREAM duplicate/outside feature byte");
          expected_byte=ref_bytes[wave*4040+offset+k];
          if(m_axi_wdata[8*k+:8]!==expected_byte)$fatal(1,"FE_AXI_STREAM numerical feature mismatch wave=%0d byte=%0d",wave,offset+k);
          // Negative oracle is tied to a real, otherwise-correct byte. Mode 1
          // cannot trigger before the completed canceled job and full recovery.
          if(corrupt_feature!=0&&offset+k==0&&((mode==0&&job_index==1&&wave==8)||
             (mode==1&&job_index==2&&wave==9&&aborts==1)))begin
            expected_byte=expected_byte^8'h01;
            if(m_axi_wdata[8*k+:8]!==expected_byte)$fatal(1,"FE_AXI_STREAM_CHECKER_FAIL CORRUPT_FEATURE");
          end
          written_mask[offset+k]=1;written[offset+k]=m_axi_wdata[8*k+:8];checks++;
        end
        w_words++;
        if(m_axi_wlast)begin
          b_pending=1;final_b=offset==4032;b_delay=final_b?32:3;
          if(final_b)final_b_events++;
        end else w_index++;
      end else if(b_pending&&!m_axi_bvalid&&b_delay>0)begin
        if(final_b)begin
          if(dv||published)$fatal(1,"FE_AXI_STREAM publication before final B");
          final_b_holds++;
        end
        b_delay--;
      end
      if(b_pending&&!m_axi_bvalid&&b_delay==0&&rsp_gate)begin
        m_axi_bid<=0;m_axi_bresp<=0;m_axi_bvalid<=1;
      end
      if(m_axi_bvalid&&m_axi_bready)begin
        if(!b_pending||!w_open||dv||published)$fatal(1,"FE_AXI_STREAM B response/early publication");
        b_count++;b_pending=0;w_open=0;m_axi_bvalid<=0;final_b=0;
      end
      if(!dv&&published&&busy)$fatal(1,"FE_AXI_STREAM stray public feature validity");
    end else if(flush)$fatal(1,"FE_AXI_STREAM forbidden flush");
  end

  task automatic configure;
    begin
      for(integer c=0;c<5;c++)begin
        @(negedge clk);cfgv=1;cfgi=3'(c);cfgd=program_mem[c];
        @(posedge clk);if(!cfgr||cfge)$fatal(1,"FE_AXI_STREAM descriptor configuration");
        @(negedge clk);cfgv=0;
      end
    end
  endtask
  task automatic start_job(input integer input_wave,input logic [63:0] src,dst,input bit do_cancel);
    begin
      @(negedge clk);
      if(!jr||busy||dv||r_open||w_open||b_pending||reserved||sample_pending||m_axi_rvalid||m_axi_bvalid)
        $fatal(1,"FE_AXI_STREAM new job before old transport drained");
      wave=input_wave;job_in=src;job_out=dst;in_base=src;out_base=dst;epoch=SAME_EPOCH;
      cancel_case=do_cancel;hold_future_r=do_cancel;cancel_guard=0;job_index++;written_mask='0;
      ar_count=0;ar_words=0;r_words=0;pcm_samples=0;aw_count=0;aw_words=0;w_words=0;b_count=0;
      local_req=0;local_rsp=0;mul_req=0;mul_rsp=0;job_mul_peak=0;
      sample_real=0;sample_dummy=0;releases=0;retired_count=0;core_starts=0;core_results=0;
      begins=0;early_starts=0;primed_257=0;credit_checks=0;tail_reservations=0;final_b_events=0;final_b_holds=0;
      credit_stalls=0;read_compute_overlap=0;local_read_overlap=0;
      jv=1;
      @(posedge clk);if(!jr)$fatal(1,"FE_AXI_STREAM external START rejected");
      @(negedge clk);jv=0;in_base=64'hbad0;out_base=64'hcafe0;epoch=16'hdead;
    end
  endtask
  task automatic future_cancel;
    integer elapsed;bit reached;
    begin
      reached=0;elapsed=0;
      while(!reached&&elapsed<1000000)begin
        @(negedge clk);elapsed++;
        reached=dut.core.sq&&!dut.core.sr&&dut.core.frame==1&&dut.core.coeff_addr==356&&
          dut.core.pcm_addr==260&&pcm_samples==260&&r_words==65&&ar_count==6&&r_open;
      end
      if(!reached||local_req!=11211||local_rsp!=11211||mul_req!=11592||mul_rsp!=11592||
         sample_real!=836||sample_pending||m_axi_rvalid||dut.pv||retired_count!=5||releases!=1)
        $fatal(1,"FE_AXI_STREAM future-cancel target/prefix not reached");
      repeat(16)begin
        @(negedge clk);
        if(!dut.core.sq||dut.core.sr||dut.core.pcm_addr!=260||pcm_samples!=260||r_words!=65||
           local_req!=11211||mul_req!=11592||dv)$fatal(1,"FE_AXI_STREAM future wait did not hold");
      end
      abort_job=1;cancel_guard=1;
      // Drain the real future sample first; no replacement PCM data is sent.
      repeat(8)@(negedge clk);
      if(sample_dummy!=1||sample_pending||local_req!=11211||mul_req!=11592)
        $fatal(1,"FE_AXI_STREAM future close failed to release sample owner");
      hold_future_r=0;
    end
  endtask
  task automatic finish_job(input bit canceled);
    integer elapsed,expected_ar,expected_aw,expected_local,expected_mul,expected_real;
    bit reached;logic [89:0] held_result;
    begin
      reached=0;elapsed=0;
      while(!reached&&elapsed<12000000)begin @(negedge clk);elapsed++;reached=dv;end
      if(!reached||status!==(canceled?2'd1:2'd0)||detail!==0||error_addr!==0||done_epoch!==SAME_EPOCH||
         published!==!canceled||outstanding||poison||core_results!=1||begins!=1||core_starts!=1||
         reserved||r_open||w_open||b_pending||sample_pending||m_axi_rvalid||m_axi_bvalid)
        $fatal(1,"FE_AXI_STREAM bad/undrained public result");
      expected_ar=canceled?6:(job_in[11:0]==12'hff8 ? 251:250);
      expected_aw=canceled?0:(job_out[11:0]==12'hff8 ? 33:32);
      expected_local=canceled?11211:1096355;expected_mul=canceled?11592:1134836;expected_real=canceled?836:48480;
      if(ar_count!=expected_ar||ar_words!=(canceled?81:4000)||r_words!=(canceled?81:4000)||pcm_samples!=(canceled?260:16000)||
         aw_count!=expected_aw||aw_words!=(canceled?0:505)||w_words!=(canceled?0:505)||b_count!=expected_aw||
         local_req!=expected_local||local_rsp!=expected_local||mul_req!=expected_mul||mul_rsp!=expected_mul||job_mul_peak!=4||
         sample_real!=expected_real||sample_dummy!=(canceled?1:0)||retired_count!=(canceled?5:505)||releases!=(canceled?1:101)||
         early_starts!=1||primed_257!=1||credit_checks!=expected_ar||tail_reservations!=(canceled?5:expected_ar)||
         final_b_events!=(canceled?0:1)||final_b_holds!=(canceled?0:32)||(!canceled&&read_compute_overlap==0)||local_read_overlap==0)
        $fatal(1,"FE_AXI_STREAM derived per-job counters ar=%0d r=%0d pcm=%0d local=%0d/%0d mul=%0d/%0d sample=%0d/%0d retired=%0d releases=%0d tail=%0d bhold=%0d",
          ar_count,r_words,pcm_samples,local_req,local_rsp,mul_req,mul_rsp,sample_real,sample_dummy,retired_count,releases,tail_reservations,final_b_holds);
      if(!canceled)begin
        if(written_mask!=='1||credit_stalls==0)$fatal(1,"FE_AXI_STREAM missing full-output/credit-pressure coverage");
        for(integer k=0;k<4040;k++)if(written[k]!==ref_bytes[wave*4040+k])$fatal(1,"FE_AXI_STREAM writeback readback mismatch");
      end else if(written_mask!=='0)$fatal(1,"FE_AXI_STREAM canceled job wrote output");
      held_result={status,detail,error_addr,done_epoch};abort_job=1;
      repeat(4)begin
        @(negedge clk);
        if(!dv||jr||held_result!=={status,detail,error_addr,done_epoch}||published!==!canceled)
          $fatal(1,"FE_AXI_STREAM held result changed on late abort");
      end
      jv=0;abort_job=0;dr=1;@(posedge clk);
      if(!dv)$fatal(1,"FE_AXI_STREAM missing result handshake");
      @(negedge clk);dr=0;
      repeat(3)@(negedge clk);
      if(!jr||busy||dv||outstanding)$fatal(1,"FE_AXI_STREAM ACK did not restore idle");
      jobs++;if(canceled)aborts++;else successes++;
      total_ar+=ar_count;total_r+=r_words;total_pcm+=pcm_samples;total_aw+=aw_count;total_w+=w_words;total_b+=b_count;
      total_retired+=retired_count;total_releases+=releases;total_local+=local_req;total_mul+=mul_req;
      total_real+=sample_real;total_dummy+=sample_dummy;total_credit+=credit_checks;total_tail+=tail_reservations;
      total_early+=early_starts;total_primed+=primed_257;total_b_events+=final_b_events;total_b_holds+=final_b_holds;
      total_credit_stalls+=credit_stalls;total_read_overlap+=read_compute_overlap;total_local_overlap+=local_read_overlap;
      $display("FE_AXI_STREAM_JOB mode=%0d index=%0d wave=%0d kind=%0s AR=%0d R=%0d PCM=%0d AW=%0d W=%0d B=%0d bytes=%0d retired=%0d releases=%0d local=%0d mul=%0d sample_real=%0d sample_dummy=%0d",
        mode,job_index,wave,canceled?"cancel":"success",ar_count,r_words,pcm_samples,aw_count,w_words,b_count,canceled?0:4040,
        retired_count,releases,local_req,mul_req,sample_real,sample_dummy);
    end
  endtask

  task automatic finish_lifetime;
    integer expected_local;
    begin
      expected_local=mode==0?2192710:1107566;
      if(lifetime.active||lifetime.pending||lifetime.starts!=2||lifetime.successes!=successes||lifetime.aborted!=aborts||
         lifetime.accepted!=expected_local||lifetime.responses!=expected_local||
         lifetime.full_frames!=101*successes||lifetime.full_stages!=909*successes||lifetime.full_pairs!=232704*successes||
         lifetime.full_count[0]!=51712*successes||lifetime.full_count[1]!=465408*successes||lifetime.full_count[2]!=465408*successes||
         lifetime.full_count[3]!=25957*successes||lifetime.full_count[4]!=25957*successes||lifetime.full_count[5]!=49793*successes||
         lifetime.full_count[6]!=4040*successes||lifetime.full_count[7]!=4040*successes||lifetime.full_count[8]!=4040*successes)
        $fatal(1,"FE_AXI_STREAM incomplete actual shared-workspace lifecycle");
      $display("FE_AXI_STREAM_LIFETIME mode=%0d jobs=2 successes=%0d aborted=%0d frames=%0d fft_stages=%0d fft_pairs=%0d frame_writes=%0d fft_reads=%0d fft_writes=%0d power_reads=%0d power_writes=%0d mel_reads=%0d mel_writes=%0d log_reads=%0d feature_writes=%0d accepted=%0d responses=%0d pending=0",
        mode,successes,aborts,lifetime.full_frames,lifetime.full_stages,lifetime.full_pairs,lifetime.full_count[0],lifetime.full_count[1],
        lifetime.full_count[2],lifetime.full_count[3],lifetime.full_count[4],lifetime.full_count[5],lifetime.full_count[6],lifetime.full_count[7],
        lifetime.full_count[8],lifetime.accepted,lifetime.responses);
    end
  endtask

  initial begin
    if($value$plusargs("MODE=%d",mode))begin end
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("CORRUPT_FEATURE=%d",corrupt_feature))begin end
    if($value$plusargs("BAD_LIFETIME=%d",bad_lifetime))begin end
    if(mode<0||mode>1||seed<=0||corrupt_feature<0||corrupt_feature>1||bad_lifetime<0||bad_lifetime>1||
       (corrupt_feature!=0&&bad_lifetime!=0))$fatal(1,"FE_AXI_STREAM invalid selector");
    rng=32'(seed);
    $display("FE_AXI_STREAM_SCOPE mode=%0d initial_resets=1 starts=2 same_epoch=17767 waves=8,9 jobs_without_reset=2",mode);
    $readmemh("job_counts.mem",counts);$readmemh("pcm.mem",pcm);
    $readmemh("job_features.mem",ref_bytes);$readmemh("program.mem",program_mem);
    if(counts[0]!==12||counts[1]!==101||counts[2]!==4040||
       (^pcm[8*16000])===1'bx||(^pcm[10*16000-1])===1'bx||
       (^ref_bytes[8*4040])===1'bx||(^ref_bytes[10*4040-1])===1'bx)
      $fatal(1,"FE_AXI_STREAM frozen fixture/profile missing");
    begin: distinguish_inputs
      integer pcm_differences,feature_differences;
      pcm_differences=0;feature_differences=0;
      for(integer k=0;k<16000;k++)if(pcm[8*16000+k]!==pcm[9*16000+k])pcm_differences++;
      for(integer k=0;k<4040;k++)if(ref_bytes[8*4040+k]!==ref_bytes[9*4040+k])feature_differences++;
      if(pcm_differences==0||feature_differences==0)$fatal(1,"FE_AXI_STREAM recovery input not distinct");
    end
    repeat(4)@(negedge clk);rst_n=1;configure();
    start_job(8,64'h1ff8,64'h12ff8,mode==1);
    if(mode==1)future_cancel();
    finish_job(mode==1);
    start_job(9,64'h1000002000,64'h2000012000,0);finish_job(0);
    finish_lifetime();
    if(jobs!=2||successes!=(mode==0?2:1)||aborts!=(mode==0?0:1)||checks!=(mode==0?8080:4040)||
       total_ar!=(mode==0?501:256)||total_r!=(mode==0?8000:4081)||total_pcm!=(mode==0?32000:16260)||
       total_aw!=(mode==0?65:32)||total_w!=(mode==0?1010:505)||total_b!=(mode==0?65:32)||
       total_retired!=(mode==0?1010:510)||total_releases!=(mode==0?202:102)||
       total_local!=(mode==0?2192710:1107566)||total_mul!=(mode==0?2269672:1146428)||
       total_real!=(mode==0?96960:49316)||total_dummy!=(mode==0?0:1)||
       total_early!=2||total_primed!=2||total_credit!=(mode==0?501:256)||total_tail!=(mode==0?501:255)||
       total_b_events!=(mode==0?2:1)||total_b_holds!=(mode==0?64:32)||corrupt_feature!=0||bad_lifetime!=0)
      $fatal(1,"FE_AXI_STREAM final exact conservation or unexercised negative");
    $display("FE_AXI_STREAM_FLOW mode=%0d seed=%0d early_starts=%0d primed_257=%0d credit_checks=%0d tail_reservations=%0d credit_stalls=%0d read_compute_overlap=%0d local_read_overlap=%0d final_b_events=%0d final_b_holds=%0d sample_real=%0d sample_dummy=%0d",
      mode,seed,total_early,total_primed,total_credit,total_tail,total_credit_stalls,total_read_overlap,total_local_overlap,total_b_events,total_b_holds,total_real,total_dummy);
    $display("FE_AXI_STREAM_PASS mode=%0d jobs=%0d successes=%0d aborts=%0d bytes=%0d AR=%0d R=%0d PCM=%0d AW=%0d W=%0d B=%0d retired=%0d releases=%0d local_requests=%0d local_responses=%0d mul_requests=%0d mul_responses=%0d pending=0",
      mode,jobs,successes,aborts,checks,total_ar,total_r,total_pcm,total_aw,total_w,total_b,total_retired,total_releases,total_local,total_local,total_mul,total_mul);
    $finish;
  end
  initial begin #350000000;$fatal(1,"FE_AXI_STREAM timeout");end
endmodule
`include "tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"
