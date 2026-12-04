`timescale 1ns/1ps

// HDL Interface: KWS V3 CU Task Mailbox Sideband, Peripheral Control AXI-Lite Master,
// Event Sink, and PER Root Clock-Gate Handshake (clk_i domain).
interface kws_v3_cu_if (input logic clk_i);
  logic        rst_ni;
  logic        irq_o;
  logic        busy_o;
  logic [3:0]  phase_o;

  // PER root clock-gating handshake
  logic        per_clk_ready_i;
  logic        per_sleep_ok_o;
  logic        per_wake_req_o;

  // CU 32-bit AXI-Lite Master -> SoC Resource Manager & I2S CSRs
  logic [31:0] cu_awaddr_o;
  logic        cu_awvalid_o;
  logic        cu_awready_i;
  logic [31:0] cu_wdata_o;
  logic [3:0]  cu_wstrb_o;
  logic        cu_wvalid_o;
  logic        cu_wready_i;
  logic [1:0]  cu_bresp_i;
  logic        cu_bvalid_i;
  logic        cu_bready_o;
  logic [31:0] cu_araddr_o;
  logic        cu_arvalid_o;
  logic        cu_arready_i;
  logic [31:0] cu_rdata_i;
  logic [1:0]  cu_rresp_i;
  logic        cu_rvalid_i;
  logic        cu_rready_o;

  // CU Capability & Task Dispatch / Completion Sideband
  logic        cu_backend_ready_o;
  logic [2:0]  cu_backend_cap_o;
  logic        cu_backend_audio_ready_o;
  logic [31:0] cu_backend_audio_cap_o;
  logic [31:0] cu_model_generation_o;

  logic        cu_result_valid_o;
  logic        cu_result_ready_i;
  logic [31:0] cu_result_seq_o;
  logic [31:0] cu_result_id_o;
  logic [31:0] cu_result_error_o;
  logic [31:0] cu_result_bytes_o;
  logic [63:0] cu_result_fault_addr_o;

  logic        cu_task_active_i;
  logic        cu_task_valid_i;
  logic        cu_task_ready_o;
  logic [31:0] cu_task_seq_i;
  logic [31:0] cu_task_id_i;
  logic [63:0] cu_task_input_addr_i;
  logic [63:0] cu_task_output_addr_i;
  logic [31:0] cu_task_input_bytes_i;
  logic [31:0] cu_task_output_capacity_i;
  logic [31:0] cu_task_resource_mask_i;
  logic [31:0] cu_task_flags_i;
  logic [31:0] cu_task_generation_i;
  logic        cu_task_audio_valid_i;
  logic [63:0] cu_task_audio_desc_addr_i;
  logic [31:0] cu_task_audio_desc_bytes_i;

  logic        cu_evt_valid_i;
  logic [7:0]  cu_evt_id_i;
  logic        cu_evt_ready_o;

  logic        cu_quiesce_req_i;
  logic        cu_reclaim_req_i;
  logic        cu_quiesce_ack_o;
  logic        cu_abort_req_i;
  logic        cu_abort_ack_o;
  logic        cu_idle_o;
  logic        cu_soc_fault_i;

  // Sideband status exported from reactive I2S peripheral responder to I2S agent
  logic        sim_i2s_src_run;
  logic        sim_i2s_src_stop;
  logic [31:0] sim_i2s_src_seq;
  logic [63:0] sim_i2s_src_count;
  logic        sim_i2s_src_drained;

  clocking mon_cb @(posedge clk_i);
    default input #1step;
    input rst_ni, irq_o, busy_o, phase_o;
    input per_clk_ready_i, per_sleep_ok_o, per_wake_req_o;
    input cu_awaddr_o, cu_awvalid_o, cu_awready_i;
    input cu_wdata_o, cu_wstrb_o, cu_wvalid_o, cu_wready_i;
    input cu_bresp_i, cu_bvalid_i, cu_bready_o;
    input cu_araddr_o, cu_arvalid_o, cu_arready_i;
    input cu_rdata_i, cu_rresp_i, cu_rvalid_i, cu_rready_o;
    input cu_backend_ready_o, cu_backend_cap_o, cu_backend_audio_ready_o;
    input cu_backend_audio_cap_o, cu_model_generation_o;
    input cu_result_valid_o, cu_result_ready_i, cu_result_seq_o, cu_result_id_o;
    input cu_result_error_o, cu_result_bytes_o, cu_result_fault_addr_o;
    input cu_task_active_i, cu_task_valid_i, cu_task_ready_o;
    input cu_task_seq_i, cu_task_id_i, cu_task_resource_mask_i, cu_task_flags_i;
    input cu_task_generation_i, cu_task_audio_valid_i;
    input cu_task_audio_desc_addr_i, cu_task_audio_desc_bytes_i;
    input cu_evt_valid_i, cu_evt_id_i, cu_evt_ready_o;
    input cu_quiesce_req_i, cu_reclaim_req_i, cu_quiesce_ack_o;
    input cu_abort_req_i, cu_abort_ack_o, cu_idle_o, cu_soc_fault_i;
  endclocking
endinterface
