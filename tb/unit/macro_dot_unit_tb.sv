`timescale 1ns/1ps

module macro_dot_unit_tb;
  import npu_types_pkg::*;

  logic clk;
  logic rst_n;
  logic cmd_valid;
  logic cmd_ready;
  macro_cmd_t cmd;
  logic [15:0] operand_index;
  logic signed [7:0] operand_input;
  logic signed [7:0] operand_weight;
  logic rsp_valid;
  logic rsp_ready;
  macro_rsp_t rsp;
  logic busy;

  logic signed [7:0] input_values  [0:NPU_MAX_ELEMENTS-1];
  logic signed [7:0] weight_values [0:NPU_MAX_ELEMENTS-1];

  macro_behavior_model #(
    .COMPUTE_LATENCY(0)
  ) dut (
    .clk_i            (clk),
    .rst_ni           (rst_n),
    .cmd_valid_i      (cmd_valid),
    .cmd_ready_o      (cmd_ready),
    .cmd_i            (cmd),
    .operand_index_o  (operand_index),
    .operand_input_i  (operand_input),
    .operand_weight_i (operand_weight),
    .rsp_valid_o      (rsp_valid),
    .rsp_ready_i      (rsp_ready),
    .rsp_o            (rsp),
    .busy_o           (busy)
  );

  always #5 clk = ~clk;

  always_comb begin
    operand_input  = input_values[operand_index];
    operand_weight = weight_values[operand_index];
  end

  task automatic run_dot_case(
    input logic [15:0] count,
    input logic signed [23:0] expected,
    input logic [7:0] tag,
    input string case_name
  );
    integer expected_index;
    logic signed [23:0] held_accumulator;
    begin
      @(negedge clk);
      cmd.opcode        = MACRO_OP_DOT;
      cmd.element_count = count;
      cmd.tag           = tag;
      cmd_valid         = 1'b1;
      rsp_ready         = 1'b0;
      while (!cmd_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;

      for (expected_index = 0; expected_index < count;
           expected_index = expected_index + 1) begin
        if (rsp_valid || !busy || cmd_ready ||
            (operand_index !== expected_index[15:0])) begin
          $fatal(1,
                 "%s: bad compute progress at element %0d index=%0d busy=%0b",
                 case_name, expected_index, operand_index, busy);
        end
        @(posedge clk);
        @(negedge clk);
      end

      if (!rsp_valid) begin
        $fatal(1, "%s: response missing after final element", case_name);
      end
      if (rsp.error || (rsp.tag !== tag) ||
          (rsp.accumulator !== expected)) begin
        $fatal(1,
               "%s: error=%0b tag=%0d accumulator=%0d expected=%0d",
               case_name, rsp.error, rsp.tag, rsp.accumulator, expected);
      end

      held_accumulator = rsp.accumulator;
      repeat (3) begin
        @(negedge clk);
        if (!rsp_valid || cmd_ready ||
            (rsp.accumulator !== held_accumulator) || (rsp.tag !== tag)) begin
          $fatal(1, "%s: response changed while backpressured", case_name);
        end
      end

      rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_ready = 1'b0;
      if (busy || rsp_valid || !cmd_ready) begin
        $fatal(1, "%s: Macro did not return to idle", case_name);
      end
    end
  endtask

  task automatic run_error_case(
    input macro_opcode_e opcode,
    input logic [15:0] count,
    input logic [7:0] tag,
    input string case_name
  );
    begin
      @(negedge clk);
      cmd.opcode        = opcode;
      cmd.element_count = count;
      cmd.tag           = tag;
      cmd_valid         = 1'b1;
      rsp_ready         = 1'b0;
      if (!cmd_ready) begin
        $fatal(1, "%s: Macro was not ready for invalid command", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;
      if (!rsp_valid || !rsp.error || (rsp.tag !== tag)) begin
        $fatal(1, "%s: invalid command was not rejected", case_name);
      end
      rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_ready = 1'b0;
    end
  endtask

  initial begin : macro_tests
    integer index;

    clk       = 1'b0;
    rst_n     = 1'b0;
    cmd_valid = 1'b0;
    cmd       = '0;
    rsp_ready = 1'b0;
    for (index = 0; index < NPU_MAX_ELEMENTS; index = index + 1) begin
      input_values[index]  = '0;
      weight_values[index] = '0;
    end

    repeat (3) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;

    input_values[0]  = 8'sd127;
    weight_values[0] = 8'sd127;
    input_values[1]  = 8'sh80;
    weight_values[1] = 8'sh80;
    input_values[2]  = 8'sd127;
    weight_values[2] = 8'sh80;
    run_dot_case(16'd3, 24'sd16257, 8'h31, "signed-product extremes");

    for (index = 0; index < NPU_MAX_ELEMENTS; index = index + 1) begin
      input_values[index]  = 8'sd127;
      weight_values[index] = 8'sd127;
    end
    run_dot_case(16'd256, 24'sd4129024, 8'h32,
                 "maximum positive operands");

    for (index = 0; index < NPU_MAX_ELEMENTS; index = index + 1) begin
      input_values[index]  = 8'sh80;
      weight_values[index] = 8'sh80;
    end
    run_dot_case(16'd256, 24'sd4194304, 8'h33,
                 "maximum negative operands");

    for (index = 0; index < NPU_MAX_ELEMENTS; index = index + 1) begin
      input_values[index]  = 8'sh80;
      weight_values[index] = 8'sd127;
    end
    run_dot_case(16'd256, -24'sd4161536, 8'h34,
                 "maximum negative accumulation");

    run_error_case(MACRO_OP_DOT, 16'd0,   8'h71, "zero count");
    run_error_case(MACRO_OP_DOT, 16'd257, 8'h72, "count above limit");
    run_error_case(MACRO_OP_ADD, 16'd1,   8'h73, "reserved opcode");

    $display("PASS: signed INT8 Macro DOT extremes and 256-element boundary");
    $finish;
  end

endmodule
