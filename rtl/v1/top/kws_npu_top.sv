`timescale 1ns/1ps
`include "rtl/v1/include/kws_npu_impl.svh"

// KWS-NPU v1.2 integration top.
//
// The CPU/SoC boundary is deliberately limited to AXI-Lite configuration,
// one AXI4 master and an interrupt.  Descriptors are runtime-programmable
// through the configuration slave; weights and quantization parameters remain
// model-image memories until the dedicated ASIC model loader is integrated.
module kws_npu_top #(
  parameter int AXIL_ADDR_W = 12,
  parameter int AXI_ADDR_W  = 64,
  parameter int AXI_DATA_W  = 64,
  parameter int AXI_ID_W    = 1,

  // FPGA/simulation keeps optional $readmemh model initialization.  ASIC
  // elaboration contains no file-initialization branch and rejects every
  // non-empty INIT_FILE parameter.
  parameter int unsigned IMPLEMENTATION_P = `KWS_NPU_IMPL_FPGA,

  // 0 selects the cycle-aware simulation model, 1 the physical Macro wrapper,
  // and 2 the controlled synthesis black box.  OOC synthesis always drives 2.
  parameter int unsigned CIM_MACRO_IMPLEMENTATION_P = 0,

  // The production DMA input is the original KWS feature image in WHC order.
  // Integration fixtures may override this layout to inject an intermediate
  // tensor.  The DMA byte count is derived from the elaborated W/H/C product;
  // the production defaults remain the fixed 4,040-element ABI input.
  parameter int unsigned INPUT_WIDTH_P    = 101,
  parameter int unsigned INPUT_HEIGHT_P   = 40,
  parameter int unsigned INPUT_CHANNELS_P = 1,

  // The checked-in metadata package remains the production default.  Keeping
  // the immutable image binding as top parameters lets a generated model (or
  // a self-contained E2E test image) select one coherent descriptor/SRAM set
  // at elaboration without forcing internal constant-connected ports.
  parameter logic        MODEL_IMAGE_VALID_P =
      kws_model_meta_pkg::MODEL_IMAGE_VALID,
  parameter logic [31:0] MODEL_ID_P = kws_model_meta_pkg::MODEL_ID,
  parameter logic [7:0]  MODEL_PROFILE_P = kws_model_meta_pkg::MODEL_PROFILE,
  parameter int unsigned DESC_COUNT_P = kws_model_meta_pkg::DESC_COUNT,
  parameter              DESC_INIT_FILE_P =
      kws_model_meta_pkg::DESC_INIT_FILE,
  parameter              WEIGHT_INIT_FILE0_P =
      kws_model_meta_pkg::WEIGHT_INIT_FILE0,
  parameter              WEIGHT_INIT_FILE1_P =
      kws_model_meta_pkg::WEIGHT_INIT_FILE1,
  parameter              WEIGHT_INIT_FILE2_P =
      kws_model_meta_pkg::WEIGHT_INIT_FILE2,
  parameter              WEIGHT_INIT_FILE3_P =
      kws_model_meta_pkg::WEIGHT_INIT_FILE3,
  parameter              PARAM_INIT_FILE0_P =
      kws_model_meta_pkg::PARAM_INIT_FILE0,
  parameter              PARAM_INIT_FILE1_P =
      kws_model_meta_pkg::PARAM_INIT_FILE1,
  parameter              PARAM_INIT_FILE2_P =
      kws_model_meta_pkg::PARAM_INIT_FILE2,
  parameter              PARAM_INIT_FILE3_P =
      kws_model_meta_pkg::PARAM_INIT_FILE3,
  parameter              LUT_INIT_FILE_P =
      kws_model_meta_pkg::LUT_INIT_FILE
) (
  input  logic                       clk_i,
  input  logic                       rst_ni,

  input  logic [AXIL_ADDR_W-1:0]     s_axil_awaddr,
  input  logic [2:0]                 s_axil_awprot,
  input  logic                       s_axil_awvalid,
  output logic                       s_axil_awready,
  input  logic [31:0]                s_axil_wdata,
  input  logic [3:0]                 s_axil_wstrb,
  input  logic                       s_axil_wvalid,
  output logic                       s_axil_wready,
  output logic [1:0]                 s_axil_bresp,
  output logic                       s_axil_bvalid,
  input  logic                       s_axil_bready,
  input  logic [AXIL_ADDR_W-1:0]     s_axil_araddr,
  input  logic [2:0]                 s_axil_arprot,
  input  logic                       s_axil_arvalid,
  output logic                       s_axil_arready,
  output logic [31:0]                s_axil_rdata,
  output logic [1:0]                 s_axil_rresp,
  output logic                       s_axil_rvalid,
  input  logic                       s_axil_rready,

  output logic                       irq_o,

  output logic [AXI_ID_W-1:0]        m_axi_arid,
  output logic [AXI_ADDR_W-1:0]      m_axi_araddr,
  output logic [7:0]                 m_axi_arlen,
  output logic [2:0]                 m_axi_arsize,
  output logic [1:0]                 m_axi_arburst,
  output logic                       m_axi_arlock,
  output logic [3:0]                 m_axi_arcache,
  output logic [2:0]                 m_axi_arprot,
  output logic [3:0]                 m_axi_arqos,
  output logic                       m_axi_arvalid,
  input  logic                       m_axi_arready,
  input  logic [AXI_ID_W-1:0]        m_axi_rid,
  input  logic [AXI_DATA_W-1:0]      m_axi_rdata,
  input  logic [1:0]                 m_axi_rresp,
  input  logic                       m_axi_rlast,
  input  logic                       m_axi_rvalid,
  output logic                       m_axi_rready,

  output logic [AXI_ID_W-1:0]        m_axi_awid,
  output logic [AXI_ADDR_W-1:0]      m_axi_awaddr,
  output logic [7:0]                 m_axi_awlen,
  output logic [2:0]                 m_axi_awsize,
  output logic [1:0]                 m_axi_awburst,
  output logic                       m_axi_awlock,
  output logic [3:0]                 m_axi_awcache,
  output logic [2:0]                 m_axi_awprot,
  output logic [3:0]                 m_axi_awqos,
  output logic                       m_axi_awvalid,
  input  logic                       m_axi_awready,
  output logic [AXI_DATA_W-1:0]      m_axi_wdata,
  output logic [AXI_DATA_W/8-1:0]    m_axi_wstrb,
  output logic                       m_axi_wlast,
  output logic                       m_axi_wvalid,
  input  logic                       m_axi_wready,
  input  logic [AXI_ID_W-1:0]        m_axi_bid,
  input  logic [1:0]                 m_axi_bresp,
  input  logic                       m_axi_bvalid,
  output logic                       m_axi_bready
);
  import kws_npu_pkg::*;
  import kws_model_meta_pkg::*;

  localparam int unsigned EFFECTIVE_DESC_COUNT =
      (DESC_COUNT_P == 0) ? 1 : DESC_COUNT_P;
  localparam int unsigned INPUT_ELEMENTS_CFG =
      INPUT_WIDTH_P * INPUT_HEIGHT_P * INPUT_CHANNELS_P;
  localparam int unsigned INPUT_BYTE_COUNT_CFG = INPUT_ELEMENTS_CFG * 4;
  localparam logic BOOT_PROGRAM_VALID = MODEL_IMAGE_VALID_P &&
                                               (DESC_COUNT_P != 0) &&
                                               (DESC_INIT_FILE_P != "");
  localparam int unsigned ERROR_SOURCES = 10;
`ifdef KWS_NPU_REAL_CIM
  // Production builds define KWS_NPU_REAL_CIM and add the delivered
  // cim_macro_top netlist/RTL to the project.  Simulation defaults to the
  // cycle-aware behavioral model without changing the top-level pin ABI.
  localparam int unsigned CIM_IMPLEMENTATION = 1;
