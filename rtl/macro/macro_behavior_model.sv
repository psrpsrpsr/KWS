`timescale 1ns/1ps

module macro_behavior_model #(
  parameter int unsigned COMPUTE_LATENCY = 4
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  logic                           cmd_valid_i,
  output logic                           cmd_ready_o,
  input  npu_types_pkg::macro_cmd_t      cmd_i,

  output logic                           rsp_valid_o,
  input  logic                           rsp_ready_i,
  output npu_types_pkg::macro_rsp_t      rsp_o,
  output logic                           busy_o
);
  import npu_types_pkg::*;

  logic [15:0] cycles_left_q;
  macro_rsp_t pending_rsp_q;

  function automatic logic signed [23:0] calculate_accumulator(
    input macro_cmd_t command
  );
    logic signed [7:0]  input_seed;
    logic signed [7:0]  weight_seed;
    logic signed [8:0]  sample_sum;
    logic signed [15:0] sample_product;
    logic signed [31:0] result;
    begin
      // Deterministic v0.1 stand-in for a real Macro: the low address bytes
      // seed repeatable signed samples.  This keeps software/RTL traces stable
      // while the physical Macro RTL is still under development.
      input_seed    = command.input_addr[7:0];
      weight_seed   = command.weight_addr[7:0];
      sample_sum     = input_seed + weight_seed;
      sample_product = input_seed * weight_seed;
      unique case (command.opcode)
        MACRO_OP_NOP: result = 32'sd0;
        MACRO_OP_DOT: result = sample_product * $signed({1'b0, command.element_count});
        MACRO_OP_ADD: result = sample_sum *
                               $signed({1'b0, command.element_count});
        MACRO_OP_MUL: result = sample_product;
        default:      result = 32'sd0;
      endcase
      calculate_accumulator = result[23:0];
    end
  endfunction

  assign cmd_ready_o = !busy_o && !rsp_valid_o;
  assign rsp_o       = pending_rsp_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cycles_left_q <= '0;
      pending_rsp_q <= '0;
      rsp_valid_o   <= 1'b0;
      busy_o        <= 1'b0;
    end else begin
      if (rsp_valid_o && rsp_ready_i) begin
        rsp_valid_o <= 1'b0;
      end

      if (cmd_valid_i && cmd_ready_o) begin
        pending_rsp_q.accumulator <= calculate_accumulator(cmd_i);
        pending_rsp_q.tag         <= cmd_i.tag;
        pending_rsp_q.error       <= (cmd_i.element_count == 0);
        busy_o                     <= 1'b1;
        if (COMPUTE_LATENCY < 1) begin
          cycles_left_q <= 16'd1;
        end else begin
          cycles_left_q <= COMPUTE_LATENCY;
        end
      end else if (busy_o) begin
        if (cycles_left_q > 1) begin
          cycles_left_q <= cycles_left_q - 1'b1;
        end else begin
          busy_o      <= 1'b0;
          rsp_valid_o <= 1'b1;
        end
      end
    end
  end

endmodule
