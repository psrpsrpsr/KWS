`timescale 1ns/1ps
`include "rtl/v1/include/kws_npu_impl.svh"

module descriptor_mem #(
  parameter int unsigned DESC_COUNT = 69,
  parameter int unsigned IMPLEMENTATION_P = `KWS_NPU_IMPL_FPGA,
  parameter              INIT_FILE  = ""
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  logic                           req_valid_i,
  output logic                           req_ready_o,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0] req_index_i,

  output logic                           rsp_valid_o,
  input  logic                           rsp_ready_i,
  output kws_npu_pkg::npu_desc_raw_t      rsp_raw_o,
  output logic                           rsp_bounds_error_o
);
  import kws_npu_pkg::*;

  npu_desc_raw_t desc_mem [0:DESC_DEPTH-1];

  npu_desc_raw_t rsp_raw_q;
  logic          rsp_valid_q;
  logic          rsp_bounds_error_q;

  initial begin : p_init
    if ((DESC_COUNT == 0) || (DESC_COUNT > DESC_DEPTH)) begin
      $fatal(1,
             "descriptor_mem: DESC_COUNT=%0d must be in the range 1..%0d",
             DESC_COUNT, DESC_DEPTH);
    end
    if ((IMPLEMENTATION_P != `KWS_NPU_IMPL_FPGA) &&
        (IMPLEMENTATION_P != `KWS_NPU_IMPL_ASIC)) begin
      $fatal(1, "descriptor_mem: illegal IMPLEMENTATION_P=%0d",
             IMPLEMENTATION_P);
    end
  end

  generate
    if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_FPGA) &&
        (INIT_FILE != "")) begin : g_fpga_init
      initial begin
        $readmemh(INIT_FILE, desc_mem, 0, DESC_COUNT - 1);
      end
    end else if ((IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC) &&
                 (INIT_FILE != "")) begin : g_asic_reject_init
      initial begin
        $fatal(1,
               "descriptor_mem: ASIC implementation forbids INIT_FILE");
      end
    end
  endgenerate

  // A request may replace a response in the cycle in which that response is
  // accepted.  Otherwise the response holding register applies backpressure.
  assign req_ready_o        = rst_ni && (!rsp_valid_q || rsp_ready_i);
  assign rsp_valid_o        = rsp_valid_q;
  assign rsp_raw_o          = rsp_raw_q;
  assign rsp_bounds_error_o = rsp_bounds_error_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rsp_valid_q        <= 1'b0;
      rsp_raw_q          <= '0;
      rsp_bounds_error_q <= 1'b0;
    end else begin
      if (rsp_valid_q && rsp_ready_i) begin
        rsp_valid_q <= 1'b0;
      end

      if (req_valid_i && req_ready_o) begin
        rsp_valid_q <= 1'b1;
        if (req_index_i < DESC_COUNT) begin
          rsp_raw_q          <= desc_mem[req_index_i];
          rsp_bounds_error_q <= 1'b0;
        end else begin
          // An invalid address never indexes the physical RAM.  It still
          // produces a normal response transaction so the sequencer cannot
          // deadlock while reporting BAD_DESCRIPTOR.
          rsp_raw_q          <= '0;
          rsp_bounds_error_q <= 1'b1;
        end
      end
    end
  end

endmodule
