`timescale 1ns/1ps

// ABI2 KWS-NPU SoC wrapper.
//
// The control path is a 12-bit/32-bit AXI4-Lite slave.  The payload path is
// a fixed 64-bit AXI4 master (ID width one, ID zero).  The original blocks
// share one clock and recovery domain. Live flush_i requests cooperative abort;
// protocol state is flushed only after complete retirement.
module abi2_kws_axi_top #(
  parameter integer I2S_PER_ID=3,
  parameter bit PER_CLK_GATING_ENABLE = 1'b0,
  parameter bit PER_ATTR_CONFIG_VALID = 1'b0,
  parameter logic [31:0] PER_CG_MASK = 32'hffff_ffff,
  parameter logic [15:0] PER_RESOURCE_MASK = 16'hffff,
  parameter logic [31:0] UDMA_ACTIVE_SLOT_MASK = 32'hffff_ffff,
  parameter integer N_UDMA_PERIPHS = 32,
  parameter bit QUIET_ENABLE = 1'b0,
  parameter logic signed [13:0] QUIET_ON_SUM = -14'sd4776,
  parameter logic signed [13:0] QUIET_OFF_SUM = -14'sd4816,
  parameter integer QUIET_FIFO_DEPTH = 4,
  parameter bit INTERNAL_SDCIM_EN = 1'b0,
  parameter bit SDCIM_ARCH_BASELINE_PAR = 1'b0,
  parameter bit SDCIM_SPARSE_OPT_EN = 1'b1,
  parameter bit SDCIM_USE_LATCH_SCM = 1'b0,
  parameter bit SDCIM_K_PRUNE_PROG = 1'b1
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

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
  input  logic [11:0]                               s_axil_araddr,
  input  logic [2:0]                                s_axil_arprot,
  input  logic                                      s_axil_arvalid,
  output logic                                      s_axil_arready,
  output logic [31:0]                               s_axil_rdata,
  output logic [1:0]                                s_axil_rresp,
  output logic                                      s_axil_rvalid,
  input  logic                                      s_axil_rready,

  output logic                                      irq_o,
  output logic                                      busy_o,
  output logic [3:0]                                phase_o,
  input  logic                                      cu_per_clk_ready_i,
  output logic                                      cu_per_sleep_ok_o,
  output logic                                      cu_per_wake_req_o,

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

  output logic                                      trace_exec_write_valid_o,
  output abi2_runtime_pkg::abi2_desc_index_t        trace_descriptor_index_o,
  output kws_npu_abi2_pkg::abi2_buffer_e            trace_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     trace_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     trace_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     trace_data_o,

  output logic                                      macro_cim_en_o,
  output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0]                                macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0]                                macro_global_row_addr_o,
  output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0]                              macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,

  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i,

  // v2新增接口：以下CU旁带均在clk_i域；I2S数据域另行标注。
  // NPU-side implementation; matching STREAM mailbox/guard upgrade required.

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
  // Manager reclaim already owns the handback transaction. External quiesce
  // stops the task too, but the NPU must still issue its normal RELEASE.
  input  logic                                      cu_reclaim_req_i,
  output logic                                      cu_quiesce_ack_o,
  input  logic                                      cu_abort_req_i,
  output logic                                      cu_abort_ack_o,
  output logic                                      cu_idle_o,
  input  logic                                      cu_soc_fault_i,

  // v2 / I2S数据：PCM、channel、seq及valid/ready属于i2s_clk_i源时钟域。
  // 输入握手携带完整32位seq，NPU内部FIFO保存{seq[15:0], channel, data}。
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
  import abi2_runtime_pkg::*;

  import kws_soc_pkg::*;
  typedef enum logic [2:0] {T_IDLE=0,T_SSTART=3,T_SRUN=4,T_RESULT=5} task_state_t;
  task_state_t task_state_q;
  logic [63:0] task_input_q,task_output_q,task_descriptor_q;
  logic [31:0] task_seq_q,task_id_q,task_gen_q,task_error_q;
  logic task_stream_q,task_cancel_q;
  logic safe_flush,stream_owner,stream_per_sleep_ok;
  logic published,stream_busy,stream_ready,stream_done,ctrl_idle,xfer_idle,program_published_q,backend_available;
  logic [31:0] generation,stream_error,stream_samples,stream_producer,stream_phase;
  logic [255:0] image_sha;
  logic legacy_cfg_req_valid,legacy_cfg_req_ready,legacy_cfg_rsp_valid,legacy_cfg_rsp_ready,legacy_cfg_rsp_error;
  logic [31:0] legacy_cfg_rsp_rdata;
  logic ext_req_ready,ext_rsp_valid,ext_rsp_error,cfg_inflight,ext_selected_q,blocked_q;
  logic [31:0] ext_rsp_data;
  logic cfg_extended,cfg_blocked,cfg_accept;
  logic x_req_valid,x_req_ready,x_req_write,x_rsp_valid,x_rsp_ready;
  logic [63:0] x_req_addr;
  logic [4:0] x_req_beats;
  logic [1023:0] x_req_data,x_rsp_data;
  logic [127:0] x_req_strb;
  logic [1:0] x_rsp_resp;
  logic c_req_valid,c_req_ready,c_req_write,c_rsp_valid,c_rsp_ready;
  logic [31:0] c_req_addr,c_req_data,c_rsp_data;
  logic [1:0] c_rsp_resp;
  logic logits_valid,logits_ready,logits_last,logits_startup;
  logic [63:0] logits_data;
  logic [31:0] logits_window;
  logic backend_start_valid_o;
  logic backend_start_ready_i;
  logic [31:0] backend_session_id_o;
  logic backend_model_ready_o;
  logic [255:0] backend_model_sha_o;
  logic backend_stop_o;
  logic backend_abort_o;
  logic backend_busy_i;
  logic [5:0] backend_phase_i;
  logic backend_done_valid_i;
  logic backend_done_ready_o;
  logic [7:0] backend_status_i;
  logic [31:0] backend_session_id_i;
  logic [31:0] backend_frames_i;
  logic [31:0] backend_decisions_i;
  logic [31:0] backend_max_cycles_i;
  logic backend_input_valid_o;
  logic backend_input_ready_i;
  logic [63:0] backend_input_data_o;
  logic backend_input_last_o;
  logic [31:0] backend_input_frame_o;
  logic [0:0] stream_m_axi_arid;
  logic [63:0] stream_m_axi_araddr;
  logic [7:0] stream_m_axi_arlen;
  logic [2:0] stream_m_axi_arsize;
  logic [1:0] stream_m_axi_arburst;
  logic stream_m_axi_arlock;
  logic [3:0] stream_m_axi_arcache;
  logic [2:0] stream_m_axi_arprot;
  logic [3:0] stream_m_axi_arqos;
  logic stream_m_axi_arvalid;
  logic stream_m_axi_arready;
  logic [0:0] stream_m_axi_rid;
  logic [63:0] stream_m_axi_rdata;
  logic [1:0] stream_m_axi_rresp;
  logic stream_m_axi_rlast;
  logic stream_m_axi_rvalid;
  logic stream_m_axi_rready;
  logic [0:0] stream_m_axi_awid;
  logic [63:0] stream_m_axi_awaddr;
  logic [7:0] stream_m_axi_awlen;
  logic [2:0] stream_m_axi_awsize;
  logic [1:0] stream_m_axi_awburst;
  logic stream_m_axi_awlock;
  logic [3:0] stream_m_axi_awcache;
  logic [2:0] stream_m_axi_awprot;
  logic [3:0] stream_m_axi_awqos;
  logic stream_m_axi_awvalid;
  logic stream_m_axi_awready;
  logic [63:0] stream_m_axi_wdata;
  logic [7:0] stream_m_axi_wstrb;
  logic stream_m_axi_wlast;
  logic stream_m_axi_wvalid;
  logic stream_m_axi_wready;
  logic [0:0] stream_m_axi_bid;
  logic [1:0] stream_m_axi_bresp;
  logic stream_m_axi_bvalid;
  logic stream_m_axi_bready;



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
  logic stream_result_published,stream_result_pressure;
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
  logic csr_core_completion_ready,csr_dma_result_ready;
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

  assign atomic_start_ready = core_start_ready && dma_job_ready && task_state_q==T_IDLE && !stream_busy && !cu_quiesce_req_i;
  assign busy_o = core_busy || dma_busy || stream_busy || (task_state_q!=T_IDLE&&task_state_q!=T_RESULT);
  assign phase_o = core_phase;
  assign trace_exec_write_valid_o = debug_trace_enable &&
                                    core_trace_exec_write_valid;

  abi2_axil_adapter #(
    .ADDR_W(12)
  ) u_axil_adapter (
    .clk_i,
    .rst_ni,
    .flush_i(safe_flush),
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

  abi2_kws_csr #(.REQUIRED_PARAMETER_RECORDS(MODEL_PARAMETER_RECORDS),
                  .REQUIRED_LUT_BYTES(MODEL_LUT_BYTES),.STREAM_RESULT_IRQ(1'b1)) u_csr (
    .clk_i,
    .rst_ni,
    .flush_i(safe_flush),
    .cfg_req_valid_i(legacy_cfg_req_valid),
    .cfg_req_ready_o(legacy_cfg_req_ready),
    .cfg_req_write_i(cfg_req_write),
    .cfg_req_addr_i(cfg_req_addr),
    .cfg_req_wdata_i(cfg_req_wdata),
    .cfg_req_wstrb_i(cfg_req_wstrb),
    .cfg_rsp_valid_o(legacy_cfg_rsp_valid),
    .cfg_rsp_ready_i(legacy_cfg_rsp_ready),
    .cfg_rsp_rdata_o(legacy_cfg_rsp_rdata),
    .cfg_rsp_error_o(legacy_cfg_rsp_error),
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
    .core_busy_i(core_busy || task_state_q!=T_IDLE || stream_busy),
    .core_phase_i(core_phase),
    .core_start_ready_i(core_start_ready),
    .core_irq_i(core_irq),
    .stream_result_published_i(stream_result_published),
    .stream_session_start_i(cu_task_valid_i && cu_task_ready_o),
    .stream_session_end_i(stream_done),
    .stream_result_pressure_i(stream_result_pressure),
    .dma_busy_i(dma_busy),
    .dma_job_ready_i(dma_job_ready),
    .dma_axi_outstanding_i(dma_axi_outstanding),
    .dma_abort_active_i(dma_transport_abort),
    .core_completion_valid_i(core_completion_valid&&task_state_q==T_IDLE),
    .core_completion_ready_o(csr_core_completion_ready),
    .core_completion_success_i(core_completion_success),
    .core_completion_job_id_i(core_completion_job_id),
    .core_completion_error_i(core_completion_error),
    .core_completion_final_src_role_is_b_i(core_completion_final_role),
    .core_completion_retired_descriptors_i(core_completion_retired),
    .core_completion_cim_descriptors_i(core_completion_cim),
    .core_completion_nfu_descriptors_i(core_completion_nfu),
    .core_completion_barriers_i(core_completion_barriers),
    .core_completion_swaps_i(core_completion_swaps),
    .dma_result_valid_i(dma_result_valid&&task_state_q==T_IDLE),
    .dma_result_ready_o(csr_dma_result_ready),
    .dma_result_error_i(dma_result_error),
    .dma_result_error_address_i(dma_result_error_address),
    .irq_o,
    .debug_trace_enable_o(debug_trace_enable)
  );

  // Internal macro bus: connects either to internal SA-SDCIM (zero-blackbox
  // full-digital build) or directly to external macro pins (default).
  logic                                           core_macro_cim_en;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] core_macro_cim_row_addr;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]    core_macro_xin;
  logic                                           core_macro_wsignd_cfg;
  logic [7:0]                                     core_macro_reuse_count_cfg;
  logic                                           core_macro_compute_ready;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] core_macro_acc_out;
  logic                                           core_macro_acc_valid;
  logic                                           core_macro_global_rw_en;
  logic                                           core_macro_global_rw_mode;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] core_macro_global_row_addr;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] core_macro_global_wdata;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] core_macro_global_bwen;
  logic                                           core_macro_global_ready;
  logic                                           core_macro_global_done;
  logic                                           core_macro_err_valid;
  logic [3:0]                                     core_macro_err_code;

  generate
    if (INTERNAL_SDCIM_EN) begin : gen_internal_sdcim
      abi2_sdcim_core #(
        .ARCH_BASELINE_PAR (SDCIM_ARCH_BASELINE_PAR),
        .SPARSE_OPT_EN     (SDCIM_SPARSE_OPT_EN),
        .USE_LATCH_SCM     (SDCIM_USE_LATCH_SCM),
        .PERF_COUNTERS_EN  (1'b0)
      ) u_sdcim_core (
        .clk_i             (clk_i),
        .rst_ni            (rst_ni),
        .cim_en_i          (core_macro_cim_en),
        .cim_row_addr_i    (core_macro_cim_row_addr),
        .xin_i             (core_macro_xin),
        .wsignd_cfg_i      (core_macro_wsignd_cfg),
        .reuse_count_cfg_i (core_macro_reuse_count_cfg),
        .compute_ready_o   (core_macro_compute_ready),
        .acc_out_o         (core_macro_acc_out),
        .acc_valid_o       (core_macro_acc_valid),
        .global_rw_en_i    (core_macro_global_rw_en),
        .global_rw_mode_i  (core_macro_global_rw_mode),
        .global_row_addr_i (core_macro_global_row_addr),
        .global_wdata_i    (core_macro_global_wdata),
        .global_bwen_i     (core_macro_global_bwen),
        .global_ready_o    (core_macro_global_ready),
        .global_done_o     (core_macro_global_done),
        .err_valid_o       (core_macro_err_valid),
        .err_code_o        (core_macro_err_code)
      );
      assign macro_cim_en_o          = 1'b0;
      assign macro_cim_row_addr_o    = '0;
      assign macro_xin_o             = '0;
      assign macro_wsignd_cfg_o      = 1'b0;
      assign macro_reuse_count_cfg_o = 8'd0;
      assign macro_global_rw_en_o    = 1'b0;
      assign macro_global_rw_mode_o  = 1'b0;
      assign macro_global_row_addr_o = '0;
      assign macro_global_wdata_o    = '0;
      assign macro_global_bwen_o     = '0;
    end else begin : gen_external_macro
      assign macro_cim_en_o             = core_macro_cim_en;
      assign macro_cim_row_addr_o       = core_macro_cim_row_addr;
      assign macro_xin_o                = core_macro_xin;
      assign macro_wsignd_cfg_o         = core_macro_wsignd_cfg;
      assign macro_reuse_count_cfg_o    = core_macro_reuse_count_cfg;
      assign core_macro_compute_ready   = macro_compute_ready_i;
      assign core_macro_acc_out         = macro_acc_out_i;
      assign core_macro_acc_valid       = macro_acc_valid_i;
      assign macro_global_rw_en_o       = core_macro_global_rw_en;
      assign macro_global_rw_mode_o     = core_macro_global_rw_mode;
      assign macro_global_row_addr_o    = core_macro_global_row_addr;
      assign macro_global_wdata_o       = core_macro_global_wdata;
      assign macro_global_bwen_o        = core_macro_global_bwen;
      assign core_macro_global_ready    = macro_global_ready_i;
      assign core_macro_global_done     = macro_global_done_i;
      assign core_macro_err_valid       = macro_err_valid_i;
      assign core_macro_err_code        = macro_err_code_i;
    end
  endgenerate

  // V3 has one streaming core: no finite activation SPAD, descriptor RAM or finite DMA.
  kws_npu_stream_top #(.QUIET_ENABLE(QUIET_ENABLE),.QUIET_ON_SUM(QUIET_ON_SUM),
    .QUIET_OFF_SUM(QUIET_OFF_SUM),.QUIET_FIFO_DEPTH(QUIET_FIFO_DEPTH),
    .K_PRUNE_PROG(INTERNAL_SDCIM_EN ? SDCIM_K_PRUNE_PROG : 1'b0)) u_core (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(safe_flush),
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
    .macro_cim_en_o(core_macro_cim_en),
    .macro_cim_row_addr_o(core_macro_cim_row_addr),
    .macro_xin_o(core_macro_xin),
    .macro_wsignd_cfg_o(core_macro_wsignd_cfg),
    .macro_reuse_count_cfg_o(core_macro_reuse_count_cfg),
    .macro_compute_ready_i(core_macro_compute_ready),
    .macro_acc_out_i(core_macro_acc_out),
    .macro_acc_valid_i(core_macro_acc_valid),
    .macro_global_rw_en_o(core_macro_global_rw_en),
    .macro_global_rw_mode_o(core_macro_global_rw_mode),
    .macro_global_row_addr_o(core_macro_global_row_addr),
    .macro_global_wdata_o(core_macro_global_wdata),
    .macro_global_bwen_o(core_macro_global_bwen),
    .macro_global_ready_i(core_macro_global_ready),
    .macro_global_done_i(core_macro_global_done),
    .macro_err_valid_i(core_macro_err_valid),
    .macro_err_code_i(core_macro_err_code),
    .start_valid_i(backend_start_valid_o),
    .start_ready_o(backend_start_ready_i),
    .session_id_i(backend_session_id_o),
    .model_ready_i(backend_model_ready_o),
    .model_image_sha256_i(backend_model_sha_o),
    .stop_i(backend_stop_o),
    .abort_i(backend_abort_o),
    .busy_o(backend_busy_i),
    .phase_o(backend_phase_i),
    .done_valid_o(backend_done_valid_i),
    .done_ready_i(backend_done_ready_o),
    .status_o(backend_status_i),
    .session_id_o(backend_session_id_i),
    .frames_committed_o(backend_frames_i),
    .decisions_o(backend_decisions_i),
    .max_frame_cycles_o(backend_max_cycles_i),
    .input_valid_i(backend_input_valid_o),
    .input_ready_o(backend_input_ready_i),
    .input_data_i(backend_input_data_o),
    .input_last_i(backend_input_last_o),
    .input_frame_i(backend_input_frame_o),
    .output_valid_o(logits_valid),
    .output_ready_i(logits_ready),
    .output_data_o(logits_data),
    .output_last_o(logits_last),
    .output_window_end_o(logits_window),
    .output_startup_context_o(logits_startup),
    .trace_write_o(core_trace_exec_write_valid),
    .trace_frame_o(),
    .trace_node_o(trace_descriptor_index_o),
    .trace_lanes_o(trace_lane_valid_o),
    .trace_addr_o(trace_addr_o),
    .trace_data_o(trace_data_o),
    .trace_frame_commit_o(),
    .saturation_count_o(),
    .macro_program_count_o(),
    .macro_compute_count_o()
  );
  // Legacy configuration result inputs are inert; unsupported accesses return SLVERR below.
  assign core_start_ready = '0;
  assign core_busy = '0;
  assign core_input_ready = '0;
  assign core_output_valid = '0;
  assign core_output_data = '0;
  assign core_output_keep = '0;
  assign core_output_last = '0;
  assign core_completion_valid = '0;
  assign core_completion_success = '0;
  assign core_completion_job_id = '0;
  assign core_completion_error = '0;
  assign core_completion_final_role = '0;
  assign core_completion_retired = '0;
  assign core_completion_cim = '0;
  assign core_completion_nfu = '0;
  assign core_completion_barriers = '0;
  assign core_completion_swaps = '0;
  assign core_irq = '0;
  assign dma_job_ready = '0;
  assign dma_input_valid = '0;
  assign dma_input_data = '0;
  assign dma_input_keep = '0;
  assign dma_input_last = '0;
  assign dma_output_ready = '0;
  assign dma_result_valid = '0;
  assign dma_result_error = '0;
  assign dma_result_error_address = '0;
  assign dma_transport_abort = '0;
  assign dma_busy = '0;
  assign dma_axi_outstanding = '0;
  assign desc_cfg_req_ready = '0;
  assign desc_cfg_rsp_valid = '0;
  assign desc_cfg_rsp_rdata = '0;
  assign desc_staging_clear_ready = '0;
  assign desc_commit_ready = '0;
  assign desc_commit_rsp_valid = '0;
  assign desc_commit_rsp_detail = '0;
  assign desc_cfg_rsp_error=1'b1;
  assign desc_commit_rsp_error=1'b1;
  assign trace_buffer_o=kws_npu_abi2_pkg::ABI2_BUFFER_ACT_SRC;
  assign core_phase=backend_phase_i[3:0];

  assign stream_owner=task_stream_q&&task_state_q!=T_IDLE;
  // The model CSR retains inert legacy completion ports; no finite backend exists.
  assign core_completion_ready=csr_core_completion_ready;
  assign dma_result_ready=csr_dma_result_ready;
  // Flush is a cooperative abort while live. Never cancel an accepted AXI transfer.
  assign safe_flush=flush_i&&cu_idle_o;
  // Sleep permission is separate from request attribution: keep PER available
  // throughout START/STOP, abort, quiesce and resource recovery.
  assign cu_per_sleep_ok_o = PER_CLK_GATING_ENABLE && rst_ni && stream_per_sleep_ok &&
                             !csr_soft_abort && !flush_i && !cu_abort_req_i &&
                             !cu_quiesce_req_i && !cu_soc_fault_i && !task_cancel_q &&
                             !cu_reclaim_req_i;
  assign cu_backend_cap_o=3'b100;
  assign cu_backend_audio_cap_o=AUDIO_CAP_STREAM;
  assign backend_available=published&&task_state_q==T_IDLE&&!busy_o&&!cfg_inflight&&!cfg_req_valid&&!cu_quiesce_req_i;
  assign cu_backend_ready_o=1'b0; // finite capability removed
  assign cu_backend_audio_ready_o=backend_available&&i2s_attached_o&&stream_ready;
  assign cu_model_generation_o=generation;
  assign cu_task_ready_o=rst_ni&&task_state_q==T_IDLE&&!core_busy&&!dma_busy&&
    !core_completion_valid&&!dma_result_valid&&!stream_busy&&!cfg_inflight&&!cfg_req_valid&&
    !csr_job_start_valid&&!cu_quiesce_req_i&&!cu_abort_req_i&&!flush_i&&stream_ready;
  assign cu_result_valid_o=rst_ni&&task_state_q==T_RESULT;
  assign cu_result_seq_o=task_seq_q;assign cu_result_id_o=task_id_q;
  assign cu_result_error_o=task_error_q;
  assign cu_result_bytes_o=32'd0; // STR1 records are published through the L2 ring
  assign cu_idle_o=(task_state_q==T_IDLE||task_state_q==T_RESULT)&&!core_busy&&!dma_busy&&
    !core_completion_valid&&!dma_result_valid&&!stream_busy&&xfer_idle&&ctrl_idle&&stream_ready;
  assign cu_quiesce_ack_o=cu_quiesce_req_i&&cu_idle_o;
  assign cu_abort_ack_o=cu_abort_req_i&&cu_idle_o;
  assign cu_evt_ready_o=rst_ni&&cu_evt_id_i>=I2S_PER_ID*4&&cu_evt_id_i<I2S_PER_ID*4+4;

  assign cfg_extended=cfg_req_addr>=12'h900;
  // IRQ mask/W1C are service operations, legal while STR1 owns the datapath.
  // All other configuration writes retain the existing ownership exclusion.
  assign cfg_blocked=(cfg_req_write&&(task_state_q!=T_IDLE||cu_task_valid_i||cu_quiesce_req_i)&&
    cfg_req_addr!=12'h010&&cfg_req_addr!=12'h014) ||
    (cfg_req_addr>=12'h100&&cfg_req_addr<12'h800) ||
    (cfg_req_write&&(cfg_req_addr==12'h004||(cfg_req_addr>=12'h018&&cfg_req_addr<=12'h028)));
  assign legacy_cfg_req_valid=cfg_req_valid&&!cfg_inflight&&!cfg_extended&&!cfg_blocked;
  assign cfg_req_ready=!cfg_inflight&&(cfg_blocked?1'b1:(cfg_extended?ext_req_ready:legacy_cfg_req_ready));
  assign cfg_accept=cfg_req_valid&&cfg_req_ready;
  assign cfg_rsp_valid=cfg_inflight&&(blocked_q|| (ext_selected_q?ext_rsp_valid:legacy_cfg_rsp_valid));
  assign cfg_rsp_error=blocked_q||(ext_selected_q?ext_rsp_error:legacy_cfg_rsp_error);
  assign cfg_rsp_rdata=blocked_q?32'd0:(ext_selected_q?ext_rsp_data:legacy_cfg_rsp_rdata);
  assign legacy_cfg_rsp_ready=cfg_rsp_ready&&cfg_inflight&&!blocked_q&&!ext_selected_q;
  always_ff @(posedge clk_i or negedge rst_ni)begin
    if(!rst_ni)program_published_q<=0;
    else if(safe_flush||!model_image_valid)program_published_q<=0;
    else if(desc_commit_rsp_valid&&desc_commit_rsp_ready&&!desc_commit_rsp_error)program_published_q<=1;
  end
  always_ff @(posedge clk_i or negedge rst_ni)begin
    if(!rst_ni)begin cfg_inflight<=0;ext_selected_q<=0;blocked_q<=0;end
    else begin
      if(cfg_rsp_valid&&cfg_rsp_ready)cfg_inflight<=0;
      if(cfg_accept)begin cfg_inflight<=1;ext_selected_q<=cfg_extended;blocked_q<=cfg_blocked;end
    end
  end
  kws_soc_identity_csr u_identity(.clk_i,.rst_ni,
    .locked_i(busy_o||task_state_q!=T_IDLE||cu_quiesce_req_i),
    .invalidate_i(cfg_accept&&!cfg_blocked&&cfg_req_write&&cfg_req_addr>=12'h800&&cfg_req_addr<=12'h850),
    .flush_i(safe_flush),
    .req_valid_i(cfg_req_valid&&!cfg_inflight&&cfg_extended&&!cfg_blocked),.req_ready_o(ext_req_ready),
    .req_write_i(cfg_req_write),.req_addr_i(cfg_req_addr),.req_data_i(cfg_req_wdata),.req_strb_i(cfg_req_wstrb),
    .rsp_valid_o(ext_rsp_valid),.rsp_ready_i(cfg_rsp_ready&&cfg_inflight&&ext_selected_q&&!blocked_q),
    .rsp_data_o(ext_rsp_data),.rsp_error_o(ext_rsp_error),.model_valid_i(model_image_valid),.model_id_i(model_id),
    .model_parameter_used_i(model_parameter_used_records),.model_lut_used_i(model_lut_used_bytes),
    .weight_commit_i(weight_load_commit),.weight_bank_i(weight_load_bank),.weight_row_i(weight_load_row),.weight_strb_i(weight_load_strb),
    .parameter_commit_i(parameter_load_commit),.parameter_bank_i(parameter_load_bank),.parameter_row_i(parameter_load_row),
    .lut_commit_i(lut_load_commit),.lut_addr_i(lut_load_addr),.session_status_i(stream_phase),.session_error_i(stream_error),
    .samples_i(stream_samples),.producer_i(stream_producer),.published_o(published),.generation_o(generation),.image_sha_o(image_sha));

  function automatic logic l2_range(input logic [63:0] base,input logic [31:0] bytes);
    logic [64:0] last;
    last={1'b0,base}+{33'b0,bytes};
    return base[2:0]==0&&base[63:32]==0&&!last[64]&&bytes!=0&&
      ((base>=64'h1c000000&&last<=65'h1c008000)||
       (base>=64'h1c008000&&last<=65'h1c010000)||
       (base>=64'h1c010000&&last<=65'h1c090000));
  endfunction
  always_ff @(posedge clk_i or negedge rst_ni)begin
    if(!rst_ni)begin
      task_state_q<=T_IDLE;task_input_q<=0;task_output_q<=0;task_descriptor_q<=0;
      task_seq_q<=0;task_id_q<=0;task_gen_q<=0;task_error_q<=0;task_stream_q<=0;
      task_cancel_q<=0;cu_result_fault_addr_o<=0;
    end else begin
      if(task_state_q!=T_IDLE&&task_state_q!=T_RESULT&&
         (cu_abort_req_i||cu_quiesce_req_i||cu_soc_fault_i||flush_i))begin
        task_cancel_q<=1;if(task_error_q==0)task_error_q<=cu_soc_fault_i?ERR_RESOURCE:ERR_ABORTED;
      end
      case(task_state_q)
        T_IDLE:if(cu_task_valid_i&&cu_task_ready_o)begin
          task_seq_q<=cu_task_seq_i;task_id_q<=cu_task_id_i;task_gen_q<=cu_task_generation_i;
          task_input_q<=cu_task_input_addr_i;task_output_q<=cu_task_output_addr_i;
          task_descriptor_q<=cu_task_audio_desc_addr_i;task_stream_q<=cu_task_flags_i==TASK_FLAG_STREAM;
          task_error_q<=0;task_cancel_q<=0;cu_result_fault_addr_o<=0;

          if(!published||cu_task_generation_i!=generation)begin task_error_q<=ERR_IDENTITY;task_state_q<=T_RESULT;end
          else if(cu_task_flags_i==TASK_FLAG_STREAM)begin
            if(!cu_task_audio_valid_i||cu_task_audio_desc_bytes_i!=DESC_BYTES||
               cu_task_resource_mask_i!=I2S_RESOURCE_MASK||cu_task_input_bytes_i!=0||cu_task_output_capacity_i!=0)
              begin task_error_q<=ERR_DESCRIPTOR;task_state_q<=T_RESULT;end
            else if(!l2_range(cu_task_audio_desc_addr_i,DESC_BYTES)||cu_task_audio_desc_addr_i[3:0]!=0||
              {1'b0,cu_task_audio_desc_addr_i[11:0]}+13'd128>13'd4096)
              begin task_error_q<=ERR_ADDRESS;cu_result_fault_addr_o<=cu_task_audio_desc_addr_i;task_state_q<=T_RESULT;end
            else if(!stream_ready)begin task_error_q<=ERR_RESOURCE;task_state_q<=T_RESULT;end
            else task_state_q<=T_SSTART;
          end else begin task_error_q<=ERR_DESCRIPTOR;task_state_q<=T_RESULT;end
        end
        T_SSTART:if(stream_ready)task_state_q<=T_SRUN;
        // The session owns the terminal snapshot, including cancellation that
        // races final publication. Do not replace its first cause afterwards.
        T_SRUN:if(stream_done)begin task_error_q<=stream_error;task_state_q<=T_RESULT;end
        T_RESULT:if(cu_result_ready_i)begin task_state_q<=T_IDLE;task_cancel_q<=0;end
        default:task_state_q<=T_IDLE;
      endcase
    end
  end
  assign m_axi_arid=stream_m_axi_arid;
  assign m_axi_araddr=stream_m_axi_araddr;
  assign m_axi_arlen=stream_m_axi_arlen;
  assign m_axi_arsize=stream_m_axi_arsize;
  assign m_axi_arburst=stream_m_axi_arburst;
  assign m_axi_arlock=stream_m_axi_arlock;
  assign m_axi_arcache=stream_m_axi_arcache;
  assign m_axi_arprot=stream_m_axi_arprot;
  assign m_axi_arqos=stream_m_axi_arqos;
  assign m_axi_arvalid=stream_m_axi_arvalid;
  assign stream_m_axi_arready=m_axi_arready;
  assign stream_m_axi_rid=m_axi_rid;
  assign stream_m_axi_rdata=m_axi_rdata;
  assign stream_m_axi_rresp=m_axi_rresp;
  assign stream_m_axi_rlast=m_axi_rlast;
  assign stream_m_axi_rvalid=m_axi_rvalid;
  assign m_axi_rready=stream_m_axi_rready;
  assign m_axi_awid=stream_m_axi_awid;
  assign m_axi_awaddr=stream_m_axi_awaddr;
  assign m_axi_awlen=stream_m_axi_awlen;
  assign m_axi_awsize=stream_m_axi_awsize;
  assign m_axi_awburst=stream_m_axi_awburst;
  assign m_axi_awlock=stream_m_axi_awlock;
  assign m_axi_awcache=stream_m_axi_awcache;
  assign m_axi_awprot=stream_m_axi_awprot;
  assign m_axi_awqos=stream_m_axi_awqos;
  assign m_axi_awvalid=stream_m_axi_awvalid;
  assign stream_m_axi_awready=m_axi_awready;
  assign m_axi_wdata=stream_m_axi_wdata;
  assign m_axi_wstrb=stream_m_axi_wstrb;
  assign m_axi_wlast=stream_m_axi_wlast;
  assign m_axi_wvalid=stream_m_axi_wvalid;
  assign stream_m_axi_wready=m_axi_wready;
  assign stream_m_axi_bid=m_axi_bid;
  assign stream_m_axi_bresp=m_axi_bresp;
  assign stream_m_axi_bvalid=m_axi_bvalid;
  assign m_axi_bready=stream_m_axi_bready;
  assign stream_m_axi_arid=1'b0;
  assign stream_m_axi_awid=1'b0;
  assign stream_m_axi_arsize=3'd3;
  assign stream_m_axi_awsize=3'd3;
  assign stream_m_axi_arburst=2'b01;
  assign stream_m_axi_awburst=2'b01;
  assign stream_m_axi_arlock=1'b0;
  assign stream_m_axi_awlock=1'b0;
  assign stream_m_axi_arcache=4'b0;
  assign stream_m_axi_awcache=4'b0;
  assign stream_m_axi_arprot=3'b0;
  assign stream_m_axi_awprot=3'b0;
  assign stream_m_axi_arqos=4'b0;
  assign stream_m_axi_awqos=4'b0;
  kws_soc_axi_transfer  u_stream_axi(
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .req_valid_i(x_req_valid),
    .req_ready_o(x_req_ready),
    .req_write_i(x_req_write),
    .req_addr_i(x_req_addr),
    .req_beats_i(x_req_beats),
    .req_data_i(x_req_data),
    .req_strb_i(x_req_strb),
    .rsp_valid_o(x_rsp_valid),
    .rsp_ready_i(x_rsp_ready),
    .rsp_data_o(x_rsp_data),
    .rsp_resp_o(x_rsp_resp),
    .idle_o(xfer_idle),
    .awaddr_o(stream_m_axi_awaddr),
    .araddr_o(stream_m_axi_araddr),
    .wdata_o(stream_m_axi_wdata),
    .awlen_o(stream_m_axi_awlen),
    .arlen_o(stream_m_axi_arlen),
    .wstrb_o(stream_m_axi_wstrb),
    .awvalid_o(stream_m_axi_awvalid),
    .arvalid_o(stream_m_axi_arvalid),
    .wvalid_o(stream_m_axi_wvalid),
    .wlast_o(stream_m_axi_wlast),
    .bready_o(stream_m_axi_bready),
    .rready_o(stream_m_axi_rready),
    .awready_i(stream_m_axi_awready),
    .arready_i(stream_m_axi_arready),
    .wready_i(stream_m_axi_wready),
    .bvalid_i(stream_m_axi_bvalid),
    .rvalid_i(stream_m_axi_rvalid),
    .rlast_i(stream_m_axi_rlast),
    .bid_i(stream_m_axi_bid),
    .rid_i(stream_m_axi_rid),
    .bresp_i(stream_m_axi_bresp),
    .rresp_i(stream_m_axi_rresp),
    .rdata_i(stream_m_axi_rdata)
  );
  kws_soc_ctrl_master #(
    .PER_CLK_GATING_ENABLE(PER_CLK_GATING_ENABLE),
    .PER_ATTR_CONFIG_VALID(PER_ATTR_CONFIG_VALID),
    .PER_CG_MASK(PER_CG_MASK),.PER_RESOURCE_MASK(PER_RESOURCE_MASK),
    .UDMA_ACTIVE_SLOT_MASK(UDMA_ACTIVE_SLOT_MASK),.N_UDMA_PERIPHS(N_UDMA_PERIPHS)
  ) u_ctrl_master(
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .req_valid_i(c_req_valid),
    .req_ready_o(c_req_ready),
    .req_write_i(c_req_write),
    .req_addr_i(c_req_addr),
    .req_data_i(c_req_data),
    .rsp_valid_o(c_rsp_valid),
    .rsp_ready_i(c_rsp_ready),
    .rsp_data_o(c_rsp_data),
    .rsp_resp_o(c_rsp_resp),
    .idle_o(ctrl_idle),
    .per_clk_ready_i(cu_per_clk_ready_i),
    .per_wake_req_o(cu_per_wake_req_o),
    .awaddr_o(cu_awaddr_o),
    .wdata_o(cu_wdata_o),
    .araddr_o(cu_araddr_o),
    .wstrb_o(cu_wstrb_o),
    .awvalid_o(cu_awvalid_o),
    .wvalid_o(cu_wvalid_o),
    .arvalid_o(cu_arvalid_o),
    .bready_o(cu_bready_o),
    .rready_o(cu_rready_o),
    .awready_i(cu_awready_i),
    .wready_i(cu_wready_i),
    .arready_i(cu_arready_i),
    .bvalid_i(cu_bvalid_i),
    .rvalid_i(cu_rvalid_i),
    .bresp_i(cu_bresp_i),
    .rresp_i(cu_rresp_i),
    .rdata_i(cu_rdata_i)
  );
  kws_soc_stream_session #(.I2S_PER_ID(I2S_PER_ID)) u_session(
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .start_valid_i(task_state_q==T_SSTART),
    .start_ready_o(stream_ready),
    .descriptor_addr_i(task_descriptor_q),
    .task_seq_i(task_seq_q),
    .generation_i(task_gen_q),
    .model_ready_i(published),
    .model_sha_i(image_sha),
    .abort_i(cu_abort_req_i||flush_i||(task_cancel_q&&task_error_q==ERR_ABORTED)),
    .quiesce_i(cu_quiesce_req_i),
    .reclaim_i(cu_reclaim_req_i),
    .soc_fault_i(cu_soc_fault_i||(task_cancel_q&&task_error_q==ERR_RESOURCE)),
    .busy_o(stream_busy),
    .per_sleep_ok_o(stream_per_sleep_ok),
    .done_valid_o(stream_done),
    .done_ready_i(task_state_q==T_SRUN),
    .error_o(stream_error),
    .samples_o(stream_samples),
    .producer_o(stream_producer),
    .result_published_o(stream_result_published),
    .result_pressure_o(stream_result_pressure),
    .phase_o(stream_phase),
    .i2s_clk_i(i2s_clk_i),
    .i2s_data_i(i2s_data_i),
    .i2s_seq_i(i2s_seq_i),
    .i2s_channel_i(i2s_channel_i),
    .i2s_valid_i(i2s_valid_i),
    .i2s_active_i(i2s_active_i),
    .i2s_fault_i(i2s_fault_i),
    .i2s_ready_o(i2s_ready_o),
    .i2s_attached_o(i2s_attached_o),
    .ctrl_req_valid_o(c_req_valid),
    .ctrl_req_ready_i(c_req_ready),
    .ctrl_req_write_o(c_req_write),
    .ctrl_req_addr_o(c_req_addr),
    .ctrl_req_data_o(c_req_data),
    .ctrl_rsp_valid_i(c_rsp_valid),
    .ctrl_rsp_ready_o(c_rsp_ready),
    .ctrl_rsp_data_i(c_rsp_data),
    .ctrl_rsp_resp_i(c_rsp_resp),
    .req_valid_o(x_req_valid),
    .req_ready_i(x_req_ready),
    .req_write_o(x_req_write),
    .req_addr_o(x_req_addr),
    .req_beats_o(x_req_beats),
    .req_data_o(x_req_data),
    .req_strb_o(x_req_strb),
    .rsp_valid_i(x_rsp_valid),
    .rsp_ready_o(x_rsp_ready),
    .rsp_data_i(x_rsp_data),
    .rsp_resp_i(x_rsp_resp),
    .logits_valid_i(logits_valid),
    .logits_ready_o(logits_ready),
    .logits_data_i(logits_data),
    .logits_last_i(logits_last),
    .logits_window_i(logits_window),
    .logits_startup_i(logits_startup),
    .backend_start_valid_o(backend_start_valid_o),
    .backend_start_ready_i(backend_start_ready_i),
    .backend_session_id_o(backend_session_id_o),
    .backend_model_ready_o(backend_model_ready_o),
    .backend_model_sha_o(backend_model_sha_o),
    .backend_stop_o(backend_stop_o),
    .backend_abort_o(backend_abort_o),
    .backend_busy_i(backend_busy_i),
    .backend_phase_i(backend_phase_i),
    .backend_done_valid_i(backend_done_valid_i),
    .backend_done_ready_o(backend_done_ready_o),
    .backend_status_i(backend_status_i),
    .backend_session_id_i(backend_session_id_i),
    .backend_frames_i(backend_frames_i),
    .backend_decisions_i(backend_decisions_i),
    .backend_max_cycles_i(backend_max_cycles_i),
    .backend_input_valid_o(backend_input_valid_o),
    .backend_input_ready_i(backend_input_ready_i),
    .backend_input_data_o(backend_input_data_o),
    .backend_input_last_o(backend_input_last_o),
    .backend_input_frame_o(backend_input_frame_o)
  );
endmodule
