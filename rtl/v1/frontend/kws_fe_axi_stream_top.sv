`timescale 1ns/1ps
// Optional streaming-PCM FE candidate; the deployed preload top is unchanged.
// External AXI/config/job interfaces and workspace routing match kws_fe_axi_top.
// The stream transport owns generation, DMA verification, and feature handoff.
module kws_fe_axi_stream_top #(
  parameter bit SHARE_WORKSPACE=1,
  parameter bit SINGLE_SCRATCH=1
)(
  input logic clk_i,rst_ni,flush_i,abort_i,
  input logic cfg_valid_i,output logic cfg_ready_o,input logic [2:0] cfg_index_i,
  input logic [127:0] cfg_data_i,output logic cfg_error_o,
  input logic job_valid_i,output logic job_ready_o,
  input logic [63:0] pcm_base_i,feature_base_i,input logic [15:0] epoch_i,
  input logic [3:0] descriptor_count_i,input logic [7:0] frame_count_i,
  input logic [31:0] multiplier_i,input logic [5:0] shift_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [1:0] status_o,output logic [7:0] detail_o,
  output logic [63:0] error_address_o,output logic [15:0] epoch_o,
  output logic feature_valid_o,axi_outstanding_o,poisoned_o,
  output logic m_axi_arid,
  output logic [63:0] m_axi_araddr,
  output logic [7:0] m_axi_arlen,
  output logic [2:0] m_axi_arsize,
  output logic [1:0] m_axi_arburst,
  output logic m_axi_arlock,
  output logic [3:0] m_axi_arcache,
  output logic [2:0] m_axi_arprot,
  output logic [3:0] m_axi_arqos,
  output logic m_axi_arvalid,
  input logic m_axi_arready,
  input logic m_axi_rid,
  input logic [63:0] m_axi_rdata,
  input logic [1:0] m_axi_rresp,
  input logic m_axi_rlast,
  input logic m_axi_rvalid,
  output logic m_axi_rready,
  output logic m_axi_awid,
  output logic [63:0] m_axi_awaddr,
  output logic [7:0] m_axi_awlen,
  output logic [2:0] m_axi_awsize,
  output logic [1:0] m_axi_awburst,
  output logic m_axi_awlock,
  output logic [3:0] m_axi_awcache,
  output logic [2:0] m_axi_awprot,
  output logic [3:0] m_axi_awqos,
  output logic m_axi_awvalid,
  input logic m_axi_awready,
  output logic [63:0] m_axi_wdata,
  output logic [7:0] m_axi_wstrb,
  output logic m_axi_wlast,
  output logic m_axi_wvalid,
  input logic m_axi_wready,
  input logic m_axi_bid,
  input logic [1:0] m_axi_bresp,
  input logic m_axi_bvalid,
  output logic m_axi_bready
);
  logic [4:0] canonical_q;
  logic local_cfg_ready,local_cfg_valid,preflight;
  logic pv,pr,pe,pc,cv,cr,ca,cd,cdr,cb,cfv;
  logic stream_begin_valid,stream_begin_ready,stream_discard,stream_primed,stream_service_fault;
  logic [15:0] stream_begin_epoch;logic [10:0] pcm_raw_free;
  logic [13:0] pa;logic [15:0] pd,ce;logic [1:0] cs;logic [8:0] retired;
  logic fq,fr,fv,fa;logic [11:0] faddr;
  logic q,qr,w,rv,rr,err;logic [2:0] bank;logic [11:0] addr;
  logic [63:0] data,rd;logic [47:0] tag,rt;
  logic [4:0] mready,mvalid,merror;
  logic [4:0] response_select_q;
  logic [63:0] mdata[0:4];logic [47:0] mtag[0:4];logic [7:0] byte_data;
  // Independent pre-DMA mirror: the local sequencer still checks the program.
  function automatic [127:0] canonical(input logic [2:0] i);
    logic [127:0] d;
    begin
      d=0;d[15:8]=1;
      case(i)
        0:begin d[7:0]=1;d[31:28]=1;d[79:64]=480;d[87:80]=1;end
        1:begin d[7:0]=2;d[27:24]=1;d[31:28]=1;d[79:64]=512;d[87:80]=2;end
        2:begin d[7:0]=3;d[27:24]=1;d[31:28]=2;d[79:64]=257;end
        3:begin d[7:0]=4;d[27:24]=2;d[31:28]=3;d[79:64]=493;d[87:80]=3;end
        4:begin d[7:0]=5;d[23:16]=1;d[27:24]=3;d[31:28]=4;d[79:64]=40;d[87:80]=4;d[95:88]=1;end
        default:d=0;
      endcase
      canonical=d;
    end
  endfunction
  assign local_cfg_valid=cfg_valid_i&&!busy_o&&!job_valid_i;
  assign cfg_ready_o=local_cfg_ready&&!busy_o&&!job_valid_i;
  assign preflight=&canonical_q && descriptor_count_i==5&&frame_count_i==101&&
                   multiplier_i==32'd1233805362&&shift_i==47;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) canonical_q<=0;
    else if(!flush_i&&cfg_valid_i&&cfg_ready_o&&cfg_index_i<5)
      canonical_q[cfg_index_i]<=cfg_data_i==canonical(cfg_index_i);
  end
  kws_fe_axi_stream_job transport(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.abort_i(abort_i),
    .invalidate_i(cfg_valid_i&&cfg_ready_o),.job_valid_i(job_valid_i),.job_ready_o(job_ready_o),.preflight_ok_i(preflight),
    .pcm_base_i(pcm_base_i),.feature_base_i(feature_base_i),.epoch_i(epoch_i),
    .busy_o(busy_o),.done_valid_o(done_valid_o),.done_ready_i(done_ready_i),
    .status_o(status_o),.detail_o(detail_o),.error_address_o(error_address_o),.epoch_o(epoch_o),
    .feature_valid_o(feature_valid_o),.axi_outstanding_o(axi_outstanding_o),.poisoned_o(poisoned_o),
    .pcm_valid_o(pv),.pcm_ready_i(pr),.pcm_addr_o(pa),.pcm_data_o(pd),
    .stream_begin_valid_o(stream_begin_valid),.stream_begin_ready_i(stream_begin_ready),
    .stream_begin_epoch_o(stream_begin_epoch),.stream_discard_o(stream_discard),
    .pcm_raw_free_i(pcm_raw_free),.stream_primed_i(stream_primed),.stream_service_fault_i(stream_service_fault),
    .core_valid_o(cv),.core_ready_i(cr),.core_abort_o(ca),
    .core_done_i(cd),.core_done_ready_o(cdr),.core_status_i(cs),.core_epoch_i(ce),.core_retired_i(retired),.core_feature_valid_i(cfv),
    .feature_req_o(fq),.feature_ready_i(fr),.feature_addr_o(faddr),
    .feature_rsp_i(fv),.feature_rsp_ready_o(fa),.feature_data_i(byte_data),
    .feature_error_i(merror[4]||mtag[4][47:12]!=0),.feature_tag_i(mtag[4][11:0]),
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
    .m_axi_bready(m_axi_bready)
  );
  kws_fe_local_top #(.STREAM_PCM(1'b1)) core(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.abort_i(ca),
    .stream_begin_valid_i(stream_begin_valid),.stream_begin_ready_o(stream_begin_ready),
    .stream_begin_epoch_i(stream_begin_epoch),.stream_discard_i(stream_discard),
    .pcm_raw_free_o(pcm_raw_free),.stream_primed_o(stream_primed),.stream_service_fault_o(stream_service_fault),
    .cfg_valid_i(local_cfg_valid),.cfg_ready_o(local_cfg_ready),.cfg_index_i(cfg_index_i),.cfg_data_i(cfg_data_i),.cfg_error_o(cfg_error_o),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_addr_i(pa),.pcm_data_i(pd),.pcm_error_o(pe),.pcm_complete_o(pc),
    .cmd_valid_i(cv),.cmd_ready_o(cr),.epoch_i(epoch_o),
    .descriptor_count_i(4'd5),.frame_count_i(8'd101),.multiplier_i(32'd1233805362),.shift_i(6'd47),
    .busy_o(cb),.done_valid_o(cd),.done_ready_i(cdr),.status_o(cs),.epoch_o(ce),.retired_o(retired),.feature_valid_o(cfv),
    .mem_req_valid_o(q),.mem_req_ready_i(qr),.mem_write_o(w),.mem_bank_o(bank),.mem_addr_o(addr),.mem_wdata_o(data),.mem_tag_o(tag),
    .mem_rsp_valid_i(rv),.mem_rsp_ready_o(rr),.mem_rdata_i(rd),.mem_tag_i(rt),.mem_error_i(err));
  // No overlapping clients: transport starts feature reads after local DONE.
  // Capture ownership with the accepted request. Payload selection must not
  // depend on response-valid priority or the next request's live bank value.
  // SRAM and selection registers update on the same edge: no extra latency.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) response_select_q<=0;
    else if(flush_i) response_select_q<=0;
    else if(q&&qr) response_select_q<=5'b00001<<bank;
    else if(rv&&rr) response_select_q<=0;
  end
  assign qr=mready[bank];
  assign rv=cb&&(|(mvalid&response_select_q));
  assign rd=({64{response_select_q[0]}}&mdata[0]) |
            ({64{response_select_q[1]}}&mdata[1]) |
            ({64{response_select_q[2]}}&mdata[2]) |
            ({64{response_select_q[3]}}&mdata[3]) |
            ({64{response_select_q[4]}}&mdata[4]);
  assign rt=({48{response_select_q[0]}}&mtag[0]) |
            ({48{response_select_q[1]}}&mtag[1]) |
            ({48{response_select_q[2]}}&mtag[2]) |
            ({48{response_select_q[3]}}&mtag[3]) |
            ({48{response_select_q[4]}}&mtag[4]);
  assign err=|(merror&response_select_q);
  assign fr=!cb&&mready[4];
  assign fv=!cb&&mvalid[4];
  if(SHARE_WORKSPACE) begin: shared_workspace
    localparam integer PHYSICAL_BANKS=SINGLE_SCRATCH ? 1 : 2;
    logic [11:0] physical_addr;
    // Canonical serial schedule only. Every FFT butterfly reads both words
    // before writing either one, and same-stage pairs are disjoint. Logical
    // ping-pong bank names may therefore share one physical in-place SRAM.
    // POWER reads each complex word before replacing it at the same address;
    // Mel consumes every input before emitting any output. A new frame/job
    // starts with all 512 FRAME writes, including after an aborted operation.
    // SINGLE_SCRATCH=0 retains the earlier two-bank lifetime-sharing mode.
    // Keep the logical POWER/Mel limits despite the larger physical memories.
    // An out-of-range sentinel preserves the SRAM adapter's tagged, one-cycle
    // zero-data error response without committing an invalid write. Retain all
    // 12 address bits: truncating 512 to nine bits would corrupt address zero.
    assign physical_addr=((bank==3'd2&&addr>=12'd257)||(bank==3'd3&&addr>=12'd40)) ? 12'd512 : addr;
    for(genvar g=0;g<PHYSICAL_BANKS;g++) begin: banks
      logic ready,valid,error;
      logic [63:0] rdata;
      logic [47:0] rtag;
      kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(512),.TAG_W(48)) mem(
        .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
        .req_valid_i(q&&(SINGLE_SCRATCH ? bank<4 : (bank==g||bank==g+2))),.req_ready_o(ready),.write_i(w),.addr_i(physical_addr),.wdata_i(data),.tag_i(tag),
        .rsp_valid_o(valid),.rsp_ready_i(cb&&rr&&(SINGLE_SCRATCH ? (|response_select_q[3:0]) : (response_select_q[g]||response_select_q[g+2]))),.rdata_o(rdata),.error_o(error),.tag_o(rtag));
      // Mirrored logical slots are aliases of one physical response, not two
      // outstanding transactions. The accepted logical onehot still owns it.
      for(genvar logical_bank=0;logical_bank<4;logical_bank++) begin: aliases
        if((SINGLE_SCRATCH ? 0 : logical_bank%2)==g) begin: mapped
          assign mready[logical_bank]=ready;
          assign mvalid[logical_bank]=valid;
          assign mdata[logical_bank]=rdata;
          assign merror[logical_bank]=error;
          assign mtag[logical_bank]=rtag;
        end
      end
    end
  end else begin: private_workspace
    // Independent banks remain available for isolated router qualification.
    for(genvar g=0;g<4;g++) begin: banks
      kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(g==2?257:g==3?40:512),.TAG_W(48)) mem(
        .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
        .req_valid_i(q&&bank==g),.req_ready_o(mready[g]),.write_i(w),.addr_i(addr),.wdata_i(data),.tag_i(tag),
        .rsp_valid_o(mvalid[g]),.rsp_ready_i(cb&&rr&&response_select_q[g]),.rdata_o(mdata[g]),.error_o(merror[g]),.tag_o(mtag[g]));
    end
  end
  kws_fe_sram_sp #(.DATA_W(8),.ADDR_W(12),.DEPTH(4040),.TAG_W(48)) features(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .req_valid_i(cb?(q&&bank==4):fq),.req_ready_o(mready[4]),.write_i(cb&&w),
    .addr_i(cb?addr:faddr),.wdata_i(data[7:0]),.tag_i(cb?tag:{36'b0,faddr}),
    .rsp_valid_o(mvalid[4]),.rsp_ready_i(cb?(rr&&response_select_q[4]):fa),.rdata_o(byte_data),.error_o(merror[4]),.tag_o(mtag[4]));
  assign mdata[4]={56'b0,byte_data};
endmodule
