`timescale 1ns/1ps

module npu_top #(
  parameter int unsigned AXIL_ADDR_WIDTH       = 8,
  parameter int unsigned DESC_QUEUE_DEPTH      = 1,
  parameter int unsigned MACRO_COMPUTE_LATENCY = 4
) (
  input  logic                                  clk_i,
  input  logic                                  rst_ni,

  input  logic [AXIL_ADDR_WIDTH-1:0]            s_axil_awaddr_i,
  input  logic                                  s_axil_awvalid_i,
  output logic                                  s_axil_awready_o,
  input  logic [31:0]                           s_axil_wdata_i,
  input  logic [3:0]                            s_axil_wstrb_i,
  input  logic                                  s_axil_wvalid_i,
  output logic                                  s_axil_wready_o,
  output logic [1:0]                            s_axil_bresp_o,
  output logic                                  s_axil_bvalid_o,
  input  logic                                  s_axil_bready_i,

  input  logic [AXIL_ADDR_WIDTH-1:0]            s_axil_araddr_i,
  input  logic                                  s_axil_arvalid_i,
  output logic                                  s_axil_arready_o,
  output logic [31:0]                           s_axil_rdata_o,
  output logic [1:0]                            s_axil_rresp_o,
  output logic                                  s_axil_rvalid_o,
  input  logic                                  s_axil_rready_i,

  output logic [0:0]                            m_axi_arid_o,
  output logic [63:0]                           m_axi_araddr_o,
  output logic [7:0]                            m_axi_arlen_o,
  output logic [2:0]                            m_axi_arsize_o,
  output logic [1:0]                            m_axi_arburst_o,
  output logic                                  m_axi_arvalid_o,
  input  logic                                  m_axi_arready_i,
  input  logic [0:0]                            m_axi_rid_i,
  input  logic [31:0]                           m_axi_rdata_i,
  input  logic [1:0]                            m_axi_rresp_i,
  input  logic                                  m_axi_rlast_i,
  input  logic                                  m_axi_rvalid_i,
  output logic                                  m_axi_rready_o,

  output logic [0:0]                            m_axi_awid_o,
  output logic [63:0]                           m_axi_awaddr_o,
  output logic [7:0]                            m_axi_awlen_o,
  output logic [2:0]                            m_axi_awsize_o,
  output logic [1:0]                            m_axi_awburst_o,
  output logic                                  m_axi_awvalid_o,
  input  logic                                  m_axi_awready_i,
  output logic [31:0]                           m_axi_wdata_o,
  output logic [3:0]                            m_axi_wstrb_o,
  output logic                                  m_axi_wlast_o,
  output logic                                  m_axi_wvalid_o,
  input  logic                                  m_axi_wready_i,
  input  logic [0:0]                            m_axi_bid_i,
  input  logic [1:0]                            m_axi_bresp_i,
  input  logic                                  m_axi_bvalid_i,
  output logic                                  m_axi_bready_o,

  output logic                                  irq_o,
  output logic                                  busy_o,
  output logic                                  done_o,
  output logic                                  error_o,
  output npu_types_pkg::npu_error_e             error_code_o,

  // Debug copy of a write that has already received a successful AXI B
  // response.  Architectural correctness is determined from system memory.
  output logic                                  writeback_valid_o,
  output logic [63:0]                           writeback_addr_o,
  output logic signed [7:0]                     writeback_data_o,
  output logic [7:0]                            writeback_tag_o,
  output logic [3:0]                            debug_state_o,

  output logic                                  trace_valid_o,
  output npu_types_pkg::npu_trace_event_e       trace_event_o,
  output logic [3:0]                            trace_state_o,
  output logic [63:0]                           trace_addr_o,
  output logic [31:0]                           trace_data_o,
  output logic [7:0]                            trace_tag_o,
  output npu_types_pkg::npu_error_e             trace_status_o
);
  import npu_types_pkg::*;

  logic regs_desc_valid;
  logic regs_desc_ready;
  npu_descriptor_t regs_desc;

  logic queue_desc_valid;
  logic queue_desc_ready;
  npu_descriptor_t queue_desc;
  logic queue_full;
  logic queue_empty;
  logic [((DESC_QUEUE_DEPTH < 1) ? 1 :
          $clog2(DESC_QUEUE_DEPTH + 1))-1:0] queue_count;

  logic dma_cmd_valid;
  logic dma_cmd_ready;
  dma_cmd_t dma_cmd;
  logic dma_done;
  logic dma_error;
  logic dma_protocol_error;
  logic [7:0] dma_rsp_tag;
  logic dma_busy;
  logic dma_read_valid;
  logic dma_read_ready;
  dma_read_beat_t dma_read_beat;

  logic macro_cmd_valid;
  logic macro_cmd_ready;
  macro_cmd_t macro_cmd;
  logic macro_rsp_valid;
  logic macro_rsp_ready;
  macro_rsp_t macro_rsp;
  logic macro_busy;
  logic [15:0] macro_operand_index;
  logic signed [7:0] macro_input_data;
  logic signed [7:0] macro_weight_data;

  logic signed [23:0] quant_value;
  logic signed [15:0] quant_multiplier;
  logic [4:0] quant_shift;
  logic signed [7:0] quant_zero_point;
  logic signed [7:0] quant_result;
  logic quant_saturated;

  logic completion_valid;
  logic completion_error;
  logic ctrl_busy;
  npu_error_e ctrl_error_code;
  logic done_sticky;
  logic error_sticky;

  // Include accepted-but-not-yet-dispatched descriptors in BUSY.  This closes
  // the one-cycle queue handoff window and enforces the v0.1 single-in-flight
  // software contract even though the queue itself is future-proofed.
  assign busy_o       = ctrl_busy || !queue_empty || regs_desc_valid;
  assign done_o       = completion_valid && !completion_error;
  assign error_o      = completion_valid && completion_error;
  assign error_code_o = ctrl_error_code;

  axi_lite_regs #(
    .ADDR_WIDTH (AXIL_ADDR_WIDTH)
  ) u_axi_lite_regs (
    .clk_i                       (clk_i),
    .rst_ni                      (rst_ni),
    .s_axil_awaddr_i             (s_axil_awaddr_i),
    .s_axil_awvalid_i            (s_axil_awvalid_i),
    .s_axil_awready_o            (s_axil_awready_o),
    .s_axil_wdata_i              (s_axil_wdata_i),
    .s_axil_wstrb_i              (s_axil_wstrb_i),
    .s_axil_wvalid_i             (s_axil_wvalid_i),
    .s_axil_wready_o             (s_axil_wready_o),
    .s_axil_bresp_o              (s_axil_bresp_o),
    .s_axil_bvalid_o             (s_axil_bvalid_o),
    .s_axil_bready_i             (s_axil_bready_i),
    .s_axil_araddr_i             (s_axil_araddr_i),
    .s_axil_arvalid_i            (s_axil_arvalid_i),
    .s_axil_arready_o            (s_axil_arready_o),
    .s_axil_rdata_o              (s_axil_rdata_o),
    .s_axil_rresp_o              (s_axil_rresp_o),
    .s_axil_rvalid_o             (s_axil_rvalid_o),
    .s_axil_rready_i             (s_axil_rready_i),
    .desc_valid_o                (regs_desc_valid),
    .desc_ready_i                (regs_desc_ready),
    .desc_o                      (regs_desc),
    .engine_busy_i               (busy_o),
    .completion_valid_i          (completion_valid),
    .completion_error_i          (completion_error),
    .completion_error_code_i     (ctrl_error_code),
    .irq_o                       (irq_o),
    .done_sticky_o               (done_sticky),
    .error_sticky_o              (error_sticky)
  );

  descriptor_queue #(
    .DEPTH (DESC_QUEUE_DEPTH)
  ) u_descriptor_queue (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .in_valid_i  (regs_desc_valid),
    .in_ready_o  (regs_desc_ready),
    .in_desc_i   (regs_desc),
    .out_valid_o (queue_desc_valid),
    .out_ready_i (queue_desc_ready),
    .out_desc_o  (queue_desc),
    .full_o      (queue_full),
    .empty_o     (queue_empty),
    .count_o     (queue_count)
  );

  npu_single_macro_ctrl u_single_macro_ctrl (
    .clk_i                  (clk_i),
    .rst_ni                 (rst_ni),
    .desc_valid_i           (queue_desc_valid),
    .desc_ready_o           (queue_desc_ready),
    .desc_i                 (queue_desc),
    .dma_cmd_valid_o        (dma_cmd_valid),
    .dma_cmd_ready_i        (dma_cmd_ready),
    .dma_cmd_o              (dma_cmd),
    .dma_done_i             (dma_done),
    .dma_error_i            (dma_error),
    .dma_protocol_error_i   (dma_protocol_error),
    .dma_rsp_tag_i          (dma_rsp_tag),
    .macro_cmd_valid_o      (macro_cmd_valid),
    .macro_cmd_ready_i      (macro_cmd_ready),
    .macro_cmd_o            (macro_cmd),
    .macro_rsp_valid_i      (macro_rsp_valid),
    .macro_rsp_ready_o      (macro_rsp_ready),
    .macro_rsp_i            (macro_rsp),
    .quant_value_o          (quant_value),
    .quant_multiplier_o     (quant_multiplier),
    .quant_shift_o          (quant_shift),
    .quant_zero_point_o     (quant_zero_point),
    .quant_result_i         (quant_result),
    .quant_saturated_i      (quant_saturated),
    .busy_o                 (ctrl_busy),
    .completion_valid_o     (completion_valid),
    .completion_error_o     (completion_error),
    .error_code_o           (ctrl_error_code),
    .state_o                (debug_state_o),
    .trace_valid_o          (trace_valid_o),
    .trace_event_o          (trace_event_o),
    .trace_state_o          (trace_state_o),
    .trace_addr_o           (trace_addr_o),
    .trace_data_o           (trace_data_o),
    .trace_tag_o            (trace_tag_o),
    .trace_status_o         (trace_status_o)
  );

  dma_engine u_dma_engine (
    .clk_i               (clk_i),
    .rst_ni              (rst_ni),
    .cmd_valid_i         (dma_cmd_valid),
    .cmd_ready_o         (dma_cmd_ready),
    .cmd_i               (dma_cmd),
    .read_valid_o        (dma_read_valid),
    .read_ready_i        (dma_read_ready),
    .read_beat_o         (dma_read_beat),
    .busy_o              (dma_busy),
    .done_o              (dma_done),
    .error_o             (dma_error),
    .protocol_error_o    (dma_protocol_error),
    .rsp_tag_o           (dma_rsp_tag),
    .m_axi_arid_o        (m_axi_arid_o),
    .m_axi_araddr_o      (m_axi_araddr_o),
    .m_axi_arlen_o       (m_axi_arlen_o),
    .m_axi_arsize_o      (m_axi_arsize_o),
    .m_axi_arburst_o     (m_axi_arburst_o),
    .m_axi_arvalid_o     (m_axi_arvalid_o),
    .m_axi_arready_i     (m_axi_arready_i),
    .m_axi_rid_i         (m_axi_rid_i),
    .m_axi_rdata_i       (m_axi_rdata_i),
    .m_axi_rresp_i       (m_axi_rresp_i),
    .m_axi_rlast_i       (m_axi_rlast_i),
    .m_axi_rvalid_i      (m_axi_rvalid_i),
    .m_axi_rready_o      (m_axi_rready_o),
    .m_axi_awid_o        (m_axi_awid_o),
    .m_axi_awaddr_o      (m_axi_awaddr_o),
    .m_axi_awlen_o       (m_axi_awlen_o),
    .m_axi_awsize_o      (m_axi_awsize_o),
    .m_axi_awburst_o     (m_axi_awburst_o),
    .m_axi_awvalid_o     (m_axi_awvalid_o),
    .m_axi_awready_i     (m_axi_awready_i),
    .m_axi_wdata_o       (m_axi_wdata_o),
    .m_axi_wstrb_o       (m_axi_wstrb_o),
    .m_axi_wlast_o       (m_axi_wlast_o),
    .m_axi_wvalid_o      (m_axi_wvalid_o),
    .m_axi_wready_i      (m_axi_wready_i),
    .m_axi_bid_i         (m_axi_bid_i),
    .m_axi_bresp_i       (m_axi_bresp_i),
    .m_axi_bvalid_i      (m_axi_bvalid_i),
    .m_axi_bready_o      (m_axi_bready_o),
    .writeback_valid_o   (writeback_valid_o),
    .writeback_addr_o    (writeback_addr_o),
    .writeback_data_o    (writeback_data_o),
    .writeback_tag_o     (writeback_tag_o)
  );

  operand_buffer u_operand_buffer (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .load_valid_i   (dma_read_valid),
    .load_ready_o   (dma_read_ready),
    .load_beat_i    (dma_read_beat),
    .read_index_i   (macro_operand_index),
    .input_data_o   (macro_input_data),
    .weight_data_o  (macro_weight_data)
  );

  macro_behavior_model #(
    .COMPUTE_LATENCY (MACRO_COMPUTE_LATENCY)
  ) u_macro_behavior_model (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .cmd_valid_i (macro_cmd_valid),
    .cmd_ready_o (macro_cmd_ready),
    .cmd_i       (macro_cmd),
    .operand_index_o  (macro_operand_index),
    .operand_input_i  (macro_input_data),
    .operand_weight_i (macro_weight_data),
    .rsp_valid_o (macro_rsp_valid),
    .rsp_ready_i (macro_rsp_ready),
    .rsp_o       (macro_rsp),
    .busy_o      (macro_busy)
  );

  int24_to_int8_quant u_int24_to_int8_quant (
    .value_i       (quant_value),
    .multiplier_i  (quant_multiplier),
    .shift_i       (quant_shift),
    .zero_point_i  (quant_zero_point),
    .value_o       (quant_result),
    .saturated_o   (quant_saturated)
  );

endmodule
