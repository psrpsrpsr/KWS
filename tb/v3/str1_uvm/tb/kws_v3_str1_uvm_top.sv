`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Production KWS V3 STR1-only UVM 1.2 Testbench Top
// Instantiates production rtl/kws/soc/abi2_kws_axi_top (N32/M4, 16B compact STR1 1.2).
module kws_v3_str1_uvm_top #(
  parameter bit QUIET_ENABLE = 1'b0,
  parameter logic signed [13:0] QUIET_ON_SUM  = -14'sd2200,
  parameter logic signed [13:0] QUIET_OFF_SUM = -14'sd2240
);
  import uvm_pkg::*;
  import kws_v3_str1_uvm_pkg::*;

  logic sys_clk = 1'b0;
  logic raw_i2s_clk = 1'b0;
  logic i2s_clk;
  always #5  sys_clk     = ~sys_clk;     // 100 MHz sim clock
  always #17 raw_i2s_clk = ~raw_i2s_clk; // Async I2S clock

  abi2_uvm_axil_if axil_vif (sys_clk);
  abi2_uvm_axi_if  axi_vif  (sys_clk);
  kws_v3_cu_if     cu_vif   (sys_clk);
  kws_v3_i2s_if    i2s_vif  (sys_clk, i2s_clk);
  kws_v3_macro_if  macro_vif(sys_clk);

  assign i2s_clk        = raw_i2s_clk && !i2s_vif.tb_gate_i2s_clk;
  assign axi_vif.rst_n  = axil_vif.rst_ni;
  assign cu_vif.rst_ni  = axil_vif.rst_ni;
  assign i2s_vif.rst_ni = axil_vif.rst_ni;
  assign macro_vif.rst_ni = axil_vif.rst_ni;

  abi2_kws_axi_top #(
    .I2S_PER_ID(3),
    .PER_CLK_GATING_ENABLE(1'b1),
    .PER_ATTR_CONFIG_VALID(1'b1),
    .PER_CG_MASK(32'h0000_00ff),
    .PER_RESOURCE_MASK(16'h00ff),
    .UDMA_ACTIVE_SLOT_MASK(32'h0000_00ff),
    .QUIET_ENABLE(QUIET_ENABLE),
    .QUIET_ON_SUM(QUIET_ON_SUM),
    .QUIET_OFF_SUM(QUIET_OFF_SUM)
  ) u_dut (
    .clk_i(sys_clk),
    .rst_ni(axil_vif.rst_ni),
    .flush_i(axil_vif.flush_i),

    .s_axil_awaddr(axil_vif.awaddr),
    .s_axil_awprot(axil_vif.awprot),
    .s_axil_awvalid(axil_vif.awvalid),
    .s_axil_awready(axil_vif.awready),
    .s_axil_wdata(axil_vif.wdata),
    .s_axil_wstrb(axil_vif.wstrb),
    .s_axil_wvalid(axil_vif.wvalid),
    .s_axil_wready(axil_vif.wready),
    .s_axil_bresp(axil_vif.bresp),
    .s_axil_bvalid(axil_vif.bvalid),
    .s_axil_bready(axil_vif.bready),
    .s_axil_araddr(axil_vif.araddr),
    .s_axil_arprot(axil_vif.arprot),
    .s_axil_arvalid(axil_vif.arvalid),
    .s_axil_arready(axil_vif.arready),
    .s_axil_rdata(axil_vif.rdata),
    .s_axil_rresp(axil_vif.rresp),
    .s_axil_rvalid(axil_vif.rvalid),
    .s_axil_rready(axil_vif.rready),

    .irq_o(cu_vif.irq_o),
    .busy_o(cu_vif.busy_o),
    .phase_o(cu_vif.phase_o),
    .cu_per_clk_ready_i(cu_vif.per_clk_ready_i),
    .cu_per_sleep_ok_o(cu_vif.per_sleep_ok_o),
    .cu_per_wake_req_o(cu_vif.per_wake_req_o),

    .m_axi_arid(axi_vif.arid),
    .m_axi_araddr(axi_vif.araddr),
    .m_axi_arlen(axi_vif.arlen),
    .m_axi_arsize(axi_vif.arsize),
    .m_axi_arburst(axi_vif.arburst),
    .m_axi_arlock(axi_vif.arlock),
    .m_axi_arcache(axi_vif.arcache),
    .m_axi_arprot(axi_vif.arprot),
    .m_axi_arqos(axi_vif.arqos),
    .m_axi_arvalid(axi_vif.arvalid),
    .m_axi_arready(axi_vif.arready),
    .m_axi_rid(axi_vif.rid),
    .m_axi_rdata(axi_vif.rdata),
    .m_axi_rresp(axi_vif.rresp),
    .m_axi_rlast(axi_vif.rlast),
    .m_axi_rvalid(axi_vif.rvalid),
    .m_axi_rready(axi_vif.rready),

    .m_axi_awid(axi_vif.awid),
    .m_axi_awaddr(axi_vif.awaddr),
    .m_axi_awlen(axi_vif.awlen),
    .m_axi_awsize(axi_vif.awsize),
    .m_axi_awburst(axi_vif.awburst),
    .m_axi_awlock(axi_vif.awlock),
    .m_axi_awcache(axi_vif.awcache),
    .m_axi_awprot(axi_vif.awprot),
    .m_axi_awqos(axi_vif.awqos),
    .m_axi_awvalid(axi_vif.awvalid),
    .m_axi_awready(axi_vif.awready),
    .m_axi_wdata(axi_vif.wdata),
    .m_axi_wstrb(axi_vif.wstrb),
    .m_axi_wlast(axi_vif.wlast),
    .m_axi_wvalid(axi_vif.wvalid),
    .m_axi_wready(axi_vif.wready),
    .m_axi_bid(axi_vif.bid),
    .m_axi_bresp(axi_vif.bresp),
    .m_axi_bvalid(axi_vif.bvalid),
    .m_axi_bready(axi_vif.bready),

    .trace_exec_write_valid_o(),
    .trace_descriptor_index_o(),
    .trace_buffer_o(),
    .trace_lane_valid_o(),
    .trace_addr_o(),
    .trace_data_o(),

    .macro_cim_en_o(macro_vif.cim_en_o),
    .macro_cim_row_addr_o(macro_vif.cim_row_addr_o),
    .macro_xin_o(macro_vif.xin_o),
    .macro_wsignd_cfg_o(macro_vif.wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_vif.reuse_count_cfg_o),
    .macro_compute_ready_i(macro_vif.compute_ready_i),
    .macro_acc_out_i(macro_vif.acc_out_i),
    .macro_acc_valid_i(macro_vif.acc_valid_i),
    .macro_global_rw_en_o(macro_vif.global_rw_en_o),
    .macro_global_rw_mode_o(macro_vif.global_rw_mode_o),
    .macro_global_row_addr_o(macro_vif.global_row_addr_o),
    .macro_global_wdata_o(macro_vif.global_wdata_o),
    .macro_global_bwen_o(macro_vif.global_bwen_o),
    .macro_global_ready_i(macro_vif.global_ready_i),
    .macro_global_done_i(macro_vif.global_done_i),
    .macro_err_valid_i(macro_vif.err_valid_i),
    .macro_err_code_i(macro_vif.err_code_i),

    .cu_awaddr_o(cu_vif.cu_awaddr_o),
    .cu_awvalid_o(cu_vif.cu_awvalid_o),
    .cu_awready_i(cu_vif.cu_awready_i),
    .cu_wdata_o(cu_vif.cu_wdata_o),
    .cu_wstrb_o(cu_vif.cu_wstrb_o),
    .cu_wvalid_o(cu_vif.cu_wvalid_o),
    .cu_wready_i(cu_vif.cu_wready_i),
    .cu_bresp_i(cu_vif.cu_bresp_i),
    .cu_bvalid_i(cu_vif.cu_bvalid_i),
    .cu_bready_o(cu_vif.cu_bready_o),
    .cu_araddr_o(cu_vif.cu_araddr_o),
    .cu_arvalid_o(cu_vif.cu_arvalid_o),
    .cu_arready_i(cu_vif.cu_arready_i),
    .cu_rdata_i(cu_vif.cu_rdata_i),
    .cu_rresp_i(cu_vif.cu_rresp_i),
    .cu_rvalid_i(cu_vif.cu_rvalid_i),
    .cu_rready_o(cu_vif.cu_rready_o),

    .cu_backend_ready_o(cu_vif.cu_backend_ready_o),
    .cu_backend_cap_o(cu_vif.cu_backend_cap_o),
    .cu_backend_audio_ready_o(cu_vif.cu_backend_audio_ready_o),
    .cu_backend_audio_cap_o(cu_vif.cu_backend_audio_cap_o),
    .cu_model_generation_o(cu_vif.cu_model_generation_o),

    .cu_result_valid_o(cu_vif.cu_result_valid_o),
    .cu_result_ready_i(cu_vif.cu_result_ready_i),
    .cu_result_seq_o(cu_vif.cu_result_seq_o),
    .cu_result_id_o(cu_vif.cu_result_id_o),
    .cu_result_error_o(cu_vif.cu_result_error_o),
    .cu_result_bytes_o(cu_vif.cu_result_bytes_o),
    .cu_result_fault_addr_o(cu_vif.cu_result_fault_addr_o),

    .cu_task_active_i(cu_vif.cu_task_active_i),
    .cu_task_valid_i(cu_vif.cu_task_valid_i),
    .cu_task_ready_o(cu_vif.cu_task_ready_o),
    .cu_task_seq_i(cu_vif.cu_task_seq_i),
    .cu_task_id_i(cu_vif.cu_task_id_i),
    .cu_task_input_addr_i(cu_vif.cu_task_input_addr_i),
    .cu_task_output_addr_i(cu_vif.cu_task_output_addr_i),
    .cu_task_input_bytes_i(cu_vif.cu_task_input_bytes_i),
    .cu_task_output_capacity_i(cu_vif.cu_task_output_capacity_i),
    .cu_task_resource_mask_i(cu_vif.cu_task_resource_mask_i),
    .cu_task_flags_i(cu_vif.cu_task_flags_i),
    .cu_task_generation_i(cu_vif.cu_task_generation_i),
    .cu_task_audio_valid_i(cu_vif.cu_task_audio_valid_i),
    .cu_task_audio_desc_addr_i(cu_vif.cu_task_audio_desc_addr_i),
    .cu_task_audio_desc_bytes_i(cu_vif.cu_task_audio_desc_bytes_i),

    .cu_evt_valid_i(cu_vif.cu_evt_valid_i),
    .cu_evt_id_i(cu_vif.cu_evt_id_i),
    .cu_evt_ready_o(cu_vif.cu_evt_ready_o),
    .cu_quiesce_req_i(cu_vif.cu_quiesce_req_i),
    .cu_reclaim_req_i(cu_vif.cu_reclaim_req_i),
    .cu_quiesce_ack_o(cu_vif.cu_quiesce_ack_o),
    .cu_abort_req_i(cu_vif.cu_abort_req_i),
    .cu_abort_ack_o(cu_vif.cu_abort_ack_o),
    .cu_idle_o(cu_vif.cu_idle_o),
    .cu_soc_fault_i(cu_vif.cu_soc_fault_i),

    .i2s_clk_i(i2s_clk),
    .i2s_data_i(i2s_vif.i2s_data_i),
    .i2s_channel_i(i2s_vif.i2s_channel_i),
    .i2s_seq_i(i2s_vif.i2s_seq_i),
    .i2s_valid_i(i2s_vif.i2s_valid_i),
    .i2s_ready_o(i2s_vif.i2s_ready_o),
    .i2s_active_i(i2s_vif.i2s_active_i),
    .i2s_fault_i(i2s_vif.i2s_fault_i),
    .i2s_attached_o(i2s_vif.i2s_attached_o)
  );

  abi2_cim_macro_model u_macro_model (
    .clk_i(sys_clk),
    .rst_ni(axil_vif.rst_ni),
    .cim_en_i(macro_vif.cim_en_o),
    .cim_row_addr_i(macro_vif.cim_row_addr_o),
    .xin_i(macro_vif.xin_o),
    .wsignd_cfg_i(macro_vif.wsignd_cfg_o),
    .reuse_count_cfg_i(macro_vif.reuse_count_cfg_o),
    .compute_ready_o(macro_vif.model_compute_ready),
    .acc_out_o(macro_vif.model_acc_out),
    .acc_valid_o(macro_vif.model_acc_valid),
    .global_rw_en_i(macro_vif.global_rw_en_o),
    .global_rw_mode_i(macro_vif.global_rw_mode_o),
    .global_row_addr_i(macro_vif.global_row_addr_o),
    .global_wdata_i(macro_vif.global_wdata_o),
    .global_bwen_i(macro_vif.global_bwen_o),
    .global_ready_o(macro_vif.model_global_ready),
    .global_done_o(macro_vif.model_global_done),
    .err_valid_o(macro_vif.model_err_valid),
    .err_code_o(macro_vif.model_err_code)
  );

  initial begin
    axil_vif.rst_ni  = 1'b0;
    axil_vif.flush_i = 1'b0;
    repeat (8) @(negedge sys_clk);
    axil_vif.rst_ni  = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual abi2_uvm_axil_if)::set(null, "uvm_test_top", "axil_vif",  axil_vif);
    uvm_config_db#(virtual abi2_uvm_axi_if)::set(null,  "uvm_test_top", "axi_vif",   axi_vif);
    uvm_config_db#(virtual kws_v3_cu_if)::set(null,     "uvm_test_top", "cu_vif",    cu_vif);
    uvm_config_db#(virtual kws_v3_i2s_if)::set(null,    "uvm_test_top", "i2s_vif",   i2s_vif);
    uvm_config_db#(virtual kws_v3_macro_if)::set(null,  "uvm_test_top", "macro_vif", macro_vif);
    run_test();
  end

  initial begin
    #2000000000;
    $fatal(1, "KWS_V3_UVM_TOP_WATCHDOG_TIMEOUT");
  end
endmodule
