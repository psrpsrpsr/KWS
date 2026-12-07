`timescale 1ns/1ps
`ifndef USE_SDCIM_CORE
`include "tb/v1/models/abi2_cim_macro_model.sv"
`endif
module kws_soc_top_tb;
  import kws_soc_pkg::*;
`ifdef KWS_SOC_TOP_QUIET_TEST
  localparam bit QUIET_TEST = 1'b1;
`else
  localparam bit QUIET_TEST = 1'b0;
`endif
  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic [11:0] s_axil_awaddr;
  logic [2:0] s_axil_awprot;
  logic s_axil_awvalid;
  logic s_axil_awready;
  logic [31:0] s_axil_wdata;
  logic [3:0] s_axil_wstrb;
  logic s_axil_wvalid;
  logic s_axil_wready;
  logic [1:0] s_axil_bresp;
  logic s_axil_bvalid;
  logic s_axil_bready;
  logic [11:0] s_axil_araddr;
  logic [2:0] s_axil_arprot;
  logic s_axil_arvalid;
  logic s_axil_arready;
  logic [31:0] s_axil_rdata;
  logic [1:0] s_axil_rresp;
  logic s_axil_rvalid;
  logic s_axil_rready;
  logic irq_o;
  logic busy_o;
  logic [3:0] phase_o;
  logic [0:0] m_axi_arid;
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
  logic [0:0] m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0] m_axi_rresp;
  logic m_axi_rlast;
  logic m_axi_rvalid;
  logic m_axi_rready;
  logic [0:0] m_axi_awid;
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
  logic [0:0] m_axi_bid;
  logic [1:0] m_axi_bresp;
  logic m_axi_bvalid;
  logic m_axi_bready;
  logic trace_exec_write_valid_o;
  abi2_runtime_pkg::abi2_desc_index_t trace_descriptor_index_o;
  kws_npu_abi2_pkg::abi2_buffer_e trace_buffer_o;
  logic [3:0] trace_lane_valid_o;
  logic [3:0][12:0] trace_addr_o;
  logic [3:0][7:0] trace_data_o;
  logic macro_cim_en_o;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o;
  logic macro_wsignd_cfg_o;
  logic [7:0] macro_reuse_count_cfg_o;
  logic macro_compute_ready_i;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i;
  logic macro_acc_valid_i;
  logic macro_global_rw_en_o;
  logic macro_global_rw_mode_o;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o;
  logic macro_global_ready_i;
  logic macro_global_done_i;
  logic macro_err_valid_i;
  logic [3:0] macro_err_code_i;
  logic [31:0] cu_awaddr_o;
  logic cu_awvalid_o;
  logic cu_awready_i;
  logic [31:0] cu_wdata_o;
  logic [3:0] cu_wstrb_o;
  logic cu_wvalid_o;
  logic cu_wready_i;
  logic [1:0] cu_bresp_i;
  logic cu_bvalid_i;
  logic cu_bready_o;
  logic [31:0] cu_araddr_o;
  logic cu_arvalid_o;
  logic cu_arready_i;
  logic [31:0] cu_rdata_i;
  logic [1:0] cu_rresp_i;
  logic cu_rvalid_i;
  logic cu_rready_o;
  logic cu_backend_ready_o;
  logic [2:0] cu_backend_cap_o;
  logic cu_backend_audio_ready_o;
  logic [31:0] cu_backend_audio_cap_o;
  logic [31:0] cu_model_generation_o;
  logic cu_result_valid_o;
  logic cu_result_ready_i;
  logic [31:0] cu_result_seq_o;
  logic [31:0] cu_result_id_o;
  logic [31:0] cu_result_error_o;
  logic [31:0] cu_result_bytes_o;
  logic [63:0] cu_result_fault_addr_o;
  logic cu_task_active_i;
  logic cu_task_valid_i;
  logic cu_task_ready_o;
  logic [31:0] cu_task_seq_i;
  logic [31:0] cu_task_id_i;
  logic [63:0] cu_task_input_addr_i;
  logic [63:0] cu_task_output_addr_i;
  logic [31:0] cu_task_input_bytes_i;
  logic [31:0] cu_task_output_capacity_i;
  logic [31:0] cu_task_resource_mask_i;
  logic [31:0] cu_task_flags_i;
  logic [31:0] cu_task_generation_i;
  logic cu_task_audio_valid_i;
  logic [63:0] cu_task_audio_desc_addr_i;
  logic [31:0] cu_task_audio_desc_bytes_i;
  logic cu_evt_valid_i;
  logic [7:0] cu_evt_id_i;
  logic cu_evt_ready_o;
  logic cu_quiesce_req_i;
  logic cu_quiesce_ack_o;
  logic cu_abort_req_i;
  logic cu_abort_ack_o;
  logic cu_idle_o;
  logic cu_soc_fault_i;
  logic i2s_clk_i;
  logic [31:0] i2s_data_i;
  logic i2s_channel_i;
  logic [31:0] i2s_seq_i;
  logic i2s_valid_i;
  logic i2s_ready_o;
  logic i2s_active_i;
  logic i2s_fault_i;
  logic i2s_attached_o;
`ifdef USE_SDCIM_CORE
  abi2_kws_axi_top #(.QUIET_ENABLE(QUIET_TEST), .QUIET_ON_SUM(-14'sd2200),
                    .QUIET_OFF_SUM(-14'sd2240), .INTERNAL_SDCIM_EN(1'b1),
                    .SDCIM_ARCH_BASELINE_PAR(1'b0), .SDCIM_SPARSE_OPT_EN(1'b1),
                    .SDCIM_USE_LATCH_SCM(1'b0), .SDCIM_K_PRUNE_PROG(1'b1)) u_dut(
`else
  abi2_kws_axi_top #(.QUIET_ENABLE(QUIET_TEST), .QUIET_ON_SUM(-14'sd2200),
                    .QUIET_OFF_SUM(-14'sd2240)) u_dut(
`endif
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(flush_i),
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
    .irq_o(irq_o),
    .busy_o(busy_o),
    .phase_o(phase_o),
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
    .m_axi_bready(m_axi_bready),
    .trace_exec_write_valid_o(trace_exec_write_valid_o),
    .trace_descriptor_index_o(trace_descriptor_index_o),
    .trace_buffer_o(trace_buffer_o),
    .trace_lane_valid_o(trace_lane_valid_o),
    .trace_addr_o(trace_addr_o),
    .trace_data_o(trace_data_o),
    .macro_cim_en_o(macro_cim_en_o),
    .macro_cim_row_addr_o(macro_cim_row_addr_o),
    .macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),
    .macro_acc_out_i(macro_acc_out_i),
    .macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),
    .macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),
    .macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),
    .macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),
    .macro_err_valid_i(macro_err_valid_i),
    .macro_err_code_i(macro_err_code_i),
    .cu_awaddr_o(cu_awaddr_o),
    .cu_awvalid_o(cu_awvalid_o),
    .cu_awready_i(cu_awready_i),
    .cu_wdata_o(cu_wdata_o),
    .cu_wstrb_o(cu_wstrb_o),
    .cu_wvalid_o(cu_wvalid_o),
    .cu_wready_i(cu_wready_i),
    .cu_bresp_i(cu_bresp_i),
    .cu_bvalid_i(cu_bvalid_i),
    .cu_bready_o(cu_bready_o),
    .cu_araddr_o(cu_araddr_o),
    .cu_arvalid_o(cu_arvalid_o),
    .cu_arready_i(cu_arready_i),
    .cu_rdata_i(cu_rdata_i),
    .cu_rresp_i(cu_rresp_i),
    .cu_rvalid_i(cu_rvalid_i),
    .cu_rready_o(cu_rready_o),
    .cu_backend_ready_o(cu_backend_ready_o),
    .cu_backend_cap_o(cu_backend_cap_o),
    .cu_backend_audio_ready_o(cu_backend_audio_ready_o),
    .cu_backend_audio_cap_o(cu_backend_audio_cap_o),
    .cu_model_generation_o(cu_model_generation_o),
    .cu_result_valid_o(cu_result_valid_o),
    .cu_result_ready_i(cu_result_ready_i),
    .cu_result_seq_o(cu_result_seq_o),
    .cu_result_id_o(cu_result_id_o),
    .cu_result_error_o(cu_result_error_o),
    .cu_result_bytes_o(cu_result_bytes_o),
    .cu_result_fault_addr_o(cu_result_fault_addr_o),
    .cu_task_active_i(cu_task_active_i),
    .cu_task_valid_i(cu_task_valid_i),
    .cu_task_ready_o(cu_task_ready_o),
    .cu_task_seq_i(cu_task_seq_i),
    .cu_task_id_i(cu_task_id_i),
    .cu_task_input_addr_i(cu_task_input_addr_i),
    .cu_task_output_addr_i(cu_task_output_addr_i),
    .cu_task_input_bytes_i(cu_task_input_bytes_i),
    .cu_task_output_capacity_i(cu_task_output_capacity_i),
    .cu_task_resource_mask_i(cu_task_resource_mask_i),
    .cu_task_flags_i(cu_task_flags_i),
    .cu_task_generation_i(cu_task_generation_i),
    .cu_task_audio_valid_i(cu_task_audio_valid_i),
    .cu_task_audio_desc_addr_i(cu_task_audio_desc_addr_i),
    .cu_task_audio_desc_bytes_i(cu_task_audio_desc_bytes_i),
    .cu_evt_valid_i(cu_evt_valid_i),
    .cu_evt_id_i(cu_evt_id_i),
    .cu_evt_ready_o(cu_evt_ready_o),
    .cu_quiesce_req_i(cu_quiesce_req_i),
    .cu_reclaim_req_i(cu_quiesce_req_i),
    .cu_quiesce_ack_o(cu_quiesce_ack_o),
    .cu_abort_req_i(cu_abort_req_i),
    .cu_abort_ack_o(cu_abort_ack_o),
    .cu_idle_o(cu_idle_o),
    .cu_soc_fault_i(cu_soc_fault_i),
    .i2s_clk_i(i2s_clk_i),
    .i2s_data_i(i2s_data_i),
    .i2s_channel_i(i2s_channel_i),
    .i2s_seq_i(i2s_seq_i),
    .i2s_valid_i(i2s_valid_i),
    .i2s_ready_o(i2s_ready_o),
    .i2s_active_i(i2s_active_i),
    .i2s_fault_i(i2s_fault_i),
    .i2s_attached_o(i2s_attached_o)
  );
