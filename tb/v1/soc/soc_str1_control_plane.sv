`timescale 1ns/1ps
// Integration-test fabric: production mailbox, ownership, event and source guards.
// Only arbitration, the immediate APB transport and the clock register mirror are TB models.
module soc_str1_control_plane #(
  parameter int I2S_PER_ID = 3,
  parameter int RECLAIM_TIMEOUT_CYCLES = 1000000
) (
  input logic clk_i, rst_ni,
  AXI_LITE.Slave ctrl,
  input logic cpu_cfg_valid_i, cpu_cfg_write_i,
  input logic [31:0] cpu_cfg_addr_i, cpu_cfg_wdata_i,
  input logic [3:0] cpu_cfg_be_i,
  output logic cpu_cfg_ready_o, cpu_cfg_error_o,
  output logic [31:0] cpu_cfg_rdata_o,
  output logic i2s_cfg_valid_o, i2s_cfg_rwn_o,
  output logic [4:0] i2s_cfg_addr_o,
  output logic [31:0] i2s_cfg_wdata_o,
  output logic [3:0] i2s_cfg_be_o,
  input logic i2s_cfg_ready_i, i2s_cfg_error_i,
  input logic [31:0] i2s_cfg_rdata_i,
  input logic i2s_idle_i, i2s_fault_i, i2s_supported_i,
  input logic [159:0] raw_soc_events_i,
  output logic soc_evt_valid_o,
  output logic [7:0] soc_evt_id_o,
  input logic soc_evt_ready_i,
  input logic quiesce_req_i,
  output logic quiesce_req_o, reclaim_req_o, quiesce_ack_o,
  input logic backend_ready_i,
  input logic [2:0] backend_cap_i,
  input logic backend_audio_ready_i,
  input logic [31:0] backend_audio_cap_i, model_generation_i,
  input logic backend_idle_i, backend_quiesce_ack_i, backend_busy_i,
  input logic dma_idle_i, dma_fault_i,
  input logic [63:0] dma_fault_addr_i,
  output logic task_active_o, config_protect_o, task_irq_o,
  output logic task_valid_o,
  input logic task_ready_i,
  output logic [31:0] task_seq_o, task_id_o,
  output logic [63:0] task_input_addr_o, task_output_addr_o,
  output logic [31:0] task_input_bytes_o, task_output_capacity_o,
  output logic [31:0] task_resource_mask_o, task_flags_o, task_generation_o,
  output logic task_audio_valid_o,
  output logic [63:0] task_audio_desc_addr_o,
  output logic [31:0] task_audio_desc_bytes_o,
  output logic abort_req_o,
  input logic abort_ack_i, result_valid_i,
  output logic result_ready_o,
  input logic [31:0] result_seq_i, result_id_i, result_error_i, result_bytes_i,
  input logic [63:0] result_fault_addr_i,
  output logic [15:0] resource_grant_o, resource_managed_o, resource_stop_req_o,
  output logic [15:0] cpu_owned_o, npu_owned_o, reserved_o, freeze_o, fault_mask_o,
  output logic soc_fault_o,
  output logic control_idle_o, guard_idle_o
);
  localparam int N_I2C = I2S_PER_ID - 3;
  localparam logic [31:0] I2S_BASE = 32'h1a102080 + I2S_PER_ID * 128;
  localparam logic [15:0] PRESENT = 16'h0011;
  logic [15:0] supported;
  logic [31:0] available_audio_cap;
  logic [15:0] authorized, manager_stop, event_pending, periph_idle, periph_fault;
  logic [15:0] clock_ready, guard_busy;
  logic cpu_cmd_valid, cpu_cmd_ready, npu_cmd_valid, npu_cmd_ready, npu_cmd_op;
  logic [1:0] cpu_cmd_op;
  logic [15:0] cpu_cmd_mask, npu_cmd_mask;
  logic [31:0] cpu_seq, npu_seq;
  logic [3:0] cpu_result, npu_result;
  logic manager_irq, npu_stop_req, diagnostic_irq, mailbox_ack;
  logic [7:0] event_index, cpu_event_index, event_cmd_id;
  logic [2:0] event_cmd_op;
  logic [31:0] event_status, cpu_event_status;
  logic event_cmd_valid, event_cmd_error, event_overflow;
  logic [159:0] suppress_events;
  logic cg_set_valid, cg_clr_valid;
  logic [31:0] cg_set_mask, cg_clr_mask, clock_value;
  logic mb_valid, mb_write, mb_ready, mb_error;
  logic [7:0] mb_addr;
  logic [31:0] mb_wdata, mb_rdata;
  logic [3:0] mb_be;
  logic bridge_req, bridge_wen, bridge_gnt, bridge_rvalid, bridge_ropc;
  logic [31:0] bridge_addr, bridge_wdata, bridge_rdata;
  logic [3:0] bridge_be;
  logic control_fault;
  logic [31:0] control_fault_addr;
  logic [1:0] g_req, g_wen, g_gnt, g_rvalid, g_ropc, g_idle, g_fault;
  logic [31:0] g_addr[2], g_wdata[2], g_rdata[2], g_fault_addr[2];
  logic [3:0] g_be[2], g_reason[2];
  logic [15:0] g_busy[2];
  logic cpu_gnt, cpu_outstanding;
  logic endpoint_valid, endpoint_read, endpoint_ready, endpoint_error;
  logic endpoint_manager, endpoint_i2s, select_cpu;
  logic [31:0] endpoint_addr, endpoint_wdata, endpoint_rdata;
  logic [3:0] endpoint_be;
  logic [31:0] apb_rdata;
  logic apb_ready, apb_error;

  assign quiesce_req_o = quiesce_req_i || npu_stop_req;
  // Only a manager-owned reclaim performs the final owner transfer itself.
  assign reclaim_req_o = npu_stop_req;
  assign quiesce_ack_o = mailbox_ack && backend_quiesce_ack_i && control_idle_o &&
      dma_idle_i && backend_idle_i && (&g_idle) && npu_owned_o == 0 && freeze_o == 0;
  assign resource_grant_o = npu_owned_o;
  assign resource_managed_o = npu_owned_o | reserved_o | freeze_o | fault_mask_o;
  assign resource_stop_req_o = manager_stop | fault_mask_o;
  assign guard_idle_o = &g_idle;
  assign guard_busy = g_busy[0] | g_busy[1];
  assign periph_idle = {11'h7ff, i2s_idle_i, 4'hf};
  assign periph_fault = {11'b0, i2s_fault_i, 4'b0};
  assign supported = {11'b0, i2s_supported_i, 4'b0001};
  assign available_audio_cap = {30'b0,
      backend_audio_cap_i[1] && supported[4],
      backend_audio_cap_i[0] && supported[4] && supported[0]};
  assign clock_ready = {11'h7ff, clock_value[I2S_PER_ID], 4'hf};
  // A rejected CPU probe must not poison the NPU owner's task.
  assign soc_fault_o = g_fault[1] || control_fault || dma_fault_i || event_overflow ||
      (|((fault_mask_o | periph_fault) & task_resource_mask_o[15:0]));

  npu_soc_ctrl_bridge i_bridge (
    .clk_i, .rst_ni, .quiesce_i(quiesce_req_o && backend_idle_i),
    .s_awvalid_i(ctrl.aw_valid), .s_awaddr_i(ctrl.aw_addr), .s_awready_o(ctrl.aw_ready),
    .s_wvalid_i(ctrl.w_valid), .s_wdata_i(ctrl.w_data), .s_wstrb_i(ctrl.w_strb), .s_wready_o(ctrl.w_ready),
    .s_bvalid_o(ctrl.b_valid), .s_bresp_o(ctrl.b_resp), .s_bready_i(ctrl.b_ready),
    .s_arvalid_i(ctrl.ar_valid), .s_araddr_i(ctrl.ar_addr), .s_arready_o(ctrl.ar_ready),
    .s_rvalid_o(ctrl.r_valid), .s_rdata_o(ctrl.r_data), .s_rresp_o(ctrl.r_resp), .s_rready_i(ctrl.r_ready),
    .m_req_o(bridge_req), .m_add_o(bridge_addr), .m_wen_o(bridge_wen),
    .m_wdata_o(bridge_wdata), .m_be_o(bridge_be), .m_gnt_i(bridge_gnt),
    .m_r_valid_i(bridge_rvalid), .m_r_rdata_i(bridge_rdata), .m_r_opc_i(bridge_ropc),
    .idle_o(control_idle_o), .fault_o(control_fault), .fault_addr_o(control_fault_addr)
  );
  // CPU completion-ready protocol: hold valid and request fields until ready is high.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) cpu_outstanding <= 0;
    else begin
      if (cpu_cfg_valid_i && !cpu_outstanding && cpu_gnt) cpu_outstanding <= 1;
      if (cpu_cfg_ready_o) cpu_outstanding <= 0;
    end
  end
  soc_access_guard #(.SOURCE_ID(0), .PULP_N_I2C(N_I2C), .PULP_N_I2S(1)) i_cpu_guard (
    .clk_i, .rst_ni, .task_active_i(task_active_o),
    .s_req_i(cpu_cfg_valid_i && !cpu_outstanding), .s_add_i(cpu_cfg_addr_i),
    .s_wen_i(!cpu_cfg_write_i), .s_wdata_i(cpu_cfg_wdata_i), .s_be_i(cpu_cfg_be_i),
    .s_gnt_o(cpu_gnt), .s_r_valid_o(cpu_cfg_ready_o), .s_r_rdata_o(cpu_cfg_rdata_o), .s_r_opc_o(cpu_cfg_error_o),
    .m_req_o(g_req[0]), .m_add_o(g_addr[0]), .m_wen_o(g_wen[0]), .m_wdata_o(g_wdata[0]), .m_be_o(g_be[0]),
    .m_gnt_i(g_gnt[0]), .m_r_valid_i(g_rvalid[0]), .m_r_rdata_i(g_rdata[0]), .m_r_opc_i(g_ropc[0]),
    .cpu_owned_i(cpu_owned_o), .npu_owned_i(npu_owned_o), .reserved_i(reserved_o), .freeze_i(freeze_o | fault_mask_o),
    .supported_i(supported), .resource_busy_o(g_busy[0]), .idle_o(g_idle[0]),
    .fault_o(g_fault[0]), .fault_addr_o(g_fault_addr[0]), .fault_reason_o(g_reason[0])
  );
  soc_access_guard #(.SOURCE_ID(1), .PULP_N_I2C(N_I2C), .PULP_N_I2S(1)) i_npu_guard (
    .clk_i, .rst_ni, .task_active_i(task_active_o),
    .s_req_i(bridge_req), .s_add_i(bridge_addr), .s_wen_i(bridge_wen), .s_wdata_i(bridge_wdata), .s_be_i(bridge_be),
    .s_gnt_o(bridge_gnt), .s_r_valid_o(bridge_rvalid), .s_r_rdata_o(bridge_rdata), .s_r_opc_o(bridge_ropc),
    .m_req_o(g_req[1]), .m_add_o(g_addr[1]), .m_wen_o(g_wen[1]), .m_wdata_o(g_wdata[1]), .m_be_o(g_be[1]),
    .m_gnt_i(g_gnt[1]), .m_r_valid_i(g_rvalid[1]), .m_r_rdata_i(g_rdata[1]), .m_r_opc_i(g_ropc[1]),
    .cpu_owned_i(cpu_owned_o), .npu_owned_i(npu_owned_o), .reserved_i(reserved_o), .freeze_i(freeze_o | fault_mask_o),
    .supported_i(supported), .resource_busy_o(g_busy[1]), .idle_o(g_idle[1]),
    .fault_o(g_fault[1]), .fault_addr_o(g_fault_addr[1]), .fault_reason_o(g_reason[1])
  );

  assign select_cpu = g_req[0];
  assign endpoint_valid = |g_req;
  assign endpoint_addr = select_cpu ? g_addr[0] : g_addr[1];
  assign endpoint_wdata = select_cpu ? g_wdata[0] : g_wdata[1];
  assign endpoint_read = select_cpu ? g_wen[0] : g_wen[1];
  assign endpoint_be = select_cpu ? g_be[0] : g_be[1];
  assign endpoint_manager = endpoint_addr[31:12] == 20'h1a107;
  assign endpoint_i2s = endpoint_addr >= I2S_BASE && endpoint_addr < I2S_BASE + 128;
  assign endpoint_ready = endpoint_manager ? apb_ready : endpoint_i2s ? i2s_cfg_ready_i : 1'b1;
  assign endpoint_error = endpoint_manager ? apb_error : endpoint_i2s ? i2s_cfg_error_i : 1'b1;
  assign endpoint_rdata = endpoint_manager ? apb_rdata : endpoint_i2s ? i2s_cfg_rdata_i : 32'b0;
  assign g_gnt = {endpoint_valid && !select_cpu && endpoint_ready,
                  endpoint_valid && select_cpu && endpoint_ready};
  assign g_rvalid = g_gnt;
  assign g_ropc = {2{endpoint_error}};
  assign g_rdata[0] = endpoint_rdata;
  assign g_rdata[1] = endpoint_rdata;
  assign i2s_cfg_valid_o = endpoint_valid && endpoint_i2s;
  assign i2s_cfg_rwn_o = endpoint_read;
  assign i2s_cfg_addr_o = endpoint_addr[6:2];
  assign i2s_cfg_wdata_o = endpoint_wdata;
  assign i2s_cfg_be_o = endpoint_be;

  soc_resource_apb #(.PULP_N_I2C(N_I2C), .PULP_N_I2S(1)) i_resource_apb (
    .clk_i, .rst_ni,
    .psel_i(endpoint_valid && endpoint_manager), .penable_i(endpoint_valid && endpoint_manager),
    .pwrite_i(!endpoint_read), .paddr_i(endpoint_addr[11:0]), .pwdata_i(endpoint_wdata), .pstrb_i(endpoint_be),
    .prdata_o(apb_rdata), .pready_o(apb_ready), .pslverr_o(apb_error),
    .cpu_cmd_valid_o(cpu_cmd_valid), .cpu_cmd_ready_i(cpu_cmd_ready), .cpu_cmd_op_o(cpu_cmd_op), .cpu_cmd_mask_o(cpu_cmd_mask),
    .npu_cmd_valid_o(npu_cmd_valid), .npu_cmd_ready_i(npu_cmd_ready), .npu_reclaim_i(npu_stop_req),
    .npu_cmd_op_o(npu_cmd_op), .npu_cmd_mask_o(npu_cmd_mask),
    .cpu_seq_i(cpu_seq), .cpu_result_i(cpu_result), .npu_seq_i(npu_seq), .npu_result_i(npu_result),
    .present_i(PRESENT), .supported_i(supported), .authorized_i(authorized), .cpu_owned_i(cpu_owned_o),
    .npu_owned_i(npu_owned_o), .reserved_i(reserved_o), .freeze_i(freeze_o | fault_mask_o),
    .periph_idle_i(periph_idle), .guard_busy_i(guard_busy), .event_pending_i(event_pending), .fault_mask_i(fault_mask_o),
    .fault_i(soc_fault_o), .fault_addr_i(dma_fault_i ? dma_fault_addr_i[31:0] : g_fault[1] ? g_fault_addr[1] : control_fault_addr),
    .fault_source_i(dma_fault_i ? 4'd6 : 4'd5), .fault_reason_i(g_fault[1] ? g_reason[1] : 4'd10), .fault_irq_o(diagnostic_irq),
    .event_index_o(event_index), .cpu_event_index_o(cpu_event_index), .event_status_i(event_status), .cpu_event_status_i(cpu_event_status),
    .event_cmd_valid_o(event_cmd_valid), .event_cmd_id_o(event_cmd_id), .event_cmd_op_o(event_cmd_op), .event_cmd_error_i(event_cmd_error),
    .cg_set_valid_o(cg_set_valid), .cg_clr_valid_o(cg_clr_valid), .cg_set_mask_o(cg_set_mask), .cg_clr_mask_o(cg_clr_mask),
    .cg_value_i(clock_value), .cg_ack_i(clock_value), .cfg_valid_o(mb_valid), .cfg_write_o(mb_write), .cfg_addr_o(mb_addr),
    .cfg_wdata_o(mb_wdata), .cfg_wstrb_o(mb_be), .cfg_ready_i(mb_ready), .cfg_rdata_i(mb_rdata), .cfg_error_i(mb_error)
  );
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) clock_value <= 32'hffffffff;
    else clock_value <= (clock_value | (cg_set_valid ? cg_set_mask : 32'b0)) &
                         ~(cg_clr_valid ? cg_clr_mask : 32'b0);
  end

  soc_resource_mgr #(.TIMEOUT_CYCLES(RECLAIM_TIMEOUT_CYCLES)) i_resource_mgr (
    .clk_i, .rst_ni, .present_i(PRESENT), .supported_i(supported), .periph_idle_i(periph_idle), .periph_fault_i(periph_fault),
    .clock_ready_i(clock_ready), .guard_busy_i(guard_busy), .event_pending_i(event_pending), .task_active_i(task_active_o),
    .task_stop_ack_i(backend_quiesce_ack_i && control_idle_o && dma_idle_i && backend_idle_i && g_idle[1] && !backend_busy_i),
    .cpu_cmd_valid_i(cpu_cmd_valid), .cpu_cmd_ready_o(cpu_cmd_ready), .cpu_cmd_op_i(cpu_cmd_op), .cpu_cmd_mask_i(cpu_cmd_mask),
    .npu_cmd_valid_i(npu_cmd_valid), .npu_cmd_ready_o(npu_cmd_ready), .npu_cmd_op_i(npu_cmd_op), .npu_cmd_mask_i(npu_cmd_mask),
    .cpu_seq_o(cpu_seq), .cpu_result_o(cpu_result), .npu_seq_o(npu_seq), .npu_result_o(npu_result), .authorized_o(authorized),
    .cpu_owned_o(cpu_owned_o), .npu_owned_o(npu_owned_o), .reserved_o(reserved_o), .freeze_o(freeze_o),
    .stop_req_o(manager_stop), .fault_mask_o(fault_mask_o), .npu_stop_req_o(npu_stop_req), .fault_irq_o(manager_irq)
  );
  npu_event_collector #(.PULP_N_I2C(N_I2C), .PULP_N_I2S(1),
      .EVENT_SUPPORTED(160'hf | (160'h3 << (I2S_PER_ID*4))), .EVENT_LEVEL(160'h0)) i_event_collector (
    .clk_i, .rst_ni, .raw_events_i(raw_soc_events_i), .npu_owned_i(npu_owned_o), .reserved_i(reserved_o), .freeze_i(freeze_o),
    .source_idle_i(periph_idle), .event_valid_o(soc_evt_valid_o), .event_id_o(soc_evt_id_o), .event_ready_i(soc_evt_ready_i),
    .resource_pending_o(event_pending), .suppress_events_o(suppress_events), .overflow_o(event_overflow), .command_error_o(event_cmd_error),
    .event_index_i(event_index), .cpu_event_index_i(cpu_event_index), .event_status_o(event_status), .cpu_event_status_o(cpu_event_status),
    .event_cmd_valid_i(event_cmd_valid), .event_cmd_id_i(event_cmd_id), .event_cmd_op_i(event_cmd_op)
  );
  soc_task_mailbox #(.NPU_AUDIO_TASK_ENABLE(1'b1)) i_mailbox (
    .clk_i, .rst_ni, .cfg_valid_i(mb_valid), .cfg_write_i(mb_write), .cfg_addr_i(mb_addr), .cfg_wdata_i(mb_wdata), .cfg_be_i(mb_be),
    .cfg_ready_o(mb_ready), .cfg_rdata_o(mb_rdata), .cfg_error_o(mb_error), .backend_ready_i, .backend_cap_i,
    .backend_audio_ready_i(backend_audio_ready_i && (|available_audio_cap[1:0])),
    .backend_audio_cap_i(available_audio_cap), .supported_resources_i(supported), .offered_resources_i(reserved_o), .model_generation_i,
    .drain_done_i(control_idle_o && dma_idle_i && backend_idle_i && !backend_busy_i && g_idle[1] &&
                  ((event_pending & task_resource_mask_o[15:0]) == 0)),
    .resources_released_i(((npu_owned_o & task_resource_mask_o[15:0]) == 0) && ((freeze_o & task_resource_mask_o[15:0]) == 0)),
    .external_fault_i(soc_fault_o), .external_fault_addr_i(dma_fault_i ? dma_fault_addr_i : {32'b0, g_fault[1] ? g_fault_addr[1] : control_fault_addr}),
    .quiesce_req_i(quiesce_req_o), .quiesce_ack_o(mailbox_ack), .task_active_o, .config_protect_o, .irq_o(task_irq_o),
    .task_valid_o, .task_ready_i, .task_seq_o, .task_id_o, .task_input_addr_o, .task_output_addr_o,
    .task_input_bytes_o, .task_output_capacity_o, .task_resource_mask_o, .task_flags_o, .task_generation_o,
    .task_audio_valid_o, .task_audio_desc_addr_o, .task_audio_desc_bytes_o, .abort_req_o, .abort_ack_i,
    .result_valid_i, .result_ready_o, .result_seq_i, .result_id_i, .result_error_i, .result_bytes_i, .result_fault_addr_i
  );
endmodule
