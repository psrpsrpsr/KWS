`timescale 1ns/1ps
// Verification-only host-sequenced FE -> shared memory -> NPU integration.
// Golden features/logits are observers ONLY, never the source of NPU R data.
// No synthesized arbiter/combined CSR or automatic hardware START is claimed.
module kws_fe_control_chain_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0;
  localparam logic [63:0] PCM_BASE=64'h100000ff8, FE_BASE=64'h100010ff8, OUT_BASE=64'h100012ff8;
  logic fe_irq,fe_busy,published,outstanding,poison;
  logic [127:0] fe_program[0:4];logic [15:0] epoch=0;
  wire dv=fe.csr.result_valid_q;
  wire [1:0] status=fe.csr.result_status_q;
  wire [7:0] detail=fe.csr.result_detail_q;
  wire [15:0] done_epoch=fe.csr.result_epoch_q;
  logic arid[0:1];
  logic [63:0] araddr[0:1];
  logic [7:0] arlen[0:1];
  logic [2:0] arsize[0:1];
  logic [1:0] arburst[0:1];
  logic arlock[0:1];
  logic [3:0] arcache[0:1];
  logic [2:0] arprot[0:1];
  logic [3:0] arqos[0:1];
  logic arvalid[0:1];
  logic arready[0:1];
  logic rid[0:1];
  logic [63:0] rdata[0:1];
  logic [1:0] rresp[0:1];
  logic rlast[0:1];
  logic rvalid[0:1];
  logic rready[0:1];
  logic awid[0:1];
  logic [63:0] awaddr[0:1];
  logic [7:0] awlen[0:1];
  logic [2:0] awsize[0:1];
  logic [1:0] awburst[0:1];
  logic awlock[0:1];
  logic [3:0] awcache[0:1];
  logic [2:0] awprot[0:1];
  logic [3:0] awqos[0:1];
  logic awvalid[0:1];
  logic awready[0:1];
  logic [63:0] wdata[0:1];
  logic [7:0] wstrb[0:1];
  logic wlast[0:1];
  logic wvalid[0:1];
  logic wready[0:1];
  logic bid[0:1];
  logic [1:0] bresp[0:1];
  logic bvalid[0:1];
  logic bready[0:1];
  logic [11:0] s_axil_awaddr=0,s_axil_araddr=0;
  logic [2:0] s_axil_awprot=0,s_axil_arprot=0;
  logic s_axil_awvalid=0,s_axil_awready,s_axil_wvalid=0,s_axil_wready;
  logic [31:0] s_axil_wdata=0,s_axil_rdata;logic [3:0] s_axil_wstrb=15;
  logic [1:0] s_axil_bresp,s_axil_rresp;
  logic s_axil_bvalid,s_axil_bready=0,s_axil_arvalid=0,s_axil_arready,s_axil_rvalid,s_axil_rready=0;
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
  integer fe_reads=0,fe_writes=0,fe_b_seen=0,fe_r_seen=0;
  bit fbheld=0,frheld=0;logic [1:0] fb_saved;logic [33:0] fr_saved;
  logic irq,npu_busy;logic [3:0] phase;
  logic trace_write;
  abi2_runtime_pkg::abi2_desc_index_t trace_index;
  kws_npu_abi2_pkg::abi2_buffer_e trace_buffer;
  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] trace_lanes;
  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0] trace_addresses;
  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0] trace_bytes;
  logic cim_en,wsigned,compute_ready,acc_valid,global_en,global_mode,global_ready,global_done,macro_err;
  logic [4:0] cim_row;logic [511:0] xin;logic [7:0] reuse_count;logic [191:0] acc;
  logic [9:0] global_row;logic [127:0] global_data;logic [15:0] global_bwen;logic [3:0] macro_code;
  logic [7:0] mem[0:131071],pcm0[0:31999],pcm1[0:31999];
  logic [7:0] features0[0:4039],features1[0:4039],logits0[0:15],logits1[0:15];
  logic [7:0] weights[0:8191],parameters[0:32767],descriptors[0:1103],lut[0:3071];
  logic [31:0] metadata[0:5],read_value;
  bit ropen[0:1],wopen[0:1],bpending[0:1],arheld[0:1],awheld[0:1],wheld[0:1];
  integer ri[0:1],rn[0:1],wi[0:1],wn[0:1],bdelay[0:1],ar_wait[0:1],aw_wait[0:1],w_wait[0:1];
  logic [63:0] ra[0:1],wa[0:1];logic [89:0] ars[0:1],aws[0:1];logic [72:0] ws[0:1];
  integer read_beats[0:1],write_beats[0:1],ar_count[0:1],aw_count[0:1],b_count[0:1];
  integer ar_stall[0:1],aw_stall[0:1],w_stall[0:1],r_stall[0:1],last_b_hold[0:1];
  integer seed=1,ticks=0,sample=0,jobs=0,csr_writes=0,csr_reads=0,completions=0,macro_count=0;
  integer owner=0,corrupt_logit=0,corrupt_handoff=0;
  bit fe_committed=0,npu_started=0;logic [31:0] rng;
  wire req_gate=rng[0]||rng[3]||ticks%8==0;
  wire rsp_gate=rng[2]||rng[5]||ticks%8==0;
  kws_fe_axil_top fe(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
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
    .irq_o(fe_irq),.busy_o(fe_busy),.feature_valid_o(published),
    .poisoned_o(poison),.axi_outstanding_o(outstanding),
    .m_axi_arid(arid[0]),
    .m_axi_araddr(araddr[0]),
    .m_axi_arlen(arlen[0]),
    .m_axi_arsize(arsize[0]),
    .m_axi_arburst(arburst[0]),
    .m_axi_arlock(arlock[0]),
    .m_axi_arcache(arcache[0]),
    .m_axi_arprot(arprot[0]),
    .m_axi_arqos(arqos[0]),
    .m_axi_arvalid(arvalid[0]),
    .m_axi_arready(arready[0]),
    .m_axi_rid(rid[0]),
    .m_axi_rdata(rdata[0]),
    .m_axi_rresp(rresp[0]),
    .m_axi_rlast(rlast[0]),
    .m_axi_rvalid(rvalid[0]),
    .m_axi_rready(rready[0]),
    .m_axi_awid(awid[0]),
    .m_axi_awaddr(awaddr[0]),
    .m_axi_awlen(awlen[0]),
    .m_axi_awsize(awsize[0]),
    .m_axi_awburst(awburst[0]),
    .m_axi_awlock(awlock[0]),
    .m_axi_awcache(awcache[0]),
    .m_axi_awprot(awprot[0]),
    .m_axi_awqos(awqos[0]),
    .m_axi_awvalid(awvalid[0]),
    .m_axi_awready(awready[0]),
    .m_axi_wdata(wdata[0]),
    .m_axi_wstrb(wstrb[0]),
    .m_axi_wlast(wlast[0]),
    .m_axi_wvalid(wvalid[0]),
    .m_axi_wready(wready[0]),
    .m_axi_bid(bid[0]),
    .m_axi_bresp(bresp[0]),
    .m_axi_bvalid(bvalid[0]),
    .m_axi_bready(bready[0]));
  abi2_kws_axi_top npu(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .s_axil_awaddr(s_axil_awaddr),
    .s_axil_awprot(s_axil_awprot),
    .s_axil_awvalid(s_axil_awvalid),
    .s_axil_awready(s_axil_awready),
    .s_axil_wdata(s_axil_wdata),
    .s_axil_wstrb(s_axil_wstrb),
    .s_axil_wvalid(s_axil_wvalid),
    .s_axil_wready(s_axil_wready),
    .s_axil_bresp(s_axil_bresp),
    .s_axil_bvalid(s_axil_bvalid),
    .s_axil_bready(s_axil_bready),
    .s_axil_araddr(s_axil_araddr),
    .s_axil_arprot(s_axil_arprot),
    .s_axil_arvalid(s_axil_arvalid),
    .s_axil_arready(s_axil_arready),
    .s_axil_rdata(s_axil_rdata),
    .s_axil_rresp(s_axil_rresp),
    .s_axil_rvalid(s_axil_rvalid),
    .s_axil_rready(s_axil_rready),
    .irq_o(irq),.busy_o(npu_busy),.phase_o(phase),
    .trace_exec_write_valid_o(trace_write),.trace_descriptor_index_o(trace_index),
    .trace_buffer_o(trace_buffer),.trace_lane_valid_o(trace_lanes),
    .trace_addr_o(trace_addresses),.trace_data_o(trace_bytes),
    .macro_cim_en_o(cim_en),.macro_cim_row_addr_o(cim_row),.macro_xin_o(xin),
    .macro_wsignd_cfg_o(wsigned),.macro_reuse_count_cfg_o(reuse_count),.macro_compute_ready_i(compute_ready),
    .macro_acc_out_i(acc),.macro_acc_valid_i(acc_valid),
    .macro_global_rw_en_o(global_en),.macro_global_rw_mode_o(global_mode),.macro_global_row_addr_o(global_row),
    .macro_global_wdata_o(global_data),.macro_global_bwen_o(global_bwen),.macro_global_ready_i(global_ready),
    .macro_global_done_i(global_done),.macro_err_valid_i(macro_err),.macro_err_code_i(macro_code),
    .m_axi_arid(arid[1]),
    .m_axi_araddr(araddr[1]),
    .m_axi_arlen(arlen[1]),
    .m_axi_arsize(arsize[1]),
    .m_axi_arburst(arburst[1]),
    .m_axi_arlock(arlock[1]),
    .m_axi_arcache(arcache[1]),
    .m_axi_arprot(arprot[1]),
    .m_axi_arqos(arqos[1]),
    .m_axi_arvalid(arvalid[1]),
    .m_axi_arready(arready[1]),
    .m_axi_rid(rid[1]),
    .m_axi_rdata(rdata[1]),
    .m_axi_rresp(rresp[1]),
    .m_axi_rlast(rlast[1]),
    .m_axi_rvalid(rvalid[1]),
    .m_axi_rready(rready[1]),
    .m_axi_awid(awid[1]),
    .m_axi_awaddr(awaddr[1]),
    .m_axi_awlen(awlen[1]),
    .m_axi_awsize(awsize[1]),
    .m_axi_awburst(awburst[1]),
    .m_axi_awlock(awlock[1]),
    .m_axi_awcache(awcache[1]),
    .m_axi_awprot(awprot[1]),
    .m_axi_awqos(awqos[1]),
    .m_axi_awvalid(awvalid[1]),
    .m_axi_awready(awready[1]),
    .m_axi_wdata(wdata[1]),
    .m_axi_wstrb(wstrb[1]),
    .m_axi_wlast(wlast[1]),
    .m_axi_wvalid(wvalid[1]),
    .m_axi_wready(wready[1]),
    .m_axi_bid(bid[1]),
    .m_axi_bresp(bresp[1]),
    .m_axi_bvalid(bvalid[1]),
    .m_axi_bready(bready[1]));
  abi2_cim_macro_model macro_model(.clk_i(clk),.rst_ni(rst_n),
    .cim_en_i(cim_en),.cim_row_addr_i(cim_row),.xin_i(xin),.wsignd_cfg_i(wsigned),.reuse_count_cfg_i(reuse_count),
    .compute_ready_o(compute_ready),.acc_out_o(acc),.acc_valid_o(acc_valid),
    .global_rw_en_i(global_en),.global_rw_mode_i(global_mode),.global_row_addr_i(global_row),
    .global_wdata_i(global_data),.global_bwen_i(global_bwen),.global_ready_o(global_ready),
    .global_done_o(global_done),.err_valid_o(macro_err),.err_code_o(macro_code));
  for(genvar p=0;p<2;p++) begin:g_ready
    assign arready[p]=rst_n&&owner==p&&!ropen[p]&&!wopen[p]&&ar_wait[p]>=2&&req_gate;
    assign awready[p]=rst_n&&owner==p&&!ropen[p]&&!wopen[p]&&aw_wait[p]>=2&&req_gate;
    assign wready[p]=rst_n&&owner==p&&wopen[p]&&!bpending[p]&&w_wait[p]>=2&&req_gate;
  end
  always @(negedge clk) begin ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  function automatic integer address_index(input logic [63:0] address);
    if(address[63:17] !== (64'h100000000>>17)) $fatal(1,"memory unmapped address %h",address);
    return integer'(address[16:0]);
  endfunction
  function automatic logic [7:0] expected_feature(input integer i);
    return sample==0?features0[i]:features1[i];
  endfunction
  function automatic logic [7:0] expected_logit(input integer i);
    return (sample==0?logits0[i]:logits1[i])^((corrupt_logit!=0&&i==0)?8'd1:8'd0);
  endfunction
  always @(posedge clk) begin: memory_and_observers
    integer base,n,room,expected_len,total;
    logic [63:0] expected_base;
    if(!rst_n) begin
      for(integer p=0;p<2;p++) begin
        ropen[p]=0;wopen[p]=0;bpending[p]=0;arheld[p]=0;awheld[p]=0;wheld[p]=0;
        rvalid[p]<=0;bvalid[p]<=0;rid[p]<=0;bid[p]<=0;rresp[p]<=0;bresp[p]<=0;
        ar_wait[p]<=0;aw_wait[p]<=0;w_wait[p]<=0;
      end
    end else begin
      if(ticks%2000000==0) $display("CHAIN_PROGRESS cycle=%0d sample=%0d owner=%0d fe_retired=%0d npu_phase=%0d",ticks,sample,owner,fe.core.retired,phase);
      if(fe.core.pe||macro_err) $fatal(1,"frontend loader or physical macro error");
      if(cim_en) macro_count++;
      if(npu.core_completion_valid&&npu.core_completion_ready) begin
        if(!npu_started||!fe_committed||!npu.core_completion_success||
           npu.core_completion_retired!=69||npu.core_completion_cim!=19||npu.core_completion_nfu!=50||
           npu.core_completion_barriers!=44||npu.core_completion_swaps!=20)
          $fatal(1,"network completion accounting");
        completions++;
      end
      if(dv&&(ropen[0]||wopen[0]||write_beats[0]!=505||read_beats[0]!=4000))
        $fatal(1,"FE completion before final B");
      if(irq&&(!fe_committed||!npu_started||ropen[1]||wopen[1]||read_beats[1]!=505||write_beats[1]!=2))
        $fatal(1,"network IRQ before output B");
      for(integer p=0;p<2;p++) begin
        if(arvalid[p]&&!arready[p]) ar_wait[p]<=ar_wait[p]+1;else ar_wait[p]<=0;
        if(awvalid[p]&&!awready[p]) aw_wait[p]<=aw_wait[p]+1;else aw_wait[p]<=0;
        if(wvalid[p]&&!wready[p]) w_wait[p]<=w_wait[p]+1;else w_wait[p]<=0;
        if((arvalid[p]||awvalid[p]||wvalid[p])&&owner!=p) $fatal(1,"inactive master traffic");
        if(p==1&&(arvalid[p]||awvalid[p])&&(!fe_committed||!npu_started)) $fatal(1,"premature network traffic");
        if(arheld[p]&&(!arvalid[p]||{arid[p],araddr[p],arlen[p],arsize[p],arburst[p],arlock[p],arcache[p],arprot[p],arqos[p]}!==ars[p]))
          $fatal(1,"AR unstable under backpressure");
        if(awheld[p]&&(!awvalid[p]||{awid[p],awaddr[p],awlen[p],awsize[p],awburst[p],awlock[p],awcache[p],awprot[p],awqos[p]}!==aws[p]))
          $fatal(1,"AW unstable under backpressure");
        if(wheld[p]&&(!wvalid[p]||{wdata[p],wstrb[p],wlast[p]}!==ws[p])) $fatal(1,"W unstable under backpressure");
        arheld[p]=arvalid[p]&&!arready[p];awheld[p]=awvalid[p]&&!awready[p];wheld[p]=wvalid[p]&&!wready[p];
        ars[p]={arid[p],araddr[p],arlen[p],arsize[p],arburst[p],arlock[p],arcache[p],arprot[p],arqos[p]};
        aws[p]={awid[p],awaddr[p],awlen[p],awsize[p],awburst[p],awlock[p],awcache[p],awprot[p],awqos[p]};
        ws[p]={wdata[p],wstrb[p],wlast[p]};
        if(arheld[p]) ar_stall[p]++;if(awheld[p]) aw_stall[p]++;if(wheld[p]) w_stall[p]++;
        if(rvalid[p]&&!rready[p]) r_stall[p]++;
        if(arvalid[p]&&arready[p]) begin
          expected_base=p==0?PCM_BASE:FE_BASE;total=p==0?4000:505;
          room=(4096-integer'(araddr[p][11:0]))/8;expected_len=total-read_beats[p];
          if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
          if(araddr[p]!==expected_base+64'(read_beats[p]*8)||arlen[p]+1!=expected_len||
             arid[p]!==0||arsize[p]!==3||arburst[p]!==1||arlock[p]!==0||
             arcache[p]!==3||arprot[p]!==0||arqos[p]!==0||ropen[p]||wopen[p])
            $fatal(1,"AR geometry p=%0d addr=%h len=%0d expected=%0d",p,araddr[p],arlen[p]+1,expected_len);
          ropen[p]=1;ra[p]=araddr[p];rn[p]=arlen[p]+1;ri[p]=0;ar_count[p]++;
        end
        if(rvalid[p]&&rready[p]) begin
          if(p==1) for(integer k=0;k<8;k++)
            if(rdata[p][8*k+:8]!==expected_feature(read_beats[p]*8+k)) $fatal(1,"NPU input differs from committed FE feature");
          read_beats[p]++;rvalid[p]<=0;
          if(rlast[p]) ropen[p]=0;else ri[p]++;
        end
        if(ropen[p]&&!rvalid[p]&&rsp_gate) begin
          base=address_index(ra[p])+8*ri[p];
          for(integer k=0;k<8;k++) rdata[p][k*8+:8]<=mem[base+k];
          rvalid[p]<=1;rlast[p]<=ri[p]==rn[p]-1;
        end
        if(awvalid[p]&&awready[p]) begin
          expected_base=p==0?FE_BASE:OUT_BASE;total=p==0?505:2;
          room=(4096-integer'(awaddr[p][11:0]))/8;expected_len=total-write_beats[p];
          if(expected_len>16) expected_len=16;if(expected_len>room) expected_len=room;
          if(awaddr[p]!==expected_base+64'(write_beats[p]*8)||awlen[p]+1!=expected_len||
             awid[p]!==0||awsize[p]!==3||awburst[p]!==1||awlock[p]!==0||
             awcache[p]!==3||awprot[p]!==0||awqos[p]!==0||ropen[p]||wopen[p])
            $fatal(1,"AW geometry p=%0d addr=%h len=%0d expected=%0d",p,awaddr[p],awlen[p]+1,expected_len);
          wopen[p]=1;wa[p]=awaddr[p];wn[p]=awlen[p]+1;wi[p]=0;aw_count[p]++;
        end
        if(wvalid[p]&&wready[p]) begin
          if(wstrb[p]!==8'hff||wlast[p] !== (wi[p]==wn[p]-1)) $fatal(1,"W strobe/last");
          base=address_index(wa[p])+8*wi[p];
          for(integer k=0;k<8;k++) begin
            n=write_beats[p]*8+k;
            if(p==0&&wdata[p][k*8+:8]!==expected_feature(n)) $fatal(1,"FE feature mismatch byte=%0d",n);
            if(p==1&&wdata[p][k*8+:8]!==expected_logit(n)) $fatal(1,"network logits mismatch byte=%0d actual=%h expected=%h",n,wdata[p][k*8+:8],expected_logit(n));
            mem[base+k]=wdata[p][k*8+:8]; // The ONLY feature/output writer during a real job.
          end
          write_beats[p]++;
          if(wlast[p]) begin bpending[p]=1;bdelay[p]=32;end else wi[p]++;
        end
        if(bvalid[p]&&bready[p]) begin bvalid[p]<=0;bpending[p]=0;wopen[p]=0;b_count[p]++;end
        if(bpending[p]&&!bvalid[p]) begin
          if(bdelay[p]>0) begin
            bdelay[p]--;
            if(write_beats[p]==(p==0?505:2)) last_b_hold[p]++;
          end else if(rsp_gate) bvalid[p]<=1;
        end
      end
    end
  end
  task automatic axil_write(input logic [11:0] a,input logic [31:0] d);
    bit aw_done,w_done;
    @(negedge clk);s_axil_awaddr=a;s_axil_wdata=d;s_axil_awvalid=1;s_axil_wvalid=1;
    aw_done=0;w_done=0;
    while(!aw_done||!w_done) begin
      @(posedge clk);if(s_axil_awvalid&&s_axil_awready) aw_done=1;if(s_axil_wvalid&&s_axil_wready) w_done=1;
      @(negedge clk);if(aw_done) s_axil_awvalid=0;if(w_done) s_axil_wvalid=0;
    end
    s_axil_bready=1;
    do @(posedge clk);while(!s_axil_bvalid);
    if(s_axil_bresp!==0) $fatal(1,"AXIL write rejected %h = %h",a,d);
    @(negedge clk);s_axil_bready=0;csr_writes++;
  endtask
  task automatic axil_read(input logic [11:0] a,output logic [31:0] d);
    @(negedge clk);s_axil_araddr=a;s_axil_arvalid=1;
    do @(posedge clk);while(!s_axil_arready);
    @(negedge clk);s_axil_arvalid=0;s_axil_rready=1;
    do @(posedge clk);while(!s_axil_rvalid);
    if(s_axil_rresp!==0) $fatal(1,"AXIL read rejected %h",a);
    d=s_axil_rdata;
    @(negedge clk);s_axil_rready=0;csr_reads++;
  endtask
  task automatic expect_csr(input logic [11:0] a,input logic [31:0] expected_value);
    logic [31:0] actual;axil_read(a,actual);
    if(actual!==expected_value) $fatal(1,"CSR mismatch %h actual=%h expected=%h",a,actual,expected_value);
  endtask

  // AXI-Lite control is the only FE stimulus. AW/W may arrive separately.
  always @(posedge clk) if(rst_n&&!flush) begin
    if(fbheld&&(!f_bvalid||f_bresp!==fb_saved)) $fatal(1,"FE B unstable");
    if(frheld&&(!f_rvalid||{f_rdata,f_rresp}!==fr_saved)) $fatal(1,"FE R unstable");
    fbheld=f_bvalid&&!f_bready;frheld=f_rvalid&&!f_rready;
    fb_saved=f_bresp;fr_saved={f_rdata,f_rresp};
    if(f_bvalid&&f_bready) fe_b_seen++;
    if(f_rvalid&&f_rready) fe_r_seen++;
  end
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

  initial begin: host
    logic [31:0] word_value;integer start_tick,plusarg_found;
    plusarg_found=$value$plusargs("SEED=%d",seed);rng=32'h42ace123^32'(seed);
    plusarg_found=$value$plusargs("CORRUPT_LOGIT=%d",corrupt_logit);
    plusarg_found=$value$plusargs("CORRUPT_HANDOFF=%d",corrupt_handoff);
    $readmemh("pcm_0.mem",pcm0);$readmemh("pcm_1.mem",pcm1);
    $readmemh("features_0.mem",features0);$readmemh("features_1.mem",features1);
    $readmemh("logits_0.mem",logits0);$readmemh("logits_1.mem",logits1);
    $readmemh("weights.mem",weights);$readmemh("parameters.mem",parameters);
    $readmemh("npu_descriptors.mem",descriptors);$readmemh("lut.mem",lut);
    $readmemh("metadata.mem",metadata);$readmemh("fe_program.mem",fe_program);
    if(metadata[0]!==32'h4b574645||metadata[1]!==32'h4b574669||metadata[2]!==2||metadata[3]!==69||metadata[4]!==1700||metadata[5]!==3072)
      $fatal(1,"wrong selected checkpoint image identity");
    for(integer p=0;p<2;p++) begin
      read_beats[p]=0;write_beats[p]=0;ar_count[p]=0;aw_count[p]=0;b_count[p]=0;
      ar_stall[p]=0;aw_stall[p]=0;w_stall[p]=0;r_stall[p]=0;last_b_hold[p]=0;
    end
    for(integer i=0;i<131072;i++) mem[i]=8'ha5;
    repeat(5) @(negedge clk);rst_n=1;repeat(3) @(negedge clk);
    axil_write('h800,1);axil_write('h700,1);axil_write('h828,15);
    for(integer loc=0;loc<2048;loc++) begin
      for(integer k=0;k<4;k++) word_value[k*8+:8]=weights[loc*4+k];
      axil_write('h820,loc);axil_write('h824,word_value);axil_write('h82c,1);
    end
    for(integer loc=0;loc<2048;loc++) begin
      axil_write('h830,loc);
      for(integer w=0;w<4;w++) begin
        for(integer k=0;k<4;k++) word_value[k*8+:8]=parameters[loc*16+w*4+k];
        axil_write(12'('h834+w*4),word_value);
      end
      axil_write('h844,1);
    end
    for(integer i=0;i<3072;i++) begin axil_write('h848,i);axil_write('h84c,{24'd0,lut[i]});axil_write('h850,1);end
    axil_write('h808,metadata[0]);axil_write('h80c,2);axil_write('h810,1700);axil_write('h814,3072);axil_write('h800,2);
    for(integer i=0;i<276;i++) begin
      for(integer k=0;k<4;k++) word_value[k*8+:8]=descriptors[i*4+k];
      axil_write(12'('h100+i*4),word_value);
    end
    axil_write('h704,69);axil_write('h708,metadata[1]);axil_write('h70c,metadata[0]);axil_write('h710,2);axil_write('h700,2);
    expect_csr('h718,1);expect_csr('h71c,metadata[1]);axil_write('h010,1);
    fe_expect('h900,'h10000);fe_expect('h908,'h300);
    fe_expect('h938,1233805362);fe_expect('h93c,47);fe_expect('h940,101);
    fe_expect('h944,32000);fe_expect('h948,4040);fe_expect('h94c,5);fe_expect('h950,'h4b574645);
    for(integer i=0;i<5;i++) for(integer w=0;w<4;w++)
      fe_expect(12'('h980+i*16+w*4),fe_program[i][w*32+:32]);
    fe_write('h910,1);
    $display("CHAIN_LOADED selected_checkpoint=815afd99 model=%h program=%h",metadata[0],metadata[1]);
    for(sample=0;sample<2;sample++) begin
      @(negedge clk);owner=0;fe_committed=0;npu_started=0;epoch=16'(sample+1);
      for(integer p=0;p<2;p++) begin
        read_beats[p]=0;write_beats[p]=0;ar_count[p]=0;aw_count[p]=0;b_count[p]=0;
      end
      for(integer i=0;i<32000;i++) mem[address_index(PCM_BASE)+i]=sample==0?pcm0[i]:pcm1[i];
      for(integer i=0;i<4040;i++) mem[address_index(FE_BASE)+i]=8'ha5;
      for(integer i=0;i<16;i++) mem[address_index(OUT_BASE)+i]=8'ha5;
      fe_write('h918,PCM_BASE[31:0],15,0,3);fe_write('h91c,PCM_BASE[63:32],15,0,-3);
      fe_write('h920,FE_BASE[31:0]);fe_write('h924,FE_BASE[63:32]);fe_write('h928,{16'd0,epoch});
      start_tick=ticks;fe_write('h904,1);
      fe_write('h904,1,15,2);fe_write('h920,'hdeadcafe,15,2);
      fe_write('h920,'hdeadcafe,0,0);fe_expect('h920,FE_BASE[31:0]);
      wait(fe_irq===1);@(negedge clk);
      fe_expect('h908,'h112);fe_expect('h90c,0);fe_expect('h92c,{16'd0,epoch});
      fe_write('h904,2,15,2);fe_write('h904,1,15,2);
      if(status!==0||detail!==0||done_epoch!==epoch||!published||poison||outstanding||
         fe.core.retired!=505||read_beats[0]!=4000||write_beats[0]!=505||aw_count[0]!=b_count[0])
        $fatal(1,"FE terminal mismatch status=%0d detail=%0d",status,detail);
      for(integer i=0;i<4040;i++) if(mem[address_index(FE_BASE)+i]!==expected_feature(i)) $fatal(1,"FE committed memory mismatch");
      fe_committed=1;
      if(fe_busy||ropen[0]||wopen[0]||outstanding) $fatal(1,"handoff has pending FE state");
      $display("CHAIN_FEATURE sample=%0d bytes=4040 frames=101 descriptors=505 cycles=%0d",sample,ticks-start_tick);
      // Negative only: corrupt actual shared-memory handoff, never the oracle.
      if(corrupt_handoff!=0) mem[address_index(FE_BASE)]^=8'd1;
      owner=1;
      axil_write('h018,FE_BASE[31:0]);axil_write('h01c,FE_BASE[63:32]);
      axil_write('h020,OUT_BASE[31:0]);axil_write('h024,OUT_BASE[63:32]);axil_write('h028,32'hbee0+sample);
      npu_started=1;axil_write('h004,1);
      wait(irq===1);@(negedge clk);
      expect_csr('h008,'h1d2);expect_csr('h028,32'hbee0+sample);axil_read('h00c,read_value);
      if(read_value[7:0]!==0||npu_busy||ropen[1]||wopen[1]||aw_count[1]!=b_count[1]) $fatal(1,"NPU error/pending after IRQ");
      if(read_beats[1]!=505||write_beats[1]!=2||completions!=sample+1||macro_count!=(sample+1)*16667) $fatal(1,"NPU counts");
      for(integer i=0;i<16;i++) begin
        if(mem[address_index(OUT_BASE)+i]!==expected_logit(i)) $fatal(1,"logits memory mismatch");
        if(mem[address_index(FE_BASE)-16+i]!==8'ha5||mem[address_index(FE_BASE)+4040+i]!==8'ha5||
           mem[address_index(OUT_BASE)-16+i]!==8'ha5||mem[address_index(OUT_BASE)+16+i]!==8'ha5) $fatal(1,"memory guard overwritten");
      end
      for(integer i=0;i<4040;i++) if(mem[address_index(FE_BASE)+i]!==expected_feature(i)) $fatal(1,"NPU modified FE input");
      jobs++;$display("CHAIN_JOB sample=%0d matched=1 FE_R=%0d FE_W=%0d NPU_R=%0d NPU_W=%0d retired=69 cim=19 nfu=50 barriers=44 swaps=20 total_cycles=%0d",
        sample,read_beats[0],write_beats[0],read_beats[1],write_beats[1],ticks-start_tick);
      axil_write('h004,4);axil_write('h014,1);expect_csr('h008,'h190);
      if(irq||npu_busy) $fatal(1,"NPU not idle after ACK");
      fe_write('h910,0);if(fe_irq) $fatal(1,"FE IRQ mask failed");fe_expect('h914,1);
      fe_write('h910,1);if(!fe_irq) $fatal(1,"FE IRQ lost");
      fe_write('h904,4);if(!fe_irq||published) $fatal(1,"FE CLEAR affected IRQ or stale feature valid");
      fe_write('h904,1,15,2);fe_write('h914,1);fe_expect('h908,'h300);
    end
    for(integer p=0;p<2;p++) begin
      if(ar_stall[p]==0||aw_stall[p]==0||w_stall[p]==0||r_stall[p]==0||last_b_hold[p]!=64||
         ropen[p]||wopen[p]||rvalid[p]||bvalid[p]) $fatal(1,"vacuous backpressure/pending p=%0d ar=%0d aw=%0d w=%0d r=%0d",p,ar_stall[p],aw_stall[p],w_stall[p],r_stall[p]);
      $display("CHAIN_STALL master=%0d AR=%0d AW=%0d W=%0d R=%0d last_B=%0d",p,ar_stall[p],aw_stall[p],w_stall[p],r_stall[p],last_b_hold[p]);
    end
    if(jobs!=2||completions!=2||csr_writes<27900||csr_reads!=10) $fatal(1,"chain count conservation");
    // Initialization: 29 reads + 1 write; each of two jobs: 6 reads + 16 writes.
    if(fe_reads!=41||fe_writes!=33||fe_reads!=fe_r_seen||fe_writes!=fe_b_seen||f_bvalid||f_rvalid)
      $fatal(1,"FE CSR traffic conservation");
    $display("FE_CONTROL_TRAFFIC reads=%0d writes=%0d R=%0d B=%0d pending=0",fe_reads,fe_writes,fe_r_seen,fe_b_seen);
    $display("FE_CONTROL_CHAIN_PASS jobs=2 frames=202 feature_bytes=8080 logits_bytes=24 padding_bytes=8 completions=2 macro=33334 pending=0");
    $finish;
  end
  // Two jobs need about 22M cycles including FE and network, plus portal load.
  initial begin repeat(30000000) @(posedge clk);$fatal(1,"chain finite watchdog (testbench only)");end
endmodule



