`timescale 1ns/1ps

package npu_types_pkg;

  // Single-Macro NPU v0.1 uses byte-addressed, 64-bit system addresses and a
  // 32-bit AXI-Lite control plane.  Keep all shared contracts in this package
  // so leaf blocks do not grow private, incompatible copies of the types.
  localparam logic [31:0] NPU_VERSION = 32'h0001_0000;
  localparam int unsigned NPU_MAX_ELEMENTS = 256;

  typedef enum logic [1:0] {
    MACRO_OP_NOP = 2'b00,
    MACRO_OP_DOT = 2'b01,
    MACRO_OP_ADD = 2'b10,
    MACRO_OP_MUL = 2'b11
  } macro_opcode_e;

  typedef enum logic [1:0] {
    DMA_READ_WEIGHT = 2'b00,
    DMA_READ_INPUT  = 2'b01,
    DMA_WRITE_OUTPUT = 2'b10
  } dma_opcode_e;

  typedef enum logic [7:0] {
    NPU_ERR_NONE         = 8'h00,
    NPU_ERR_INVALID_DESC = 8'h01,
    NPU_ERR_DMA          = 8'h02,
    NPU_ERR_MACRO        = 8'h03,
    NPU_ERR_PROTOCOL     = 8'h04,
    NPU_ERR_TIMEOUT      = 8'h05
  } npu_error_e;

  // v0.1 produces one accumulated result per descriptor.  quant_multiplier
  // and quant_shift implement: round(acc * multiplier / 2**shift) + zero_point.
  typedef struct packed {
    logic [63:0]          input_addr;
    logic [63:0]          weight_addr;
    logic [63:0]          output_addr;
    logic [15:0]          element_count;
    logic signed [15:0]   quant_multiplier;
    logic [4:0]           quant_shift;
    logic signed [7:0]    output_zero_point;
    macro_opcode_e        opcode;
    logic [7:0]           tag;
  } npu_descriptor_t;

  typedef struct packed {
    dma_opcode_e          opcode;
    logic [63:0]          addr;
    logic [15:0]          length;
    logic signed [7:0]    write_data;
    logic [7:0]           tag;
  } dma_cmd_t;

  // Payload returned by a DMA read.  v0.1 is byte-addressed and both operand
  // arrays contain signed INT8 values, so one accepted beat is one element.
  typedef struct packed {
    logic                 is_weight;
    logic signed [7:0]    data;
    logic [15:0]          index;
    logic                 last;
    logic [7:0]           tag;
  } dma_read_beat_t;

  typedef struct packed {
    macro_opcode_e        opcode;
    logic [15:0]          element_count;
    logic [7:0]           tag;
  } macro_cmd_t;

  typedef struct packed {
    logic signed [23:0]   accumulator;
    logic [7:0]           tag;
    logic                 error;
  } macro_rsp_t;

  // Registered functional events used by the simulator-independent trace
  // checker.  Absolute cycles are intentionally not part of the contract.
  typedef enum logic [3:0] {
    TRACE_DESC_ACCEPT,
    TRACE_DMA_WEIGHT_START,
    TRACE_DMA_WEIGHT_DONE,
    TRACE_DMA_INPUT_START,
    TRACE_DMA_INPUT_DONE,
    TRACE_MACRO_PROGRAM,
    TRACE_COMPUTE_START,
    TRACE_MACRO_RESULT,
    TRACE_POST_OP_DONE,
    TRACE_WRITEBACK_START,
    TRACE_WRITEBACK_DONE,
    TRACE_COMPLETE
  } npu_trace_event_e;

endpackage