`ifdef USE_SDCIM_CORE
  // Internal SA-SDCIM instantiated inside abi2_kws_axi_top; tie off unused external inputs.
  assign macro_compute_ready_i = 1'b1;
  assign macro_acc_out_i       = '0;
  assign macro_acc_valid_i     = 1'b0;
  assign macro_global_ready_i  = 1'b1;
  assign macro_global_done_i   = 1'b0;
  assign macro_err_valid_i     = 1'b0;
  assign macro_err_code_i      = 4'd0;
`else
  abi2_cim_macro_model u_macro_model (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o), .xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),
    .reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),
    .acc_out_o(macro_acc_out_i), .acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),
    .global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),
    .global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),
    .global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),
    .err_valid_o(macro_err_valid_i), .err_code_o(macro_err_code_i)
  );
`endif


  always #5 clk_i=~clk_i;
  always #7 i2s_clk_i=~i2s_clk_i;
  integer cycles=0,checks=0,sample_count=1200,pcm_index=0,feature_bytes=0,decision_count=0,mixed=0,cancel_mode=0;
`ifdef KWS_220_BATCH_TRACE
  always @(posedge clk_i) if(rst_ni) begin
    if(u_dut.stream_result_published)
      $display("BATCH_PUB %0d %0d",cycles,u_dut.stream_producer);
    if(u_dut.u_csr.stream_notify)
      $display("BATCH_NOTIFY %0d",cycles);
  end
