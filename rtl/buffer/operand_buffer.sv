`timescale 1ns/1ps

module operand_buffer (
  input  logic                                clk_i,
  input  logic                                rst_ni,

  input  logic                                load_valid_i,
  output logic                                load_ready_o,
  input  npu_types_pkg::dma_read_beat_t       load_beat_i,

  input  logic [15:0]                         read_index_i,
  output logic signed [7:0]                   input_data_o,
  output logic signed [7:0]                   weight_data_o
);
  import npu_types_pkg::*;

  logic signed [7:0] input_mem  [0:NPU_MAX_ELEMENTS-1];
  logic signed [7:0] weight_mem [0:NPU_MAX_ELEMENTS-1];

  assign load_ready_o = (load_beat_i.index < NPU_MAX_ELEMENTS);

  always_ff @(posedge clk_i) begin
    if (load_valid_i && load_ready_o) begin
      if (load_beat_i.is_weight) begin
        weight_mem[load_beat_i.index] <= load_beat_i.data;
      end else begin
        input_mem[load_beat_i.index] <= load_beat_i.data;
      end
    end
  end

  always_comb begin
    input_data_o  = '0;
    weight_data_o = '0;
    if (read_index_i < NPU_MAX_ELEMENTS) begin
      input_data_o  = input_mem[read_index_i];
      weight_data_o = weight_mem[read_index_i];
    end
  end

  // Operand RAM contents are intentionally not reset.  Every accepted job
  // overwrites exactly element_count entries in both arrays before compute.
  logic unused_reset;
  assign unused_reset = rst_ni;

endmodule
