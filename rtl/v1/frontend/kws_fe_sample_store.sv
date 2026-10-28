`timescale 1ns/1ps
// PCM SRAM + immutable profile Hamming ROM read on the same accepted request.
// Loader writes only while ownership is unlocked. Integration must load the
// entire PCM block before START; reset does not initialize or erase the SRAM.
module kws_fe_sample_store (
  input logic clk_i, rst_ni, flush_i, locked_i,
  input logic load_valid_i, output logic load_ready_o,
  input logic [13:0] load_addr_i, input logic [15:0] load_data_i,
  output logic load_error_o,
  input logic req_valid_i, output logic req_ready_o,
  input logic [13:0] pcm_addr_i, input logic [8:0] coeff_addr_i,
  input logic [31:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [15:0] pcm_o, coeff_o,
  output logic [31:0] tag_o, output logic error_o
);
  `include "rtl/kws/frontend/kws_fe_hamming_table.svh"
  logic [15:0] pcm_mem [0:15999];
  logic valid_q;
  logic [15:0] pcm_read_q;
  logic pcm_zero_q;
  assign req_ready_o = rst_ni && !flush_i && locked_i && !valid_q;
  assign load_ready_o = rst_ni && !flush_i && !locked_i && !valid_q;
  assign rsp_valid_o = rst_ni && !flush_i && valid_q;
  assign pcm_o = pcm_zero_q ? 16'b0 : pcm_read_q;
  // Data storage has no asynchronous reset. The accepted-transfer enables
  // already exclude reset/flush; only response ownership must be reset.
  // Read data and its invalid-address mask are captured on the SAME edge as
  // valid/tag below, preserving the original one-response latency.
  always_ff @(posedge clk_i) begin
    if (load_valid_i && load_ready_o && load_addr_i < 16000)
      pcm_mem[load_addr_i] <= load_data_i;
    if (req_valid_i && req_ready_o) begin
      pcm_zero_q <= pcm_addr_i >= 16000;
      if (pcm_addr_i < 16000) pcm_read_q <= pcm_mem[pcm_addr_i];
      coeff_o <= coeff_addr_i < 480 ? HAMMING_Q15[coeff_addr_i] : 16'b0;
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin valid_q<=1'b0; load_error_o<=1'b0; end
    else if (flush_i) begin valid_q<=1'b0; load_error_o<=1'b0; end
    else begin
      load_error_o <= 1'b0;
      if (load_valid_i && load_ready_o) begin
        load_error_o <= load_addr_i >= 16000;
      end
      if (rsp_valid_o && rsp_ready_i) valid_q <= 1'b0;
      if (req_valid_i && req_ready_o) begin
        valid_q<=1'b1; tag_o<=tag_i;
        error_o <= (pcm_addr_i >= 16000) || (coeff_addr_i >= 480);
      end
    end
  end
endmodule
