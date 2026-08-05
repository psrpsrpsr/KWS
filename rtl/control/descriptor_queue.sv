`timescale 1ns/1ps

module descriptor_queue #(
  parameter int unsigned DEPTH = 2
) (
  input  logic                                  clk_i,
  input  logic                                  rst_ni,

  input  logic                                  in_valid_i,
  output logic                                  in_ready_o,
  input  npu_types_pkg::npu_descriptor_t        in_desc_i,

  output logic                                  out_valid_o,
  input  logic                                  out_ready_i,
  output npu_types_pkg::npu_descriptor_t        out_desc_o,

  output logic                                  full_o,
  output logic                                  empty_o,
  output logic [((DEPTH < 1) ? 1 : $clog2(DEPTH + 1))-1:0] count_o
);
  import npu_types_pkg::*;

  localparam int unsigned PTR_W = (DEPTH <= 1) ? 1 : $clog2(DEPTH);

  npu_descriptor_t mem [0:DEPTH-1];
  logic [PTR_W-1:0] rd_ptr_q;
  logic [PTR_W-1:0] wr_ptr_q;
  logic push;
  logic pop;

  initial begin
    if (DEPTH < 1) begin
      $fatal(1, "descriptor_queue DEPTH must be at least one");
    end
  end

  assign empty_o     = (count_o == '0);
  assign full_o      = (count_o == DEPTH);
  assign in_ready_o  = !full_o;
  assign out_valid_o = !empty_o;
  assign out_desc_o  = mem[rd_ptr_q];
  assign push        = in_valid_i && in_ready_o;
  assign pop         = out_valid_o && out_ready_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_ptr_q <= '0;
      wr_ptr_q <= '0;
      count_o  <= '0;
    end else begin
      if (push) begin
        mem[wr_ptr_q] <= in_desc_i;
        if (wr_ptr_q == DEPTH-1) begin
          wr_ptr_q <= '0;
        end else begin
          wr_ptr_q <= wr_ptr_q + 1'b1;
        end
      end

      if (pop) begin
        if (rd_ptr_q == DEPTH-1) begin
          rd_ptr_q <= '0;
        end else begin
          rd_ptr_q <= rd_ptr_q + 1'b1;
        end
      end

      unique case ({push, pop})
        2'b10: count_o <= count_o + 1'b1;
        2'b01: count_o <= count_o - 1'b1;
        default: count_o <= count_o;
      endcase
    end
  end

endmodule
