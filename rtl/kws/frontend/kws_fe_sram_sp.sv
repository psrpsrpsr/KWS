`timescale 1ns/1ps
// Portable synchronous single-port memory adapter. One acknowledged operation
// outstanding; a write is committed at request acceptance, response follows.
// Reset/flush discard responses, not memory contents or already accepted writes.
module kws_fe_sram_sp #(
  parameter integer DATA_W=64, ADDR_W=9, DEPTH=512, TAG_W=32
) (
  input logic clk_i, rst_ni, flush_i,
  input logic req_valid_i, output logic req_ready_o,
  input logic write_i, input logic [ADDR_W-1:0] addr_i,
  input logic [DATA_W-1:0] wdata_i, input logic [TAG_W-1:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [DATA_W-1:0] rdata_o, output logic error_o,
  output logic [TAG_W-1:0] tag_o
);
  logic [DATA_W-1:0] mem [0:DEPTH-1];
  logic valid_q;
  logic [DATA_W-1:0] read_data_q;
  logic read_zero_q;
  assign req_ready_o = rst_ni && !flush_i && !valid_q;
  assign rsp_valid_o = rst_ni && !flush_i && valid_q;
  assign rdata_o = read_zero_q ? '0 : read_data_q;
  // Portable synchronous RAM template: data array and read register have no
  // reset. A separate response mask preserves zero-data write/error replies
  // without imposing an asynchronous reset on inferred storage.
  always_ff @(posedge clk_i) begin
    if (req_valid_i && req_ready_o) begin
      read_zero_q <= write_i || addr_i >= DEPTH;
      if (addr_i < DEPTH) begin
        if (write_i) mem[addr_i] <= wdata_i;
        else read_data_q <= mem[addr_i];
      end
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) valid_q <= 1'b0;
    else if (flush_i) valid_q <= 1'b0;
    else begin
      if (rsp_valid_o && rsp_ready_i) valid_q <= 1'b0;
      if (req_valid_i && req_ready_o) begin
        valid_q <= 1'b1; tag_o <= tag_i; error_o <= addr_i >= DEPTH;
      end
    end
  end
endmodule
