`timescale 1ns/1ps

// Reuse the production Header AXI/CSR/SPAD harness while selecting the
// CONV2D-on-CIM descriptor, K16 spatial gather and A8 exact-range parameters.
`include "tb/v1/integration/kws_npu_top_header_w101_e2e_tb.sv"

module kws_npu_top_header_w101_cim_e2e_tb;
  kws_npu_top_header_w101_e2e_tb #(
    .CIM_HEADER_P (1'b1)
  ) u_cim_header_test ();
endmodule
