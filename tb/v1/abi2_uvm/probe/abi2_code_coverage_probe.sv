`timescale 1ns/1ps
module abi2_code_coverage_probe_dut(input logic clk, rst, enable, output logic q);
  typedef enum logic [1:0] {IDLE, RUN, DONE} state_t;
  state_t state;
  always @(posedge clk) begin
    if (rst) begin state <= IDLE; q <= 0; end
    else case (state)
      IDLE: if (enable) begin state <= RUN; q <= 1; end
      RUN: begin state <= DONE; q <= !q; end
      DONE: begin state <= IDLE; q <= 0; end
      default: state <= IDLE;
    endcase
  end
endmodule
module abi2_code_coverage_probe;
  logic clk=0, rst=1, enable=0, q;
  always #5 clk=~clk;
  abi2_code_coverage_probe_dut dut(.*);
  initial begin
    repeat(2) @(negedge clk); rst=0;
    repeat(2) @(negedge clk); enable=1;
    repeat(8) @(negedge clk);
    if (dut.state !== dut.DONE) $fatal(1,"state probe failed");
    $display("ABI2_CODE_COVERAGE_PROBE_PASS"); $finish;
  end
endmodule
