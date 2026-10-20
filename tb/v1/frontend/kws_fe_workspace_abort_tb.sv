`timescale 1ns/1ps
`include "tb/v1/frontend/kws_fe_inplace_lifetime_checker.svh"
// Real default-shared FE: five first-write cancellations plus an FFT cancellation
// with four accepted multiplies in flight. Reload PCM and completely recover
// after each case without reset/flush. No forced RTL or arithmetic completion.
// Default: six continuous pairs. TEST_CASE=1..6: one pair. BRIDGE=1: cases 3,6
// continuously, proving this selected warm-history bridge, not every ordering.
module kws_fe_workspace_abort_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cfgv=0,cfgr,cfge,jv=0,jr,busy,dv,dr=0,published,outstanding,poison;
  logic [2:0] cfgi;logic [127:0] cfgd,program_mem[0:4];
  logic [63:0] in_base=64'h2000,out_base=64'h12000,job_in,job_out,error_addr;
  logic [15:0] epoch=0,job_epoch,done_epoch;logic [1:0] status;logic [7:0] detail;
  logic [3:0] nd=5;logic [7:0] nf=101;logic [31:0] mult=1233805362;logic [5:0] shift=47;logic pgood=1;
  logic pv,pr;logic [13:0] pa;logic [15:0] pd;
  logic cv,cr,ca,cd,cdr,cfv;logic [1:0] cs;logic [15:0] ce;logic [8:0] retired;
  logic fq,fr,fv,fa,fe;logic [11:0] faddr,ftag;logic [7:0] fd;wire [4:0] state;
  logic m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize;
  logic [1:0] m_axi_arburst;
  logic m_axi_arlock;
  logic [3:0] m_axi_arcache;
  logic [2:0] m_axi_arprot;
  logic [3:0] m_axi_arqos;
  logic m_axi_arvalid;
  logic m_axi_arready;
  logic m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0] m_axi_rresp;
  logic m_axi_rlast;
  logic m_axi_rvalid;
  logic m_axi_rready;
  logic m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize;
  logic [1:0] m_axi_awburst;
  logic m_axi_awlock;
  logic [3:0] m_axi_awcache;
  logic [2:0] m_axi_awprot;
  logic [3:0] m_axi_awqos;
  logic m_axi_awvalid;
  logic m_axi_awready;
  logic [63:0] m_axi_wdata;
  logic [7:0] m_axi_wstrb;
  logic m_axi_wlast;
  logic m_axi_wvalid;
  logic m_axi_wready;
  logic m_axi_bid;
  logic [1:0] m_axi_bresp;
  logic m_axi_bvalid;
  logic m_axi_bready;
  logic [15:0] pcm[0:191999];logic [7:0] ref_bytes[0:48479],written[0:4039];logic [31:0] counts[0:2];
  integer seed=1,wave=8,ticks=0,checks=0,jobs=0,bad_programs=0,aborts=0,faults=0,poisons=0,flushes=0,corrupt_feature=0;
  integer ar_words=0,r_words=0,pcm_samples=0,aw_words=0,w_words=0,b_count=0,aw_count=0,feature_reads=0,core_count=0;
  integer ar_stalls=0,aw_stalls=0,w_stalls=0,r_stalls=0,final_b_holds=0;
  logic [31:0] rng;bit stalls=1,hold_ar=0,hold_r=0,hold_aw=0,hold_w=0,hold_b=0;
  bit hold_pcm=0,hold_core=0,hold_core_rsp=0,hold_freq=0,hold_frsp=0;
  integer r_fault=0,b_fault=0,core_fault=0,feature_fault=0;
  bit r_fault_sent=0,b_fault_sent=0,release_owned=0,release_foreign=0,r_pause=0,b_pause=0;
  bit r_open=0,w_open=0,b_pending=0;integer r_index=0,r_len=0,w_index=0,w_len=0,b_delay=0;
  logic [63:0] r_address,w_address;
  bit ar_held=0,aw_held=0,w_held=0,pcm_held=0;
  logic [89:0] ar_saved,aw_saved;logic [72:0] w_saved;logic [29:0] pcm_saved;

  integer test_case=-1,case_id=1,target_op=1,case_count=0,expected_case_count=0;
  integer bridge=0,expected_aligned_write=0,expected_aligned_mul=0;
  bit test_case_given=0,bridge_given=0;
  integer local_requests=0,local_responses=0,total_local_requests=0,total_local_responses=0;
  integer target_writes=0,child_results=0,aligned_count=0,total_starts=0,total_core_results=0;
  integer total_ar=0,total_r=0,total_aw=0,total_w=0,total_b=0,total_pcm=0,full_feature_bytes=0;
  integer retired_sum=0,expected_retired_sum=0,expected_local_sum=0;
  integer local_mul_requests=0,local_mul_responses=0,total_mul_requests=0,total_mul_responses=0,expected_mul_sum=0;
  integer fft_requests=0,fft_responses=0,aligned_write=0,aligned_mul=0,mul_peak=0;
  bit armed_abort=0,partial_ready=0,mul_boundary_ready=0,abort_aligned=0;
  wire [3:0] mul_accept=g_real.dut.core.mul_qv&g_real.dut.core.mul_qr;
  wire [3:0] mul_retire=g_real.dut.core.mul_rv&g_real.dut.core.mul_rr;
  logic [47:0] accepted_write_tag;
  wire [1:0] physical_valid={g_real.dut.features.rsp_valid_o,
    g_real.dut.shared_workspace.banks[0].mem.rsp_valid_o};
  wire req_gate=!stalls||rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=!stalls||rng[2]||rng[5]||ticks%8==0;
  generate if(1) begin:g_real
    kws_fe_axi_top dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
      .cfg_valid_i(cfgv),.cfg_ready_o(cfgr),.cfg_index_i(cfgi),.cfg_data_i(cfgd),.cfg_error_o(cfge),
      .job_valid_i(jv),.job_ready_o(jr),.pcm_base_i(in_base),.feature_base_i(out_base),.epoch_i(epoch),
      .descriptor_count_i(nd),.frame_count_i(nf),.multiplier_i(mult),.shift_i(shift),
      .busy_o(busy),.done_valid_o(dv),.done_ready_i(dr),.status_o(status),.detail_o(detail),.error_address_o(error_addr),
      .epoch_o(done_epoch),.feature_valid_o(published),.axi_outstanding_o(outstanding),.poisoned_o(poison),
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
    assign state=dut.transport.state_q;
    assign pv=dut.pv;assign pr=dut.pr;assign pa=dut.pa;assign pd=dut.pd;
    assign cv=dut.cv;assign cr=dut.cr;assign cd=dut.cd;assign cdr=dut.cdr;
    assign fq=dut.fq;assign fr=dut.fr;
    always @(posedge clk) if(rst_n&&!flush&&dut.pe) $fatal(1,"AXI PCM loader error");
  end endgenerate
  kws_fe_inplace_lifetime_checker lifetime(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .start_valid_i(g_real.dut.cv),.start_ready_i(g_real.dut.cr),.epoch_i(g_real.dut.epoch_o),
    .done_valid_i(g_real.dut.cd),.done_ready_i(g_real.dut.cdr),.status_i(g_real.dut.cs),
    .done_epoch_i(g_real.dut.ce),.retired_i(g_real.dut.retired),
    .req_valid_i(g_real.dut.q),.req_ready_i(g_real.dut.qr),.write_i(g_real.dut.w),
    .bank_i(g_real.dut.bank),.addr_i(g_real.dut.addr),.wdata_i(g_real.dut.data),.tag_i(g_real.dut.tag),
    .rsp_valid_i(g_real.dut.rv),.rsp_ready_i(g_real.dut.rr),.error_i(g_real.dut.err),
    .rdata_i(g_real.dut.rd),.rsp_tag_i(g_real.dut.rt));
  assign m_axi_arready=rst_n&&!flush&&!r_open&&!w_open&&!hold_ar&&req_gate;
  assign m_axi_awready=rst_n&&!flush&&!w_open&&!r_open&&!hold_aw&&req_gate;
  assign m_axi_wready=rst_n&&!flush&&w_open&&!b_pending&&!hold_w&&req_gate;
  always @(negedge clk) begin ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  always @(posedge clk) begin: memory_model
    integer base,n,room,expected_len;
    if(!rst_n||flush) begin
      r_open=0;w_open=0;b_pending=0;r_pause=0;b_pause=0;
      m_axi_rvalid<=0;m_axi_bvalid<=0;b_delay=0;
      ar_held=0;aw_held=0;w_held=0;pcm_held=0;
    end else begin
      if(busy&&(jr||cfgr)) $fatal(1,"AXI busy lock");
      if(ar_held&&(!m_axi_arvalid||{m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos}!==ar_saved)) $fatal(1,"AR stalled payload changed");
      if(aw_held&&(!m_axi_awvalid||{m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos}!==aw_saved)) $fatal(1,"AW stalled payload changed");
      if(w_held&&(!m_axi_wvalid||{m_axi_wdata,m_axi_wstrb,m_axi_wlast}!==w_saved)) $fatal(1,"W stalled payload changed");
      if(pcm_held&&(!pv||{pa,pd}!==pcm_saved)) $fatal(1,"PCM stalled payload changed");
      ar_held=m_axi_arvalid&&!m_axi_arready;aw_held=m_axi_awvalid&&!m_axi_awready;
      w_held=m_axi_wvalid&&!m_axi_wready;pcm_held=pv&&!pr;
      ar_saved={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};
      aw_saved={m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos};
      w_saved={m_axi_wdata,m_axi_wstrb,m_axi_wlast};pcm_saved={pa,pd};
      if(ar_held) ar_stalls++;if(aw_held) aw_stalls++;if(w_held) w_stalls++;
      if(m_axi_rvalid&&!m_axi_rready) r_stalls++;
      if(pv&&pr) begin
        if(pa!==14'(pcm_samples)||pd!==pcm[wave*16000+pcm_samples]) $fatal(1,"PCM unpack mismatch");
        pcm_samples++;
      end
      if(cv&&cr) begin if(pcm_samples!=16000||r_open||r_words!=4000) $fatal(1,"core started before PCM retired");core_count++;end
      if(fq&&fr) feature_reads++;
      if(m_axi_arvalid&&m_axi_arready) begin
        room=(4096-integer'(m_axi_araddr[11:0]))/8;expected_len=4000-ar_words;
        if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
        if(r_open||w_open||m_axi_arid!==0||m_axi_araddr!==job_in+64'(8*ar_words)||m_axi_arlen+1!=expected_len||
           m_axi_arsize!==3||m_axi_arburst!==1||m_axi_arlock!==0||m_axi_arcache!==3||m_axi_arprot!==0||m_axi_arqos!==0) $fatal(1,"AR geometry/ownership mismatch");
        r_open=1;r_address=m_axi_araddr;r_len=m_axi_arlen+1;r_index=0;ar_words+=r_len;
      end
      if(m_axi_rvalid&&m_axi_rready) begin
        m_axi_rvalid<=0;
        if(m_axi_rid==0) begin
          r_words++;
          if(m_axi_rlast) begin r_open=0;r_pause=0;end
          else if(r_index==r_len-1) r_pause=1;
          else r_index++;
        end else r_pause=1;
      end
      if(r_open&&!m_axi_rvalid&&!hold_r&&rsp_gate) begin
        if(!r_pause) begin
          base=integer'((r_address-job_in)/2)+4*r_index;
          for(integer k=0;k<4;k++) m_axi_rdata[16*k+:16]<=pcm[wave*16000+base+k];
          m_axi_rid<=0;m_axi_rresp<=0;m_axi_rlast<=r_index==r_len-1;
          if(!r_fault_sent) begin
            if(r_fault==1||r_fault==5) begin m_axi_rresp<=r_fault==1?2'd2:2'd3;r_fault_sent=1;end
            if(r_fault==2) begin m_axi_rlast<=1;r_fault_sent=1;end
            if(r_fault==3&&r_index==r_len-1) begin m_axi_rlast<=0;r_fault_sent=1;end
            if(r_fault==4) begin m_axi_rid<=1;m_axi_rlast<=1;r_fault_sent=1;end
          end
          m_axi_rvalid<=1;
        end else if(release_foreign||release_owned) begin
          m_axi_rid<=release_foreign?1'b1:1'b0;m_axi_rresp<=3;m_axi_rlast<=1;m_axi_rdata<=0;m_axi_rvalid<=1;
          release_foreign=0;release_owned=0;
        end
      end
      if(m_axi_awvalid&&m_axi_awready) begin
        room=(4096-integer'(m_axi_awaddr[11:0]))/8;expected_len=505-aw_words;
        if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
        if(r_open||w_open||core_count!=1||m_axi_awid!==0||m_axi_awaddr!==job_out+64'(8*aw_words)||m_axi_awlen+1!=expected_len||
           m_axi_awsize!==3||m_axi_awburst!==1||m_axi_awlock!==0||m_axi_awcache!==3||m_axi_awprot!==0||m_axi_awqos!==0) $fatal(1,"AW geometry/ownership mismatch");
        w_open=1;w_address=m_axi_awaddr;w_len=m_axi_awlen+1;w_index=0;aw_words+=w_len;aw_count++;
      end
      if(m_axi_wvalid&&m_axi_wready) begin
        if(!w_open||m_axi_wlast!==(w_index==w_len-1)||!(m_axi_wstrb==0||m_axi_wstrb==255)) $fatal(1,"W geometry mismatch");
        base=integer'(w_address-job_out)+8*w_index;
        if(base<0||base+7>=4040) $fatal(1,"W outside output region");
        for(integer k=0;k<8;k++) if(m_axi_wstrb[k]) begin
          if(m_axi_wdata[8*k+:8]!==(ref_bytes[wave*4040+base+k]^((corrupt_feature!=0&&base+k==0)?8'd1:8'd0)))
            $fatal(1,"FE_WORKSPACE_ABORT oracle mismatch");
          written[base+k]=m_axi_wdata[8*k+:8];
        end
        w_words++;w_index++;
        if(m_axi_wlast) begin
          b_pending=1;b_delay=base==4032?32:3;
          if(base==4032) final_b_holds++;
        end
      end
      if(b_pending&&b_delay>0) begin
        b_delay--;
        if(aw_words==505&&(dv||published)) $fatal(1,"completed before final B");
      end
      if(m_axi_bvalid&&m_axi_bready) begin
        m_axi_bvalid<=0;
        if(m_axi_bid==0) begin w_open=0;b_pending=0;b_pause=0;b_count++;end
        else b_pause=1;
      end
      if(b_pending&&b_delay==0&&!m_axi_bvalid&&!hold_b&&rsp_gate) begin
        if(!b_pause) begin
          m_axi_bid<=0;m_axi_bresp<=0;
          if(!b_fault_sent&&b_fault!=0) begin
            m_axi_bid<=b_fault==3;m_axi_bresp<=b_fault==2?2'd3:b_fault==1?2'd2:2'd0;b_fault_sent=1;
          end
          m_axi_bvalid<=1;
        end else if(release_foreign||release_owned) begin
          m_axi_bid<=release_foreign?1'b1:1'b0;m_axi_bresp<=3;m_axi_bvalid<=1;release_foreign=0;release_owned=0;
        end
      end
    end
  end
  task automatic cfg(input integer index,input logic [127:0] value);
    begin @(negedge clk);cfgv=1;cfgi=3'(index);cfgd=value;@(posedge clk);if(!cfgr) $fatal(1,"config blocked");
      @(negedge clk);cfgv=0;if(cfge) $fatal(1,"config index rejected");end
  endtask
  task automatic configure;
    begin for(integer i=0;i<5;i++) cfg(i,program_mem[i]);end
  endtask
  task automatic start_job(input logic [63:0] src=64'h2000,input logic [63:0] dst=64'h12000);
    begin
      @(negedge clk);in_base=src;out_base=dst;job_in=src;job_out=dst;epoch++;job_epoch=epoch;
      ar_words=0;r_words=0;pcm_samples=0;aw_words=0;w_words=0;aw_count=0;b_count=0;feature_reads=0;core_count=0;
      local_requests=0;local_responses=0;target_writes=0;child_results=0;partial_ready=0;abort_aligned=0;
      local_mul_requests=0;local_mul_responses=0;fft_requests=0;fft_responses=0;mul_boundary_ready=0;
      r_fault_sent=0;b_fault_sent=0;release_foreign=0;release_owned=0;
      for(integer i=0;i<4040;i++) written[i]=8'ha5;
      jv=1;@(posedge clk);if(!jr) $fatal(1,"start not ready");
      @(negedge clk);jv=0;in_base=0;out_base=0;epoch=~job_epoch;
      if(published) $fatal(1,"new START retained publication");
    end
  endtask
  task automatic wait_done;
    integer n;
    begin n=0;while(!dv) begin @(negedge clk);n++;if(n>10000000) $fatal(1,"AXI job timeout state=%0d",state);end end
  endtask
  task automatic finish_job(input integer code,input integer why=0);
    integer n;logic [89:0] saved_result;
    begin
      wait_done();
      if(status!==2'(code)||detail!==8'(why)||done_epoch!==job_epoch||published!==(code==0)) $fatal(1,"AXI result mismatch status=%0d detail=%h expected=%0d/%h",status,detail,code,why);
      saved_result={status,detail,error_addr,done_epoch};jv=1;abort_job=1;
      repeat(4) begin @(negedge clk);if(!dv||{status,detail,error_addr,done_epoch}!==saved_result||jr) $fatal(1,"held result changed");end
      jv=0;abort_job=0;dr=1;@(negedge clk);dr=0;
      n=0;while(busy) begin @(negedge clk);n++;if(n>500) $fatal(1,"result did not drain");end
      if(outstanding||r_open||w_open||m_axi_rvalid||m_axi_bvalid||dv) $fatal(1,"pending at completion");
      if(code==0) begin
        if(ar_words!=4000||r_words!=4000||pcm_samples!=16000||aw_words!=505||w_words!=505||b_count!=aw_count||feature_reads!=4040||core_count!=1||!published) $fatal(1,"AXI full counts mismatch");
        for(integer i=0;i<4040;i++) if(written[i]!==ref_bytes[wave*4040+i]) $fatal(1,"AXI readback mismatch");
        jobs++;
      end
      checks++;
    end
  endtask

  function automatic integer prefix_count(input integer id);
    case(id)1:prefix_count=1;2:prefix_count=515;3:prefix_count=9730;
      4:prefix_count=10736;5:prefix_count=10777;6:prefix_count=514;default:prefix_count=-1;endcase
  endfunction
  function automatic integer cancel_mul_count(input integer id);
    case(id)1:cancel_mul_count=1;2:cancel_mul_count=484;3:cancel_mul_count=9698;
      4:cancel_mul_count=11196;5:cancel_mul_count=11197;6:cancel_mul_count=484;default:cancel_mul_count=-1;endcase
  endfunction
  function automatic logic [1:0] physical_select(input integer b);
    case(b)0,1,2,3:physical_select=2'b01;
      4:physical_select=2'b10;default:physical_select=0;endcase
  endfunction
  // All observations are passive. The only cancellation stimulus is abort_i.
  always @(posedge clk) begin: lifecycle_monitor
    if(rst_n&&!flush)begin
      if(jv&&jr)total_starts++;
      if(m_axi_arvalid&&m_axi_arready)total_ar++;
      if(m_axi_rvalid&&m_axi_rready)total_r++;
      if(m_axi_awvalid&&m_axi_awready)total_aw++;
      if(m_axi_wvalid&&m_axi_wready)begin
        if(armed_abort||m_axi_wstrb!==8'hff)$fatal(1,"FE_WORKSPACE_ABORT unexpected feature write");
        total_w++;full_feature_bytes+=8;
      end
      if(m_axi_bvalid&&m_axi_bready)total_b++;
      if(pv&&pr)total_pcm++;
      if((mul_accept&(mul_accept-4'd1))!=0||(mul_retire&(mul_retire-4'd1))!=0||
         local_mul_requests-local_mul_responses>4||local_mul_responses>local_mul_requests||
         g_real.dut.core.mul_pending!==3'(local_mul_requests-local_mul_responses))
        $fatal(1,"FE_WORKSPACE_ABORT independent multiply conservation");
      if(integer'(g_real.dut.core.mul_pending)>mul_peak)mul_peak=integer'(g_real.dut.core.mul_pending);
      // On the FIRST ABORT edge, cases 1..5 retire the committed write. Case 6
      // starts with all four FFT products independently observed as accepted,
      // none retired, and then permits the arithmetic pipeline to drain.
      if(armed_abort&&abort_job&&!abort_aligned)begin
        if(g_real.dut.core.opcode!==3'(target_op)||g_real.dut.core.frame!==0||
           !g_real.dut.core.operator_abort||g_real.dut.transport.cancel_q!==0||g_real.dut.core.seq.cancel_q!==0)
          $fatal(1,"FE_WORKSPACE_ABORT first-ABORT owner/alignment");
        if(case_id==6)begin
          if(!mul_boundary_ready||target_writes!=0||fft_requests!=4||fft_responses!=0||
             local_requests!=514||local_responses!=514||local_mul_requests!=484||local_mul_responses!=480||
             g_real.dut.core.mul_pending!==4||g_real.dut.core.mul_idle||g_real.dut.core.mul_error||
             g_real.dut.core.fft.u_butterfly.issued_q!==4||g_real.dut.core.fft.u_butterfly.received_q!==0||
             g_real.dut.core.fft.stage_q!==1||g_real.dut.core.fft.butterfly_q!==0||
             g_real.dut.q||g_real.dut.rv||g_real.dut.core.pending_q||(|physical_valid)||g_real.dut.response_select_q!=0)
            $fatal(1,"FE_WORKSPACE_ABORT four-product boundary");
          aligned_mul++;
        end else begin
          if(!partial_ready||target_writes!=1||local_requests!=prefix_count(case_id)||
             local_responses!=prefix_count(case_id)-1||!g_real.dut.rv||!g_real.dut.rr||
             g_real.dut.err||g_real.dut.rt!==accepted_write_tag||
             g_real.dut.response_select_q!==(5'b00001<<(target_op-1))||
             physical_valid!==physical_select(target_op-1))
            $fatal(1,"FE_WORKSPACE_ABORT first-ABORT/write-response alignment");
          aligned_write++;
        end
        abort_aligned=1;aligned_count++;
      end
      if(|mul_accept)begin
        local_mul_requests++;total_mul_requests++;
        if(armed_abort&&case_id==6&&mul_accept[1])begin
          if(fft_requests>=4||g_real.dut.core.mul_qtag[1]!==40'(fft_requests)||
             g_real.dut.core.opcode!==2||g_real.dut.core.frame!==0||
             g_real.dut.core.fft.stage_q!==1||g_real.dut.core.fft.butterfly_q!==0)
            $fatal(1,"FE_WORKSPACE_ABORT FFT request sequence");
          fft_requests++;if(fft_requests==4)mul_boundary_ready=1;
        end
      end
      if(|mul_retire)begin
        local_mul_responses++;total_mul_responses++;
        if(armed_abort&&case_id==6&&mul_retire[1])begin
          if(!abort_aligned||fft_responses>=4||g_real.dut.core.mul_rtag[1]!==40'(fft_responses))
            $fatal(1,"FE_WORKSPACE_ABORT FFT response sequence");
          fft_responses++;
        end
      end
      if(g_real.dut.q&&g_real.dut.qr)begin
        local_requests++;total_local_requests++;
        if(armed_abort&&g_real.dut.w&&g_real.dut.core.opcode==target_op)begin
          target_writes++;
          if(case_id==6||target_writes!=1||g_real.dut.core.frame!==0||g_real.dut.bank!==3'(target_op-1)||g_real.dut.addr!==0)
            $fatal(1,"FE_WORKSPACE_ABORT wrong partial-write boundary");
          partial_ready=1;accepted_write_tag=g_real.dut.tag;
        end
      end
      if(g_real.dut.rv&&g_real.dut.rr)begin local_responses++;total_local_responses++;end
      if(local_responses>local_requests||local_requests>local_responses+1)
        $fatal(1,"FE_WORKSPACE_ABORT local response conservation");
      if(cd&&cdr)begin
        child_results++;total_core_results++;retired_sum+=integer'(g_real.dut.retired);
        if(g_real.dut.core.pending_q||g_real.dut.core.sample_pending_q||g_real.dut.core.mul_pending!=0||
           !g_real.dut.core.mul_idle||g_real.dut.core.mul_error||(|physical_valid)||
           g_real.dut.response_select_q!=0||local_requests!=local_responses||local_mul_requests!=local_mul_responses)
          $fatal(1,"FE_WORKSPACE_ABORT core DONE before SRAM/sample/multiply drain");
        if(armed_abort)begin
          if(!abort_aligned||g_real.dut.cs!==1||g_real.dut.retired!==9'(target_op-1)||
             g_real.dut.cfv||local_requests!=prefix_count(case_id)||local_mul_requests!=cancel_mul_count(case_id)||
             (case_id==6&&(fft_requests!=4||fft_responses!=4||target_writes!=0)))
            $fatal(1,"FE_WORKSPACE_ABORT partial job retirement");
        end else if(g_real.dut.cs!==0||g_real.dut.retired!==505||!g_real.dut.cfv||local_requests!=1096355||local_mul_requests!=1134836)
          $fatal(1,"FE_WORKSPACE_ABORT full job retirement");
      end
    end
  end

  task automatic wait_partial_write;
    integer n;
    begin
      n=0;
      // Scalar flag avoids XSim 2021.1's problematic while/ternary lowering.
      while(!partial_ready)begin
        @(negedge clk);n++;if(n>300000)$fatal(1,"FE_WORKSPACE_ABORT boundary timeout op=%0d",target_op);
      end
      if(dv||published||!g_real.dut.rv||!g_real.dut.rr||!g_real.dut.core.pending_q||
         g_real.dut.transport.cancel_q||g_real.dut.core.seq.cancel_q)
        $fatal(1,"FE_WORKSPACE_ABORT target response not pending");
      abort_job=1;
    end
  endtask
  task automatic wait_four_products;
    integer n;
    begin
      n=0;
      while(!mul_boundary_ready)begin
        @(negedge clk);n++;if(n>300000)$fatal(1,"FE_WORKSPACE_ABORT multiply boundary timeout");
      end
      if(dv||published||target_writes!=0||fft_requests!=4||fft_responses!=0||
         g_real.dut.core.mul_pending!==4||g_real.dut.core.fft.u_butterfly.issued_q!==4||
         g_real.dut.core.fft.u_butterfly.received_q!==0||g_real.dut.transport.cancel_q||g_real.dut.core.seq.cancel_q)
        $fatal(1,"FE_WORKSPACE_ABORT four products not in flight");
      abort_job=1;
    end
  endtask
  task automatic exercise_case(input integer id);
    integer cancel_wave,recovery_wave;
    begin
      case_id=id;target_op=id==6?2:id;armed_abort=1;
      cancel_wave=id%2?8:9;recovery_wave=id%2?9:8;wave=cancel_wave;
      start_job(64'h1ff8,64'h12ff8);
      if(id==6)wait_four_products();else wait_partial_write();
      finish_job(1);
      if(child_results!=1||target_writes!=(id==6?0:1)||!abort_aligned||local_requests!=prefix_count(id)||
         local_responses!=prefix_count(id)||local_mul_requests!=cancel_mul_count(id)||local_mul_responses!=cancel_mul_count(id)||
         (id==6&&(fft_requests!=4||fft_responses!=4))||ar_words!=4000||r_words!=4000||pcm_samples!=16000||
         core_count!=1||aw_words!=0||w_words!=0||aw_count!=0||b_count!=0||feature_reads!=0||
         g_real.dut.core.pending_q||g_real.dut.core.sample_pending_q||g_real.dut.core.mul_pending!=0||
         !g_real.dut.core.mul_idle||g_real.dut.core.mul_error||(|physical_valid)||published)
        $fatal(1,"FE_WORKSPACE_ABORT cancel/drain/traffic mismatch case=%0d",id);
      aborts++;
      // No reset, no flush, no PCM backdoor: AXI transport reloads all 16000
      // samples and initializes the complete scratch/feature result naturally.
      armed_abort=0;wave=recovery_wave;start_job(64'h1ff8,64'h12ff8);finish_job(0);
      if(child_results!=1||local_requests!=1096355||local_responses!=1096355||
         local_mul_requests!=1134836||local_mul_responses!=1134836||
         g_real.dut.core.mul_pending!=0||!g_real.dut.core.mul_idle||g_real.dut.core.mul_error||
         g_real.dut.core.pending_q||g_real.dut.core.sample_pending_q||(|physical_valid))
        $fatal(1,"FE_WORKSPACE_ABORT recovery completion mismatch case=%0d",id);
      case_count++;expected_local_sum+=prefix_count(id)+1096355;expected_retired_sum+=target_op-1+505;
      expected_mul_sum+=cancel_mul_count(id)+1134836;
      $display("FE_WORKSPACE_ABORT_CASE case=%0d kind=%0s op=%0d cancel_wave=%0d recovery_wave=%0d cancelled_requests=%0d cancelled_retired=%0d cancelled_mul=%0d recovery_requests=1096355 recovery_retired=505 recovery_mul=1134836 bytes=4040",
        id,id==6?"mul":"write",target_op,cancel_wave,recovery_wave,prefix_count(id),target_op-1,cancel_mul_count(id));
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("CORRUPT_FEATURE=%d",corrupt_feature))begin end
    if($value$plusargs("TEST_CASE=%d",test_case))test_case_given=1;
    if($value$plusargs("BRIDGE=%d",bridge))bridge_given=1;
    if(seed<=0||(test_case!=-1&&(test_case<1||test_case>6))||
       (bridge_given&&bridge!=1)||(bridge_given&&test_case_given))
      $fatal(1,"FE_WORKSPACE_ABORT invalid arguments");
    rng=32'(seed);$readmemh("job_counts.mem",counts);
    if(counts[0]!==12||counts[1]!==101||counts[2]!==4040)$fatal(1,"FE_WORKSPACE_ABORT fixture counts");
    $readmemh("pcm.mem",pcm);$readmemh("job_features.mem",ref_bytes);$readmemh("program.mem",program_mem);
    repeat(4)@(negedge clk);rst_n=1;configure();
    if(bridge==1)begin
      expected_case_count=2;expected_aligned_write=1;expected_aligned_mul=1;
      $display("FE_WORKSPACE_ABORT_SCOPE mode=bridge initial_resets=1 case_ids=3,6 jobs_without_reset=4");
      exercise_case(3);exercise_case(6);
    end else if(test_case!=-1)begin
      expected_case_count=1;expected_aligned_write=test_case==6?0:1;expected_aligned_mul=test_case==6?1:0;
      $display("FE_WORKSPACE_ABORT_SCOPE mode=case initial_resets=1 case_ids=%0d jobs_without_reset=2",test_case);
      exercise_case(test_case);
    end else begin
      expected_case_count=6;expected_aligned_write=5;expected_aligned_mul=1;
      $display("FE_WORKSPACE_ABORT_SCOPE mode=continuous initial_resets=1 case_ids=1,2,3,4,5,6 jobs_without_reset=12");
      for(integer id=1;id<=6;id++)exercise_case(id);
    end
    if(case_count!=expected_case_count||jobs!=case_count||aborts!=case_count||checks!=2*case_count||
       aligned_count!=case_count||total_starts!=2*case_count||total_core_results!=2*case_count||
       aligned_write!=expected_aligned_write||aligned_mul!=expected_aligned_mul||
       total_pcm!=32000*case_count||total_ar!=502*case_count||total_r!=8000*case_count||
       total_aw!=33*case_count||total_w!=505*case_count||total_b!=33*case_count||
       full_feature_bytes!=4040*case_count||retired_sum!=expected_retired_sum||
       total_local_requests!=expected_local_sum||total_local_responses!=expected_local_sum||
       total_mul_requests!=expected_mul_sum||total_mul_responses!=expected_mul_sum||mul_peak!=4||
       ar_stalls==0||aw_stalls==0||w_stalls==0||r_stalls==0||final_b_holds!=case_count||
       flush||!rst_n||busy||dv||outstanding||poison||(|physical_valid))
      $fatal(1,"FE_WORKSPACE_ABORT aggregate cases=%0d jobs=%0d aborts=%0d aligned=%0d local=%0d/%0d expected=%0d AR=%0d R=%0d AW=%0d W=%0d B=%0d bytes=%0d",
        case_count,jobs,aborts,aligned_count,total_local_requests,total_local_responses,expected_local_sum,
        total_ar,total_r,total_aw,total_w,total_b,full_feature_bytes);
    lifetime.finish(expected_case_count,expected_local_sum);
    $display("FE_WORKSPACE_ABORT_TRAFFIC starts=%0d core_results=%0d PCM=%0d AR=%0d R=%0d AW=%0d W=%0d B=%0d retired=%0d reset=0 flush=0",
      total_starts,total_core_results,total_pcm,total_ar,total_r,total_aw,total_w,total_b,retired_sum);
    $display("FE_WORKSPACE_ABORT_MUL accepted=%0d responses=%0d peak=%0d pending=0",
      total_mul_requests,total_mul_responses,mul_peak);
    $display("FE_WORKSPACE_ABORT_PASS cases=%0d aborts=%0d recoveries=%0d full_feature_bytes=%0d aligned=%0d aligned_write=%0d aligned_mul=%0d local_requests=%0d local_responses=%0d pending=0",
      case_count,aborts,jobs,full_feature_bytes,aligned_count,aligned_write,aligned_mul,total_local_requests,total_local_responses);
    $finish;
  end
  initial begin repeat(70000000)@(posedge clk);$fatal(1,"FE_WORKSPACE_ABORT global timeout");end
endmodule