`endif
  logic [127:0] finite_descriptors[69];
  logic [7:0] finite_input[4040],finite_logits[12];
  logic [63:0] memory[0:8191];
  logic [31:0] weight0[512],weight1[512],weight2[512],weight3[512];
  logic [127:0] param0[512],param1[512],param2[512],param3[512];
  logic [7:0] lut[3072],features[16384],gold_logits[3072];
  logic [15:0] pcm_mem[65536];
  logic [31:0] quiet_counts[8],quiet_windows[256];
  logic [7:0] quiet_startup[256];
  logic signed [15:0] quiet_thresholds[2];
  int unsigned peak_skips=0,peak_restores=0;
  string fixture,mempath;
  logic aw_active=0,ar_active=0;
  logic [31:0] wa_q,ra_q;
  integer wi=0,ri=0,wn=0,rn=0,delay_b=0;
  logic cu_aw_seen=0,cu_w_seen=0;
  logic [31:0] cu_addr_q,cu_data_q,manager_seq=0,grant=0,event_index=0,event_mask=0,source_seq=0;
  logic source_run=0,source_stop=0,source_finished=1;
  integer source_count=0,claim_count=0,release_count=0;
  logic [31:0] rd32;
  assign m_axi_awready=rst_ni&&!aw_active&&!m_axi_bvalid&&delay_b==0&&cycles%3==0;
  assign m_axi_wready=rst_ni&&aw_active&&cycles%5!=0;
  assign m_axi_arready=rst_ni&&!ar_active&&!m_axi_rvalid&&cycles%4==0;
  assign cu_awready_i=rst_ni&&!cu_aw_seen&&!cu_bvalid_i&&cycles%3==0;
  assign cu_wready_i=rst_ni&&!cu_w_seen&&!cu_bvalid_i&&cycles%5==0;
  assign cu_arready_i=rst_ni&&!cu_rvalid_i&&cycles%4==0;
  always @(posedge clk_i) if(rst_ni)begin
    cycles<=cycles+1;
    if(QUIET_TEST)begin
      if(u_dut.u_core.quiet_skipped_frames_o>peak_skips)peak_skips<=u_dut.u_core.quiet_skipped_frames_o;
      if(u_dut.u_core.quiet_restores_o>peak_restores)peak_restores<=u_dut.u_core.quiet_restores_o;
    end
    if(m_axi_awvalid&&m_axi_awready)begin
      if(m_axi_awaddr[63:32]!=0||m_axi_awaddr<64'h1c010000||m_axi_awaddr>=64'h1c020000||m_axi_awsize!=3||m_axi_awburst!=1)
        $fatal(1,"illegal AW %h",m_axi_awaddr);
      aw_active<=1;wa_q<=m_axi_awaddr[31:0];wi<=0;wn<=m_axi_awlen+1;
    end
    if(m_axi_wvalid&&m_axi_wready)begin
      for(integer b=0;b<8;b++)if(m_axi_wstrb[b])memory[((wa_q-32'h1c010000)>>3)+wi][8*b+:8]<=m_axi_wdata[8*b+:8];
      if(m_axi_wlast!=(wi==wn-1))$fatal(1,"WLAST");
      if(m_axi_wlast)begin aw_active<=0;delay_b<=7;end else wi<=wi+1;
    end
    if(delay_b>0)begin delay_b<=delay_b-1;if(delay_b==1)m_axi_bvalid<=1;end
    if(m_axi_bvalid&&m_axi_bready)m_axi_bvalid<=0;
    if(m_axi_arvalid&&m_axi_arready)begin
      if(m_axi_araddr[63:32]!=0||m_axi_araddr<64'h1c010000||m_axi_araddr>=64'h1c020000||m_axi_arsize!=3||m_axi_arburst!=1)
        $fatal(1,"illegal AR %h",m_axi_araddr);
      ar_active<=1;ra_q<=m_axi_araddr[31:0];ri<=0;rn<=m_axi_arlen+1;
    end
    if(ar_active&&!m_axi_rvalid&&cycles%3!=0)begin
      m_axi_rvalid<=1;m_axi_rdata<=memory[((ra_q-32'h1c010000)>>3)+ri];m_axi_rlast<=ri==rn-1;
    end
    if(m_axi_rvalid&&m_axi_rready)begin m_axi_rvalid<=0;if(m_axi_rlast)ar_active<=0;else ri<=ri+1;end
    if(cu_awvalid_o&&cu_awready_i)begin cu_aw_seen<=1;cu_addr_q<=cu_awaddr_o;end
    if(cu_wvalid_o&&cu_wready_i)begin cu_w_seen<=1;cu_data_q<=cu_wdata_o;end
    if(cu_aw_seen&&cu_w_seen&&!cu_bvalid_i)begin
      cu_aw_seen<=0;cu_w_seen<=0;cu_bvalid_i<=1;
      case(cu_addr_q)
        32'h1a107080:begin if(cu_data_q!=16||grant!=0)$fatal(1,"CLAIM");grant<=16;manager_seq<=manager_seq+1;claim_count<=claim_count+1;end
        32'h1a107084:begin if(i2s_active_i||event_mask!=0)$fatal(1,"RELEASE before drain");grant<=0;release_count<=release_count+1;end
        32'h1a107200:event_index<=cu_data_q;
        32'h1a107208:begin
          if(event_index<12||event_index>15)$fatal(1,"event ID");
          if(cu_data_q==1)event_mask[event_index-12]<=1;
          else if(cu_data_q==2)event_mask[event_index-12]<=0;
          else $fatal(1,"event command");
        end
        32'h1a102254: $fatal(1,"write read-only status");
        32'h1a102250:begin source_run<=1;source_stop<=0;source_seq<=source_seq+1;i2s_active_i<=1;end
        32'h1a102248:source_stop<=1;
        default:begin end
      endcase
    end
    if(cu_bvalid_i&&cu_bready_o)cu_bvalid_i<=0;
    if(cu_arvalid_o&&cu_arready_i)begin
      cu_rvalid_i<=1;cu_rdata_i<=0;
      case(cu_araddr_o)
        32'h1a107090:cu_rdata_i<=manager_seq;
        32'h1a107088:cu_rdata_i<=grant;
        32'h1a10708c,32'h1a10720c:cu_rdata_i<=0;
        32'h1a107204:cu_rdata_i<=32'h400|(event_mask[event_index-12]?32'h200:0);
        32'h1a102254:cu_rdata_i<={31'b0,i2s_active_i};
        32'h1a102258:cu_rdata_i<=source_count;
        32'h1a102260:cu_rdata_i<=0;
        32'h1a10225c:cu_rdata_i<=source_seq;
        default:$fatal(1,"unexpected CU read %h",cu_araddr_o);
      endcase
    end
    if(cu_rvalid_i&&cu_rready_o)cu_rvalid_i<=0;
    if(source_stop&&source_finished)i2s_active_i<=0;
    if(u_dut.backend_input_valid_o&&u_dut.backend_input_ready_i)begin
      for(integer b=0;b<8;b++)if(u_dut.backend_input_data_o[b*8+:8]!==features[feature_bytes+b])
        $fatal(1,"feature mismatch byte=%0d got=%h expected=%h",feature_bytes+b,u_dut.backend_input_data_o[b*8+:8],features[feature_bytes+b]);
      feature_bytes<=feature_bytes+8;
    end
  end
  task automatic check(input logic condition,input string message);
    if(condition!==1'b1)$fatal(1,"%s",message);checks++;
  endtask
  task automatic write32(input logic [11:0] address,input logic [31:0] value,input logic [1:0] response=0);
    @(negedge clk_i);s_axil_awaddr=address;s_axil_awvalid=1;
    do @(posedge clk_i);while(!s_axil_awready);
    @(negedge clk_i);s_axil_awvalid=0;
    repeat(2)@(negedge clk_i);s_axil_wdata=value;s_axil_wvalid=1;
    do @(posedge clk_i);while(!s_axil_wready);
    @(negedge clk_i);s_axil_wvalid=0;s_axil_bready=1;
    do @(posedge clk_i);while(!s_axil_bvalid);
    if(s_axil_bresp!==response)$fatal(1,"CSR write addr=%h data=%h resp=%h expected=%h",address,value,s_axil_bresp,response);
    @(negedge clk_i);s_axil_bready=0;
  endtask
  task automatic read32(input logic [11:0] address,output logic [31:0] value);
    @(negedge clk_i);s_axil_araddr=address;s_axil_arvalid=1;
    do @(posedge clk_i);while(!s_axil_arready);
    @(negedge clk_i);s_axil_arvalid=0;s_axil_rready=1;
    do @(posedge clk_i);while(!s_axil_rvalid);
    if(s_axil_rresp!=0)$fatal(1,"CSR read %h",address);value=s_axil_rdata;
    @(negedge clk_i);s_axil_rready=0;
  endtask
  task automatic load_model;
    logic [31:0] w;logic [127:0] p;
    mempath=$sformatf("%s/model/weight_bank0.mem",fixture);$readmemh(mempath,weight0);mempath=$sformatf("%s/model/weight_bank1.mem",fixture);$readmemh(mempath,weight1);
    mempath=$sformatf("%s/model/weight_bank2.mem",fixture);$readmemh(mempath,weight2);mempath=$sformatf("%s/model/weight_bank3.mem",fixture);$readmemh(mempath,weight3);
    mempath=$sformatf("%s/model/param_bank0.mem",fixture);$readmemh(mempath,param0);mempath=$sformatf("%s/model/param_bank1.mem",fixture);$readmemh(mempath,param1);
    mempath=$sformatf("%s/model/param_bank2.mem",fixture);$readmemh(mempath,param2);mempath=$sformatf("%s/model/param_bank3.mem",fixture);$readmemh(mempath,param3);
    mempath=$sformatf("%s/model/lut.mem",fixture);$readmemh(mempath,lut);
    write32(12'h800,1);write32(CSR_MODEL_CONTROL,CSR_MODEL_BEGIN);
    write32(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,2);
    write32(12'h808,MODEL_ID);write32(12'h80c,kws_npu_abi2_pkg::NUMERIC_PROFILE_W8A8_SYM_RNE);write32(12'h810,MODEL_PARAMETER_RECORDS);write32(12'h814,MODEL_LUT_BYTES);write32(12'h828,15);
    for(integer row=0;row<512;row++)for(integer bank=0;bank<4;bank++)begin
      case(bank)0:begin w=weight0[row];p=param0[row];end 1:begin w=weight1[row];p=param1[row];end
        2:begin w=weight2[row];p=param2[row];end 3:begin w=weight3[row];p=param3[row];end endcase
      write32(12'h820,row*4+bank);write32(12'h824,w);write32(12'h82c,1);
      if(row*4+bank<MODEL_PARAMETER_RECORDS)begin
        write32(12'h830,row*4+bank);
        for(integer j=0;j<4;j++)write32(12'h834+j*4,p[j*32+:32]);
        write32(12'h844,1);
      end
    end
    for(integer i=0;i<MODEL_LUT_BYTES;i++)begin write32(12'h848,i);write32(12'h84c,{24'b0,lut[i]});write32(12'h850,1);end
    write32(12'h800,2);
    for(integer i=0;i<8;i++)write32(CSR_IMAGE_SHA_BASE+i*4,MODEL_IMAGE_SHA256[i*32+:32]);
    write32(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH);
    read32(CSR_MODEL_STATUS,rd32);check(rd32[0]&&rd32[2],"full loader coverage and publication");
    check(cu_model_generation_o==1,"generation publish");
    $display("MODEL_PORTAL PASS cycles=%0d",cycles);
  endtask
  task automatic submit;
    @(negedge clk_i);cu_task_valid_i=1;cu_task_active_i=1;
    do @(posedge clk_i);while(!cu_task_ready_o);
    @(negedge clk_i);cu_task_valid_i=0;
  endtask
  task automatic consume(input logic [31:0] expected);
    wait(cu_result_valid_o);check(cu_result_error_o==expected,"final task error");
    check(cu_result_seq_o==cu_task_seq_i&&cu_result_id_o==cu_task_id_i,"final task identity");
    repeat(5)@(negedge clk_i);check(cu_result_valid_o,"held result");
    check(cu_idle_o,"idle independent of mailbox active/result acceptance");
    cu_result_ready_i=1;@(negedge clk_i);cu_result_ready_i=0;cu_task_active_i=0;
  endtask
  initial begin
    rst_ni='0;
    flush_i='0;
    s_axil_awaddr='0;
    s_axil_awprot='0;
    s_axil_awvalid='0;
    s_axil_wdata='0;
    s_axil_wstrb='0;
    s_axil_wvalid='0;
    s_axil_bready='0;
    s_axil_araddr='0;
    s_axil_arprot='0;
    s_axil_arvalid='0;
    s_axil_rready='0;
    m_axi_rid='0;
    m_axi_rdata='0;
    m_axi_rresp='0;
    m_axi_rlast='0;
    m_axi_rvalid='0;
    m_axi_bid='0;
    m_axi_bresp='0;
    m_axi_bvalid='0;
    cu_bresp_i='0;
    cu_bvalid_i='0;
    cu_rdata_i='0;
    cu_rresp_i='0;
    cu_rvalid_i='0;
    cu_result_ready_i='0;
    cu_task_active_i='0;
    cu_task_valid_i='0;
    cu_task_seq_i='0;
    cu_task_id_i='0;
    cu_task_input_addr_i='0;
    cu_task_output_addr_i='0;
    cu_task_input_bytes_i='0;
    cu_task_output_capacity_i='0;
    cu_task_resource_mask_i='0;
    cu_task_flags_i='0;
    cu_task_generation_i='0;
    cu_task_audio_valid_i='0;
    cu_task_audio_desc_addr_i='0;
    cu_task_audio_desc_bytes_i='0;
    cu_evt_valid_i='0;
    cu_evt_id_i='0;
    cu_quiesce_req_i='0;
    cu_abort_req_i='0;
    cu_soc_fault_i='0;
    i2s_data_i='0;
    i2s_channel_i='0;
    i2s_seq_i='0;
    i2s_valid_i='0;
    i2s_active_i='0;
    i2s_fault_i='0;
    clk_i=0;i2s_clk_i=0;s_axil_wstrb=15;
    for(integer i=0;i<8192;i++)memory[i]=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"fixture required");
    if($value$plusargs("SAMPLES=%d",sample_count))begin end
    if($value$plusargs("MIXED=%d",mixed))begin end
    if($value$plusargs("CANCEL=%d",cancel_mode))begin end
    if(QUIET_TEST)begin
      if(cancel_mode!=0)$fatal(1,"quiet PCM fixture requires a complete session");
      mempath=$sformatf("%s/quiet_pcm_counts.mem",fixture);$readmemh(mempath,quiet_counts);
      mempath=$sformatf("%s/quiet_pcm_thresholds.mem",fixture);$readmemh(mempath,quiet_thresholds);
      if(quiet_thresholds[0]!==-16'sd2200||quiet_thresholds[1]!==-16'sd2240||
         (^quiet_counts[0])===1'bx||(^quiet_counts[1])===1'bx||(^quiet_counts[3])===1'bx||
         quiet_counts[0]==0||quiet_counts[0]>$size(pcm_mem)||
         quiet_counts[1]==0||quiet_counts[1]>$size(features)/40||
         quiet_counts[3]==0||quiet_counts[3]>$size(quiet_windows))$fatal(1,"invalid quiet PCM fixture");
      sample_count=quiet_counts[0];
      mempath=$sformatf("%s/quiet_pcm_samples.mem",fixture);$readmemh(mempath,pcm_mem,0,sample_count-1);
      mempath=$sformatf("%s/quiet_pcm_features.mem",fixture);$readmemh(mempath,features,0,quiet_counts[1]*40-1);
      mempath=$sformatf("%s/quiet_pcm_logits.mem",fixture);$readmemh(mempath,gold_logits,0,quiet_counts[3]*12-1);
      mempath=$sformatf("%s/quiet_pcm_windows.mem",fixture);$readmemh(mempath,quiet_windows,0,quiet_counts[3]-1);
      mempath=$sformatf("%s/quiet_pcm_startup.mem",fixture);$readmemh(mempath,quiet_startup,0,quiet_counts[3]-1);
    end else begin
      mempath=$sformatf("%s/pcm_fixture/pcm.mem",fixture);$readmemh(mempath,pcm_mem);
      mempath=$sformatf("%s/pcm_fixture/feature.mem",fixture);$readmemh(mempath,features);
      mempath=$sformatf("%s/pcm_fixture/logits.mem",fixture);$readmemh(mempath,gold_logits);
    end
    repeat(5)@(negedge clk_i);rst_ni=1;
    read32(CSR_VERSION,rd32);check(rd32==ABI_VERSION,"STR1 ABI");
    load_model();
`ifdef KWS_220_BATCH_TRACE
    write32(CSR_IRQ_BATCH,10);
    write32(CSR_IRQ_TIMEOUT,1228800);
    write32(CSR_IRQ_ENABLE,2);