`else
  localparam int unsigned CIM_IMPLEMENTATION = CIM_MACRO_IMPLEMENTATION_P;
`endif

  initial begin
    if ((IMPLEMENTATION_P != `KWS_NPU_IMPL_FPGA) &&
        (IMPLEMENTATION_P != `KWS_NPU_IMPL_ASIC)) begin
      $fatal(1, "kws_npu_top: illegal IMPLEMENTATION_P=%0d",
             IMPLEMENTATION_P);
    end
    if (CIM_MACRO_IMPLEMENTATION_P > 2) begin
      $fatal(1, "kws_npu_top: CIM_MACRO_IMPLEMENTATION_P must be 0, 1 or 2");
    end
    if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC) &&
        ((DESC_INIT_FILE_P != "") ||
         (WEIGHT_INIT_FILE0_P != "") ||
         (WEIGHT_INIT_FILE1_P != "") ||
         (WEIGHT_INIT_FILE2_P != "") ||
         (WEIGHT_INIT_FILE3_P != "") ||
         (PARAM_INIT_FILE0_P != "") ||
         (PARAM_INIT_FILE1_P != "") ||
         (PARAM_INIT_FILE2_P != "") ||
         (PARAM_INIT_FILE3_P != "") ||
         (LUT_INIT_FILE_P != ""))) begin
      $fatal(1,
             "kws_npu_top: ASIC implementation forbids INIT_FILE parameters");
    end
    if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC) &&
        ((INPUT_WIDTH_P != 101) || (INPUT_HEIGHT_P != 40) ||
         (INPUT_CHANNELS_P != 1))) begin
      $fatal(1,
             "kws_npu_top: ASIC v1.2 input profile is fixed at W101/H40/C1");
    end
    if ((AXIL_ADDR_W != 12) || (AXI_ADDR_W != 64) ||
        (AXI_DATA_W != 64) || (AXI_ID_W != 1)) begin
      $fatal(1, "kws_npu_top: v1.2 interface widths are fixed at 12/64/64/1");
    end
    if (DESC_COUNT_P > DESC_DEPTH) begin
      $fatal(1, "kws_npu_top: model descriptor count exceeds ROM depth");
    end
  end

  logic core_rst_ni;

  // CSR/sequencer status and job snapshot.
  logic start_pulse;
  logic abort_pulse;
  logic status_clear_pulse;
  job_cfg_t job_cfg;
  logic irq_enable;
  logic irq_pending;
  logic [1:0] debug_ctrl;
  logic done_sticky;
  logic error_sticky;
  npu_error_event_t error_event_sticky;
  logic sequencer_busy;
  logic sequencer_aborting;
  logic sequencer_fatal;
  npu_ctrl_state_e sequencer_state;
  logic [6:0] current_desc_index;
  logic src_role_is_b;
  logic role_swap_pulse;
  logic completion_valid;
  logic completion_error;
  logic sequencer_error_valid;
  npu_error_event_t sequencer_error;
  logic [31:0] total_cycles;
  logic [31:0] op_cycles;
  logic [31:0] stall_cycles;
  logic [31:0] dma_cycles;
  logic [31:0] nfu_cycles;
  logic [31:0] cim_cycles;
  logic [31:0] postop_cycles;
  logic [31:0] debug_status;

  // Protocol-neutral configuration fabric.  AXI-Lite is only an adapter;
  // descriptor and CSR semantics live below this boundary.
  logic                         cfg_req_valid;
  logic                         cfg_req_ready;
  logic                         cfg_req_write;
  logic [AXIL_ADDR_W-1:0]       cfg_req_addr;
  logic [31:0]                  cfg_req_wdata;
  logic [3:0]                   cfg_req_wstrb;
  logic                         cfg_rsp_valid;
  logic                         cfg_rsp_ready;
  logic [31:0]                  cfg_rsp_rdata;
  logic                         cfg_rsp_error;

  logic                         desc_cfg_req_valid;
  logic                         desc_cfg_req_ready;
  logic                         desc_cfg_req_write;
  logic [AXIL_ADDR_W-1:0]       desc_cfg_req_addr;
  logic [31:0]                  desc_cfg_req_wdata;
  logic [3:0]                   desc_cfg_req_wstrb;
  logic                         desc_cfg_rsp_valid;
  logic                         desc_cfg_rsp_ready;
  logic [31:0]                  desc_cfg_rsp_rdata;
  logic                         desc_cfg_rsp_error;

  logic                         store_cfg_req_valid;
  logic                         store_cfg_req_ready;
  logic                         store_cfg_req_write;
  logic [DESC_INDEX_W-1:0]      store_cfg_desc_index;
  logic [1:0]                   store_cfg_word_index;
  logic [31:0]                  store_cfg_wdata;
  logic [3:0]                   store_cfg_wstrb;
  logic                         store_cfg_rsp_valid;
  logic                         store_cfg_rsp_ready;
  logic [31:0]                  store_cfg_rsp_rdata;
  logic                         store_cfg_rsp_error;
  logic                         store_clear_valid;
  logic                         store_clear_ready;
  logic                         store_commit_valid;
  logic                         store_commit_ready;
  logic                         store_commit_allow;
  logic [DESC_INDEX_W-1:0]      store_commit_count;
  logic [31:0]                  store_commit_program_id;
  logic [7:0]                   store_commit_profile;
  logic [31:0]                  store_commit_expected_model_id;
  logic                         store_commit_rsp_valid;
  logic                         store_commit_rsp_ready;
  logic                         store_commit_rsp_error;
  logic [3:0]                   store_commit_rsp_detail;

  logic                         active_program_valid;
  logic                         active_program_compatible;
  logic                         active_desc_bank;
  logic [DESC_INDEX_W-1:0]      active_desc_count;
  logic [31:0]                  active_program_id;
  logic [7:0]                   active_program_profile;
  logic [31:0]                  active_expected_model_id;
  logic [31:0]                  active_program_generation;
  logic                         staging_desc_bank;

  // Descriptor front end.
  logic fetch_valid;
  logic fetch_ready;
  logic [15:0] fetch_job_id;
  logic [6:0] fetch_desc_index;
  logic fetch_desc_bank;
  logic fetch_src_role_is_b;
  logic [6:0] fetch_desc_count;
  logic desc_req_valid;
  logic desc_req_ready;
  logic desc_req_bank;
  logic [6:0] desc_req_index;
  logic [6:0] desc_req_count;
  logic desc_rsp_valid;
  logic desc_rsp_ready;
  npu_desc_raw_t desc_rsp_raw;
  logic desc_rsp_bounds_error;
  logic decoded_op_valid;
  logic decoded_op_ready;
  logic sequencer_decoded_op_ready;
  op_cmd_t decoded_op;
  logic decode_error_valid;
  logic decode_error_ready;
  logic sequencer_decode_error_ready;
  npu_error_event_t decode_error;
  logic decode_pipeline_busy;

  // Sequencer dispatch and lossless issue fanout.
  logic dispatch_valid;
  logic dispatch_ready;
  op_cmd_t dispatch_cmd;
  logic issue_engine_valid;
  logic issue_engine_ready;
  op_cmd_t issue_engine_cmd;
  logic postop_cfg_valid;
  logic postop_cfg_ready;
  op_cmd_t postop_cfg;
  logic commit_cfg_valid;
  logic commit_cfg_ready;
  op_cmd_t commit_cfg;
  logic issue_busy;

  // Dispatcher/engine command channels.
  logic ctrl_cmd_valid;
  logic ctrl_cmd_ready;
  op_cmd_t ctrl_cmd;
  logic nfu_cmd_valid;
  logic nfu_cmd_ready;
  op_cmd_t nfu_cmd;
  logic cim_dispatch_valid;
  logic cim_dispatch_ready;
  op_cmd_t cim_dispatch_cmd;
  logic dispatch_error_valid;
  logic dispatch_error_ready;
  npu_error_event_t dispatch_error;

  logic active_owner_valid_q;
  npu_engine_e active_owner_q;

  // Engine response/result channels.
  logic ctrl_rsp_valid;
  logic ctrl_rsp_ready;
  engine_rsp_t ctrl_rsp;
  logic ctrl_busy;
  logic nfu_result_valid;
  logic nfu_result_ready;
  eng_result_t nfu_result;
  logic nfu_rsp_valid;
  logic nfu_rsp_ready;
  engine_rsp_t nfu_rsp;
  logic nfu_error_valid;
  logic nfu_error_ready;
  npu_error_event_t nfu_error;
  logic nfu_busy;
  logic cim_result_valid;
  logic cim_result_ready;
  eng_result_t cim_result;
  logic cim_rsp_valid;
  logic cim_rsp_ready;
  engine_rsp_t cim_rsp;
  logic cim_error_valid;
  logic cim_error_ready;
  npu_error_event_t cim_error;
  logic cim_engine_busy;
  logic [31:0] cim_precision_sat_count;
  logic engine_rsp_valid;
  logic engine_rsp_ready;
  engine_rsp_t engine_rsp;
  logic engine_rsp_mux_error_valid;
  logic engine_rsp_mux_error_ready;
  npu_error_event_t engine_rsp_mux_error;
  logic engine_result_valid;
  logic engine_result_ready;
  eng_result_t engine_result;
  logic engine_result_mux_error_valid;
  logic engine_result_mux_error_ready;
  npu_error_event_t engine_result_mux_error;

  // Shared post-processing and commit.
  logic param_result_valid;
  logic param_result_ready;
  eng_result_t param_result;
  logic [3:0][127:0] param_raw;
  logic postop_param_busy;
  logic post_valid;
  logic post_ready;
  post_result_t post_result;
  logic shared_postop_busy;
  logic commit_rsp_valid;
  logic commit_rsp_ready;
  commit_rsp_t commit_rsp;
  logic commit_busy;

  // DMA job-level and raw channels.
  logic sequencer_dma_cmd_valid;
  logic sequencer_dma_cmd_ready;
  npu_dma_cmd_t sequencer_dma_cmd;
  logic sequencer_dma_rsp_valid;
  logic sequencer_dma_rsp_ready;
  npu_dma_rsp_t sequencer_dma_rsp;
  logic raw_dma_cmd_valid;
  logic raw_dma_cmd_ready;
  npu_dma_cmd_t raw_dma_cmd;
  logic raw_dma_rsp_valid;
  logic raw_dma_rsp_ready;
  npu_dma_rsp_t raw_dma_rsp;
  logic dma_job_busy;
  logic raw_dma_busy;
  logic axi_outstanding;
  logic dma_read_valid;
  logic dma_read_ready;
  logic [63:0] dma_read_data;
  logic dma_read_last;
  logic loader_read_valid;
  logic [63:0] loader_read_data;
  logic loader_read_last;
  logic dma_write_valid;
  logic dma_write_ready;
  logic [63:0] dma_write_data;
  logic [7:0] dma_write_strb;
  logic dma_write_last;

  // DMA frontend channels.
  logic input_cfg_valid;
  logic input_cfg_ready;
  logic [63:0] input_cfg_address;
  logic input_loader_busy;
  logic input_read_ready;
  logic input_done_valid;
  logic input_done_ready;
  logic input_done_error;
  logic input_error_valid;
  logic input_error_ready;
  npu_error_event_t input_error;
  logic output_cfg_valid;
  logic output_cfg_ready;
  logic [63:0] output_cfg_address;
  npu_buffer_e output_cfg_buffer;
  logic output_writer_busy;
  logic output_done_valid;
  logic output_done_ready;
  logic output_done_error;
  logic output_error_valid;
  logic output_error_ready;
  npu_error_event_t output_error;
  logic output_dma_stream_valid;
  logic output_dma_stream_ready;
  logic [63:0] output_dma_stream_data;
  logic [7:0] output_dma_stream_strb;
  logic output_dma_stream_last;
  logic raw_dma_kind_valid_q;
  npu_dma_kind_e raw_dma_kind_q;
  logic read_discard_active;
  logic read_drain_done;
  logic write_pad_active;
  logic write_pad_done;
  logic write_last_error;
  logic [2:0] write_beats_sent;
  logic dma_frontend_cleanup;

  // Activation SPAD client and physical ports.
  logic output_spad_rd_valid;
  logic output_spad_rd_ready;
  npu_buffer_e output_spad_rd_buffer;
  logic [3:0] output_spad_rd_lane_valid;
  logic [3:0][12:0] output_spad_rd_addr;
  logic output_spad_rsp_valid;
  logic output_spad_rsp_ready;
  logic [3:0] output_spad_rsp_lane_valid;
  logic [3:0][23:0] output_spad_rsp_data;
  logic output_spad_rsp_bounds_error;
  logic nfu_spad_rd_valid;
  logic nfu_spad_rd_ready;
  npu_buffer_e nfu_spad_rd_buffer;
  logic [3:0] nfu_spad_rd_lane_valid;
  logic [3:0][12:0] nfu_spad_rd_addr;
  logic nfu_spad_rsp_valid;
  logic nfu_spad_rsp_ready;
  logic [3:0] nfu_spad_rsp_lane_valid;
  logic [3:0][23:0] nfu_spad_rsp_data;
  logic nfu_spad_rsp_bounds_error;
  logic nfu_spad_role;
  logic cim_spad_rd_valid;
  logic cim_spad_rd_ready;
  npu_buffer_e cim_spad_rd_buffer;
  logic [3:0] cim_spad_rd_lane_valid;
  logic [3:0][12:0] cim_spad_rd_addr;
  logic cim_spad_rsp_valid;
  logic cim_spad_rsp_ready;
  logic [3:0] cim_spad_rsp_lane_valid;
  logic [3:0][23:0] cim_spad_rsp_data;
  logic cim_spad_rsp_bounds_error;
  logic input_spad_wr_valid;
  logic input_spad_wr_ready;
  npu_buffer_e input_spad_wr_buffer;
  logic [3:0] input_spad_wr_lane_valid;
  logic [3:0][12:0] input_spad_wr_addr;
  logic [3:0][23:0] input_spad_wr_data;
  logic input_spad_wr_commit;
  logic input_spad_wr_bounds_error;
  logic postop_spad_wr_valid;
  logic postop_spad_wr_ready;
  npu_buffer_e postop_spad_wr_buffer;
  logic [3:0] postop_spad_wr_lane_valid;
  logic [3:0][12:0] postop_spad_wr_addr;
  logic [3:0][23:0] postop_spad_wr_data;
  logic postop_spad_wr_commit;
  logic postop_spad_wr_bounds_error;
  logic [1:0] spad_read_owner;
  logic [1:0] spad_write_owner;
  logic spad_role;
  logic physical_spad_rd_valid;
  logic physical_spad_rd_ready;
  npu_buffer_e physical_spad_rd_buffer;
  logic [3:0] physical_spad_rd_lane_valid;
  logic [3:0][12:0] physical_spad_rd_addr;
  logic physical_spad_rsp_valid;
  logic physical_spad_rsp_ready;
  logic [3:0] physical_spad_rsp_lane_valid;
  logic [3:0][23:0] physical_spad_rsp_data;
  logic physical_spad_rsp_bounds_error;
  logic physical_spad_wr_valid;
  logic physical_spad_wr_ready;
  npu_buffer_e physical_spad_wr_buffer;
  logic [3:0] physical_spad_wr_lane_valid;
  logic [3:0][12:0] physical_spad_wr_addr;
  logic [3:0][23:0] physical_spad_wr_data;
  logic physical_spad_wr_commit;
  logic physical_spad_wr_bounds_error;
  logic physical_spad_bounds_error;
  logic spad_router_error_valid;
  logic spad_router_error_ready;
  npu_error_event_t spad_router_error;
  logic spad_router_busy;

  // Model SRAM physical ports and two-client routers.
  logic nfu_weight_req_valid;
  logic nfu_weight_req_ready;
  logic [8:0] nfu_weight_req_row;
  logic nfu_weight_rsp_valid;
  logic nfu_weight_rsp_ready;
  logic [127:0] nfu_weight_rsp_data;
  logic cim_weight_req_valid;
  logic cim_weight_req_ready;
  logic [8:0] cim_weight_req_row;
  logic cim_weight_rsp_valid;
  logic cim_weight_rsp_ready;
  logic [127:0] cim_weight_rsp_data;
  logic model_weight_req_valid;
  logic model_weight_req_ready;
  logic [8:0] model_weight_req_row;
  logic model_weight_rsp_valid;
  logic model_weight_rsp_ready;
  logic [127:0] model_weight_rsp_data;
  logic weight_router_error_valid;
  logic weight_router_error_ready;
  npu_error_event_t weight_router_error;
  logic weight_router_busy;
  logic cim_weight_fetch_busy;

  logic postop_param_req_valid;
  logic postop_param_req_ready;
  logic [PARAM_ROW_W-1:0] postop_param_req_row;
  logic postop_param_rsp_valid;
  logic postop_param_rsp_ready;
  logic [511:0] postop_param_rsp_data;
  logic cim_param_req_valid;
  logic cim_param_req_ready;
  logic [PARAM_ROW_W-1:0] cim_param_req_row;
  logic cim_param_rsp_valid;
  logic cim_param_rsp_ready;
  logic [511:0] cim_param_rsp_data;
  logic model_param_req_valid;
  logic model_param_req_ready;
  logic [PARAM_ROW_W-1:0] model_param_req_row;
  logic model_param_rsp_valid;
  logic model_param_rsp_ready;
  logic [511:0] model_param_rsp_data;
  logic param_router_error_valid;
  logic param_router_error_ready;
  npu_error_event_t param_router_error;
  logic param_router_busy;
  logic cim_param_fetch_busy;
  logic lut_req_valid;
  logic lut_req_ready;
  logic [3:0][7:0] lut_req_addr;
  logic [3:0] lut_req_lane_valid;
  logic lut_rsp_valid;
  logic lut_rsp_ready;
  logic [3:0][7:0] lut_rsp_data;

  // CIM command pre-parameter and line interfaces.
  logic cim_launch_valid;
  logic cim_launch_ready;
  logic cim_engine_cmd_ready;
  op_cmd_t cim_launch_cmd;
  logic signed [15:0] cim_pre_mult;
  logic [5:0] cim_pre_shift;
  npu_round_e cim_pre_round;
  logic cim_spad_line_req_valid;
  logic cim_spad_line_req_ready;
  npu_buffer_e cim_spad_line_buffer;
  logic [12:0] cim_spad_line_position;
  logic [10:0] cim_spad_line_channel_base;
  logic [12:0] cim_spad_line_row_base;
  logic [6:0] cim_spad_line_valid_count;
  logic cim_spad_line_spatial;
  op_cmd_t cim_spad_line_cmd;
  logic [6:0] cim_spad_line_output_w;
  logic [5:0] cim_spad_line_output_h;
  logic [10:0] cim_spad_line_k_base;
  logic cim_spad_line_rsp_valid;
  logic cim_spad_line_rsp_ready;
  logic [CIM_N-1:0][23:0] cim_spad_line_rsp_data;
  logic cim_spad_line_rsp_fast_a8;
  logic [CIM_XIN_W-1:0] cim_spad_line_rsp_xin;
  logic cim_spad_line_rsp_error;
  npu_error_event_t cim_spad_line_rsp_error_event;
  logic cim_spad_line_busy;
  logic cim_point_line_req_ready;
  logic cim_point_line_rsp_valid;
  logic cim_point_line_rsp_ready;
  logic [CIM_N-1:0][23:0] cim_point_line_rsp_data;
  logic cim_point_line_rsp_error;
  logic cim_point_line_busy;
  logic cim_spatial_line_req_ready;
  logic cim_spatial_line_rsp_valid;
  logic cim_spatial_line_rsp_ready;
  logic [CIM_N-1:0][23:0] cim_spatial_line_rsp_data;
  logic [CIM_N-1:0] cim_spatial_line_rsp_padding;
  logic cim_spatial_line_rsp_error;
  npu_error_event_t cim_spatial_line_rsp_error_event;
  logic cim_spatial_line_busy;
  logic cim_header_fast_select;
  logic cim_header_line_req_ready;
  logic cim_header_line_rsp_valid;
  logic cim_header_line_rsp_ready;
  logic [CIM_XIN_W-1:0] cim_header_line_rsp_xin;
  logic [6:0] cim_header_line_rsp_valid_count;
  logic [CIM_N-1:0] cim_header_line_rsp_padding;
  logic [6:0] cim_header_line_rsp_w;
  logic [5:0] cim_header_line_rsp_h;
  logic cim_header_line_rsp_unsupported;
  logic cim_header_line_rsp_error;
  npu_error_event_t cim_header_line_rsp_error_event;
  logic [31:0] cim_header_line_sat_count;
  logic cim_header_line_busy;
  logic cim_header_spad_rd_valid;
  logic cim_header_spad_rd_ready;
  npu_buffer_e cim_header_spad_rd_buffer;
  logic [3:0] cim_header_spad_rd_lane_valid;
  logic [3:0][12:0] cim_header_spad_rd_addr;
  logic cim_header_spad_rsp_ready;
  logic cim_point_spad_rd_valid;
  logic cim_point_spad_rd_ready;
  npu_buffer_e cim_point_spad_rd_buffer;
  logic [3:0] cim_point_spad_rd_lane_valid;
  logic [3:0][12:0] cim_point_spad_rd_addr;
  logic cim_point_spad_rsp_ready;
  logic cim_spatial_spad_rd_valid;
  logic cim_spatial_spad_rd_ready;
  npu_buffer_e cim_spatial_spad_rd_buffer;
  logic [3:0] cim_spatial_spad_rd_lane_valid;
  logic [3:0][12:0] cim_spatial_spad_rd_addr;
  logic cim_spatial_spad_rsp_ready;
  logic cim_weight_line_req_valid;
  logic cim_weight_line_req_ready;
  logic [12:0] cim_weight_line_base;
  logic [3:0] cim_weight_line_oc_group;
  logic [4:0] cim_weight_line_k_tile;
  logic [6:0] cim_weight_line_valid_count;
  logic [10:0] cim_weight_line_k_total;
  logic [5:0] cim_weight_line_cout;
  logic cim_weight_line_rsp_valid;
  logic cim_weight_line_rsp_ready;
  logic [CIM_M-1:0][CIM_N-1:0][7:0] cim_weight_line_rsp_data;
  logic cim_weight_line_rsp_error;

  // CIM macro adapter boundary.
  logic adapter_flush;
  logic adapter_prog_req_valid;
  logic adapter_prog_req_ready;
  logic [CIM_GLOBAL_ADDR_W-1:0] adapter_prog_addr;
  logic [CIM_PROG_W-1:0] adapter_prog_data;
  logic [CIM_PROG_BE_W-1:0] adapter_prog_bwen;
  logic adapter_prog_rsp_valid;
  logic adapter_prog_rsp_ready;
  npu_error_e adapter_prog_rsp_status;
  logic [3:0] adapter_prog_rsp_macro_code;
  logic adapter_compute_cmd_valid;
  logic adapter_compute_cmd_ready;
  logic [4:0] adapter_compute_row;
  logic [7:0] adapter_compute_reuse_count;
  logic [4:0] adapter_compute_expected_results;
  logic adapter_xin_valid;
  logic adapter_xin_ready;
  logic [CIM_XIN_W-1:0] adapter_xin;
  logic adapter_result_valid;
  logic adapter_result_ready;
  logic [CIM_M-1:0][39:0] adapter_result_data;
  logic [4:0] adapter_result_index;
  logic adapter_result_last;
  logic adapter_compute_rsp_valid;
  logic adapter_compute_rsp_ready;
  npu_error_e adapter_compute_rsp_status;
  logic [3:0] adapter_compute_rsp_macro_code;
  logic [4:0] adapter_compute_rsp_result_count;
  logic adapter_busy;
  logic macro_cim_en;
  logic [4:0] macro_cim_row;
  logic [CIM_XIN_W-1:0] macro_xin;
  logic macro_wsignd;
  logic [7:0] macro_reuse;
  logic macro_compute_ready;
  logic [CIM_ACC_OUT_W-1:0] macro_acc_out;
  logic macro_acc_valid;
  logic macro_compute_done;
  logic macro_global_en;
  logic macro_global_mode;
  logic [CIM_GLOBAL_ADDR_W-1:0] macro_global_addr;
  logic [CIM_PROG_W-1:0] macro_global_data;
  logic [CIM_PROG_BE_W-1:0] macro_global_bwen;
  logic macro_global_ready;
  logic macro_global_done;
  logic [1:0] macro_mux_sel;
  logic [$clog2(CIM_ICP_N)-1:0] macro_dbg_icp_sel;
  logic macro_sd;
  logic macro_slp;
  logic [7:0] macro_rt;
  logic [7:0] macro_wt;
  logic [3:0] macro_tm;
  logic macro_err_valid;
  logic [3:0] macro_err_code;
  logic [CIM_M*4-1:0] macro_gread_data;
  logic macro_gread_valid;
  logic macro_all_aligned;
  logic macro_dbg_aligned;
  logic macro_dbg_grant;
  logic macro_dbg_seen;
  logic [7:0] macro_dbg_conflicts;

  // Runtime error aggregation.
  logic [ERROR_SOURCES-1:0] error_src_valid;
  logic [ERROR_SOURCES-1:0] error_src_ready;
  npu_error_event_t error_src_event [ERROR_SOURCES-1:0];
  logic runtime_error_valid;
  logic runtime_error_ready;
  npu_error_event_t runtime_error;
  logic barrier_ok;
  logic drain_ok;
  logic stall_any;
  logic compute_abort_cleanup;
  logic compute_abort_q;
  logic aborting_prev_q;
  npu_ctrl_state_e sequencer_state_prev_q;
  logic macro_quiescent;
  logic macro_prog_inflight_q;
  logic macro_compute_inflight_q;
  logic macro_compute_done_seen_q;
  logic [2:0] macro_tail_guard_q;

  function automatic logic is_compute_phase(input npu_ctrl_state_e state);
    return (state == CTRL_FETCH) || (state == CTRL_DECODE) ||
           (state == CTRL_DISPATCH) || (state == CTRL_RUN) ||
           (state == CTRL_BARRIER);
  endfunction

  npu_reset_sync u_reset_sync (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .core_rst_ni_o  (core_rst_ni)
  );

  assign active_program_compatible = active_program_valid &&
      MODEL_IMAGE_VALID_P && (active_expected_model_id == MODEL_ID_P) &&
      (active_program_profile == MODEL_PROFILE_P);

  npu_axil_adapter #(
    .ADDR_W (AXIL_ADDR_W)
  ) u_axil_adapter (
    .clk_i               (clk_i),
    .rst_ni              (core_rst_ni),
    .s_axil_awaddr       (s_axil_awaddr),
    .s_axil_awprot       (s_axil_awprot),
    .s_axil_awvalid      (s_axil_awvalid),
    .s_axil_awready      (s_axil_awready),
    .s_axil_wdata        (s_axil_wdata),
    .s_axil_wstrb        (s_axil_wstrb),
    .s_axil_wvalid       (s_axil_wvalid),
    .s_axil_wready       (s_axil_wready),
    .s_axil_bresp        (s_axil_bresp),
    .s_axil_bvalid       (s_axil_bvalid),
    .s_axil_bready       (s_axil_bready),
    .s_axil_araddr       (s_axil_araddr),
    .s_axil_arprot       (s_axil_arprot),
    .s_axil_arvalid      (s_axil_arvalid),
    .s_axil_arready      (s_axil_arready),
    .s_axil_rdata        (s_axil_rdata),
    .s_axil_rresp        (s_axil_rresp),
    .s_axil_rvalid       (s_axil_rvalid),
    .s_axil_rready       (s_axil_rready),
    .cfg_req_valid_o     (cfg_req_valid),
    .cfg_req_ready_i     (cfg_req_ready),
    .cfg_req_write_o     (cfg_req_write),
    .cfg_req_addr_o      (cfg_req_addr),
    .cfg_req_wdata_o     (cfg_req_wdata),
    .cfg_req_wstrb_o     (cfg_req_wstrb),
    .cfg_rsp_valid_i     (cfg_rsp_valid),
    .cfg_rsp_ready_o     (cfg_rsp_ready),
    .cfg_rsp_rdata_i     (cfg_rsp_rdata),
    .cfg_rsp_error_i     (cfg_rsp_error)
  );

  npu_cfg_core #(
    .ADDR_W (AXIL_ADDR_W)
  ) u_cfg_core (
    .clk_i                        (clk_i),
    .rst_ni                       (core_rst_ni),
    .cfg_req_valid_i              (cfg_req_valid),
    .cfg_req_ready_o              (cfg_req_ready),
    .cfg_req_write_i              (cfg_req_write),
    .cfg_req_addr_i               (cfg_req_addr),
    .cfg_req_wdata_i              (cfg_req_wdata),
    .cfg_req_wstrb_i              (cfg_req_wstrb),
    .cfg_rsp_valid_o              (cfg_rsp_valid),
    .cfg_rsp_ready_i              (cfg_rsp_ready),
    .cfg_rsp_rdata_o              (cfg_rsp_rdata),
    .cfg_rsp_error_o              (cfg_rsp_error),
    .desc_cfg_req_valid_o         (desc_cfg_req_valid),
    .desc_cfg_req_ready_i         (desc_cfg_req_ready),
    .desc_cfg_req_write_o         (desc_cfg_req_write),
    .desc_cfg_req_addr_o          (desc_cfg_req_addr),
    .desc_cfg_req_wdata_o         (desc_cfg_req_wdata),
    .desc_cfg_req_wstrb_o         (desc_cfg_req_wstrb),
    .desc_cfg_rsp_valid_i         (desc_cfg_rsp_valid),
    .desc_cfg_rsp_ready_o         (desc_cfg_rsp_ready),
    .desc_cfg_rsp_rdata_i         (desc_cfg_rsp_rdata),
    .desc_cfg_rsp_error_i         (desc_cfg_rsp_error),
    .model_valid_i                (MODEL_IMAGE_VALID_P),
    .model_id_i                   (MODEL_ID_P),
    .model_profile_i              (MODEL_PROFILE_P),
    .active_program_valid_i       (active_program_valid),
    .active_program_compatible_i  (active_program_compatible),
    .active_desc_bank_i           (active_desc_bank),
    .active_desc_count_i          (active_desc_count),
    .active_generation_i          (active_program_generation),
    .active_program_id_i          (active_program_id),
    .busy_i                       (sequencer_busy),
    .aborting_i                   (sequencer_aborting),
    .fatal_i                      (sequencer_fatal),
    .completion_valid_i           (completion_valid),
    .completion_error_i           (completion_error),
    .error_event_valid_i          (sequencer_error_valid),
    .error_event_i                (sequencer_error),
    .total_cycles_i               (total_cycles),
    .op_cycles_i                  (op_cycles),
    .stall_cycles_i               (stall_cycles),
    .desc_index_i                 (current_desc_index),
    .dma_cycles_i                 (dma_cycles),
    .nfu_cycles_i                 (nfu_cycles),
    .cim_cycles_i                 (cim_cycles),
    .postop_cycles_i              (postop_cycles),
    .debug_status_i               (debug_status),
    .start_pulse_o                (start_pulse),
    .abort_pulse_o                (abort_pulse),
    .status_clear_pulse_o         (status_clear_pulse),
    .job_cfg_o                    (job_cfg),
    .irq_o                        (irq_o),
    .irq_enable_o                 (irq_enable),
    .irq_pending_o                (irq_pending),
    .debug_ctrl_o                 (debug_ctrl),
    .done_sticky_o                (done_sticky),
    .error_sticky_o               (error_sticky),
    .error_event_sticky_o         (error_event_sticky)
  );

  descriptor_cfg_regs #(
    .ADDR_W (AXIL_ADDR_W)
  ) u_descriptor_cfg (
    .clk_i                              (clk_i),
    .rst_ni                             (core_rst_ni),
    .cfg_req_valid_i                    (desc_cfg_req_valid),
    .cfg_req_ready_o                    (desc_cfg_req_ready),
    .cfg_req_write_i                    (desc_cfg_req_write),
    .cfg_req_addr_i                     (desc_cfg_req_addr),
    .cfg_req_wdata_i                    (desc_cfg_req_wdata),
    .cfg_req_wstrb_i                    (desc_cfg_req_wstrb),
    .cfg_rsp_valid_o                    (desc_cfg_rsp_valid),
    .cfg_rsp_ready_i                    (desc_cfg_rsp_ready),
    .cfg_rsp_rdata_o                    (desc_cfg_rsp_rdata),
    .cfg_rsp_error_o                    (desc_cfg_rsp_error),
    .model_valid_i                      (MODEL_IMAGE_VALID_P),
    .model_id_i                         (MODEL_ID_P),
    .model_profile_i                    (MODEL_PROFILE_P),
    .busy_i                             (sequencer_busy),
    .aborting_i                         (sequencer_aborting),
    .fatal_i                            (sequencer_fatal),
    .store_cfg_req_valid_o              (store_cfg_req_valid),
    .store_cfg_req_ready_i              (store_cfg_req_ready),
    .store_cfg_req_write_o              (store_cfg_req_write),
    .store_cfg_desc_index_o             (store_cfg_desc_index),
    .store_cfg_word_index_o             (store_cfg_word_index),
    .store_cfg_wdata_o                  (store_cfg_wdata),
    .store_cfg_wstrb_o                  (store_cfg_wstrb),
    .store_cfg_rsp_valid_i              (store_cfg_rsp_valid),
    .store_cfg_rsp_ready_o              (store_cfg_rsp_ready),
    .store_cfg_rsp_rdata_i              (store_cfg_rsp_rdata),
    .store_cfg_rsp_error_i              (store_cfg_rsp_error),
    .store_clear_valid_o                (store_clear_valid),
    .store_clear_ready_i                (store_clear_ready),
    .store_commit_valid_o               (store_commit_valid),
    .store_commit_ready_i               (store_commit_ready),
    .store_commit_allow_o               (store_commit_allow),
    .store_commit_count_o               (store_commit_count),
    .store_commit_program_id_o          (store_commit_program_id),
    .store_commit_profile_o             (store_commit_profile),
    .store_commit_expected_model_id_o   (store_commit_expected_model_id),
    .store_commit_rsp_valid_i           (store_commit_rsp_valid),
    .store_commit_rsp_ready_o           (store_commit_rsp_ready),
    .store_commit_rsp_error_i           (store_commit_rsp_error),
    .store_commit_rsp_detail_i          (store_commit_rsp_detail),
    .active_program_valid_i             (active_program_valid),
    .active_bank_i                      (active_desc_bank),
    .active_desc_count_i                (active_desc_count),
    .active_program_id_i                (active_program_id),
    .active_profile_i                   (active_program_profile),
    .active_expected_model_id_i         (active_expected_model_id),
    .active_generation_i                (active_program_generation)
  );

  job_sequencer #(
    .INPUT_BYTE_COUNT (INPUT_BYTE_COUNT_CFG)
  ) u_sequencer (
    .clk_i                    (clk_i),
    .rst_ni                   (core_rst_ni),
    .start_pulse_i            (start_pulse),
    .job_cfg_i                (job_cfg),
    .soft_abort_pulse_i       (abort_pulse),
    .dma_cmd_valid_o          (sequencer_dma_cmd_valid),
    .dma_cmd_ready_i          (sequencer_dma_cmd_ready),
    .dma_cmd_o                (sequencer_dma_cmd),
    .dma_rsp_valid_i          (sequencer_dma_rsp_valid),
    .dma_rsp_ready_o          (sequencer_dma_rsp_ready),
    .dma_rsp_i                (sequencer_dma_rsp),
    .fetch_valid_o            (fetch_valid),
    .fetch_ready_i            (fetch_ready),
    .fetch_job_id_o           (fetch_job_id),
    .fetch_desc_index_o       (fetch_desc_index),
    .fetch_desc_bank_o        (fetch_desc_bank),
    .fetch_src_role_is_b_o    (fetch_src_role_is_b),
    .fetch_desc_count_o       (fetch_desc_count),
    .decoded_op_valid_i       (decoded_op_valid),
    .decoded_op_ready_o       (sequencer_decoded_op_ready),
    .decoded_op_i             (decoded_op),
    .decode_error_valid_i     (decode_error_valid),
    .decode_error_ready_o     (sequencer_decode_error_ready),
    .decode_error_i           (decode_error),
    .dispatch_valid_o         (dispatch_valid),
    .dispatch_ready_i         (dispatch_ready),
    .dispatch_cmd_o           (dispatch_cmd),
    .engine_rsp_valid_i       (engine_rsp_valid),
    .engine_rsp_ready_o       (engine_rsp_ready),
    .engine_rsp_i             (engine_rsp),
    .commit_rsp_valid_i       (commit_rsp_valid),
    .commit_rsp_ready_o       (commit_rsp_ready),
    .commit_rsp_i             (commit_rsp),
    .runtime_error_valid_i    (runtime_error_valid),
    .runtime_error_ready_o    (runtime_error_ready),
    .runtime_error_i          (runtime_error),
    .barrier_ok_i             (barrier_ok),
    .drain_ok_i               (drain_ok),
    .stall_any_i              (stall_any),
    .dma_active_i             (dma_job_busy || raw_dma_busy),
    .nfu_active_i             (nfu_busy),
    .cim_active_i             (cim_engine_busy || adapter_busy),
    .postop_active_i          (postop_param_busy || shared_postop_busy ||
                               commit_busy),
    .busy_o                   (sequencer_busy),
    .aborting_o               (sequencer_aborting),
    .fatal_o                  (sequencer_fatal),
    .state_o                  (sequencer_state),
    .current_desc_index_o     (current_desc_index),
    .src_role_is_b_o          (src_role_is_b),
    .role_swap_pulse_o        (role_swap_pulse),
    .completion_valid_o       (completion_valid),
    .completion_error_o       (completion_error),
    .error_event_valid_o      (sequencer_error_valid),
    .error_event_o            (sequencer_error),
    .total_cycles_o           (total_cycles),
    .op_cycles_o              (op_cycles),
    .stall_cycles_o           (stall_cycles),
    .dma_cycles_o             (dma_cycles),
    .nfu_cycles_o             (nfu_cycles),
    .cim_cycles_o             (cim_cycles),
    .postop_cycles_o          (postop_cycles)
  );

  descriptor_store #(
    .IMPLEMENTATION_P         (IMPLEMENTATION_P),
    .BOOT_INIT_FILE          (DESC_INIT_FILE_P),
    .BOOT_PROGRAM_VALID      (BOOT_PROGRAM_VALID),
    .BOOT_DESC_COUNT         (DESC_COUNT_P),
    .BOOT_PROGRAM_ID         (32'h0000_0000),
    .BOOT_PROFILE            (MODEL_PROFILE_P),
    .BOOT_EXPECTED_MODEL_ID  (MODEL_ID_P)
  ) u_descriptor_store (
    .clk_i                        (clk_i),
    .rst_ni                       (core_rst_ni),
    .cfg_req_valid_i              (store_cfg_req_valid),
    .cfg_req_ready_o              (store_cfg_req_ready),
    .cfg_req_write_i              (store_cfg_req_write),
    .cfg_desc_index_i             (store_cfg_desc_index),
    .cfg_word_index_i             (store_cfg_word_index),
    .cfg_wdata_i                  (store_cfg_wdata),
    .cfg_wstrb_i                  (store_cfg_wstrb),
    .cfg_rsp_valid_o              (store_cfg_rsp_valid),
    .cfg_rsp_ready_i              (store_cfg_rsp_ready),
    .cfg_rsp_rdata_o              (store_cfg_rsp_rdata),
    .cfg_rsp_error_o              (store_cfg_rsp_error),
    .staging_clear_valid_i        (store_clear_valid),
    .staging_clear_ready_o        (store_clear_ready),
    .commit_req_valid_i           (store_commit_valid),
    .commit_req_ready_o           (store_commit_ready),
    .commit_allow_i               (store_commit_allow),
    .commit_desc_count_i          (store_commit_count),
    .commit_program_id_i          (store_commit_program_id),
    .commit_profile_i             (store_commit_profile),
    .commit_expected_model_id_i   (store_commit_expected_model_id),
    .current_model_id_i           (MODEL_ID_P),
    .commit_rsp_valid_o           (store_commit_rsp_valid),
    .commit_rsp_ready_i           (store_commit_rsp_ready),
    .commit_rsp_error_o           (store_commit_rsp_error),
    .commit_rsp_detail_o          (store_commit_rsp_detail),
    .active_program_valid_o       (active_program_valid),
    .active_bank_o                (active_desc_bank),
    .active_desc_count_o          (active_desc_count),
    .active_program_id_o          (active_program_id),
    .active_profile_o             (active_program_profile),
    .active_expected_model_id_o   (active_expected_model_id),
    .active_generation_o          (active_program_generation),
    .staging_bank_o               (staging_desc_bank),
    .exec_req_valid_i             (desc_req_valid),
    .exec_req_ready_o             (desc_req_ready),
    .exec_req_bank_i              (desc_req_bank),
    .exec_req_count_i             (desc_req_count),
    .exec_req_index_i             (desc_req_index),
    .exec_rsp_valid_o             (desc_rsp_valid),
    .exec_rsp_ready_i             (desc_rsp_ready),
    .exec_rsp_raw_o               (desc_rsp_raw),
    .exec_rsp_bounds_error_o      (desc_rsp_bounds_error)
  );

  desc_fetch_decode u_desc_fetch_decode (
    .clk_i                     (clk_i),
    .rst_ni                    (core_rst_ni),
    .fetch_valid_i             (fetch_valid),
    .fetch_ready_o             (fetch_ready),
    .fetch_job_id_i            (fetch_job_id),
    .fetch_desc_index_i        (fetch_desc_index),
    .fetch_desc_bank_i         (fetch_desc_bank),
    .fetch_src_role_is_b_i     (fetch_src_role_is_b),
    .fetch_desc_count_i        (fetch_desc_count),
    .desc_req_valid_o          (desc_req_valid),
    .desc_req_ready_i          (desc_req_ready),
    .desc_req_bank_o           (desc_req_bank),
    .desc_req_index_o          (desc_req_index),
    .desc_req_count_o          (desc_req_count),
    .desc_rsp_valid_i          (desc_rsp_valid),
    .desc_rsp_ready_o          (desc_rsp_ready),
    .desc_rsp_raw_i            (desc_rsp_raw),
    .desc_rsp_bounds_error_i   (desc_rsp_bounds_error),
    .op_valid_o                (decoded_op_valid),
    .op_ready_i                (decoded_op_ready),
    .op_o                      (decoded_op),
    .err_valid_o               (decode_error_valid),
    .err_ready_i               (decode_error_ready),
    .err_o                     (decode_error)
  );

  op_issue_fanout u_issue_fanout (
    .clk_i               (clk_i),
    .rst_ni              (core_rst_ni),
    .flush_i             (sequencer_aborting),
    .cmd_valid_i         (dispatch_valid),
    .cmd_ready_o         (dispatch_ready),
    .cmd_i               (dispatch_cmd),
    .engine_cmd_valid_o  (issue_engine_valid),
    .engine_cmd_ready_i  (issue_engine_ready),
    .engine_cmd_o        (issue_engine_cmd),
    .postop_cfg_valid_o  (postop_cfg_valid),
    .postop_cfg_ready_i  (postop_cfg_ready),
    .postop_cfg_o        (postop_cfg),
    .commit_cfg_valid_o  (commit_cfg_valid),
    .commit_cfg_ready_i  (commit_cfg_ready),
    .commit_cfg_o        (commit_cfg),
    .busy_o              (issue_busy)
  );

  op_dispatcher u_dispatcher (
    .cmd_valid_i       (issue_engine_valid),
    .cmd_ready_o       (issue_engine_ready),
    .cmd_i             (issue_engine_cmd),
    .ctrl_cmd_valid_o  (ctrl_cmd_valid),
    .ctrl_cmd_ready_i  (ctrl_cmd_ready),
    .ctrl_cmd_o        (ctrl_cmd),
    .nfu_cmd_valid_o   (nfu_cmd_valid),
    .nfu_cmd_ready_i   (nfu_cmd_ready),
    .nfu_cmd_o         (nfu_cmd),
    .cim_cmd_valid_o   (cim_dispatch_valid),
    .cim_cmd_ready_i   (cim_dispatch_ready),
    .cim_cmd_o         (cim_dispatch_cmd),
    .err_valid_o       (dispatch_error_valid),
    .err_ready_i       (dispatch_error_ready),
    .err_o             (dispatch_error)
  );

  always_ff @(posedge clk_i or negedge core_rst_ni) begin
    if (!core_rst_ni) begin
      active_owner_valid_q <= 1'b0;
      active_owner_q       <= ENG_CTRL;
    end else begin
      if (dispatch_valid && dispatch_ready) begin
        active_owner_valid_q <= 1'b1;
        active_owner_q       <= dispatch_cmd.desc.engine;
      end else if ((sequencer_state == CTRL_IDLE) ||
                   (sequencer_state == CTRL_INPUT_DMA) ||
                   (sequencer_state == CTRL_FETCH) ||
                   (sequencer_state == CTRL_DECODE) ||
                   (sequencer_state == CTRL_OUTPUT_DMA) ||
                   (sequencer_state == CTRL_COMPLETE)) begin
        active_owner_valid_q <= 1'b0;
      end
    end
  end

  // Physical Macro operations survive a local adapter flush. Track actual
  // accepted pin-level launches through completion so DRAIN cannot mistake an
  // early-ready indication for quiescence.  After compute-done, require four
  // quiet cycles; this covers the documented three-cycle acc_out tail and is
  // restarted by any later acc_valid pulse.
  always_ff @(posedge clk_i or negedge core_rst_ni) begin
    if (!core_rst_ni) begin
      macro_prog_inflight_q         <= 1'b0;
      macro_compute_inflight_q      <= 1'b0;
      macro_compute_done_seen_q     <= 1'b0;
      macro_tail_guard_q            <= 3'b0;
    end else begin
      if (macro_global_en) begin
        macro_prog_inflight_q <= 1'b1;
      end
      if (macro_global_done) begin
        macro_prog_inflight_q <= 1'b0;
      end

      if (macro_cim_en) begin
        macro_compute_inflight_q  <= 1'b1;
        macro_compute_done_seen_q <= 1'b0;
        macro_tail_guard_q        <= 3'b0;
      end
      if (macro_compute_done && macro_compute_inflight_q) begin
        macro_compute_done_seen_q <= 1'b1;
        macro_tail_guard_q        <= 3'd4;
      end else if (macro_compute_done_seen_q) begin
        if (macro_acc_valid) begin
          macro_tail_guard_q <= 3'd4;
        end else if (macro_tail_guard_q != 0) begin
          macro_tail_guard_q <= macro_tail_guard_q - 1'b1;
        end else begin
          macro_compute_inflight_q  <= 1'b0;
          macro_compute_done_seen_q <= 1'b0;
        end
      end
    end
  end

  ctrl_engine u_ctrl_engine (
    .clk_i         (clk_i),
    .rst_ni        (core_rst_ni),
    .cmd_valid_i  (ctrl_cmd_valid),
    .cmd_ready_o  (ctrl_cmd_ready),
    .cmd_i        (ctrl_cmd),
    .rsp_valid_o  (ctrl_rsp_valid),
    .rsp_ready_i  (ctrl_rsp_ready),
    .rsp_o        (ctrl_rsp),
    .busy_o       (ctrl_busy)
  );

  nfu_core u_nfu (
    .clk_i                       (clk_i),
    .rst_ni                      (core_rst_ni),
    .flush_i                     (compute_abort_cleanup),
    .busy_o                      (nfu_busy),
    .op_cmd_valid_i              (nfu_cmd_valid),
    .op_cmd_ready_o              (nfu_cmd_ready),
    .op_cmd_i                    (nfu_cmd),
    .eng_result_valid_o          (nfu_result_valid),
    .eng_result_ready_i          (nfu_result_ready),
    .eng_result_o                (nfu_result),
    .engine_rsp_valid_o          (nfu_rsp_valid),
    .engine_rsp_ready_i          (nfu_rsp_ready),
    .engine_rsp_o                (nfu_rsp),
    .err_valid_o                 (nfu_error_valid),
    .err_ready_i                 (nfu_error_ready),
    .err_o                       (nfu_error),
    .spad_src_role_is_b_o        (nfu_spad_role),
    .spad_rd_req_valid_o         (nfu_spad_rd_valid),
    .spad_rd_req_ready_i         (nfu_spad_rd_ready),
    .spad_rd_buffer_o            (nfu_spad_rd_buffer),
    .spad_rd_lane_valid_o        (nfu_spad_rd_lane_valid),
    .spad_rd_addr_o              (nfu_spad_rd_addr),
    .spad_rd_rsp_valid_i         (nfu_spad_rsp_valid),
    .spad_rd_rsp_ready_o         (nfu_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i    (nfu_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i          (nfu_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i  (nfu_spad_rsp_bounds_error),
    .weight_req_valid_o          (nfu_weight_req_valid),
    .weight_req_ready_i          (nfu_weight_req_ready),
    .weight_req_row_o            (nfu_weight_req_row),
    .weight_rsp_valid_i          (nfu_weight_rsp_valid),
    .weight_rsp_ready_o          (nfu_weight_rsp_ready),
    .weight_rsp_data_i           (nfu_weight_rsp_data)
  );

  cim_cmd_param_fetch u_cim_cmd_param_fetch (
    .clk_i             (clk_i),
    .rst_ni            (core_rst_ni),
    .flush_i           (compute_abort_cleanup),
    .cmd_valid_i       (cim_dispatch_valid),
    .cmd_ready_o       (cim_dispatch_ready),
    .cmd_i             (cim_dispatch_cmd),
    .launch_valid_o    (cim_launch_valid),
    .launch_ready_i    (cim_launch_ready),
    .launch_cmd_o      (cim_launch_cmd),
    .cim_pre_mult_o    (cim_pre_mult),
    .cim_pre_shift_o   (cim_pre_shift),
    .cim_pre_round_o   (cim_pre_round),
    .param_req_valid_o (cim_param_req_valid),
    .param_req_ready_i (cim_param_req_ready),
    .param_req_row_o   (cim_param_req_row),
    .param_rsp_valid_i (cim_param_rsp_valid),
    .param_rsp_ready_o (cim_param_rsp_ready),
    .param_rsp_data_i  (cim_param_rsp_data),
    .busy_o            (cim_param_fetch_busy)
  );

  cim_linear_engine u_cim_engine (
    .clk_i                                  (clk_i),
    .rst_ni                                 (core_rst_ni),
    .flush_i                               (compute_abort_cleanup),
    .cmd_valid_i                           (cim_launch_valid),
    .cmd_ready_o                           (cim_engine_cmd_ready),
    .cmd_i                                 (cim_launch_cmd),
    .cim_pre_mult_i                        (cim_pre_mult),
    .cim_pre_shift_i                       (cim_pre_shift),
    .cim_pre_round_i                       (cim_pre_round),
    .result_valid_o                        (cim_result_valid),
    .result_ready_i                        (cim_result_ready),
    .result_o                              (cim_result),
    .engine_rsp_valid_o                    (cim_rsp_valid),
    .engine_rsp_ready_i                    (cim_rsp_ready),
    .engine_rsp_o                          (cim_rsp),
    .error_valid_o                         (cim_error_valid),
    .error_ready_i                         (cim_error_ready),
    .error_o                               (cim_error),
    .busy_o                                (cim_engine_busy),
    .precision_sat_count_o                 (cim_precision_sat_count),
    .spad_line_req_valid_o                 (cim_spad_line_req_valid),
    .spad_line_req_ready_i                 (cim_spad_line_req_ready),
    .spad_line_buffer_o                    (cim_spad_line_buffer),
    .spad_line_position_o                  (cim_spad_line_position),
    .spad_line_channel_base_o              (cim_spad_line_channel_base),
    .spad_line_row_base_o                  (cim_spad_line_row_base),
    .spad_line_valid_count_o               (cim_spad_line_valid_count),
    .spad_line_spatial_o                   (cim_spad_line_spatial),
    .spad_line_cmd_o                       (cim_spad_line_cmd),
    .spad_line_output_w_o                  (cim_spad_line_output_w),
    .spad_line_output_h_o                  (cim_spad_line_output_h),
    .spad_line_k_base_o                    (cim_spad_line_k_base),
    .spad_line_rsp_valid_i                 (cim_spad_line_rsp_valid),
    .spad_line_rsp_ready_o                 (cim_spad_line_rsp_ready),
    .spad_line_rsp_data_i                  (cim_spad_line_rsp_data),
    .spad_line_rsp_fast_a8_i               (cim_spad_line_rsp_fast_a8),
    .spad_line_rsp_xin_i                   (cim_spad_line_rsp_xin),
    .spad_line_fast_sat_count_i            (cim_header_line_sat_count),
    .spad_line_rsp_error_i                 (cim_spad_line_rsp_error),
    .spad_line_rsp_error_event_i           (cim_spad_line_rsp_error_event),
    .weight_line_req_valid_o               (cim_weight_line_req_valid),
    .weight_line_req_ready_i               (cim_weight_line_req_ready),
    .weight_line_base_o                    (cim_weight_line_base),
    .weight_line_oc_group_o                (cim_weight_line_oc_group),
    .weight_line_k_tile_o                  (cim_weight_line_k_tile),
    .weight_line_valid_count_o             (cim_weight_line_valid_count),
    .weight_line_k_total_o                 (cim_weight_line_k_total),
    .weight_line_cout_o                    (cim_weight_line_cout),
    .weight_line_rsp_valid_i               (cim_weight_line_rsp_valid),
    .weight_line_rsp_ready_o               (cim_weight_line_rsp_ready),
    .weight_line_rsp_data_i                (cim_weight_line_rsp_data),
    .weight_line_rsp_error_i               (cim_weight_line_rsp_error),
    .adapter_flush_o                       (adapter_flush),
    .adapter_prog_req_valid_o              (adapter_prog_req_valid),
    .adapter_prog_req_ready_i              (adapter_prog_req_ready),
    .adapter_prog_addr_o                   (adapter_prog_addr),
    .adapter_prog_data_o                   (adapter_prog_data),
    .adapter_prog_bwen_o                   (adapter_prog_bwen),
    .adapter_prog_rsp_valid_i              (adapter_prog_rsp_valid),
    .adapter_prog_rsp_ready_o              (adapter_prog_rsp_ready),
    .adapter_prog_rsp_status_i             (adapter_prog_rsp_status),
    .adapter_prog_rsp_macro_code_i         (adapter_prog_rsp_macro_code),
    .adapter_compute_cmd_valid_o           (adapter_compute_cmd_valid),
    .adapter_compute_cmd_ready_i           (adapter_compute_cmd_ready),
    .adapter_compute_row_o                 (adapter_compute_row),
    .adapter_compute_reuse_count_o         (adapter_compute_reuse_count),
    .adapter_compute_expected_results_o    (adapter_compute_expected_results),
    .adapter_xin_valid_o                   (adapter_xin_valid),
    .adapter_xin_ready_i                   (adapter_xin_ready),
    .adapter_xin_o                         (adapter_xin),
    .adapter_result_valid_i                (adapter_result_valid),
    .adapter_result_ready_o                (adapter_result_ready),
    .adapter_result_data_i                 (adapter_result_data),
    .adapter_result_index_i                (adapter_result_index),
    .adapter_result_last_i                 (adapter_result_last),
    .adapter_compute_rsp_valid_i           (adapter_compute_rsp_valid),
    .adapter_compute_rsp_ready_o           (adapter_compute_rsp_ready),
    .adapter_compute_rsp_status_i          (adapter_compute_rsp_status),
    .adapter_compute_rsp_macro_code_i      (adapter_compute_rsp_macro_code),
    .adapter_compute_rsp_result_count_i    (adapter_compute_rsp_result_count),
    .adapter_busy_i                        (adapter_busy)
  );

  // A following CIM descriptor may prefetch P2, but it cannot enter the
  // engine until the preceding physical Macro tail has become quiescent.
  assign cim_launch_ready = cim_engine_cmd_ready && macro_quiescent;

  // Static, side-effect-free Header profile selection.  A predicate miss goes
  // to the generic K64 gather path before either frontend accepts the request;
  // an error after acceptance is reported and never causes dynamic fallback.
  assign cim_header_fast_select = cim_spad_line_spatial &&
      (cim_spad_line_cmd.desc.opcode == OP_CONV2D) &&
      (cim_spad_line_cmd.desc.engine == ENG_CIM) &&
      (cim_spad_line_cmd.desc.cin == 6'd1) &&
      (cim_spad_line_cmd.desc.kernel_h == 3'd5) &&
      (cim_spad_line_cmd.desc.kernel_w == 3'd5) &&
      (cim_spad_line_cmd.desc.dilation_log2 == 2'd0) &&
      cim_spad_line_cmd.desc.stride_h_2 &&
      !cim_spad_line_cmd.desc.stride_w_2 &&
      (cim_spad_line_cmd.desc.pad_mode == PAD_SAME_ZERO) &&
      (cim_spad_line_cmd.desc.hin != 0) &&
      (cim_spad_line_cmd.desc.hin <= 6'd40) &&
      (cim_spad_line_cmd.desc.hout ==
       ((cim_spad_line_cmd.desc.hin + 1'b1) >> 1)) &&
      (cim_spad_line_cmd.desc.width != 0) &&
      (cim_spad_line_cmd.desc.width <= 7'd101) &&
      (cim_spad_line_k_base == 0) &&
      (cim_spad_line_valid_count == 7'd25);

  assign cim_spad_line_req_ready = !cim_spad_line_spatial ?
      cim_point_line_req_ready :
      (cim_header_fast_select ? cim_header_line_req_ready :
                                cim_spatial_line_req_ready);
  assign cim_spad_line_rsp_valid = !cim_spad_line_spatial ?
      cim_point_line_rsp_valid :
      (cim_header_fast_select ? cim_header_line_rsp_valid :
                                cim_spatial_line_rsp_valid);
  assign cim_spad_line_rsp_data = !cim_spad_line_spatial ?
      cim_point_line_rsp_data :
      (cim_header_fast_select ? '0 : cim_spatial_line_rsp_data);
  assign cim_spad_line_rsp_fast_a8 = cim_spad_line_spatial &&
      cim_header_fast_select && cim_header_line_rsp_valid &&
      !cim_header_line_rsp_unsupported;
  assign cim_spad_line_rsp_xin = cim_header_line_rsp_xin;
  assign cim_spad_line_rsp_error = !cim_spad_line_spatial ?
      cim_point_line_rsp_error :
      (cim_header_fast_select ?
       (cim_header_line_rsp_error || cim_header_line_rsp_unsupported ||
        (cim_header_line_rsp_valid_count != 7'd25) ||
        (cim_header_line_rsp_w != cim_spad_line_output_w) ||
        (cim_header_line_rsp_h != cim_spad_line_output_h)) :
       cim_spatial_line_rsp_error);
  always_comb begin
    cim_spad_line_rsp_error_event = '0;
    if (cim_spad_line_spatial && cim_header_fast_select) begin
      cim_spad_line_rsp_error_event = cim_header_line_rsp_error_event;
      if (!cim_header_line_rsp_error &&
          (cim_header_line_rsp_unsupported ||
           (cim_header_line_rsp_valid_count != 7'd25) ||
           (cim_header_line_rsp_w != cim_spad_line_output_w) ||
           (cim_header_line_rsp_h != cim_spad_line_output_h))) begin
        cim_spad_line_rsp_error_event.code = NPU_ERR_CIM;
        cim_spad_line_rsp_error_event.desc_index =
            cim_spad_line_cmd.desc_index;
        cim_spad_line_rsp_error_event.controller_state = CTRL_RUN;
        cim_spad_line_rsp_error_event.detail = 8'h63;
      end
    end else if (cim_spad_line_spatial) begin
      cim_spad_line_rsp_error_event = cim_spatial_line_rsp_error_event;
    end else if (cim_point_line_rsp_error) begin
      cim_spad_line_rsp_error_event.code = NPU_ERR_SPAD_BOUNDS;
      cim_spad_line_rsp_error_event.desc_index =
          cim_spad_line_cmd.desc_index;
      cim_spad_line_rsp_error_event.controller_state = CTRL_RUN;
      cim_spad_line_rsp_error_event.detail = 8'h30;
      cim_spad_line_rsp_error_event.address = cim_spad_line_row_base;
    end
  end
  assign cim_point_line_rsp_ready = cim_spad_line_rsp_ready &&
                                    !cim_spad_line_spatial;
  assign cim_header_line_rsp_ready = cim_spad_line_rsp_ready &&
                                     cim_spad_line_spatial &&
                                     cim_header_fast_select;
  assign cim_spatial_line_rsp_ready = cim_spad_line_rsp_ready &&
                                      cim_spad_line_spatial &&
                                      !cim_header_fast_select;

  cim_spad_line_fetch u_cim_spad_line_fetch (
    .clk_i                         (clk_i),
    .rst_ni                        (core_rst_ni),
    .flush_i                       (compute_abort_cleanup),
    .line_req_valid_i              (cim_spad_line_req_valid &&
                                    !cim_spad_line_spatial),
    .line_req_ready_o              (cim_point_line_req_ready),
    .line_buffer_i                 (cim_spad_line_buffer),
    .line_position_i               (cim_spad_line_position),
    .line_channel_base_i           (cim_spad_line_channel_base),
    .line_row_base_i               (cim_spad_line_row_base),
    .line_valid_count_i            (cim_spad_line_valid_count),
    .line_rsp_valid_o              (cim_point_line_rsp_valid),
    .line_rsp_ready_i              (cim_point_line_rsp_ready),
    .line_rsp_data_o               (cim_point_line_rsp_data),
    .line_rsp_error_o              (cim_point_line_rsp_error),
    .spad_rd_req_valid_o           (cim_point_spad_rd_valid),
    .spad_rd_req_ready_i           (cim_point_spad_rd_ready),
    .spad_rd_buffer_o              (cim_point_spad_rd_buffer),
    .spad_rd_lane_valid_o          (cim_point_spad_rd_lane_valid),
    .spad_rd_addr_o                (cim_point_spad_rd_addr),
    .spad_rd_rsp_valid_i           (cim_spad_rsp_valid &&
                                    cim_point_line_busy),
    .spad_rd_rsp_ready_o           (cim_point_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i      (cim_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i            (cim_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i    (cim_spad_rsp_bounds_error),
    .busy_o                        (cim_point_line_busy)
  );

  cim_header_fast_a8_line_buffer u_cim_header_fast_line_buffer (
    .clk_i                         (clk_i),
    .rst_ni                        (core_rst_ni),
    .flush_i                       (compute_abort_cleanup),
    .clear_sat_count_i             (cim_launch_valid && cim_launch_ready),
    .req_valid_i                   (cim_spad_line_req_valid &&
                                    cim_spad_line_spatial &&
                                    cim_header_fast_select),
    .req_ready_o                   (cim_header_line_req_ready),
    .req_cmd_i                     (cim_spad_line_cmd),
    .req_output_w_i                (cim_spad_line_output_w),
    .req_output_h_i                (cim_spad_line_output_h),
    .req_pre_mult_i                (cim_pre_mult),
    .req_pre_shift_i               (cim_pre_shift),
    .req_pre_round_i               (cim_pre_round),
    .rsp_valid_o                   (cim_header_line_rsp_valid),
    .rsp_ready_i                   (cim_header_line_rsp_ready),
    .rsp_xin_o                     (cim_header_line_rsp_xin),
    .rsp_valid_count_o             (cim_header_line_rsp_valid_count),
    .rsp_padding_zero_o            (cim_header_line_rsp_padding),
    .rsp_output_w_o                (cim_header_line_rsp_w),
    .rsp_output_h_o                (cim_header_line_rsp_h),
    .rsp_unsupported_o             (cim_header_line_rsp_unsupported),
    .rsp_error_o                   (cim_header_line_rsp_error),
    .rsp_error_event_o             (cim_header_line_rsp_error_event),
    .spad_rd_req_valid_o           (cim_header_spad_rd_valid),
    .spad_rd_req_ready_i           (cim_header_spad_rd_ready),
    .spad_rd_buffer_o              (cim_header_spad_rd_buffer),
    .spad_rd_lane_valid_o          (cim_header_spad_rd_lane_valid),
    .spad_rd_addr_o                (cim_header_spad_rd_addr),
    .spad_rd_rsp_valid_i           (cim_spad_rsp_valid &&
                                    cim_header_line_busy),
    .spad_rd_rsp_ready_o           (cim_header_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i      (cim_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i            (cim_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i    (cim_spad_rsp_bounds_error),
    .saturation_count_o            (cim_header_line_sat_count),
    .busy_o                        (cim_header_line_busy)
  );

  cim_spatial_line_fetch u_cim_spatial_line_fetch (
    .clk_i                         (clk_i),
    .rst_ni                        (core_rst_ni),
    .flush_i                       (compute_abort_cleanup),
    .line_req_valid_i              (cim_spad_line_req_valid &&
                                    cim_spad_line_spatial &&
                                    !cim_header_fast_select),
    .line_req_ready_o              (cim_spatial_line_req_ready),
    .line_cmd_i                    (cim_spad_line_cmd),
    .line_output_w_i               (cim_spad_line_output_w),
    .line_output_h_i               (cim_spad_line_output_h),
    .line_k_base_i                 (cim_spad_line_k_base),
    .line_valid_count_i            (cim_spad_line_valid_count),
    .line_rsp_valid_o              (cim_spatial_line_rsp_valid),
    .line_rsp_ready_i              (cim_spatial_line_rsp_ready),
    .line_rsp_data_o               (cim_spatial_line_rsp_data),
    .line_rsp_padding_zero_o       (cim_spatial_line_rsp_padding),
    .line_rsp_error_o              (cim_spatial_line_rsp_error),
    .line_rsp_error_event_o        (cim_spatial_line_rsp_error_event),
    .spad_rd_req_valid_o           (cim_spatial_spad_rd_valid),
    .spad_rd_req_ready_i           (cim_spatial_spad_rd_ready),
    .spad_rd_buffer_o              (cim_spatial_spad_rd_buffer),
    .spad_rd_lane_valid_o          (cim_spatial_spad_rd_lane_valid),
    .spad_rd_addr_o                (cim_spatial_spad_rd_addr),
    .spad_rd_rsp_valid_i           (cim_spad_rsp_valid &&
                                    cim_spatial_line_busy),
    .spad_rd_rsp_ready_o           (cim_spatial_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i      (cim_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i            (cim_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i    (cim_spad_rsp_bounds_error),
    .busy_o                        (cim_spatial_line_busy)
  );

  assign cim_spad_rd_valid = cim_point_line_busy ?
      cim_point_spad_rd_valid :
      (cim_header_line_busy ? cim_header_spad_rd_valid :
                              cim_spatial_spad_rd_valid);
  assign cim_spad_rd_buffer = cim_point_line_busy ?
      cim_point_spad_rd_buffer :
      (cim_header_line_busy ? cim_header_spad_rd_buffer :
                              cim_spatial_spad_rd_buffer);
  assign cim_spad_rd_lane_valid = cim_point_line_busy ?
      cim_point_spad_rd_lane_valid :
      (cim_header_line_busy ? cim_header_spad_rd_lane_valid :
                              cim_spatial_spad_rd_lane_valid);
  assign cim_spad_rd_addr = cim_point_line_busy ?
      cim_point_spad_rd_addr :
      (cim_header_line_busy ? cim_header_spad_rd_addr :
                              cim_spatial_spad_rd_addr);
  assign cim_point_spad_rd_ready = cim_spad_rd_ready &&
                                   cim_point_line_busy;
  assign cim_header_spad_rd_ready = cim_spad_rd_ready &&
                                    cim_header_line_busy &&
                                    !cim_point_line_busy;
  assign cim_spatial_spad_rd_ready = cim_spad_rd_ready &&
                                     cim_spatial_line_busy &&
                                     !cim_point_line_busy &&
                                     !cim_header_line_busy;
  assign cim_spad_rsp_ready = cim_point_line_busy ?
      cim_point_spad_rsp_ready :
      (cim_header_line_busy ? cim_header_spad_rsp_ready :
       (cim_spatial_line_busy ? cim_spatial_spad_rsp_ready : 1'b0));
  assign cim_spad_line_busy = cim_point_line_busy ||
                              cim_header_line_busy ||
                              cim_spatial_line_busy;

  cim_weight_line_fetch u_cim_weight_line_fetch (
    .clk_i                    (clk_i),
    .rst_ni                   (core_rst_ni),
    .flush_i                  (compute_abort_cleanup),
    .line_req_valid_i         (cim_weight_line_req_valid),
    .line_req_ready_o         (cim_weight_line_req_ready),
    .line_base_i              (cim_weight_line_base),
    .line_oc_group_i          (cim_weight_line_oc_group),
    .line_k_tile_i            (cim_weight_line_k_tile),
    .line_valid_count_i       (cim_weight_line_valid_count),
    .line_k_total_i           (cim_weight_line_k_total),
    .line_cout_i              (cim_weight_line_cout),
    .line_rsp_valid_o         (cim_weight_line_rsp_valid),
    .line_rsp_ready_i         (cim_weight_line_rsp_ready),
    .line_rsp_data_o          (cim_weight_line_rsp_data),
    .line_rsp_error_o         (cim_weight_line_rsp_error),
    .weight_req_valid_o       (cim_weight_req_valid),
    .weight_req_ready_i       (cim_weight_req_ready),
    .weight_req_row_o         (cim_weight_req_row),
    .weight_rsp_valid_i       (cim_weight_rsp_valid),
    .weight_rsp_ready_o       (cim_weight_rsp_ready),
    .weight_rsp_data_i        (cim_weight_rsp_data),
    .busy_o                   (cim_weight_fetch_busy)
  );

  cim_macro_adapter u_cim_adapter (
    .clk_i                       (clk_i),
    .rst_ni                      (core_rst_ni),
    .flush_i                     (adapter_flush || compute_abort_cleanup),
    .prog_req_valid_i            (adapter_prog_req_valid),
    .prog_req_ready_o            (adapter_prog_req_ready),
    .prog_addr_i                 (adapter_prog_addr),
    .prog_data_i                 (adapter_prog_data),
    .prog_bwen_i                 (adapter_prog_bwen),
    .prog_rsp_valid_o            (adapter_prog_rsp_valid),
    .prog_rsp_ready_i            (adapter_prog_rsp_ready),
    .prog_rsp_status_o           (adapter_prog_rsp_status),
    .prog_rsp_macro_code_o       (adapter_prog_rsp_macro_code),
    .compute_cmd_valid_i         (adapter_compute_cmd_valid),
    .compute_cmd_ready_o         (adapter_compute_cmd_ready),
    .compute_row_i               (adapter_compute_row),
    .compute_reuse_count_i       (adapter_compute_reuse_count),
    .compute_expected_results_i  (adapter_compute_expected_results),
    .xin_valid_i                 (adapter_xin_valid),
    .xin_ready_o                 (adapter_xin_ready),
    .xin_i                       (adapter_xin),
    .result_valid_o              (adapter_result_valid),
    .result_ready_i              (adapter_result_ready),
    .result_data_o               (adapter_result_data),
    .result_index_o              (adapter_result_index),
    .result_last_o               (adapter_result_last),
    .compute_rsp_valid_o         (adapter_compute_rsp_valid),
    .compute_rsp_ready_i         (adapter_compute_rsp_ready),
    .compute_rsp_status_o        (adapter_compute_rsp_status),
    .compute_rsp_macro_code_o    (adapter_compute_rsp_macro_code),
    .compute_rsp_result_count_o  (adapter_compute_rsp_result_count),
    .busy_o                      (adapter_busy),
    .macro_cim_en_o              (macro_cim_en),
    .macro_cim_row_addr_o        (macro_cim_row),
    .macro_xin_o                 (macro_xin),
    .macro_wsignd_cfg_o          (macro_wsignd),
    .macro_reuse_count_cfg_o     (macro_reuse),
    .macro_compute_ready_i       (macro_compute_ready),
    .macro_acc_out_i             (macro_acc_out),
    .macro_acc_valid_i           (macro_acc_valid),
    .macro_dbg_compute_done_i    (macro_compute_done),
    .macro_global_rw_en_o        (macro_global_en),
    .macro_global_rw_mode_o      (macro_global_mode),
    .macro_global_row_addr_o     (macro_global_addr),
    .macro_global_wdata_o        (macro_global_data),
    .macro_global_bwen_o         (macro_global_bwen),
    .macro_global_ready_i        (macro_global_ready),
    .macro_global_done_i         (macro_global_done),
    .macro_mux_sel_o             (macro_mux_sel),
    .macro_dbg_icp_sel_o         (macro_dbg_icp_sel),
    .macro_sd_o                  (macro_sd),
    .macro_slp_o                 (macro_slp),
    .macro_rt_o                  (macro_rt),
    .macro_wt_o                  (macro_wt),
    .macro_tm_o                  (macro_tm),
    .macro_err_valid_i           (macro_err_valid),
    .macro_err_code_i            (macro_err_code)
  );

  cim_macro_select #(
    .IMPLEMENTATION (CIM_IMPLEMENTATION)
  ) u_cim_macro (
    .clk                    (clk_i),
    .rst_n                  (core_rst_ni),
    .cim_en                 (macro_cim_en),
    .cim_row_addr           (macro_cim_row),
    .global_rw_en           (macro_global_en),
    .global_rw_mode         (macro_global_mode),
    .global_row_addr        (macro_global_addr),
    .global_wdata           (macro_global_data),
    .global_bwen            (macro_global_bwen),
    .MUX_SEL                (macro_mux_sel),
    .wsignd_cfg             (macro_wsignd),
    .reuse_count_cfg        (macro_reuse),
    .dbg_icp_sel            (macro_dbg_icp_sel),
    .xin                    (macro_xin),
    .SD                     (macro_sd),
    .SLP                    (macro_slp),
    .RT                     (macro_rt),
    .WT                     (macro_wt),
    .TM                     (macro_tm),
    .acc_out                (macro_acc_out),
    .acc_valid              (macro_acc_valid),
    .gread_data             (macro_gread_data),
    .gread_valid            (macro_gread_valid),
    .compute_ready          (macro_compute_ready),
    .global_ready           (macro_global_ready),
    .dbg_compute_done       (macro_compute_done),
    .global_done            (macro_global_done),
    .ALL_ALIGNED            (macro_all_aligned),
    .ERR_CODE               (macro_err_code),
    .ERR_VALID              (macro_err_valid),
    .dbg_icp_epoch_aligned  (macro_dbg_aligned),
    .dbg_icp_access_grant   (macro_dbg_grant),
    .dbg_icp_pg_sel_seen    (macro_dbg_seen),
    .dbg_icp_conflict_count (macro_dbg_conflicts)
  );

  engine_rsp_mux u_engine_rsp_mux (
    .owner_valid_i (active_owner_valid_q),
    .owner_i       (active_owner_q),
    .ctrl_valid_i  (ctrl_rsp_valid),
    .ctrl_ready_o  (ctrl_rsp_ready),
    .ctrl_rsp_i    (ctrl_rsp),
    .nfu_valid_i   (nfu_rsp_valid),
    .nfu_ready_o   (nfu_rsp_ready),
    .nfu_rsp_i     (nfu_rsp),
    .cim_valid_i   (cim_rsp_valid),
    .cim_ready_o   (cim_rsp_ready),
    .cim_rsp_i     (cim_rsp),
    .rsp_valid_o   (engine_rsp_valid),
    .rsp_ready_i   (engine_rsp_ready),
    .rsp_o         (engine_rsp),
    .err_valid_o   (engine_rsp_mux_error_valid),
    .err_ready_i   (engine_rsp_mux_error_ready),
    .err_o         (engine_rsp_mux_error)
  );

  engine_result_mux u_engine_result_mux (
    .owner_valid_i (active_owner_valid_q),
    .owner_i       (active_owner_q),
    .nfu_valid_i   (nfu_result_valid),
    .nfu_ready_o   (nfu_result_ready),
    .nfu_result_i  (nfu_result),
    .cim_valid_i   (cim_result_valid),
    .cim_ready_o   (cim_result_ready),
    .cim_result_i  (cim_result),
    .result_valid_o(engine_result_valid),
    .result_ready_i(engine_result_ready),
    .result_o      (engine_result),
    .err_valid_o   (engine_result_mux_error_valid),
    .err_ready_i   (engine_result_mux_error_ready),
    .err_o         (engine_result_mux_error)
  );

  postop_param_fetch u_postop_param_fetch (
    .clk_i             (clk_i),
    .rst_ni            (core_rst_ni),
    .flush_i           (compute_abort_cleanup),
    .result_valid_i    (engine_result_valid),
    .result_ready_o    (engine_result_ready),
    .result_i          (engine_result),
    .param_req_valid_o (postop_param_req_valid),
    .param_req_ready_i (postop_param_req_ready),
    .param_req_row_o   (postop_param_req_row),
    .param_rsp_valid_i (postop_param_rsp_valid),
    .param_rsp_ready_o (postop_param_rsp_ready),
    .param_rsp_data_i  (postop_param_rsp_data),
    .result_valid_o    (param_result_valid),
    .result_ready_i    (param_result_ready),
    .result_o          (param_result),
    .param_raw_o       (param_raw),
    .busy_o            (postop_param_busy)
  );

  shared_postop u_shared_postop (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .flush_i               (compute_abort_cleanup),
    .op_cfg_valid_i        (postop_cfg_valid),
    .op_cfg_ready_o        (postop_cfg_ready),
    .op_cfg_i              (postop_cfg),
    .eng_valid_i           (param_result_valid),
    .eng_ready_o           (param_result_ready),
    .eng_result_i          (param_result),
    .param_raw_i           (param_raw),
    .lut_req_valid_o       (lut_req_valid),
    .lut_req_ready_i       (lut_req_ready),
    .lut_req_addr_o        (lut_req_addr),
    .lut_req_lane_valid_o  (lut_req_lane_valid),
    .lut_rsp_valid_i       (lut_rsp_valid),
    .lut_rsp_ready_o       (lut_rsp_ready),
    .lut_rsp_data_i        (lut_rsp_data),
    .post_valid_o          (post_valid),
    .post_ready_i          (post_ready),
    .post_result_o         (post_result),
    .busy_o                (shared_postop_busy)
  );

  spad_commit u_spad_commit (
    .clk_i                  (clk_i),
    .rst_ni                 (core_rst_ni),
    .flush_i                (compute_abort_cleanup),
    .op_cfg_valid_i         (commit_cfg_valid),
    .op_cfg_ready_o         (commit_cfg_ready),
    .op_cfg_i               (commit_cfg),
    .post_valid_i           (post_valid),
    .post_ready_o           (post_ready),
    .post_result_i          (post_result),
    .spad_wr_valid_o        (postop_spad_wr_valid),
    .spad_wr_ready_i        (postop_spad_wr_ready),
    .spad_wr_buffer_o       (postop_spad_wr_buffer),
    .spad_wr_lane_valid_o   (postop_spad_wr_lane_valid),
    .spad_wr_addr_o         (postop_spad_wr_addr),
    .spad_wr_data_o         (postop_spad_wr_data),
    .spad_wr_commit_i       (postop_spad_wr_commit),
    .spad_bounds_error_i    (postop_spad_wr_bounds_error),
    .commit_rsp_valid_o     (commit_rsp_valid),
    .commit_rsp_ready_i     (commit_rsp_ready),
    .commit_rsp_o           (commit_rsp),
    .busy_o                 (commit_busy)
  );

  model_read_router #(
    .ADDR_W (9),
    .DATA_W (128)
  ) u_weight_router (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .flush_i               (compute_abort_cleanup),
    .selected_client_i     (cim_engine_busy || cim_weight_fetch_busy),
    .active_desc_index_i   (current_desc_index),
    .controller_state_i    (sequencer_state),
    .client0_req_valid_i   (nfu_weight_req_valid),
    .client0_req_ready_o   (nfu_weight_req_ready),
    .client0_req_addr_i    (nfu_weight_req_row),
    .client0_rsp_valid_o   (nfu_weight_rsp_valid),
    .client0_rsp_ready_i   (nfu_weight_rsp_ready),
    .client0_rsp_data_o    (nfu_weight_rsp_data),
    .client1_req_valid_i   (cim_weight_req_valid),
    .client1_req_ready_o   (cim_weight_req_ready),
    .client1_req_addr_i    (cim_weight_req_row),
    .client1_rsp_valid_o   (cim_weight_rsp_valid),
    .client1_rsp_ready_i   (cim_weight_rsp_ready),
    .client1_rsp_data_o    (cim_weight_rsp_data),
    .mem_req_valid_o       (model_weight_req_valid),
    .mem_req_ready_i       (model_weight_req_ready),
    .mem_req_addr_o        (model_weight_req_row),
    .mem_rsp_valid_i       (model_weight_rsp_valid),
    .mem_rsp_ready_o       (model_weight_rsp_ready),
    .mem_rsp_data_i        (model_weight_rsp_data),
    .error_valid_o         (weight_router_error_valid),
    .error_ready_i         (weight_router_error_ready),
    .error_o               (weight_router_error),
    .busy_o                (weight_router_busy)
  );

  model_read_router #(
    .ADDR_W (PARAM_ROW_W),
    .DATA_W (512)
  ) u_param_router (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .flush_i               (compute_abort_cleanup),
    .selected_client_i     (cim_param_fetch_busy || cim_dispatch_valid),
    .active_desc_index_i   (current_desc_index),
    .controller_state_i    (sequencer_state),
    .client0_req_valid_i   (postop_param_req_valid),
    .client0_req_ready_o   (postop_param_req_ready),
    .client0_req_addr_i    (postop_param_req_row),
    .client0_rsp_valid_o   (postop_param_rsp_valid),
    .client0_rsp_ready_i   (postop_param_rsp_ready),
    .client0_rsp_data_o    (postop_param_rsp_data),
    .client1_req_valid_i   (cim_param_req_valid),
    .client1_req_ready_o   (cim_param_req_ready),
    .client1_req_addr_i    (cim_param_req_row),
    .client1_rsp_valid_o   (cim_param_rsp_valid),
    .client1_rsp_ready_i   (cim_param_rsp_ready),
    .client1_rsp_data_o    (cim_param_rsp_data),
    .mem_req_valid_o       (model_param_req_valid),
    .mem_req_ready_i       (model_param_req_ready),
    .mem_req_addr_o        (model_param_req_row),
    .mem_rsp_valid_i       (model_param_rsp_valid),
    .mem_rsp_ready_o       (model_param_rsp_ready),
    .mem_rsp_data_i        (model_param_rsp_data),
    .error_valid_o         (param_router_error_valid),
    .error_ready_i         (param_router_error_ready),
    .error_o               (param_router_error),
    .busy_o                (param_router_busy)
  );

  model_sram_subsys #(
    .IMPLEMENTATION_P    (IMPLEMENTATION_P),
    .WEIGHT_INIT_FILE0 (WEIGHT_INIT_FILE0_P),
    .WEIGHT_INIT_FILE1 (WEIGHT_INIT_FILE1_P),
    .WEIGHT_INIT_FILE2 (WEIGHT_INIT_FILE2_P),
    .WEIGHT_INIT_FILE3 (WEIGHT_INIT_FILE3_P),
    .PARAM_INIT_FILE0  (PARAM_INIT_FILE0_P),
    .PARAM_INIT_FILE1  (PARAM_INIT_FILE1_P),
    .PARAM_INIT_FILE2  (PARAM_INIT_FILE2_P),
    .PARAM_INIT_FILE3  (PARAM_INIT_FILE3_P),
    .LUT_INIT_FILE     (LUT_INIT_FILE_P)
  ) u_model_sram (
    .clk_i               (clk_i),
    .rst_ni              (core_rst_ni),
    .weight_req_valid_i  (model_weight_req_valid),
    .weight_req_ready_o  (model_weight_req_ready),
    .weight_req_row_i    (model_weight_req_row),
    .weight_rsp_valid_o  (model_weight_rsp_valid),
    .weight_rsp_ready_i  (model_weight_rsp_ready),
    .weight_rsp_data_o   (model_weight_rsp_data),
    .param_req_valid_i   (model_param_req_valid),
    .param_req_ready_o   (model_param_req_ready),
    .param_req_row_i     (model_param_req_row),
    .param_rsp_valid_o   (model_param_rsp_valid),
    .param_rsp_ready_i   (model_param_rsp_ready),
    .param_rsp_data_o    (model_param_rsp_data),
    .lut_req_valid_i     (lut_req_valid),
    .lut_req_ready_o     (lut_req_ready),
    .lut_req_addr_i      (lut_req_addr),
    .lut_rsp_valid_o     (lut_rsp_valid),
    .lut_rsp_ready_i     (lut_rsp_ready),
    .lut_rsp_data_o      (lut_rsp_data)
  );

  dma_job_control u_dma_job_control (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .flush_i               (1'b0),
    .abort_i               (sequencer_aborting),
    .job_cmd_valid_i       (sequencer_dma_cmd_valid),
    .job_cmd_ready_o       (sequencer_dma_cmd_ready),
    .job_cmd_i             (sequencer_dma_cmd),
    .job_rsp_valid_o       (sequencer_dma_rsp_valid),
    .job_rsp_ready_i       (sequencer_dma_rsp_ready),
    .job_rsp_o             (sequencer_dma_rsp),
    .dma_cmd_valid_o       (raw_dma_cmd_valid),
    .dma_cmd_ready_i       (raw_dma_cmd_ready),
    .dma_cmd_o             (raw_dma_cmd),
    .dma_rsp_valid_i       (raw_dma_rsp_valid),
    .dma_rsp_ready_o       (raw_dma_rsp_ready),
    .dma_rsp_i             (raw_dma_rsp),
    .input_cfg_valid_o     (input_cfg_valid),
    .input_cfg_ready_i     (input_cfg_ready),
    .input_address_o       (input_cfg_address),
    .input_done_valid_i    (input_done_valid),
    .input_done_ready_o    (input_done_ready),
    .input_done_error_i    (input_done_error),
    .output_cfg_valid_o    (output_cfg_valid),
    .output_cfg_ready_i    (output_cfg_ready),
    .output_address_o      (output_cfg_address),
    .output_buffer_o       (output_cfg_buffer),
    .output_done_valid_i   (output_done_valid),
    .output_done_ready_o   (output_done_ready),
    .output_done_error_i   (output_done_error),
    .busy_o                (dma_job_busy)
  );

  input_loader #(
    .INPUT_WIDTH_P    (INPUT_WIDTH_P),
    .INPUT_HEIGHT_P   (INPUT_HEIGHT_P),
    .INPUT_CHANNELS_P (INPUT_CHANNELS_P)
  ) u_input_loader (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .flush_i               (dma_frontend_cleanup),
    .cfg_valid_i           (input_cfg_valid),
    .cfg_ready_o           (input_cfg_ready),
    .input_address_i       (input_cfg_address),
    .busy_o                (input_loader_busy),
    .dma_read_valid_i      (loader_read_valid),
    .dma_read_ready_o      (input_read_ready),
    .dma_read_data_i       (loader_read_data),
    .dma_read_last_i       (loader_read_last),
    .spad_wr_valid_o       (input_spad_wr_valid),
    .spad_wr_ready_i       (input_spad_wr_ready),
    .spad_wr_buffer_o      (input_spad_wr_buffer),
    .spad_wr_lane_valid_o  (input_spad_wr_lane_valid),
    .spad_wr_addr_o        (input_spad_wr_addr),
    .spad_wr_data_o        (input_spad_wr_data),
    .spad_wr_commit_i      (input_spad_wr_commit),
    .spad_bounds_error_i   (input_spad_wr_bounds_error),
    .done_valid_o          (input_done_valid),
    .done_ready_i          (input_done_ready),
    .done_error_o          (input_done_error),
    .error_valid_o         (input_error_valid),
    .error_ready_i         (input_error_ready),
    .error_event_o         (input_error)
  );

  output_writer u_output_writer (
    .clk_i                       (clk_i),
    .rst_ni                      (core_rst_ni),
    .flush_i                     (dma_frontend_cleanup),
    .cfg_valid_i                 (output_cfg_valid),
    .cfg_ready_o                 (output_cfg_ready),
    .output_address_i            (output_cfg_address),
    .logit_buffer_i              (output_cfg_buffer),
    .busy_o                      (output_writer_busy),
    .spad_rd_req_valid_o         (output_spad_rd_valid),
    .spad_rd_req_ready_i         (output_spad_rd_ready),
    .spad_rd_buffer_o            (output_spad_rd_buffer),
    .spad_rd_lane_valid_o        (output_spad_rd_lane_valid),
    .spad_rd_addr_o              (output_spad_rd_addr),
    .spad_rd_rsp_valid_i         (output_spad_rsp_valid),
    .spad_rd_rsp_ready_o         (output_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i    (output_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i          (output_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i  (output_spad_rsp_bounds_error),
    .dma_write_valid_o           (output_dma_stream_valid),
    .dma_write_ready_i           (output_dma_stream_ready),
    .dma_write_data_o            (output_dma_stream_data),
    .dma_write_strb_o            (output_dma_stream_strb),
    .dma_write_last_o            (output_dma_stream_last),
    .done_valid_o                (output_done_valid),
    .done_ready_i                (output_done_ready),
    .done_error_o                (output_done_error),
    .error_valid_o               (output_error_valid),
    .error_ready_i               (output_error_ready),
    .error_event_o               (output_error)
  );

  always_ff @(posedge clk_i or negedge core_rst_ni) begin
    if (!core_rst_ni) begin
      raw_dma_kind_valid_q <= 1'b0;
      raw_dma_kind_q       <= DMA_JOB_INPUT;
    end else begin
      if (raw_dma_cmd_valid && raw_dma_cmd_ready) begin
        raw_dma_kind_valid_q <= 1'b1;
        raw_dma_kind_q       <= raw_dma_cmd.kind;
      end
      if (raw_dma_rsp_valid && raw_dma_rsp_ready) begin
        raw_dma_kind_valid_q <= 1'b0;
      end
    end
  end

  // Frontends are cancellable local state, while the raw DMA is not.  A
  // sequencer abort or a consumed raw-DMA error drops the frontend obligation;
  // dma_job_control and dma_abort_drain continue servicing any accepted AXI
  // transaction until its response is observed.
  assign dma_frontend_cleanup = sequencer_aborting ||
      (raw_dma_rsp_valid && raw_dma_rsp_ready &&
       (raw_dma_rsp.status != NPU_ERR_NONE));

  // The drain shim is deliberately outside the DMA: it preserves the normal
  // frontend contracts, yet guarantees that an already-issued AXI command can
  // finish after a local data/SPAD fault or a software abort.
  dma_abort_drain u_dma_abort_drain (
    .clk_i                  (clk_i),
    .rst_ni                 (core_rst_ni),
    .abort_i                (sequencer_aborting),
    .read_discard_i         ((input_done_valid && input_done_error) ||
                             input_error_valid),
    .write_fault_i          ((output_done_valid && output_done_error) ||
                             output_error_valid),
    .read_active_i          (raw_dma_kind_valid_q &&
                             (raw_dma_kind_q == DMA_JOB_INPUT)),
    .write_active_i         (raw_dma_kind_valid_q &&
                             (raw_dma_kind_q == DMA_JOB_OUTPUT)),
    .dma_read_valid_i       (dma_read_valid),
    .dma_read_ready_o       (dma_read_ready),
    .dma_read_data_i        (dma_read_data),
    .dma_read_last_i        (dma_read_last),
    .loader_read_valid_o    (loader_read_valid),
    .loader_read_ready_i    (input_read_ready),
    .loader_read_data_o     (loader_read_data),
    .loader_read_last_o     (loader_read_last),
    .writer_write_valid_i   (output_dma_stream_valid),
    .writer_write_ready_o   (output_dma_stream_ready),
    .writer_write_data_i    (output_dma_stream_data),
    .writer_write_strb_i    (output_dma_stream_strb),
    .writer_write_last_i    (output_dma_stream_last),
    .dma_write_valid_o      (dma_write_valid),
    .dma_write_ready_i      (dma_write_ready),
    .dma_write_data_o       (dma_write_data),
    .dma_write_strb_o       (dma_write_strb),
    .dma_write_last_o       (dma_write_last),
    .read_discard_active_o  (read_discard_active),
    .read_drain_done_o      (read_drain_done),
    .write_pad_active_o     (write_pad_active),
    .write_pad_done_o       (write_pad_done),
    .write_last_error_o     (write_last_error),
    .write_beats_sent_o     (write_beats_sent)
  );

  npu_dma u_dma (
    .clk_i                 (clk_i),
    .rst_ni                (core_rst_ni),
    .dma_cmd_valid_i       (raw_dma_cmd_valid),
    .dma_cmd_ready_o       (raw_dma_cmd_ready),
    .dma_cmd_i             (raw_dma_cmd),
    .dma_rsp_valid_o       (raw_dma_rsp_valid),
    .dma_rsp_ready_i       (raw_dma_rsp_ready),
    .dma_rsp_o             (raw_dma_rsp),
    .busy_o                (raw_dma_busy),
    .axi_outstanding_o     (axi_outstanding),
    .read_stream_valid_o   (dma_read_valid),
    .read_stream_ready_i   (dma_read_ready),
    .read_stream_data_o    (dma_read_data),
    .read_stream_last_o    (dma_read_last),
    .write_stream_valid_i  (dma_write_valid),
    .write_stream_ready_o  (dma_write_ready),
    .write_stream_data_i   (dma_write_data),
    .write_stream_strb_i   (dma_write_strb),
    .write_stream_last_i   (dma_write_last),
    .m_axi_arid            (m_axi_arid),
    .m_axi_araddr          (m_axi_araddr),
    .m_axi_arlen           (m_axi_arlen),
    .m_axi_arsize          (m_axi_arsize),
    .m_axi_arburst         (m_axi_arburst),
    .m_axi_arlock          (m_axi_arlock),
    .m_axi_arcache         (m_axi_arcache),
    .m_axi_arprot          (m_axi_arprot),
    .m_axi_arqos           (m_axi_arqos),
    .m_axi_arvalid         (m_axi_arvalid),
    .m_axi_arready         (m_axi_arready),
    .m_axi_rid             (m_axi_rid),
    .m_axi_rdata           (m_axi_rdata),
    .m_axi_rresp           (m_axi_rresp),
    .m_axi_rlast           (m_axi_rlast),
    .m_axi_rvalid          (m_axi_rvalid),
    .m_axi_rready          (m_axi_rready),
    .m_axi_awid            (m_axi_awid),
    .m_axi_awaddr          (m_axi_awaddr),
    .m_axi_awlen           (m_axi_awlen),
    .m_axi_awsize          (m_axi_awsize),
    .m_axi_awburst         (m_axi_awburst),
    .m_axi_awlock          (m_axi_awlock),
    .m_axi_awcache         (m_axi_awcache),
    .m_axi_awprot          (m_axi_awprot),
    .m_axi_awqos           (m_axi_awqos),
    .m_axi_awvalid         (m_axi_awvalid),
    .m_axi_awready         (m_axi_awready),
    .m_axi_wdata           (m_axi_wdata),
    .m_axi_wstrb           (m_axi_wstrb),
    .m_axi_wlast           (m_axi_wlast),
    .m_axi_wvalid          (m_axi_wvalid),
    .m_axi_wready          (m_axi_wready),
    .m_axi_bid             (m_axi_bid),
    .m_axi_bresp           (m_axi_bresp),
    .m_axi_bvalid          (m_axi_bvalid),
    .m_axi_bready          (m_axi_bready)
  );

  always_comb begin
    spad_read_owner = 2'd0;
    if (output_writer_busy) begin
      spad_read_owner = 2'd1;
    end else if (nfu_busy) begin
      spad_read_owner = 2'd2;
    end else if (cim_engine_busy || cim_spad_line_busy) begin
      spad_read_owner = 2'd3;
    end

    spad_write_owner = 2'd0;
    if (input_loader_busy) begin
      spad_write_owner = 2'd1;
    end else if (commit_busy) begin
      spad_write_owner = 2'd2;
    end
  end

  activation_spad_router u_spad_router (
    .clk_i                            (clk_i),
    .rst_ni                           (core_rst_ni),
    .flush_i                          (compute_abort_cleanup ||
                                       dma_frontend_cleanup),
    .src_role_is_b_i                  (src_role_is_b),
    .spad_src_role_is_b_o             (spad_role),
    .read_owner_i                     (spad_read_owner),
    .write_owner_i                    (spad_write_owner),
    .active_desc_index_i              (current_desc_index),
    .controller_state_i               (sequencer_state),
    .output_rd_valid_i                (output_spad_rd_valid),
    .output_rd_ready_o                (output_spad_rd_ready),
    .output_rd_buffer_i               (output_spad_rd_buffer),
    .output_rd_lane_valid_i           (output_spad_rd_lane_valid),
    .output_rd_addr_i                 (output_spad_rd_addr),
    .output_rsp_valid_o               (output_spad_rsp_valid),
    .output_rsp_ready_i               (output_spad_rsp_ready),
    .output_rsp_lane_valid_o          (output_spad_rsp_lane_valid),
    .output_rsp_data_o                (output_spad_rsp_data),
    .output_rsp_bounds_error_o        (output_spad_rsp_bounds_error),
    .nfu_rd_valid_i                   (nfu_spad_rd_valid),
    .nfu_rd_ready_o                   (nfu_spad_rd_ready),
    .nfu_rd_buffer_i                  (nfu_spad_rd_buffer),
    .nfu_rd_lane_valid_i              (nfu_spad_rd_lane_valid),
    .nfu_rd_addr_i                    (nfu_spad_rd_addr),
    .nfu_rsp_valid_o                  (nfu_spad_rsp_valid),
    .nfu_rsp_ready_i                  (nfu_spad_rsp_ready),
    .nfu_rsp_lane_valid_o             (nfu_spad_rsp_lane_valid),
    .nfu_rsp_data_o                   (nfu_spad_rsp_data),
    .nfu_rsp_bounds_error_o           (nfu_spad_rsp_bounds_error),
    .cim_rd_valid_i                   (cim_spad_rd_valid),
    .cim_rd_ready_o                   (cim_spad_rd_ready),
    .cim_rd_buffer_i                  (cim_spad_rd_buffer),
    .cim_rd_lane_valid_i              (cim_spad_rd_lane_valid),
    .cim_rd_addr_i                    (cim_spad_rd_addr),
    .cim_rsp_valid_o                  (cim_spad_rsp_valid),
    .cim_rsp_ready_i                  (cim_spad_rsp_ready),
    .cim_rsp_lane_valid_o             (cim_spad_rsp_lane_valid),
    .cim_rsp_data_o                   (cim_spad_rsp_data),
    .cim_rsp_bounds_error_o           (cim_spad_rsp_bounds_error),
    .input_wr_valid_i                 (input_spad_wr_valid),
    .input_wr_ready_o                 (input_spad_wr_ready),
    .input_wr_buffer_i                (input_spad_wr_buffer),
    .input_wr_lane_valid_i            (input_spad_wr_lane_valid),
    .input_wr_addr_i                  (input_spad_wr_addr),
    .input_wr_data_i                  (input_spad_wr_data),
    .input_wr_commit_o                (input_spad_wr_commit),
    .input_wr_bounds_error_o          (input_spad_wr_bounds_error),
    .postop_wr_valid_i                (postop_spad_wr_valid),
    .postop_wr_ready_o                (postop_spad_wr_ready),
    .postop_wr_buffer_i               (postop_spad_wr_buffer),
    .postop_wr_lane_valid_i           (postop_spad_wr_lane_valid),
    .postop_wr_addr_i                 (postop_spad_wr_addr),
    .postop_wr_data_i                 (postop_spad_wr_data),
    .postop_wr_commit_o               (postop_spad_wr_commit),
    .postop_wr_bounds_error_o         (postop_spad_wr_bounds_error),
    .spad_rd_req_valid_o              (physical_spad_rd_valid),
    .spad_rd_req_ready_i              (physical_spad_rd_ready),
    .spad_rd_buffer_o                 (physical_spad_rd_buffer),
    .spad_rd_lane_valid_o             (physical_spad_rd_lane_valid),
    .spad_rd_addr_o                   (physical_spad_rd_addr),
    .spad_rd_rsp_valid_i              (physical_spad_rsp_valid),
    .spad_rd_rsp_ready_o              (physical_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i         (physical_spad_rsp_lane_valid),
    .spad_rd_rsp_data_i               (physical_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i       (physical_spad_rsp_bounds_error),
    .spad_wr_valid_o                  (physical_spad_wr_valid),
    .spad_wr_ready_i                  (physical_spad_wr_ready),
    .spad_wr_buffer_o                 (physical_spad_wr_buffer),
    .spad_wr_lane_valid_o             (physical_spad_wr_lane_valid),
    .spad_wr_addr_o                   (physical_spad_wr_addr),
    .spad_wr_data_o                   (physical_spad_wr_data),
    .spad_wr_commit_i                 (physical_spad_wr_commit),
    .spad_wr_bounds_error_i           (physical_spad_wr_bounds_error),
    .error_event_valid_o              (spad_router_error_valid),
    .error_event_ready_i              (spad_router_error_ready),
    .error_event_o                    (spad_router_error),
    .busy_o                           (spad_router_busy)
  );

  activation_spad u_activation_spad (
    .clk_i                  (clk_i),
    .rst_ni                 (core_rst_ni),
    .src_role_is_b_i        (spad_role),
    .rd_req_valid_i         (physical_spad_rd_valid),
    .rd_req_ready_o         (physical_spad_rd_ready),
    .rd_buffer_i            (physical_spad_rd_buffer),
    .rd_lane_valid_i        (physical_spad_rd_lane_valid),
    .rd_addr_i              (physical_spad_rd_addr),
    .rd_rsp_valid_o         (physical_spad_rsp_valid),
    .rd_rsp_ready_i         (physical_spad_rsp_ready),
    .rd_rsp_lane_valid_o    (physical_spad_rsp_lane_valid),
    .rd_rsp_data_o          (physical_spad_rsp_data),
    .rd_rsp_bounds_error_o  (physical_spad_rsp_bounds_error),
    .wr_valid_i             (physical_spad_wr_valid),
    .wr_ready_o             (physical_spad_wr_ready),
    .wr_buffer_i            (physical_spad_wr_buffer),
    .wr_lane_valid_i        (physical_spad_wr_lane_valid),
    .wr_addr_i              (physical_spad_wr_addr),
    .wr_data_i              (physical_spad_wr_data),
    .wr_commit_o            (physical_spad_wr_commit),
    .wr_bounds_error_o      (physical_spad_wr_bounds_error),
    .bounds_error_o         (physical_spad_bounds_error)
  );

  assign error_src_valid[0] = dispatch_error_valid;
  assign error_src_event[0] = dispatch_error;
  assign dispatch_error_ready = error_src_ready[0];
  assign error_src_valid[1] = engine_rsp_mux_error_valid;
  assign error_src_event[1] = engine_rsp_mux_error;
  assign engine_rsp_mux_error_ready = error_src_ready[1];
  assign error_src_valid[2] = engine_result_mux_error_valid;
  assign error_src_event[2] = engine_result_mux_error;
  assign engine_result_mux_error_ready = error_src_ready[2];
  assign error_src_valid[3] = nfu_error_valid;
  assign error_src_event[3] = nfu_error;
  assign nfu_error_ready = error_src_ready[3];
  assign error_src_valid[4] = cim_error_valid;
  assign error_src_event[4] = cim_error;
  assign cim_error_ready = error_src_ready[4];
  assign error_src_valid[5] = spad_router_error_valid;
  assign error_src_event[5] = spad_router_error;
  assign spad_router_error_ready = error_src_ready[5];
  assign error_src_valid[6] = input_error_valid;
  assign error_src_event[6] = input_error;
  assign input_error_ready = error_src_ready[6];
  assign error_src_valid[7] = output_error_valid;
  assign error_src_event[7] = output_error;
  assign output_error_ready = error_src_ready[7];
  assign error_src_valid[8] = weight_router_error_valid;
  assign error_src_event[8] = weight_router_error;
  assign weight_router_error_ready = error_src_ready[8];
  assign error_src_valid[9] = param_router_error_valid;
  assign error_src_event[9] = param_router_error;
  assign param_router_error_ready = error_src_ready[9];

  npu_error_arbiter #(
    .NUM_SOURCES (ERROR_SOURCES)
  ) u_error_arbiter (
    .clk_i          (clk_i),
    .rst_ni         (core_rst_ni),
    .src_valid_i    (error_src_valid),
    .src_ready_o    (error_src_ready),
    .src_event_i    (error_src_event),
    .event_valid_o  (runtime_error_valid),
    .event_ready_i  (runtime_error_ready),
    .event_o        (runtime_error)
  );

  always_ff @(posedge clk_i or negedge core_rst_ni) begin
    if (!core_rst_ni) begin
      compute_abort_q       <= 1'b0;
      aborting_prev_q       <= 1'b0;
      sequencer_state_prev_q <= CTRL_IDLE;
    end else begin
      aborting_prev_q        <= sequencer_aborting;
      sequencer_state_prev_q <= sequencer_state;
      if (!sequencer_aborting) begin
        compute_abort_q <= 1'b0;
      end else if (!aborting_prev_q &&
                   is_compute_phase(sequencer_state_prev_q)) begin
        compute_abort_q <= 1'b1;
      end
    end
  end

  // Outside CTRL_DECODE, valid decoder outputs are stale work.  Consume them
  // during DRAIN and wait until the decoder once again advertises IDLE.
  assign decoded_op_ready = sequencer_decoded_op_ready ||
                            sequencer_aborting;
  assign decode_error_ready = sequencer_decode_error_ready ||
                              sequencer_aborting;
  assign decode_pipeline_busy = !fetch_ready;

  // A compute-phase abort cancels producers and consumers together.  SRAM and
  // SPAD routers keep their downstream outstanding bit and locally consume
  // the registered response, so this early flush cannot strand a memory port.
  // DMA-phase aborts use dma_abort_drain instead and never assert this signal.
  assign compute_abort_cleanup = compute_abort_q ||
      (sequencer_aborting && !aborting_prev_q &&
       is_compute_phase(sequencer_state_prev_q));

  // A real Macro has no architectural cancel pin.  After adapter cancellation
  // the physical operation is allowed to finish, with its outputs ignored;
  // DRAIN cannot retire until the Macro reports both interfaces idle.
  assign macro_quiescent = !macro_prog_inflight_q &&
                           !macro_compute_inflight_q &&
                           !macro_acc_valid && !macro_err_valid;

  assign barrier_ok = !issue_busy && !ctrl_busy && !nfu_busy &&
                      !cim_param_fetch_busy && !cim_engine_busy &&
                      !cim_spad_line_busy && !cim_weight_fetch_busy &&
                      !adapter_busy && macro_quiescent && !postop_param_busy &&
                      !shared_postop_busy && !commit_busy &&
                      !weight_router_busy && !param_router_busy &&
                      !spad_router_busy && !lut_rsp_valid && !dma_job_busy &&
                      !raw_dma_busy && !axi_outstanding;

  assign drain_ok = barrier_ok && !input_loader_busy &&
                    !output_writer_busy && !runtime_error_valid &&
                    !decode_pipeline_busy && !read_discard_active &&
                    !write_pad_active;

  assign stall_any = (issue_engine_valid && !issue_engine_ready) ||
                     (engine_result_valid && !engine_result_ready) ||
                     (param_result_valid && !param_result_ready) ||
                     (post_valid && !post_ready) ||
                     (engine_rsp_valid && !engine_rsp_ready) ||
                     (commit_rsp_valid && !commit_rsp_ready) ||
                     (raw_dma_cmd_valid && !raw_dma_cmd_ready) ||
                     (raw_dma_rsp_valid && !raw_dma_rsp_ready);

  assign debug_status = {
    macro_err_valid,
    macro_all_aligned,
    axi_outstanding,
    spad_router_busy,
    param_router_busy,
    weight_router_busy,
    output_writer_busy,
    input_loader_busy,
    commit_busy,
    shared_postop_busy,
    postop_param_busy,
    adapter_busy,
    cim_engine_busy,
    nfu_busy,
    dma_job_busy,
    raw_dma_busy,
    active_owner_valid_q,
    active_owner_q,
    sequencer_state,
    current_desc_index[4:0]
  };

endmodule
