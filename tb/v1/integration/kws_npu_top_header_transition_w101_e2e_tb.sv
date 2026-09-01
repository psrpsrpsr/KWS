`timescale 1ns/1ps

// Reuse the production-input AXI/CSR/SPAD harness.  COMBINED_P selects the
// seven-descriptor Header -> Transition block0 program, its independent
// golden pipeline, and its architectural event expectations.
`include "tb/v1/integration/kws_npu_top_header_w101_e2e_tb.sv"

module kws_npu_top_header_transition_w101_e2e_tb;
  kws_npu_top_header_w101_e2e_tb #(
    .COMBINED_P (1'b1)
  ) u_combined_test ();
endmodule