`endif
    // An invalid generation is rejected before DMA or resource claim.
    cu_task_seq_i=11;cu_task_id_i=31;cu_task_generation_i=0;
    submit();consume(ERR_IDENTITY);check(claim_count==0,"reject before claim");
    if(mixed!=0)$fatal(1,"V3 has no finite MIXED mode; use V2 tag");
    cu_task_generation_i=1;cu_task_flags_i=0;submit();consume(ERR_DESCRIPTOR);
    memory[0]={ABI_VERSION,DESC_MAGIC};memory[1]={32'd0,DESC_BYTES};memory[2]={PROGRAM_ID,MODEL_ID};
    memory[3]={SAMPLE_RATE,32'd1};memory[4]=0;
    memory[5]=64'h1c011000;memory[6]={32'h1c010080,QUIET_TEST?32'd256:32'd16};memory[7]={32'(sample_count),32'd0};
    memory[8]=0;
    memory[16]={32'd12,32'd1};memory[17]=0;
    cu_task_seq_i=12;cu_task_id_i=32;cu_task_generation_i=1;
    cu_task_flags_i=TASK_FLAG_STREAM;cu_task_audio_valid_i=1;
    cu_task_input_bytes_i=0;cu_task_output_capacity_i=0;
    cu_task_audio_desc_addr_i=64'h1c010000;cu_task_audio_desc_bytes_i=DESC_BYTES;cu_task_resource_mask_i=I2S_RESOURCE_MASK;
    submit();
    // Writes are rejected even without a SoC access guard.
    write32(12'h824,32'hdeadbeef,2);
    fork
      begin
        wait(source_run);source_finished=0;source_count=0;
        for(integer n=0;n<sample_count*2;n++)begin
          if(cancel_mode!=0&&source_stop)break;
          @(negedge i2s_clk_i);i2s_seq_i=source_seq;i2s_channel_i=n%2;i2s_data_i=(n%2==0)?{16'd0,pcm_mem[n/2]}:32'habcd1234;i2s_valid_i=1;
          if(cancel_mode==3&&n==64)i2s_seq_i=source_seq+1;
          do @(posedge i2s_clk_i);while(!i2s_ready_o);
          source_count++;
          @(negedge i2s_clk_i);i2s_valid_i=0;
        end
        repeat(4)@(negedge i2s_clk_i);source_finished=1;
      end
      begin consume(cancel_mode==0?32'd0:(cancel_mode==3?ERR_PCM:ERR_ABORTED));end
      begin
        if(cancel_mode==1||cancel_mode==2)begin
          wait(u_dut.stream_samples>=300);@(negedge clk_i);
          if(cancel_mode==1)cu_abort_req_i=1;else cu_quiesce_req_i=1;
          wait(cancel_mode==1?cu_abort_ack_o:cu_quiesce_ack_o);
          @(negedge clk_i);cu_abort_req_i=0;cu_quiesce_req_i=0;
        end
      end
    join
    if(cancel_mode==2)begin
      check(claim_count==1&&release_count==0&&event_mask==0,"CPU reclaim did not compete with CU RELEASE");grant=0;
    end else check(claim_count==1&&release_count==1&&grant==0&&event_mask==0,"resource lifecycle");
    if(cancel_mode==0)check(memory[19][31:0]==sample_count,"exact accepted PCM limit");
    else check(memory[19][31:0]<sample_count,"cancel stopped PCM consumption");
    check(memory[18][63:32]==(cancel_mode==0?STATUS_STOPPED:(cancel_mode==3?STATUS_FAILED:STATUS_ABORTED)),"final status");
    decision_count=memory[18][31:0];
    if(QUIET_TEST)begin
      check(feature_bytes==quiet_counts[1]*40,"quiet FE feature coverage");
      check(decision_count==quiet_counts[3],"quiet decision count");
      check(peak_skips==quiet_counts[4]&&peak_restores==quiet_counts[5],"quiet sleep/restore coverage");
    end
    if(sample_count>=16416)check(decision_count>0,"real PCM produced logits");
    for(integer n=0;n<decision_count;n++)begin
      check(memory[16]=={32'd12,32'd1},"control generation/sequence");
`ifdef KWS_220_BATCH_TRACE
      $display("BATCH_ROW %0d %0d %016h %08h",n,memory[513+2*n][62:32],memory[512+2*n],memory[513+2*n][31:0]);
