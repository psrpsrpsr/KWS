`timescale 1ns/1ps

module dma_engine #(
  parameter int unsigned BASE_LATENCY = 2,
  parameter int unsigned BYTES_PER_CYCLE = 16
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  logic                           cmd_valid_i,
  output logic                           cmd_ready_o,
  input  npu_types_pkg::dma_cmd_t        cmd_i,

  output logic                           busy_o,
  output logic                           done_o,
  output logic                           error_o,

  // v0.1 exposes the committed INT8 write so a testbench or a later memory
  // adapter can observe it. Read commands model transfer time; their payload
  // is consumed by the Macro behavior model through the descriptor seeds.
  output logic                           writeback_valid_o,
  output logic [63:0]                    writeback_addr_o,
  output logic signed [7:0]              writeback_data_o,
  output logic [7:0]                     writeback_tag_o
);
  import npu_types_pkg::*;

  dma_cmd_t cmd_q;
  logic [31:0] cycles_left_q;
  logic invalid_cmd_q;
  logic [31:0] transfer_cycles;

  initial begin
    if (BYTES_PER_CYCLE < 1) begin
      $fatal(1, "dma_engine BYTES_PER_CYCLE must be at least one");
    end
  end

  always_comb begin
    if (BYTES_PER_CYCLE < 1) begin
      transfer_cycles = 1;
    end else begin
      transfer_cycles =
        (cmd_i.length + BYTES_PER_CYCLE - 1) / BYTES_PER_CYCLE;
    end
    if (transfer_cycles == 0) begin
      transfer_cycles = 1;
    end
  end

  assign cmd_ready_o = !busy_o;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cmd_q              <= '0;
      cycles_left_q      <= '0;
      invalid_cmd_q      <= 1'b0;
      busy_o              <= 1'b0;
      done_o              <= 1'b0;
      error_o             <= 1'b0;
      writeback_valid_o   <= 1'b0;
      writeback_addr_o    <= '0;
      writeback_data_o    <= '0;
      writeback_tag_o     <= '0;
    end else begin
      done_o            <= 1'b0;
      error_o           <= 1'b0;
      writeback_valid_o <= 1'b0;

      if (cmd_valid_i && cmd_ready_o) begin
        cmd_q         <= cmd_i;
        busy_o         <= 1'b1;
        invalid_cmd_q <= (cmd_i.length == 0) || (cmd_i.opcode == 2'b11);
        if ((cmd_i.length == 0) || (cmd_i.opcode == 2'b11)) begin
          cycles_left_q <= 32'd1;
        end else begin
          cycles_left_q <= BASE_LATENCY + transfer_cycles;
        end
      end else if (busy_o) begin
        if (cycles_left_q > 1) begin
          cycles_left_q <= cycles_left_q - 1'b1;
        end else begin
          busy_o <= 1'b0;
          if (invalid_cmd_q) begin
            error_o <= 1'b1;
          end else begin
            done_o <= 1'b1;
            if (cmd_q.opcode == DMA_WRITE_OUTPUT) begin
              writeback_valid_o <= 1'b1;
              writeback_addr_o  <= cmd_q.addr;
              writeback_data_o  <= cmd_q.write_data;
              writeback_tag_o   <= cmd_q.tag;
            end
          end
        end
      end
    end
  end

endmodule
