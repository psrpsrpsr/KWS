// PULP interface adapter for the supplied NPU top.
// data: 32-bit address, 64-bit data, SOC_ID_W-bit ID.
// SOC_CHANGE BEGIN F032_B001 | source lines 3-64 | annotated lines 5-66 | base lines 3-10
// SOC_CHANGE NOTE F032_B001 | Wire CU/I2S to the NPU top and qualify native DMA addresses before SoC narrowing.
// Native DMA addresses are qualified before narrowing to the SoC address bus.
// CU and I2S connect to the NPU top; no external backend bypass is present.
module abi2_kws_pulp_adapter #(
  parameter int SOC_ID_W = 6,
  parameter bit NPU_CU_ENABLE = 1'b0,
  parameter bit NPU_AUDIO_TASK_ENABLE = 1'b0,
  parameter bit NPU_I2S_STREAM_ENABLE = 1'b0,
  parameter int I2S_PER_ID = 3,
  parameter bit PER_CLK_GATING_ENABLE = 1'b0,
  parameter bit PER_ATTR_CONFIG_VALID = 1'b0,
  parameter logic [31:0] PER_CG_MASK = 32'hffff_ffff,
  parameter logic [15:0] PER_RESOURCE_MASK = 16'hffff,
  parameter logic [31:0] UDMA_ACTIVE_SLOT_MASK = 32'hffff_ffff,
  parameter integer N_UDMA_PERIPHS = 32
) (
  // Source-clock payload/ready; system-clock active/fault. No CDC is implemented here.
  output logic soc_i2s_ready_o,
  output logic i2s_attached_o,
  input logic soc_i2s_clk_i,
  input logic [31:0] soc_i2s_data_i,
  input logic soc_i2s_valid_i,
  input logic soc_i2s_channel_i,
  input logic [31:0] soc_i2s_seq_i,
  input logic soc_i2s_active_i,
  input logic soc_i2s_fault_i,
  input logic clk_i,
  input logic rst_ni,
  input logic per_clk_ready_i,
  output logic per_sleep_ok_o,
  output logic per_wake_req_o,
  AXI_LITE.Slave ctrl,
  AXI_BUS.Master data,
  AXI_LITE.Master soc_ctrl,
  input logic quiesce_req_i,
  input logic reclaim_req_i,
  output logic quiesce_ack_o,
  output logic backend_idle_o,
  output logic backend_ready_o,
  output logic [2:0] backend_cap_o,
  output logic backend_audio_ready_o,
  output logic [31:0] backend_audio_cap_o,
  output logic [31:0] model_generation_o,
  input logic task_active_i,
  input logic task_valid_i,
  output logic task_ready_o,
  input logic [31:0] task_seq_i,
  input logic [31:0] task_id_i,
  input logic [63:0] task_input_addr_i,
  input logic [63:0] task_output_addr_i,
  input logic [31:0] task_input_bytes_i,
  input logic [31:0] task_output_capacity_i,
  input logic [31:0] task_resource_mask_i,
  input logic [31:0] task_flags_i,
  input logic [31:0] task_generation_i,
  input logic task_audio_valid_i,
  input logic [63:0] task_audio_desc_addr_i,
  input logic [31:0] task_audio_desc_bytes_i,
  input logic abort_req_i,
  output logic abort_ack_o,
  output logic result_valid_o,
  input logic result_ready_i,
  output logic [31:0] result_seq_o,
  output logic [31:0] result_id_o,
  output logic [31:0] result_error_o,
  output logic [31:0] result_bytes_o,
  output logic [63:0] result_fault_addr_o,
  input logic soc_evt_valid_i,
  output logic soc_evt_ready_o,
  input logic [7:0] soc_evt_id_i,
  input logic soc_fault_i,
  output logic dma_idle_o,
  output logic dma_fault_o,
  output logic [63:0] dma_fault_addr_o,
// SOC_CHANGE END F032_B001 | annotated lines 5-66
  output logic irq_o,
  output logic busy_o,
  output logic [3:0] phase_o,
  output logic trace_exec_write_valid_o,
  output abi2_runtime_pkg::abi2_desc_index_t trace_descriptor_index_o,
  output kws_npu_abi2_pkg::abi2_buffer_e trace_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] trace_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0] trace_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0] trace_data_o,
  output logic macro_cim_en_o,
  output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o,
  output logic macro_wsignd_cfg_o,
  output logic [7:0] macro_reuse_count_cfg_o,
  input logic macro_compute_ready_i,
  input logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i,
  input logic macro_acc_valid_i,
  output logic macro_global_rw_en_o,
  output logic macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o,
  output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o,
  input logic macro_global_ready_i,
  input logic macro_global_done_i,
  input logic macro_err_valid_i,
  input logic [3:0] macro_err_code_i
);
// SOC_CHANGE BEGIN F032_B002 | source lines 92-193 | annotated lines 97-198 | base lines 38-44
// SOC_CHANGE NOTE F032_B002 | Wire CU/I2S to the NPU top and qualify native DMA addresses before SoC narrowing.
`ifdef KWS_PULP_QUIET_ENABLE
  localparam bit PULP_QUIET_ENABLE = 1'b1;
  localparam bit PULP_QUIET_CONFIGURED =
`ifdef KWS_STREAM_PROFILE_SELECTED
`ifdef KWS_STREAM_PROFILE_VQ04
    1'b1 &&
`elsif KWS_STREAM_PROFILE_VQ03
    1'b1 &&
