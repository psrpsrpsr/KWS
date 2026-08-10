`timescale 1ns/1ps

module npu_single_macro_ctrl (
  input  logic                                  clk_i,
  input  logic                                  rst_ni,

  input  logic                                  desc_valid_i,
  output logic                                  desc_ready_o,
  input  npu_types_pkg::npu_descriptor_t        desc_i,

  output logic                                  dma_cmd_valid_o,
  input  logic                                  dma_cmd_ready_i,
  output npu_types_pkg::dma_cmd_t               dma_cmd_o,
  input  logic                                  dma_done_i,
  input  logic                                  dma_error_i,
  input  logic                                  dma_protocol_error_i,
  input  logic [7:0]                            dma_rsp_tag_i,

  output logic                                  macro_cmd_valid_o,
  input  logic                                  macro_cmd_ready_i,
  output npu_types_pkg::macro_cmd_t             macro_cmd_o,
  input  logic                                  macro_rsp_valid_i,
  output logic                                  macro_rsp_ready_o,
  input  npu_types_pkg::macro_rsp_t             macro_rsp_i,

  output logic signed [23:0]                    quant_value_o,
  output logic signed [15:0]                    quant_multiplier_o,
  output logic        [4:0]                     quant_shift_o,
  output logic signed [7:0]                     quant_zero_point_o,
  input  logic signed [7:0]                     quant_result_i,
  input  logic                                  quant_saturated_i,

  output logic                                  busy_o,
  output logic                                  completion_valid_o,
  output logic                                  completion_error_o,
  output npu_types_pkg::npu_error_e             error_code_o,
  output logic [3:0]                            state_o,

  output logic                                  trace_valid_o,
  output npu_types_pkg::npu_trace_event_e       trace_event_o,
  output logic [3:0]                            trace_state_o,
  output logic [63:0]                           trace_addr_o,
  output logic [31:0]                           trace_data_o,
  output logic [7:0]                            trace_tag_o,
  output npu_types_pkg::npu_error_e             trace_status_o
);
  import npu_types_pkg::*;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_WEIGHT_REQ,
    ST_WEIGHT_WAIT,
    ST_INPUT_REQ,
    ST_INPUT_WAIT,
    ST_MACRO_REQ,
    ST_MACRO_WAIT,
    ST_POST_OP,
    ST_WRITEBACK_REQ,
    ST_WRITEBACK_WAIT,
    ST_COMPLETE,
    ST_ERROR
  } state_e;

  state_e state_q;
  state_e state_d;
  state_e previous_state_q;
  npu_descriptor_t desc_q;
  logic signed [23:0] accumulator_q;
  logic signed [7:0] quantized_q;
  npu_error_e error_code_q;

  function automatic logic descriptor_is_invalid(
    input npu_descriptor_t descriptor
  );
    begin
      descriptor_is_invalid =
        (descriptor.element_count == 0) ||
        (descriptor.input_addr == 0) ||
        (descriptor.weight_addr == 0) ||
        (descriptor.output_addr == 0) ||
        (descriptor.element_count > NPU_MAX_ELEMENTS) ||
        (descriptor.opcode != MACRO_OP_DOT) ||
        (descriptor.input_addr[1:0] != 2'b00) ||
        (descriptor.weight_addr[1:0] != 2'b00) ||
        (descriptor.output_addr[1:0] != 2'b00);
    end
  endfunction

  assign state_o             = state_q;
  assign error_code_o        = error_code_q;
  assign quant_value_o       = accumulator_q;
  assign quant_multiplier_o  = desc_q.quant_multiplier;
  assign quant_shift_o       = desc_q.quant_shift;
  assign quant_zero_point_o  = desc_q.output_zero_point;

  always_comb begin
    state_d              = state_q;
    desc_ready_o         = 1'b0;
    dma_cmd_valid_o      = 1'b0;
    dma_cmd_o            = '0;
    macro_cmd_valid_o    = 1'b0;
    macro_cmd_o          = '0;
    macro_rsp_ready_o    = 1'b0;
    busy_o               = 1'b1;
    completion_valid_o   = 1'b0;
    completion_error_o   = 1'b0;

    unique case (state_q)
      ST_IDLE: begin
        busy_o       = 1'b0;
        desc_ready_o = 1'b1;
        if (desc_valid_i && desc_ready_o) begin
          if (descriptor_is_invalid(desc_i)) begin
            state_d = ST_ERROR;
          end else begin
            state_d = ST_WEIGHT_REQ;
          end
        end
      end

      ST_WEIGHT_REQ: begin
        dma_cmd_valid_o = 1'b1;
        dma_cmd_o.opcode = DMA_READ_WEIGHT;
        dma_cmd_o.addr   = desc_q.weight_addr;
        dma_cmd_o.length = desc_q.element_count;
        dma_cmd_o.tag    = desc_q.tag;
        if (dma_cmd_valid_o && dma_cmd_ready_i) begin
          state_d = ST_WEIGHT_WAIT;
        end
      end

      ST_WEIGHT_WAIT: begin
        if ((dma_done_i || dma_error_i || dma_protocol_error_i) &&
            (dma_rsp_tag_i != desc_q.tag)) begin
          state_d = ST_ERROR;
        end else if (dma_protocol_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_done_i) begin
          state_d = ST_INPUT_REQ;
        end
      end

      ST_INPUT_REQ: begin
        dma_cmd_valid_o = 1'b1;
        dma_cmd_o.opcode = DMA_READ_INPUT;
        dma_cmd_o.addr   = desc_q.input_addr;
        dma_cmd_o.length = desc_q.element_count;
        dma_cmd_o.tag    = desc_q.tag;
        if (dma_cmd_valid_o && dma_cmd_ready_i) begin
          state_d = ST_INPUT_WAIT;
        end
      end

      ST_INPUT_WAIT: begin
        if ((dma_done_i || dma_error_i || dma_protocol_error_i) &&
            (dma_rsp_tag_i != desc_q.tag)) begin
          state_d = ST_ERROR;
        end else if (dma_protocol_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_done_i) begin
          state_d = ST_MACRO_REQ;
        end
      end

      ST_MACRO_REQ: begin
        macro_cmd_valid_o          = 1'b1;
        macro_cmd_o.opcode         = desc_q.opcode;
        macro_cmd_o.element_count  = desc_q.element_count;
        macro_cmd_o.tag            = desc_q.tag;
        if (macro_cmd_valid_o && macro_cmd_ready_i) begin
          state_d = ST_MACRO_WAIT;
        end
      end

      ST_MACRO_WAIT: begin
        macro_rsp_ready_o = 1'b1;
        if (macro_rsp_valid_i && macro_rsp_ready_o) begin
          if ((macro_rsp_i.tag != desc_q.tag) || macro_rsp_i.error) begin
            state_d = ST_ERROR;
          end else begin
            state_d = ST_POST_OP;
          end
        end
      end

      ST_POST_OP: begin
        // The quantizer is combinational. Spend one explicit state here so its
        // result is registered before being presented to the DMA write command.
        state_d = ST_WRITEBACK_REQ;
      end

      ST_WRITEBACK_REQ: begin
        dma_cmd_valid_o       = 1'b1;
        dma_cmd_o.opcode      = DMA_WRITE_OUTPUT;
        dma_cmd_o.addr        = desc_q.output_addr;
        dma_cmd_o.length      = 16'd1;
        dma_cmd_o.write_data  = quantized_q;
        dma_cmd_o.tag         = desc_q.tag;
        if (dma_cmd_valid_o && dma_cmd_ready_i) begin
          state_d = ST_WRITEBACK_WAIT;
        end
      end

      ST_WRITEBACK_WAIT: begin
        if ((dma_done_i || dma_error_i || dma_protocol_error_i) &&
            (dma_rsp_tag_i != desc_q.tag)) begin
          state_d = ST_ERROR;
        end else if (dma_protocol_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_error_i) begin
          state_d = ST_ERROR;
        end else if (dma_done_i) begin
          state_d = ST_COMPLETE;
        end
      end

      ST_COMPLETE: begin
        completion_valid_o = 1'b1;
        state_d            = ST_IDLE;
      end

      ST_ERROR: begin
        completion_valid_o = 1'b1;
        completion_error_o = 1'b1;
        state_d            = ST_IDLE;
      end

      default: state_d = ST_ERROR;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q          <= ST_IDLE;
      previous_state_q <= ST_IDLE;
      desc_q           <= '0;
      accumulator_q    <= '0;
      quantized_q      <= '0;
      error_code_q     <= NPU_ERR_NONE;
      trace_valid_o    <= 1'b0;
      trace_event_o    <= TRACE_DESC_ACCEPT;
      trace_state_o    <= '0;
      trace_addr_o     <= '0;
      trace_data_o     <= '0;
      trace_tag_o      <= '0;
      trace_status_o   <= NPU_ERR_NONE;
    end else begin
      previous_state_q <= state_q;
      state_q          <= state_d;
      trace_valid_o    <= 1'b0;

      if (desc_valid_i && desc_ready_o) begin
        desc_q <= desc_i;
        if (descriptor_is_invalid(desc_i)) begin
          error_code_q <= NPU_ERR_INVALID_DESC;
        end else begin
          error_code_q <= NPU_ERR_NONE;
        end
      end

      if ((state_q == ST_WEIGHT_WAIT || state_q == ST_INPUT_WAIT ||
           state_q == ST_WRITEBACK_WAIT) &&
          (dma_done_i || dma_error_i || dma_protocol_error_i)) begin
        if (dma_rsp_tag_i != desc_q.tag) begin
          error_code_q <= NPU_ERR_PROTOCOL;
        end else if (dma_protocol_error_i) begin
          error_code_q <= NPU_ERR_PROTOCOL;
        end else if (dma_error_i) begin
          error_code_q <= NPU_ERR_DMA;
        end
      end

      if (state_q == ST_MACRO_WAIT && macro_rsp_valid_i && macro_rsp_ready_o) begin
        accumulator_q <= macro_rsp_i.accumulator;
        if (macro_rsp_i.tag != desc_q.tag) begin
          error_code_q <= NPU_ERR_PROTOCOL;
        end else if (macro_rsp_i.error) begin
          error_code_q <= NPU_ERR_MACRO;
        end
      end

      if (state_q == ST_POST_OP) begin
        quantized_q <= quant_result_i;
      end

      // Emit at most one registered event per cycle.  These events describe
      // accepted work and completed handshakes, not requested intentions.
      if (desc_valid_i && desc_ready_o) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_DESC_ACCEPT;
        trace_state_o  <= ST_IDLE;
        trace_addr_o   <= '0;
        trace_data_o   <= {16'd0, desc_i.element_count};
        trace_tag_o    <= desc_i.tag;
        trace_status_o <= descriptor_is_invalid(desc_i) ?
                          NPU_ERR_INVALID_DESC : NPU_ERR_NONE;
      end else if ((state_q == ST_WEIGHT_REQ) &&
                   dma_cmd_valid_o && dma_cmd_ready_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_DMA_WEIGHT_START;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.weight_addr;
        trace_data_o   <= {16'd0, desc_q.element_count};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_WEIGHT_WAIT) && dma_done_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_DMA_WEIGHT_DONE;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.weight_addr;
        trace_data_o   <= {16'd0, desc_q.element_count};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= (dma_rsp_tag_i == desc_q.tag) ?
                          NPU_ERR_NONE : NPU_ERR_PROTOCOL;
      end else if ((state_q == ST_INPUT_REQ) &&
                   dma_cmd_valid_o && dma_cmd_ready_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_DMA_INPUT_START;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.input_addr;
        trace_data_o   <= {16'd0, desc_q.element_count};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_INPUT_WAIT) && dma_done_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_DMA_INPUT_DONE;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.input_addr;
        trace_data_o   <= {16'd0, desc_q.element_count};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= (dma_rsp_tag_i == desc_q.tag) ?
                          NPU_ERR_NONE : NPU_ERR_PROTOCOL;
      end else if ((state_q == ST_MACRO_REQ) &&
                   macro_cmd_valid_o && macro_cmd_ready_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_MACRO_PROGRAM;
        trace_state_o  <= state_q;
        trace_addr_o   <= '0;
        trace_data_o   <= {30'd0, desc_q.opcode};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_MACRO_WAIT) &&
                   (previous_state_q == ST_MACRO_REQ)) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_COMPUTE_START;
        trace_state_o  <= state_q;
        trace_addr_o   <= '0;
        trace_data_o   <= {16'd0, desc_q.element_count};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_MACRO_WAIT) &&
                   macro_rsp_valid_i && macro_rsp_ready_o) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_MACRO_RESULT;
        trace_state_o  <= state_q;
        trace_addr_o   <= '0;
        trace_data_o   <= {8'd0, macro_rsp_i.accumulator};
        trace_tag_o    <= macro_rsp_i.tag;
        trace_status_o <= (macro_rsp_i.tag != desc_q.tag) ?
                          NPU_ERR_PROTOCOL :
                          (macro_rsp_i.error ? NPU_ERR_MACRO : NPU_ERR_NONE);
      end else if (state_q == ST_POST_OP) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_POST_OP_DONE;
        trace_state_o  <= state_q;
        trace_addr_o   <= '0;
        trace_data_o   <= {24'd0, quant_result_i};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_WRITEBACK_REQ) &&
                   dma_cmd_valid_o && dma_cmd_ready_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_WRITEBACK_START;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.output_addr;
        trace_data_o   <= 32'd1;
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= NPU_ERR_NONE;
      end else if ((state_q == ST_WRITEBACK_WAIT) && dma_done_i) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_WRITEBACK_DONE;
        trace_state_o  <= state_q;
        trace_addr_o   <= desc_q.output_addr;
        trace_data_o   <= {24'd0, quantized_q};
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= (dma_rsp_tag_i == desc_q.tag) ?
                          NPU_ERR_NONE : NPU_ERR_PROTOCOL;
      end else if ((state_q == ST_COMPLETE) || (state_q == ST_ERROR)) begin
        trace_valid_o  <= 1'b1;
        trace_event_o  <= TRACE_COMPLETE;
        trace_state_o  <= state_q;
        trace_addr_o   <= '0;
        trace_data_o   <= '0;
        trace_tag_o    <= desc_q.tag;
        trace_status_o <= (state_q == ST_COMPLETE) ?
                          NPU_ERR_NONE : error_code_q;
      end
    end
  end

  // Kept visible in waveforms even though saturation is informational in v0.1.
  logic unused_quant_saturated;
  assign unused_quant_saturated = quant_saturated_i;

endmodule
