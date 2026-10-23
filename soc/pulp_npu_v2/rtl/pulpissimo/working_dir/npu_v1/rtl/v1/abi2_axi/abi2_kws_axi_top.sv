`timescale 1ns/1ps

// ABI2 KWS-NPU SoC wrapper.
//
// The control path is a 12-bit/32-bit AXI4-Lite slave.  The payload path is
// SOC_CHANGE BEGIN F031_B001 | source lines 6-15 | annotated lines 8-17 | base lines 6-13
// SOC_CHANGE NOTE F031_B001 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
// a fixed 64-bit AXI4 master (ID width one, ID zero).  The original blocks
// share one clock and recovery domain.  flush_i is therefore allowed to cancel the
// protocol adapters as well as the bus-neutral ABI2 core.
module abi2_kws_axi_top (
  // v1：公共时钟与恢复控制。原核、CSR和DMA使用clk_i/rst_ni；flush_i用于协调恢复。
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  // v1 / SoC→NPU控制：AXI-Lite从口写通道，接收原NPU寄存器配置并返回写响应。
// SOC_CHANGE END F031_B001 | annotated lines 8-17
  input  logic [11:0]                               s_axil_awaddr,
  input  logic [2:0]                                s_axil_awprot,
  input  logic                                      s_axil_awvalid,
  output logic                                      s_axil_awready,
  input  logic [31:0]                               s_axil_wdata,
  input  logic [3:0]                                s_axil_wstrb,
  input  logic                                      s_axil_wvalid,
  output logic                                      s_axil_wready,
  output logic [1:0]                                s_axil_bresp,
  output logic                                      s_axil_bvalid,
  input  logic                                      s_axil_bready,

// SOC_CHANGE BEGIN F031_B002 | source lines 28-28 | annotated lines 33-33 | base insertion anchor after line 25
// SOC_CHANGE NOTE F031_B002 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
  // v1 / SoC→NPU控制：AXI-Lite从口读通道，返回原NPU配置、状态和错误信息。
// SOC_CHANGE END F031_B002 | annotated lines 33-33
  input  logic [11:0]                               s_axil_araddr,
  input  logic [2:0]                                s_axil_arprot,
  input  logic                                      s_axil_arvalid,
  output logic                                      s_axil_arready,
  output logic [31:0]                               s_axil_rdata,
  output logic [1:0]                                s_axil_rresp,
  output logic                                      s_axil_rvalid,
  input  logic                                      s_axil_rready,

// SOC_CHANGE BEGIN F031_B003 | source lines 38-43 | annotated lines 46-51 | base lines 35-38
// SOC_CHANGE NOTE F031_B003 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
  // v1 / NPU→SoC状态：原核中断、忙状态和阶段；busy_o不等于新增后端已排空。
  output logic                                      irq_o,
  output logic                                      busy_o,
  output logic [3:0]                                phase_o,

  // v1 / DMA数据：AXI4主口读通道，从SoC存储器取得模型或计算数据。
// SOC_CHANGE END F031_B003 | annotated lines 46-51
  output logic [0:0]                                m_axi_arid,
  output logic [63:0]                               m_axi_araddr,
  output logic [7:0]                                m_axi_arlen,
  output logic [2:0]                                m_axi_arsize,
  output logic [1:0]                                m_axi_arburst,
  output logic                                      m_axi_arlock,
  output logic [3:0]                                m_axi_arcache,
  output logic [2:0]                                m_axi_arprot,
  output logic [3:0]                                m_axi_arqos,
  output logic                                      m_axi_arvalid,
  input  logic                                      m_axi_arready,
  input  logic [0:0]                                m_axi_rid,
  input  logic [63:0]                               m_axi_rdata,
  input  logic [1:0]                                m_axi_rresp,
  input  logic                                      m_axi_rlast,
  input  logic                                      m_axi_rvalid,
  output logic                                      m_axi_rready,

// SOC_CHANGE BEGIN F031_B004 | source lines 62-62 | annotated lines 73-73 | base insertion anchor after line 56
// SOC_CHANGE NOTE F031_B004 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
  // v1 / DMA数据：AXI4主口写通道，向SoC存储器写回结果并接收写响应。
// SOC_CHANGE END F031_B004 | annotated lines 73-73
  output logic [0:0]                                m_axi_awid,
  output logic [63:0]                               m_axi_awaddr,
  output logic [7:0]                                m_axi_awlen,
  output logic [2:0]                                m_axi_awsize,
  output logic [1:0]                                m_axi_awburst,
  output logic                                      m_axi_awlock,
  output logic [3:0]                                m_axi_awcache,
  output logic [2:0]                                m_axi_awprot,
  output logic [3:0]                                m_axi_awqos,
  output logic                                      m_axi_awvalid,
  input  logic                                      m_axi_awready,
  output logic [63:0]                               m_axi_wdata,
  output logic [7:0]                                m_axi_wstrb,
  output logic                                      m_axi_wlast,
  output logic                                      m_axi_wvalid,
  input  logic                                      m_axi_wready,
  input  logic [0:0]                                m_axi_bid,
  input  logic [1:0]                                m_axi_bresp,
  input  logic                                      m_axi_bvalid,
  output logic                                      m_axi_bready,

// SOC_CHANGE BEGIN F031_B005 | source lines 84-84 | annotated lines 98-98 | base lines 78-78
// SOC_CHANGE NOTE F031_B005 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
  // v1 / 执行观测：已接受的写入位置与数据，用于确定性验证和调试。
// SOC_CHANGE END F031_B005 | annotated lines 98-98
  output logic                                      trace_exec_write_valid_o,
  output abi2_runtime_pkg::abi2_desc_index_t        trace_descriptor_index_o,
  output kws_npu_abi2_pkg::abi2_buffer_e            trace_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     trace_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     trace_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     trace_data_o,

// SOC_CHANGE BEGIN F031_B006 | source lines 95-95 | annotated lines 112-112 | base lines 89-89
// SOC_CHANGE NOTE F031_B006 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.
  // v1 / Macro-CIM：N64/M8/R18/ACC24物理计算边界，发送计算输入并接收累加结果。
// SOC_CHANGE END F031_B006 | annotated lines 112-112
  output logic                                      macro_cim_en_o,
  output logic [4:0]                                macro_cim_row_addr_o,
  output logic [511:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [191:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
// SOC_CHANGE BEGIN F031_B007 | source lines 104-105 | annotated lines 124-125 | base insertion anchor after line 97
// SOC_CHANGE NOTE F031_B007 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.

  // v1 / Macro-CIM：全局读写请求及完成确认，用于原有宏访问流程。
// SOC_CHANGE END F031_B007 | annotated lines 124-125
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [9:0]                                macro_global_row_addr_o,
  output logic [127:0]                              macro_global_wdata_o,
  output logic [15:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,
// SOC_CHANGE BEGIN F031_B008 | source lines 113-234 | annotated lines 136-257 | base lines 105-107
// SOC_CHANGE NOTE F031_B008 | Add fixed CU and I2S ports with safe inactive outputs; preserve the existing compute/CSR/DMA core.

  // v1 / Macro-CIM：宏侧错误有效与错误码，供原核处理异常。
  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i,

  // v2新增接口：以下CU旁带均在clk_i域；I2S数据域另行标注。
  // 当前仅提供接口，CU执行器和CDC FIFO尚未实现，新增输出保持安全值0。

  // v2 / NPU→SoC控制：CU AXI-Lite主口写通道（clk_i域）。AW/W独立握手，B返回写结果。
  output logic [31:0]                               cu_awaddr_o,
  output logic                                      cu_awvalid_o,
  input  logic                                      cu_awready_i,
  output logic [31:0]                               cu_wdata_o,
  output logic [3:0]                                cu_wstrb_o,
  output logic                                      cu_wvalid_o,
  input  logic                                      cu_wready_i,
  input  logic [1:0]                                cu_bresp_i,
  input  logic                                      cu_bvalid_i,
  output logic                                      cu_bready_o,

  // v2 / NPU→SoC控制：CU AXI-Lite主口读通道。经SoC控制桥访问寄存器，R返回数据/状态。
  output logic [31:0]                               cu_araddr_o,
  output logic                                      cu_arvalid_o,
  input  logic                                      cu_arready_i,
  input  logic [31:0]                               cu_rdata_i,
  input  logic [1:0]                                cu_rresp_i,
  input  logic                                      cu_rvalid_i,
  output logic                                      cu_rready_o,

  // v2 / 后端能力：向SoC任务邮箱声明就绪、普通/音频能力和模型版本；backend不是独立总线。
  output logic                                      cu_backend_ready_o,
  output logic [2:0]                                cu_backend_cap_o,
  output logic                                      cu_backend_audio_ready_o,
  output logic [31:0]                               cu_backend_audio_cap_o,
  output logic [31:0]                               cu_model_generation_o,

  // v2 / 结果返回：向SoC邮箱提交任务结果记录；valid/ready握手不代表资源已释放或最终IRQ已发布。
  output logic                                      cu_result_valid_o,
  input  logic                                      cu_result_ready_i,
  output logic [31:0]                               cu_result_seq_o,
  output logic [31:0]                               cu_result_id_o,
  output logic [31:0]                               cu_result_error_o,
  output logic [31:0]                               cu_result_bytes_o,
  output logic [63:0]                               cu_result_fault_addr_o,

  // v2 / SoC→NPU任务分发：邮箱保存CPU任务快照后送至CU，valid/ready握手接收；active覆盖任务生命周期。
  input  logic                                      cu_task_active_i,
  input  logic                                      cu_task_valid_i,
  output logic                                      cu_task_ready_o,
  input  logic [31:0]                               cu_task_seq_i,
  input  logic [31:0]                               cu_task_id_i,
  input  logic [63:0]                               cu_task_input_addr_i,
  input  logic [63:0]                               cu_task_output_addr_i,
  input  logic [31:0]                               cu_task_input_bytes_i,
  input  logic [31:0]                               cu_task_output_capacity_i,
  input  logic [31:0]                               cu_task_resource_mask_i,
  input  logic [31:0]                               cu_task_flags_i,
  input  logic [31:0]                               cu_task_generation_i,

  // v2 / 音频任务扩展：与任务快照一起传送描述符地址和长度，不直接传送PCM或描述符内容。
  input  logic                                      cu_task_audio_valid_i,
  input  logic [63:0]                               cu_task_audio_desc_addr_i,
  input  logic [31:0]                               cu_task_audio_desc_bytes_i,

  // v2 / 外设事件：SoC的CU事件收集器发送事件编号，CU以valid/ready握手确认消费。
  input  logic                                      cu_evt_valid_i,
  input  logic [7:0]                                cu_evt_id_i,
  output logic                                      cu_evt_ready_o,

  // v2 / 停止与故障：quiesce请求停止并排空，abort中止任务；idle/ack须由真实后端确认。
  // cu_idle_o需覆盖后端工作，不可仅由原busy_o反相产生；cu_soc_fault_i通知SoC任务相关故障。
  input  logic                                      cu_quiesce_req_i,
  output logic                                      cu_quiesce_ack_o,
  input  logic                                      cu_abort_req_i,
  output logic                                      cu_abort_ack_o,
  output logic                                      cu_idle_o,
  input  logic                                      cu_soc_fault_i,

  // v2 / I2S数据：PCM、channel、seq及valid/ready属于i2s_clk_i源时钟域。
  // 每次握手原子接收65位{seq, channel, data}；跨域FIFO由NPU内部提供，adapter不新增FIFO。
  input  logic                                      i2s_clk_i,
  input  logic [31:0]                               i2s_data_i,
  input  logic                                      i2s_channel_i,
  input  logic [31:0]                               i2s_seq_i,
  input  logic                                      i2s_valid_i,
  output logic                                      i2s_ready_o,

  // v2 / I2S状态：active/fault及attached属于clk_i系统域；attached声明接收端实际接入，不替代逐字ready。
  input  logic                                      i2s_active_i,
  input  logic                                      i2s_fault_i,
  output logic                                      i2s_attached_o
);
  // Reserved backend outputs fail closed until the CU and audio FIFO are integrated.
  // No task, event, or PCM word is accepted by this interface-only implementation.
  assign cu_awvalid_o = '0;
  assign cu_awaddr_o = '0;
  assign cu_wvalid_o = '0;
  assign cu_wdata_o = '0;
  assign cu_wstrb_o = '0;
  assign cu_bready_o = '0;
  assign cu_arvalid_o = '0;
  assign cu_araddr_o = '0;
  assign cu_rready_o = '0;
  assign cu_idle_o = '0;
  assign cu_backend_ready_o = '0;
  assign cu_backend_cap_o = '0;
  assign cu_backend_audio_ready_o = '0;
  assign cu_backend_audio_cap_o = '0;
  assign cu_model_generation_o = '0;
  assign cu_result_valid_o = '0;
  assign cu_result_seq_o = '0;
  assign cu_result_id_o = '0;
  assign cu_result_error_o = '0;
  assign cu_result_bytes_o = '0;
  assign cu_result_fault_addr_o = '0;
  assign cu_task_ready_o = '0;
  assign cu_evt_ready_o = '0;
  assign cu_quiesce_ack_o = '0;
  assign cu_abort_ack_o = '0;
  assign i2s_ready_o = '0;
  assign i2s_attached_o = '0;

// SOC_CHANGE END F031_B008 | annotated lines 136-257
  import abi2_runtime_pkg::*;

  logic cfg_req_valid;
  logic cfg_req_ready;
  logic cfg_req_write;
  logic [11:0] cfg_req_addr;
  logic [31:0] cfg_req_wdata;
  logic [3:0] cfg_req_wstrb;
  logic cfg_rsp_valid;
  logic cfg_rsp_ready;
  logic [31:0] cfg_rsp_rdata;
  logic cfg_rsp_error;

  logic desc_cfg_req_valid;
  logic desc_cfg_req_ready;
  logic desc_cfg_req_write;
  abi2_desc_index_t desc_cfg_index;
  logic [1:0] desc_cfg_word_index;
  logic [31:0] desc_cfg_wdata;
  logic [3:0] desc_cfg_wstrb;
  logic desc_cfg_rsp_valid;
  logic desc_cfg_rsp_ready;
  logic [31:0] desc_cfg_rsp_rdata;
  logic desc_cfg_rsp_error;
  logic desc_staging_clear_valid;
  logic desc_staging_clear_ready;
  logic desc_commit_valid;
  logic desc_commit_ready;
  abi2_desc_index_t desc_commit_count;
  logic [31:0] desc_commit_program_id;
  logic [31:0] desc_commit_model_id;
  logic [7:0] desc_commit_profile;
  logic desc_commit_rsp_valid;
  logic desc_commit_rsp_ready;
  logic desc_commit_rsp_error;
  logic [3:0] desc_commit_rsp_detail;

  logic model_image_valid;
  logic [31:0] model_id;
  logic [7:0] model_numeric_profile;
  logic [11:0] model_parameter_used_records;
  logic [12:0] model_lut_used_bytes;
  logic weight_load_valid;
  logic weight_load_ready;
  logic [1:0] weight_load_bank;
  logic [8:0] weight_load_row;
  logic [31:0] weight_load_data;
  logic [3:0] weight_load_strb;
  logic weight_load_commit;
  logic parameter_load_valid;
  logic parameter_load_ready;
  logic [1:0] parameter_load_bank;
  logic [8:0] parameter_load_row;
  logic [127:0] parameter_load_data;
  logic parameter_load_commit;
  logic lut_load_valid;
  logic lut_load_ready;
  logic [11:0] lut_load_addr;
  logic [7:0] lut_load_data;
  logic lut_load_commit;
  logic lut_load_bounds_error;

  logic csr_job_start_valid;
  logic atomic_start_ready;
  abi2_job_id_t csr_job_id;
  logic [63:0] csr_input_addr;
  logic [63:0] csr_output_addr;
  logic csr_soft_abort;

  logic core_start_ready;
  logic core_busy;
  logic [3:0] core_phase;
  logic core_irq;
  logic dma_job_ready;
  logic dma_busy;
  logic dma_axi_outstanding;
  logic dma_transport_abort;

  logic dma_input_valid;
  logic core_input_ready;
  logic [63:0] dma_input_data;
  logic [7:0] dma_input_keep;
  logic dma_input_last;
  logic core_output_valid;
  logic dma_output_ready;
  logic [63:0] core_output_data;
  logic [7:0] core_output_keep;
  logic core_output_last;

  logic core_completion_valid;
  logic core_completion_ready;
  logic core_completion_success;
  abi2_job_id_t core_completion_job_id;
  abi2_runtime_error_t core_completion_error;
  logic core_completion_final_role;
  abi2_desc_index_t core_completion_retired;
  abi2_desc_index_t core_completion_cim;
  abi2_desc_index_t core_completion_nfu;
  abi2_desc_index_t core_completion_barriers;
  abi2_desc_index_t core_completion_swaps;

  logic dma_result_valid;
  logic dma_result_ready;
  abi2_runtime_error_t dma_result_error;
  logic [63:0] dma_result_error_address;
  logic debug_trace_enable;
  logic core_trace_exec_write_valid;

  assign atomic_start_ready = core_start_ready && dma_job_ready;
  assign busy_o = core_busy || dma_busy;
  assign phase_o = core_phase;
  assign trace_exec_write_valid_o = debug_trace_enable &&
                                    core_trace_exec_write_valid;

  abi2_axil_adapter #(
    .ADDR_W(12)
  ) u_axil_adapter (
    .clk_i,
    .rst_ni,
    .flush_i,
    .s_axil_awaddr,
    .s_axil_awprot,
    .s_axil_awvalid,
    .s_axil_awready,
    .s_axil_wdata,
    .s_axil_wstrb,
    .s_axil_wvalid,
    .s_axil_wready,
    .s_axil_bresp,
    .s_axil_bvalid,
    .s_axil_bready,
    .s_axil_araddr,
    .s_axil_arprot,
    .s_axil_arvalid,
    .s_axil_arready,
    .s_axil_rdata,
    .s_axil_rresp,
    .s_axil_rvalid,
    .s_axil_rready,
    .cfg_req_valid_o(cfg_req_valid),
    .cfg_req_ready_i(cfg_req_ready),
    .cfg_req_write_o(cfg_req_write),
    .cfg_req_addr_o(cfg_req_addr),
    .cfg_req_wdata_o(cfg_req_wdata),
    .cfg_req_wstrb_o(cfg_req_wstrb),
    .cfg_rsp_valid_i(cfg_rsp_valid),
    .cfg_rsp_ready_o(cfg_rsp_ready),
    .cfg_rsp_rdata_i(cfg_rsp_rdata),
    .cfg_rsp_error_i(cfg_rsp_error)
  );

  abi2_kws_csr u_csr (
    .clk_i,
    .rst_ni,
    .flush_i,
    .cfg_req_valid_i(cfg_req_valid),
    .cfg_req_ready_o(cfg_req_ready),
    .cfg_req_write_i(cfg_req_write),
    .cfg_req_addr_i(cfg_req_addr),
    .cfg_req_wdata_i(cfg_req_wdata),
    .cfg_req_wstrb_i(cfg_req_wstrb),
    .cfg_rsp_valid_o(cfg_rsp_valid),
    .cfg_rsp_ready_i(cfg_rsp_ready),
    .cfg_rsp_rdata_o(cfg_rsp_rdata),
    .cfg_rsp_error_o(cfg_rsp_error),
    .desc_cfg_req_valid_o(desc_cfg_req_valid),
    .desc_cfg_req_ready_i(desc_cfg_req_ready),
    .desc_cfg_req_write_o(desc_cfg_req_write),
    .desc_cfg_index_o(desc_cfg_index),
    .desc_cfg_word_index_o(desc_cfg_word_index),
    .desc_cfg_wdata_o(desc_cfg_wdata),
    .desc_cfg_wstrb_o(desc_cfg_wstrb),
    .desc_cfg_rsp_valid_i(desc_cfg_rsp_valid),
    .desc_cfg_rsp_ready_o(desc_cfg_rsp_ready),
    .desc_cfg_rsp_rdata_i(desc_cfg_rsp_rdata),
    .desc_cfg_rsp_error_i(desc_cfg_rsp_error),
    .desc_staging_clear_valid_o(desc_staging_clear_valid),
    .desc_staging_clear_ready_i(desc_staging_clear_ready),
    .desc_commit_valid_o(desc_commit_valid),
    .desc_commit_ready_i(desc_commit_ready),
    .desc_commit_count_o(desc_commit_count),
    .desc_commit_program_id_o(desc_commit_program_id),
    .desc_commit_model_id_o(desc_commit_model_id),
    .desc_commit_profile_o(desc_commit_profile),
    .desc_commit_rsp_valid_i(desc_commit_rsp_valid),
    .desc_commit_rsp_ready_o(desc_commit_rsp_ready),
    .desc_commit_rsp_error_i(desc_commit_rsp_error),
    .desc_commit_rsp_detail_i(desc_commit_rsp_detail),
    .model_image_valid_o(model_image_valid),
    .model_id_o(model_id),
    .model_numeric_profile_o(model_numeric_profile),
    .model_parameter_used_records_o(model_parameter_used_records),
    .model_lut_used_bytes_o(model_lut_used_bytes),
    .weight_load_valid_o(weight_load_valid),
    .weight_load_ready_i(weight_load_ready),
    .weight_load_bank_o(weight_load_bank),
    .weight_load_row_o(weight_load_row),
    .weight_load_data_o(weight_load_data),
    .weight_load_strb_o(weight_load_strb),
    .weight_load_commit_i(weight_load_commit),
    .parameter_load_valid_o(parameter_load_valid),
    .parameter_load_ready_i(parameter_load_ready),
    .parameter_load_bank_o(parameter_load_bank),
    .parameter_load_row_o(parameter_load_row),
    .parameter_load_data_o(parameter_load_data),
    .parameter_load_commit_i(parameter_load_commit),
    .lut_load_valid_o(lut_load_valid),
    .lut_load_ready_i(lut_load_ready),
    .lut_load_addr_o(lut_load_addr),
    .lut_load_data_o(lut_load_data),
    .lut_load_commit_i(lut_load_commit),
    .lut_load_bounds_error_i(lut_load_bounds_error),
    .job_start_valid_o(csr_job_start_valid),
    .job_start_ready_i(atomic_start_ready),
    .job_id_o(csr_job_id),
    .input_addr_o(csr_input_addr),
    .output_addr_o(csr_output_addr),
    .soft_abort_pulse_o(csr_soft_abort),
    .core_busy_i(core_busy),
    .core_phase_i(core_phase),
    .core_start_ready_i(core_start_ready),
    .core_irq_i(core_irq),
    .dma_busy_i(dma_busy),
    .dma_job_ready_i(dma_job_ready),
    .dma_axi_outstanding_i(dma_axi_outstanding),
    .dma_abort_active_i(dma_transport_abort),
    .core_completion_valid_i(core_completion_valid),
    .core_completion_ready_o(core_completion_ready),
    .core_completion_success_i(core_completion_success),
    .core_completion_job_id_i(core_completion_job_id),
    .core_completion_error_i(core_completion_error),
    .core_completion_final_src_role_is_b_i(core_completion_final_role),
    .core_completion_retired_descriptors_i(core_completion_retired),
    .core_completion_cim_descriptors_i(core_completion_cim),
    .core_completion_nfu_descriptors_i(core_completion_nfu),
    .core_completion_barriers_i(core_completion_barriers),
    .core_completion_swaps_i(core_completion_swaps),
    .dma_result_valid_i(dma_result_valid),
    .dma_result_ready_o(dma_result_ready),
    .dma_result_error_i(dma_result_error),
    .dma_result_error_address_i(dma_result_error_address),
    .irq_o,
    .debug_trace_enable_o(debug_trace_enable)
  );

  abi2_axi_dma u_dma (
    .clk_i,
    .rst_ni,
    .flush_i,
    .job_valid_i(csr_job_start_valid),
    .job_ready_o(dma_job_ready),
    .job_input_addr_i(csr_input_addr),
    .job_output_addr_i(csr_output_addr),
    .abort_i(csr_soft_abort),
    .core_completion_valid_i(core_completion_valid),
    .core_completion_success_i(core_completion_success),
    .input_valid_o(dma_input_valid),
    .input_ready_i(core_input_ready),
    .input_data_o(dma_input_data),
    .input_keep_o(dma_input_keep),
    .input_last_o(dma_input_last),
    .output_valid_i(core_output_valid),
    .output_ready_o(dma_output_ready),
    .output_data_i(core_output_data),
    .output_keep_i(core_output_keep),
    .output_last_i(core_output_last),
    .result_valid_o(dma_result_valid),
    .result_ready_i(dma_result_ready),
    .result_error_o(dma_result_error),
    .result_error_address_o(dma_result_error_address),
    .transport_abort_o(dma_transport_abort),
    .busy_o(dma_busy),
    .axi_outstanding_o(dma_axi_outstanding),
    .m_axi_arid,
    .m_axi_araddr,
    .m_axi_arlen,
    .m_axi_arsize,
    .m_axi_arburst,
    .m_axi_arlock,
    .m_axi_arcache,
    .m_axi_arprot,
    .m_axi_arqos,
    .m_axi_arvalid,
    .m_axi_arready,
    .m_axi_rid,
    .m_axi_rdata,
    .m_axi_rresp,
    .m_axi_rlast,
    .m_axi_rvalid,
    .m_axi_rready,
    .m_axi_awid,
    .m_axi_awaddr,
    .m_axi_awlen,
    .m_axi_awsize,
    .m_axi_awburst,
    .m_axi_awlock,
    .m_axi_awcache,
    .m_axi_awprot,
    .m_axi_awqos,
    .m_axi_awvalid,
    .m_axi_awready,
    .m_axi_wdata,
    .m_axi_wstrb,
    .m_axi_wlast,
    .m_axi_wvalid,
    .m_axi_wready,
    .m_axi_bid,
    .m_axi_bresp,
    .m_axi_bvalid,
    .m_axi_bready
  );

  abi2_kws_core u_core (
    .clk_i,
    .rst_ni,
    .flush_i,
    .desc_cfg_req_valid_i(desc_cfg_req_valid),
    .desc_cfg_req_ready_o(desc_cfg_req_ready),
    .desc_cfg_req_write_i(desc_cfg_req_write),
    .desc_cfg_index_i(desc_cfg_index),
    .desc_cfg_word_index_i(desc_cfg_word_index),
    .desc_cfg_wdata_i(desc_cfg_wdata),
    .desc_cfg_wstrb_i(desc_cfg_wstrb),
    .desc_cfg_rsp_valid_o(desc_cfg_rsp_valid),
    .desc_cfg_rsp_ready_i(desc_cfg_rsp_ready),
    .desc_cfg_rsp_rdata_o(desc_cfg_rsp_rdata),
    .desc_cfg_rsp_error_o(desc_cfg_rsp_error),
    .desc_staging_clear_valid_i(desc_staging_clear_valid),
    .desc_staging_clear_ready_o(desc_staging_clear_ready),
    .desc_commit_valid_i(desc_commit_valid),
    .desc_commit_ready_o(desc_commit_ready),
    .desc_commit_count_i(desc_commit_count),
    .desc_commit_program_id_i(desc_commit_program_id),
    .desc_commit_model_id_i(desc_commit_model_id),
    .desc_commit_profile_i(desc_commit_profile),
    .desc_commit_rsp_valid_o(desc_commit_rsp_valid),
    .desc_commit_rsp_ready_i(desc_commit_rsp_ready),
    .desc_commit_rsp_error_o(desc_commit_rsp_error),
    .desc_commit_rsp_detail_o(desc_commit_rsp_detail),
    .model_image_valid_i(model_image_valid),
    .model_id_i(model_id),
    .model_numeric_profile_i(model_numeric_profile),
    .model_parameter_used_records_i(model_parameter_used_records),
    .model_lut_used_bytes_i(model_lut_used_bytes),
    .weight_load_valid_i(weight_load_valid),
    .weight_load_ready_o(weight_load_ready),
    .weight_load_bank_i(weight_load_bank),
    .weight_load_row_i(weight_load_row),
    .weight_load_data_i(weight_load_data),
    .weight_load_strb_i(weight_load_strb),
    .weight_load_commit_o(weight_load_commit),
    .parameter_load_valid_i(parameter_load_valid),
    .parameter_load_ready_o(parameter_load_ready),
    .parameter_load_bank_i(parameter_load_bank),
    .parameter_load_row_i(parameter_load_row),
    .parameter_load_data_i(parameter_load_data),
    .parameter_load_commit_o(parameter_load_commit),
    .lut_load_valid_i(lut_load_valid),
    .lut_load_ready_o(lut_load_ready),
    .lut_load_addr_i(lut_load_addr),
    .lut_load_data_i(lut_load_data),
    .lut_load_commit_o(lut_load_commit),
    .lut_load_bounds_error_o(lut_load_bounds_error),
    .start_valid_i(csr_job_start_valid),
    .start_ready_o(core_start_ready),
    .start_job_id_i(csr_job_id),
    .soft_abort_i(csr_soft_abort || dma_transport_abort),
    .busy_o(core_busy),
    .phase_o(core_phase),
    .input_valid_i(dma_input_valid),
    .input_ready_o(core_input_ready),
    .input_data_i(dma_input_data),
    .input_keep_i(dma_input_keep),
    .input_last_i(dma_input_last),
    .output_valid_o(core_output_valid),
    .output_ready_i(dma_output_ready),
    .output_data_o(core_output_data),
    .output_keep_o(core_output_keep),
    .output_last_o(core_output_last),
    .completion_valid_o(core_completion_valid),
    .completion_ready_i(core_completion_ready),
    .completion_success_o(core_completion_success),
    .completion_job_id_o(core_completion_job_id),
    .completion_error_o(core_completion_error),
    .completion_final_src_role_is_b_o(core_completion_final_role),
    .completion_retired_descriptors_o(core_completion_retired),
    .completion_cim_descriptors_o(core_completion_cim),
    .completion_nfu_descriptors_o(core_completion_nfu),
    .completion_barriers_o(core_completion_barriers),
    .completion_swaps_o(core_completion_swaps),
    .irq_o(core_irq),
    .trace_exec_write_valid_o(core_trace_exec_write_valid),
    .trace_descriptor_index_o,
    .trace_buffer_o,
    .trace_lane_valid_o,
    .trace_addr_o,
    .trace_data_o,
    .macro_cim_en_o,
    .macro_cim_row_addr_o,
    .macro_xin_o,
    .macro_wsignd_cfg_o,
    .macro_reuse_count_cfg_o,
    .macro_compute_ready_i,
    .macro_acc_out_i,
    .macro_acc_valid_i,
    .macro_global_rw_en_o,
    .macro_global_rw_mode_o,
    .macro_global_row_addr_o,
    .macro_global_wdata_o,
    .macro_global_bwen_o,
    .macro_global_ready_i,
    .macro_global_done_i,
    .macro_err_valid_i,
    .macro_err_code_i
  );

endmodule