`endif
      if(QUIET_TEST)begin
        check(!quiet_windows[n][31]&&quiet_startup[n]<=1,"quiet fixture fits compact metadata");
        check(memory[513+2*n][63:32]=={quiet_startup[n][0],quiet_windows[n][30:0]},"quiet record window/startup");
      end else
        check(memory[513+2*n][63:32]=={1'(n<116),31'(100+n)},"dense record window/startup");
      for(integer b=0;b<12;b++)check(memory[512+2*n+b/8][(b%8)*8+:8]===gold_logits[n*12+b],"golden logits");
    end
    if(cancel_mode==0)check(feature_bytes>0,"real FE numerical checks");


    if(QUIET_TEST)$display("SOC_QUIET skips=%0d restores=%0d thresholds=-2200/-2240",peak_skips,peak_restores);
    $display("kws_soc_top_tb PASS samples=%0d cancel=%0d feature_bytes=%0d decisions=%0d checks=%0d cycles=%0d",sample_count,cancel_mode,feature_bytes,decision_count,checks,cycles);$finish;
  end
  initial begin #300000000;$fatal(1,"watchdog task=%d session=%d resource=%d fe=%d core=%d slots=%d count=%d sample=%d err=%h",u_dut.task_state_q,u_dut.u_session.state_q,u_dut.u_session.u_resource.step_q,u_dut.u_session.fe_phase,u_dut.backend_phase_i,u_dut.u_session.fmt_slots,source_count,u_dut.stream_samples,u_dut.stream_error);end
endmodule
