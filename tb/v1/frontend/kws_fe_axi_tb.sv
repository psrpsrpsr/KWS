`timescale 1ns/1ps
// REAL=0 qualifies transport only with a mock core; REAL=1 runs all FE RTL.
module kws_fe_axi_tb #(parameter bit REAL=0);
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
  wire req_gate=!stalls||rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=!stalls||rng[2]||rng[5]||ticks%8==0;
  generate if(REAL) begin:g_real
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
  end else begin:g_mock
    bit cpending=0,fpending=0,cabort=0;integer delay_q=0;
    logic [15:0] cepoch;logic [11:0] saved_addr;
    assign cfgr=rst_n&&!flush&&!busy&&!jv;assign cfge=0;
    assign state=dut.state_q;
    assign pr=rst_n&&!flush&&!hold_pcm&&req_gate;
    assign cr=rst_n&&!flush&&!cpending&&!hold_core;
    assign cd=cpending&&delay_q==0&&!hold_core_rsp;
    assign cs=core_fault==1?2'd2:(cabort?2'd1:2'd0);
    assign ce=cepoch^(core_fault==2?16'd1:16'd0);
    assign retired=core_fault==3?9'd504:9'd505;assign cfv=core_fault!=4;
    assign fr=rst_n&&!flush&&!fpending&&!hold_freq&&req_gate;
    assign fv=fpending&&!hold_frsp;
    assign fd=ref_bytes[wave*4040+saved_addr]^((corrupt_feature!=0&&saved_addr==0)?8'd1:8'd0);
    assign fe=feature_fault==1;
    assign ftag=saved_addr^(feature_fault==2?12'd1:12'd0);
    always @(posedge clk) begin
      if(!rst_n||flush) begin cpending<=0;fpending<=0;cabort<=0;end
      else begin
        if(cv&&cr) begin cpending<=1;cepoch<=done_epoch;delay_q<=8;cabort<=ca;end
        if(cpending) begin if(ca) cabort<=1;if(delay_q>0) delay_q<=delay_q-1;if(cd&&cdr) cpending<=0;end
        if(fq&&fr) begin fpending<=1;saved_addr<=faddr;end
        if(fv&&fa) fpending<=0;
      end
    end
    kws_fe_axi_job dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),.invalidate_i(cfgv&&cfgr),
      .job_valid_i(jv),.job_ready_o(jr),.preflight_ok_i(pgood),
      .pcm_base_i(in_base),.feature_base_i(out_base),.epoch_i(epoch),
      .busy_o(busy),.done_valid_o(dv),.done_ready_i(dr),.status_o(status),.detail_o(detail),.error_address_o(error_addr),
      .epoch_o(done_epoch),.feature_valid_o(published),.axi_outstanding_o(outstanding),.poisoned_o(poison),
      .pcm_valid_o(pv),.pcm_ready_i(pr),.pcm_addr_o(pa),.pcm_data_o(pd),
      .core_valid_o(cv),.core_ready_i(cr),.core_abort_o(ca),.core_done_i(cd),.core_done_ready_o(cdr),
      .core_status_i(cs),.core_epoch_i(ce),.core_retired_i(retired),.core_feature_valid_i(cfv),
      .feature_req_o(fq),.feature_ready_i(fr),.feature_addr_o(faddr),
      .feature_rsp_i(fv),.feature_rsp_ready_o(fa),.feature_data_i(fd),.feature_error_i(fe),.feature_tag_i(ftag),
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
  end endgenerate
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
          if(m_axi_wdata[8*k+:8]!==ref_bytes[wave*4040+base+k]) $fatal(1,"AXI feature oracle mismatch");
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
  task automatic reach(input integer target);
    integer n;
    begin n=0;while(state!=target) begin @(negedge clk);n++;if(n>100000) $fatal(1,"unreached AXI state %0d actual %0d",target,state);end end
  endtask
  task automatic poisoned_finish(input integer why);
    logic [89:0] saved_result;integer n;
    begin
      wait_done();if(status!=2||detail!=why||!poison||!outstanding) $fatal(1,"poison result missing");
      saved_result={status,detail,error_addr,done_epoch};release_foreign=1;
      repeat(16) begin @(negedge clk);if(!busy||jr||!outstanding||!dv||{status,detail,error_addr,done_epoch}!==saved_result) $fatal(1,"foreign response released/changed owner");end
      dr=1;@(negedge clk);dr=0;
      repeat(8) begin @(negedge clk);if(!busy||jr||!outstanding||dv) $fatal(1,"poison ack released owner");end
      release_owned=1;n=0;while(busy) begin @(negedge clk);n++;if(n>100) $fatal(1,"matching response did not recover");end
      if(dv||outstanding||r_open||w_open) $fatal(1,"poison duplicate/pending");poisons++;checks++;
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("CORRUPT_FEATURE=%d",corrupt_feature)) begin end
    rng=seed;$readmemh("job_counts.mem",counts);
    if(counts[0]!==12||counts[1]!==101||counts[2]!==4040) $fatal(1,"invalid AXI counts");
    $readmemh("pcm.mem",pcm);$readmemh("job_features.mem",ref_bytes);$readmemh("program.mem",program_mem);
    repeat(4) @(negedge clk);rst_n=1;configure();
    // All illegal commands must fail before any external request.
    for(integer i=0;i<7;i++) begin
      case(i)
        0:start_job(0,64'h12000);
        1:start_job(64'h2001,64'h12000);
        2:start_job(64'h2000,0);
        3:start_job(64'h2000,64'h12001);
        4:start_job(64'hffffffffffff8300,64'h12000); // exclusive end =2^64
        5:start_job(64'h2000,64'hfffffffffffff038); // exclusive end =2^64
        6:start_job(64'h2000,64'h2008);
      endcase
      finish_job(3,1);if(ar_words||aw_words) $fatal(1,"preflight DMA side effect");
    end
    if(REAL) begin
      for(integer i=0;i<5;i++) for(integer bitno=0;bitno<128;bitno++) begin
        cfg(i,program_mem[i]^(128'd1<<bitno));start_job();finish_job(3,1);
        if(ar_words||aw_words) $fatal(1,"bad descriptor launched AXI");cfg(i,program_mem[i]);bad_programs++;
      end
      for(integer field=0;field<4;field++) begin
        case(field) 0:nd=4;1:nf=100;2:mult=1233805361;3:shift=46;endcase
        start_job();finish_job(3,1);nd=5;nf=101;mult=1233805362;shift=47;
      end
      // Read-phase cancellation and missing-LAST do not incur an expensive compute.
      hold_ar=1;start_job();reach(3);abort_job=1;repeat(5) @(negedge clk);abort_job=0;hold_ar=0;finish_job(1);aborts++;
      r_fault=3;start_job();poisoned_finish('h12);r_fault=0;
      wave=8;start_job(64'h1ff8,64'h12ff8);finish_job(0);$display("AXI_PROGRESS REAL=1 job=%0d",jobs);
      wave=9;start_job(64'h1000002000,64'h2000012000);finish_job(0);
      if(jobs!=2||bad_programs!=640||aborts!=1||poisons!=1) $fatal(1,"REAL matrix incomplete");
    end else begin
      pgood=0;start_job();finish_job(3,1);pgood=1;
      start_job(64'h1ff8,64'h12ff8);finish_job(0);
      for(integer target=3;target<=12;target++) begin
        hold_ar=target==3;hold_r=target==4;hold_pcm=target==5;hold_core=target==6;hold_core_rsp=target==7;
        hold_freq=target==8;hold_frsp=target==9;hold_aw=target==10;hold_w=target==11;hold_b=target==12;
        start_job();reach(target);abort_job=1;repeat(5) @(negedge clk);abort_job=0;
        hold_ar=0;hold_r=0;hold_pcm=0;hold_core=0;hold_core_rsp=0;hold_freq=0;hold_frsp=0;hold_aw=0;hold_w=0;hold_b=0;
        finish_job(1);aborts++;
      end
      for(integer mode=1;mode<=5;mode++) begin
        r_fault=mode;start_job();
        if(mode==3||mode==4) poisoned_finish(mode==3?'h12:'h11);
        else begin
          // Force error + abort on the very same accepted R.
          while(!(m_axi_rvalid&&(m_axi_rresp!=0||m_axi_rlast))) @(negedge clk);
          abort_job=1;finish_job(2,mode==2?'h12:'h13);faults++;
        end
        r_fault=0;
      end
      for(integer mode=1;mode<=3;mode++) begin
        b_fault=mode;start_job();
        if(mode==3) poisoned_finish('h24);
        else begin
          while(!m_axi_bvalid) @(negedge clk);abort_job=1;finish_job(2,'h25);faults++;
        end
        b_fault=0;
      end
      for(integer mode=1;mode<=4;mode++) begin core_fault=mode;start_job();finish_job(2,'h30);faults++;end
      core_fault=0;
      for(integer mode=1;mode<=2;mode++) for(integer after_aw=0;after_aw<2;after_aw++) begin
        start_job();reach(8);
        if(after_aw) begin while(w_words==0) @(negedge clk);reach(8);end
        feature_fault=mode;finish_job(2,'h31);feature_fault=0;faults++;
      end
      for(integer target=4;target<=12;target+=4) begin
        start_job();reach(target);flush=1;@(negedge clk);flush=0;
        repeat(5) begin @(negedge clk);if(busy||dv||outstanding||published||r_open||w_open) $fatal(1,"stale after common flush");end
        flushes++;
      end
      // Flush poison without a matching RLAST, then reset an open W transaction.
      r_fault=3;start_job();wait_done();flush=1;@(negedge clk);flush=0;r_fault=0;flushes++;
      start_job();reach(11);rst_n=0;@(negedge clk);rst_n=1;
      start_job(64'h2000,64'h9d00);finish_job(0); // exactly adjacent to PCM region
      if(jobs!=2||aborts!=10||poisons!=3||faults!=13||flushes!=4) $fatal(1,"transport matrix incomplete jobs=%0d aborts=%0d poison=%0d faults=%0d flush=%0d",jobs,aborts,poisons,faults,flushes);
    end
    if(ar_stalls==0||aw_stalls==0||w_stalls==0||r_stalls==0||final_b_holds<2) $fatal(1,"AXI coverage empty");
    $display("FE_AXI_PASS REAL=%0d jobs=%0d checks=%0d mutations=%0d aborts=%0d faults=%0d poisons=%0d flushes=%0d ar_stalls=%0d aw_stalls=%0d w_stalls=%0d r_stalls=%0d final_b_holds=%0d pending=0",
      REAL,jobs,checks,bad_programs,aborts,faults,poisons,flushes,ar_stalls,aw_stalls,w_stalls,r_stalls,final_b_holds);$finish;
  end
  initial begin #450000000;$fatal(1,"AXI global timeout");end
endmodule
module kws_fe_axi_transport_tb;kws_fe_axi_tb #(.REAL(0)) testbench();endmodule
module kws_fe_axi_full_tb;kws_fe_axi_tb #(.REAL(1)) testbench();endmodule