`elsif KWS_STREAM_PROFILE_VQ01
    1'b1 &&
`else
    1'b0 &&
`endif
`ifdef KWS_QUIET_TEMPLATE_SELECTED
    1'b1;
`else
    1'b0;
`endif
`else
    1'b0;
`endif
  if (!PULP_QUIET_CONFIGURED) begin: g_invalid_quiet_build
    initial $fatal(1, "KWS_PULP_QUIET_ENABLE requires the selected quiet schedule and quiet template");
  end
`else
  localparam bit PULP_QUIET_ENABLE = 1'b0;
  localparam bit PULP_QUIET_CONFIGURED = 1'b1;
`endif

  // CU and PCM interfaces terminate only at the instantiated NPU top.
  logic top_cu_awvalid_o;
  logic [31:0] top_cu_awaddr_o;
  logic top_cu_wvalid_o;
  logic [31:0] top_cu_wdata_o;
  logic [3:0] top_cu_wstrb_o;
  logic top_cu_bready_o;
  logic top_cu_arvalid_o;
  logic [31:0] top_cu_araddr_o;
  logic top_cu_rready_o;
  logic top_cu_idle_o;
  logic top_cu_backend_ready_o;
  logic [2:0] top_cu_backend_cap_o;
  logic top_cu_backend_audio_ready_o;
  logic [31:0] top_cu_backend_audio_cap_o;
  logic [31:0] top_cu_model_generation_o;
  logic top_cu_result_valid_o;
  logic [31:0] top_cu_result_seq_o;
  logic [31:0] top_cu_result_id_o;
  logic [31:0] top_cu_result_error_o;
  logic [31:0] top_cu_result_bytes_o;
  logic [63:0] top_cu_result_fault_addr_o;
  logic top_cu_task_ready_o;
  logic top_cu_evt_ready_o;
  logic top_cu_quiesce_ack_o;
  logic top_cu_abort_ack_o;
  logic top_i2s_ready_o;
  logic top_i2s_attached_o;

  logic [63:0] npu_awaddr, npu_araddr;
  logic [0:0] npu_awid, npu_arid;

  logic [7:0] npu_awlen, npu_arlen;
  logic [2:0] npu_awsize, npu_arsize;
  logic [1:0] npu_awburst, npu_arburst;
  logic npu_awvalid, npu_awready, npu_arvalid, npu_arready;
  logic [63:0] npu_wdata, npu_rdata;
  logic npu_rid, npu_bid;
  logic [7:0] npu_wstrb;
  logic npu_wlast, npu_wvalid, npu_wready, npu_rlast, npu_rvalid, npu_rready;
  logic [1:0] npu_bresp, npu_rresp;
  logic npu_bvalid, npu_bready;

  assign soc_i2s_ready_o = NPU_I2S_STREAM_ENABLE ? top_i2s_ready_o : 1'b0;
  assign i2s_attached_o = NPU_I2S_STREAM_ENABLE && top_i2s_attached_o;

  assign quiesce_ack_o = NPU_CU_ENABLE ? top_cu_quiesce_ack_o : '0;
  assign backend_idle_o = NPU_CU_ENABLE ? top_cu_idle_o : '0;
  assign backend_ready_o = NPU_CU_ENABLE ? top_cu_backend_ready_o : '0;
  assign backend_cap_o = NPU_CU_ENABLE ? top_cu_backend_cap_o : '0;
  assign model_generation_o = NPU_CU_ENABLE ? top_cu_model_generation_o : '0;
  assign task_ready_o = NPU_CU_ENABLE ? top_cu_task_ready_o : '0;
  assign abort_ack_o = NPU_CU_ENABLE ? top_cu_abort_ack_o : '0;
  assign soc_evt_ready_o = NPU_CU_ENABLE ? top_cu_evt_ready_o : '0;
  assign result_valid_o = NPU_CU_ENABLE ? top_cu_result_valid_o : '0;
  assign result_seq_o = NPU_CU_ENABLE ? top_cu_result_seq_o : '0;
  assign result_id_o = NPU_CU_ENABLE ? top_cu_result_id_o : '0;
  assign result_error_o = NPU_CU_ENABLE ? top_cu_result_error_o : '0;
  assign result_bytes_o = NPU_CU_ENABLE ? top_cu_result_bytes_o : '0;
  assign result_fault_addr_o = NPU_CU_ENABLE ? top_cu_result_fault_addr_o : '0;
  assign backend_audio_ready_o = PULP_QUIET_CONFIGURED && NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE && top_cu_backend_audio_ready_o;
  assign backend_audio_cap_o = (PULP_QUIET_CONFIGURED && NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE) ?
      (top_cu_backend_audio_cap_o & (32'h1 |
       (NPU_I2S_STREAM_ENABLE ? kws_soc_pkg::AUDIO_CAP_STREAM : 32'b0))) : '0;

  assign soc_ctrl.aw_addr = NPU_CU_ENABLE ? top_cu_awaddr_o : '0;
  assign soc_ctrl.aw_valid = NPU_CU_ENABLE ? top_cu_awvalid_o : '0;
  assign soc_ctrl.w_data = NPU_CU_ENABLE ? top_cu_wdata_o : '0;
  assign soc_ctrl.w_strb = NPU_CU_ENABLE ? top_cu_wstrb_o : '0;
  assign soc_ctrl.w_valid = NPU_CU_ENABLE ? top_cu_wvalid_o : '0;
  assign soc_ctrl.b_ready = NPU_CU_ENABLE ? top_cu_bready_o : '0;
  assign soc_ctrl.ar_addr = NPU_CU_ENABLE ? top_cu_araddr_o : '0;
  assign soc_ctrl.ar_valid = NPU_CU_ENABLE ? top_cu_arvalid_o : '0;
  assign soc_ctrl.r_ready = NPU_CU_ENABLE ? top_cu_rready_o : '0;
  assign soc_ctrl.aw_prot = '0;
  assign soc_ctrl.ar_prot = '0;

  assign data.aw_len = npu_awlen;
  assign data.aw_size = npu_awsize;
  assign data.aw_burst = npu_awburst;
  assign data.ar_len = npu_arlen;
  assign data.ar_size = npu_arsize;
  assign data.ar_burst = npu_arburst;
  soc_npu_dma_guard i_dma_guard (
    // Stop the backend immediately, then seal new DMA only after final writebacks drain.
    .clk_i(clk_i), .rst_ni(rst_ni),
    .quiesce_req_i(quiesce_req_i && (!NPU_CU_ENABLE || top_cu_idle_o)),
    .idle_o(dma_idle_o), .fault_o(dma_fault_o), .fault_addr_o(dma_fault_addr_o),
    .s_araddr_i(npu_araddr), .s_arlen_i(npu_arlen), .s_arsize_i(npu_arsize),
    .s_arburst_i(npu_arburst), .s_arvalid_i(npu_arvalid), .s_arready_o(npu_arready),
    .s_rdata_o(npu_rdata), .s_rid_o(npu_rid), .s_rresp_o(npu_rresp), .s_rlast_o(npu_rlast),
    .s_rvalid_o(npu_rvalid), .s_rready_i(npu_rready),
    .s_awaddr_i(npu_awaddr), .s_awlen_i(npu_awlen), .s_awsize_i(npu_awsize),
    .s_awburst_i(npu_awburst), .s_awvalid_i(npu_awvalid), .s_awready_o(npu_awready),
    .s_wdata_i(npu_wdata), .s_wstrb_i(npu_wstrb), .s_wlast_i(npu_wlast),
    .s_wvalid_i(npu_wvalid), .s_wready_o(npu_wready),
    .s_bresp_o(npu_bresp), .s_bid_o(npu_bid), .s_bvalid_o(npu_bvalid), .s_bready_i(npu_bready),
    .m_araddr_o(data.ar_addr), .m_arvalid_o(data.ar_valid), .m_arready_i(data.ar_ready),
    .m_rdata_i(data.r_data), .m_rid_i(data.r_id[0]), .m_rresp_i(data.r_resp), .m_rlast_i(data.r_last),
    .m_rvalid_i(data.r_valid), .m_rready_o(data.r_ready),
    .m_awaddr_o(data.aw_addr), .m_awvalid_o(data.aw_valid), .m_awready_i(data.aw_ready),
    .m_wdata_o(data.w_data), .m_wstrb_o(data.w_strb), .m_wlast_o(data.w_last),
    .m_wvalid_o(data.w_valid), .m_wready_i(data.w_ready),
    .m_bresp_i(data.b_resp), .m_bid_i(data.b_id[0]), .m_bvalid_i(data.b_valid), .m_bready_o(data.b_ready)
  );

// SOC_CHANGE END F032_B002 | annotated lines 97-198
  assign data.aw_id = {{(SOC_ID_W-1){1'b0}}, npu_awid};
  assign data.ar_id = {{(SOC_ID_W-1){1'b0}}, npu_arid};

  assign data.aw_region = '0;
  assign data.ar_region = '0;
  assign data.aw_user = '0;
  assign data.w_user = '0;
  assign data.ar_user = '0;
  assign data.aw_atop = '0;
  abi2_kws_axi_top #(.I2S_PER_ID(I2S_PER_ID),
    .PER_CLK_GATING_ENABLE(PER_CLK_GATING_ENABLE),
    .PER_ATTR_CONFIG_VALID(PER_ATTR_CONFIG_VALID),
    .PER_CG_MASK(PER_CG_MASK),.PER_RESOURCE_MASK(PER_RESOURCE_MASK),
    .UDMA_ACTIVE_SLOT_MASK(UDMA_ACTIVE_SLOT_MASK),.N_UDMA_PERIPHS(N_UDMA_PERIPHS),
`ifdef KWS_PULP_QUIET_ENABLE
    .QUIET_ON_SUM(-14'sd2200),.QUIET_OFF_SUM(-14'sd2240),
`endif
    .QUIET_ENABLE(PULP_QUIET_ENABLE)
  ) i_npu (
    .cu_per_clk_ready_i(per_clk_ready_i),
    .cu_per_sleep_ok_o(per_sleep_ok_o),
    .cu_per_wake_req_o(per_wake_req_o),
// SOC_CHANGE BEGIN F032_B003 | source lines 204-266 | annotated lines 212-274 | base insertion anchor after line 54
// SOC_CHANGE NOTE F032_B003 | Wire CU/I2S to the NPU top and qualify native DMA addresses before SoC narrowing.
    .cu_awvalid_o(top_cu_awvalid_o),
    .cu_awaddr_o(top_cu_awaddr_o),
    .cu_awready_i((NPU_CU_ENABLE) ? soc_ctrl.aw_ready : '0),
    .cu_wvalid_o(top_cu_wvalid_o),
    .cu_wdata_o(top_cu_wdata_o),
    .cu_wstrb_o(top_cu_wstrb_o),
    .cu_wready_i((NPU_CU_ENABLE) ? soc_ctrl.w_ready : '0),
    .cu_bvalid_i((NPU_CU_ENABLE) ? soc_ctrl.b_valid : '0),
    .cu_bresp_i((NPU_CU_ENABLE) ? soc_ctrl.b_resp : '0),
    .cu_bready_o(top_cu_bready_o),
    .cu_arvalid_o(top_cu_arvalid_o),
    .cu_araddr_o(top_cu_araddr_o),
    .cu_arready_i((NPU_CU_ENABLE) ? soc_ctrl.ar_ready : '0),
    .cu_rvalid_i((NPU_CU_ENABLE) ? soc_ctrl.r_valid : '0),
    .cu_rdata_i((NPU_CU_ENABLE) ? soc_ctrl.r_data : '0),
    .cu_rresp_i((NPU_CU_ENABLE) ? soc_ctrl.r_resp : '0),
    .cu_rready_o(top_cu_rready_o),
    .cu_idle_o(top_cu_idle_o),
    .cu_backend_ready_o(top_cu_backend_ready_o),
    .cu_backend_cap_o(top_cu_backend_cap_o),
    .cu_backend_audio_ready_o(top_cu_backend_audio_ready_o),
    .cu_backend_audio_cap_o(top_cu_backend_audio_cap_o),
    .cu_model_generation_o(top_cu_model_generation_o),
    .cu_result_valid_o(top_cu_result_valid_o),
    .cu_result_ready_i((NPU_CU_ENABLE) ? result_ready_i : '0),
    .cu_result_seq_o(top_cu_result_seq_o),
    .cu_result_id_o(top_cu_result_id_o),
    .cu_result_error_o(top_cu_result_error_o),
    .cu_result_bytes_o(top_cu_result_bytes_o),
    .cu_result_fault_addr_o(top_cu_result_fault_addr_o),
    .cu_task_active_i((NPU_CU_ENABLE) ? task_active_i : '0),
    .cu_task_valid_i((NPU_CU_ENABLE) ? task_valid_i : '0),
    .cu_task_ready_o(top_cu_task_ready_o),
    .cu_task_seq_i((NPU_CU_ENABLE) ? task_seq_i : '0),
    .cu_task_id_i((NPU_CU_ENABLE) ? task_id_i : '0),
    .cu_task_input_addr_i((NPU_CU_ENABLE) ? task_input_addr_i : '0),
    .cu_task_output_addr_i((NPU_CU_ENABLE) ? task_output_addr_i : '0),
    .cu_task_input_bytes_i((NPU_CU_ENABLE) ? task_input_bytes_i : '0),
    .cu_task_output_capacity_i((NPU_CU_ENABLE) ? task_output_capacity_i : '0),
    .cu_task_resource_mask_i((NPU_CU_ENABLE) ? task_resource_mask_i : '0),
    .cu_task_flags_i((NPU_CU_ENABLE) ? task_flags_i : '0),
    .cu_task_generation_i((NPU_CU_ENABLE) ? task_generation_i : '0),
    .cu_task_audio_valid_i((NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE) ? task_audio_valid_i : '0),
    .cu_task_audio_desc_addr_i((NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE) ? task_audio_desc_addr_i : '0),
    .cu_task_audio_desc_bytes_i((NPU_CU_ENABLE && NPU_AUDIO_TASK_ENABLE) ? task_audio_desc_bytes_i : '0),
    .cu_evt_valid_i((NPU_CU_ENABLE) ? soc_evt_valid_i : '0),
    .cu_evt_ready_o(top_cu_evt_ready_o),
    .cu_evt_id_i((NPU_CU_ENABLE) ? soc_evt_id_i : '0),
    .cu_quiesce_req_i((NPU_CU_ENABLE) ? quiesce_req_i : '0),
    .cu_reclaim_req_i((NPU_CU_ENABLE) ? reclaim_req_i : '0),
    .cu_quiesce_ack_o(top_cu_quiesce_ack_o),
    .cu_abort_req_i((NPU_CU_ENABLE) ? abort_req_i : '0),
    .cu_abort_ack_o(top_cu_abort_ack_o),
    .cu_soc_fault_i((NPU_CU_ENABLE) ? soc_fault_i : '0),
    .i2s_clk_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_clk_i : '0),
    .i2s_data_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_data_i : '0),
    .i2s_valid_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_valid_i : '0),
    .i2s_ready_o(top_i2s_ready_o),
    .i2s_channel_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_channel_i : '0),
    .i2s_seq_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_seq_i : '0),
    .i2s_active_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_active_i : '0),
    .i2s_fault_i(NPU_I2S_STREAM_ENABLE ? soc_i2s_fault_i : '0),
    .i2s_attached_o(top_i2s_attached_o),

// SOC_CHANGE END F032_B003 | annotated lines 212-274
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(1'b0),
    .s_axil_awaddr(ctrl.aw_addr[11:0]),
    .s_axil_awprot(ctrl.aw_prot),
    .s_axil_awvalid(ctrl.aw_valid),
    .s_axil_awready(ctrl.aw_ready),
    .s_axil_wdata(ctrl.w_data),
    .s_axil_wstrb(ctrl.w_strb),
    .s_axil_wvalid(ctrl.w_valid),
    .s_axil_wready(ctrl.w_ready),
    .s_axil_bresp(ctrl.b_resp),
    .s_axil_bvalid(ctrl.b_valid),
    .s_axil_bready(ctrl.b_ready),
    .s_axil_araddr(ctrl.ar_addr[11:0]),
    .s_axil_arprot(ctrl.ar_prot),
    .s_axil_arvalid(ctrl.ar_valid),
    .s_axil_arready(ctrl.ar_ready),
    .s_axil_rdata(ctrl.r_data),
    .s_axil_rresp(ctrl.r_resp),
    .s_axil_rvalid(ctrl.r_valid),
    .s_axil_rready(ctrl.r_ready),
    .irq_o(irq_o),
    .busy_o(busy_o),
    .phase_o(phase_o),
    .m_axi_arid(npu_arid),
    .m_axi_araddr(npu_araddr),
// SOC_CHANGE BEGIN F032_B004 | source lines 294-328 | annotated lines 305-339 | base lines 82-116
// SOC_CHANGE NOTE F032_B004 | Wire CU/I2S to the NPU top and qualify native DMA addresses before SoC narrowing.
    .m_axi_arlen(npu_arlen),
    .m_axi_arsize(npu_arsize),
    .m_axi_arburst(npu_arburst),
    .m_axi_arlock(data.ar_lock),
    .m_axi_arcache(data.ar_cache),
    .m_axi_arprot(data.ar_prot),
    .m_axi_arqos(data.ar_qos),
    .m_axi_arvalid(npu_arvalid),
    .m_axi_arready(npu_arready),
    .m_axi_rid(npu_rid),
    .m_axi_rdata(npu_rdata),
    .m_axi_rresp(npu_rresp),
    .m_axi_rlast(npu_rlast),
    .m_axi_rvalid(npu_rvalid),
    .m_axi_rready(npu_rready),
    .m_axi_awid(npu_awid),
    .m_axi_awaddr(npu_awaddr),
    .m_axi_awlen(npu_awlen),
    .m_axi_awsize(npu_awsize),
    .m_axi_awburst(npu_awburst),
    .m_axi_awlock(data.aw_lock),
    .m_axi_awcache(data.aw_cache),
    .m_axi_awprot(data.aw_prot),
    .m_axi_awqos(data.aw_qos),
    .m_axi_awvalid(npu_awvalid),
    .m_axi_awready(npu_awready),
    .m_axi_wdata(npu_wdata),
    .m_axi_wstrb(npu_wstrb),
    .m_axi_wlast(npu_wlast),
    .m_axi_wvalid(npu_wvalid),
    .m_axi_wready(npu_wready),
    .m_axi_bid(npu_bid),
    .m_axi_bresp(npu_bresp),
    .m_axi_bvalid(npu_bvalid),
    .m_axi_bready(npu_bready),
// SOC_CHANGE END F032_B004 | annotated lines 305-339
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
    .macro_err_code_i(macro_err_code_i)
  );
endmodule
