`timescale 1ns/1ps

module macro_behavior_model #(
  parameter int unsigned COMPUTE_LATENCY = 4
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  logic                           cmd_valid_i,
  output logic                           cmd_ready_o,
  input  npu_types_pkg::macro_cmd_t      cmd_i,

  output logic [15:0]                    operand_index_o,
  input  logic signed [7:0]              operand_input_i,
  input  logic signed [7:0]              operand_weight_i,

  output logic                           rsp_valid_o,
  input  logic                           rsp_ready_i,
  output npu_types_pkg::macro_rsp_t      rsp_o,
  output logic                           busy_o
);
  import npu_types_pkg::*;

  typedef enum logic [1:0] {
    ST_IDLE,
    ST_COMPUTE,
    ST_DELAY,
    ST_RESPONSE
  } state_e;

  state_e state_q;
  macro_cmd_t command_q;
  macro_rsp_t pending_rsp_q;
  logic [15:0] operand_index_q;
  logic [15:0] cycles_left_q;
  logic signed [31:0] accumulator_q;
  logic signed [15:0] product;
  logic signed [31:0] product_extended;
  logic signed [31:0] accumulator_next;

  initial begin
    if (COMPUTE_LATENCY > 65535) begin
      $fatal(1, "macro_behavior_model COMPUTE_LATENCY must fit 16 bits");
    end
  end

  assign cmd_ready_o      = (state_q == ST_IDLE);
  assign rsp_valid_o      = (state_q == ST_RESPONSE);
  assign rsp_o            = pending_rsp_q;
  assign busy_o           = (state_q != ST_IDLE);
  assign operand_index_o  = operand_index_q;

  always_comb begin
    product          = $signed(operand_input_i) * $signed(operand_weight_i);
    product_extended = {{16{product[15]}}, product};
    accumulator_next = accumulator_q + product_extended;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q          <= ST_IDLE;
      command_q        <= '0;
      pending_rsp_q    <= '0;
      operand_index_q  <= '0;
      cycles_left_q    <= '0;
      accumulator_q    <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            command_q                    <= cmd_i;
            operand_index_q             <= '0;
            cycles_left_q               <= '0;
            accumulator_q               <= '0;
            pending_rsp_q.accumulator   <= '0;
            pending_rsp_q.tag           <= cmd_i.tag;
            pending_rsp_q.error         <=
              (cmd_i.opcode != MACRO_OP_DOT) ||
              (cmd_i.element_count == 0) ||
              (cmd_i.element_count > NPU_MAX_ELEMENTS);
            if ((cmd_i.opcode != MACRO_OP_DOT) ||
                (cmd_i.element_count == 0) ||
                (cmd_i.element_count > NPU_MAX_ELEMENTS)) begin
              state_q <= ST_RESPONSE;
            end else begin
              state_q <= ST_COMPUTE;
            end
          end
        end

        ST_COMPUTE: begin
          accumulator_q <= accumulator_next;
          if (operand_index_q + 1'b1 == command_q.element_count) begin
            pending_rsp_q.accumulator <= accumulator_next[23:0];
            if (COMPUTE_LATENCY == 0) begin
              state_q <= ST_RESPONSE;
            end else begin
              cycles_left_q <= COMPUTE_LATENCY;
              state_q       <= ST_DELAY;
            end
          end else begin
            operand_index_q <= operand_index_q + 1'b1;
          end
        end

        ST_DELAY: begin
          if (cycles_left_q <= 1) begin
            state_q <= ST_RESPONSE;
          end else begin
            cycles_left_q <= cycles_left_q - 1'b1;
          end
        end

        ST_RESPONSE: begin
          if (rsp_valid_o && rsp_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: begin
          pending_rsp_q.error <= 1'b1;
          state_q              <= ST_RESPONSE;
        end
      endcase
    end
  end

endmodule
