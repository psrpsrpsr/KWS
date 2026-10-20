`timescale 1ns/1ps

// ASIC-safe storage boundary for the ABI-2 W8/typed-parameter/LUT image.
//
// The loader writes physical banks while load_locked_i is low.  Runtime reads
// use logical ABI addresses and have one outstanding request per independent
// memory.  Contents intentionally have neither reset nor file initialization;
// an SoC loader, scan/MBIST path, or testbench must populate them explicitly.
module abi2_model_mem (
  input  logic                         clk_i,
  input  logic                         rst_ni,
  input  logic                         flush_i,
  input  logic                         load_locked_i,

  input  logic                         weight_load_valid_i,
  output logic                         weight_load_ready_o,
  input  logic [1:0]                   weight_load_bank_i,
  input  logic [8:0]                   weight_load_row_i,
  input  logic [31:0]                  weight_load_data_i,
  input  logic [3:0]                   weight_load_strb_i,
  output logic                         weight_load_commit_o,

  input  logic                         parameter_load_valid_i,
  output logic                         parameter_load_ready_o,
  input  logic [1:0]                   parameter_load_bank_i,
  input  logic [8:0]                   parameter_load_row_i,
  input  logic [127:0]                 parameter_load_data_i,
  output logic                         parameter_load_commit_o,

  input  logic                         lut_load_valid_i,
  output logic                         lut_load_ready_o,
  input  logic [11:0]                  lut_load_addr_i,
  input  logic [7:0]                   lut_load_data_i,
  output logic                         lut_load_commit_o,
  output logic                         lut_load_bounds_error_o,

  // One logical 16-byte weight line.  Byte n is returned in [8*n +: 8].
  input  logic                         weight_req_valid_i,
  output logic                         weight_req_ready_o,
  input  logic [8:0]                   weight_req_row_i,
  output logic                         weight_rsp_valid_o,
  input  logic                         weight_rsp_ready_i,
  output logic [127:0]                 weight_rsp_data_o,

  // Global parameter index maps to bank=index[1:0], row=index[10:2].
  input  logic                         parameter_req_valid_i,
  output logic                         parameter_req_ready_o,
  input  logic [10:0]                  parameter_req_index_i,
  output logic                         parameter_rsp_valid_o,
  input  logic                         parameter_rsp_ready_i,
  output logic [127:0]                 parameter_rsp_data_o,

  input  logic                         lut_req_valid_i,
  output logic                         lut_req_ready_o,
  input  logic [11:0]                  lut_req_addr_i,
  output logic                         lut_rsp_valid_o,
  input  logic                         lut_rsp_ready_i,
  output logic [7:0]                   lut_rsp_data_o,
  output logic                         lut_rsp_bounds_error_o
);
  import kws_npu_abi2_pkg::*;

  localparam int unsigned WEIGHT_ROWS =
      WEIGHT_BANK_SECTION_BYTES / SPAD_WORD_BYTES;
  localparam int unsigned PARAMETER_ROWS =
      PARAMETER_RECORD_COUNT / SPAD_BANK_COUNT;

  (* ram_style = "block" *)
  logic [127:0] parameter_mem [0:SPAD_BANK_COUNT-1][0:PARAMETER_ROWS-1];
  (* ram_style = "block" *)
  logic [7:0] lut_mem [0:LUT_BACKING_SECTION_BYTES-1];

  // Keep the read registers unpacked.  Each generated memory process
  // then owns one distinct variable instead of driving a constant slice of one
  // packed variable, which is accepted inconsistently by ASIC lint/inference
  // tools.
  logic [7:0] weight_rd_byte_q [0:SPAD_BANK_COUNT-1][0:SPAD_WORD_BYTES-1];
  logic [127:0] parameter_rd_record_q [0:SPAD_BANK_COUNT-1];
  logic [1:0]   parameter_rsp_bank_q;
  logic [7:0]   lut_rd_byte_q;

  logic weight_rsp_valid_q;
  logic parameter_rsp_valid_q;
  logic lut_rsp_valid_q;
  logic lut_rsp_bounds_error_q;

  logic weight_load_accept;
  logic parameter_load_accept;
  logic lut_load_accept;
  logic weight_req_accept;
  logic parameter_req_accept;
  logic lut_req_accept;
  logic lut_load_in_bounds;
  logic lut_req_in_bounds;

  assign weight_load_ready_o = rst_ni && !flush_i && !load_locked_i;
  assign parameter_load_ready_o = rst_ni && !flush_i && !load_locked_i;
  assign lut_load_ready_o = rst_ni && !flush_i && !load_locked_i;

  assign weight_load_accept = weight_load_valid_i && weight_load_ready_o;
  assign parameter_load_accept =
      parameter_load_valid_i && parameter_load_ready_o;
  assign lut_load_accept = lut_load_valid_i && lut_load_ready_o;
  assign lut_load_in_bounds =
      int'(lut_load_addr_i) < LUT_BACKING_SECTION_BYTES;

  assign weight_req_ready_o = rst_ni && !flush_i &&
                              (!weight_rsp_valid_q || weight_rsp_ready_i);
  assign parameter_req_ready_o = rst_ni && !flush_i &&
                                 (!parameter_rsp_valid_q ||
                                  parameter_rsp_ready_i);
  assign lut_req_ready_o = rst_ni && !flush_i &&
                           (!lut_rsp_valid_q || lut_rsp_ready_i);
  assign weight_req_accept = weight_req_valid_i && weight_req_ready_o;
  assign parameter_req_accept =
      parameter_req_valid_i && parameter_req_ready_o;
  assign lut_req_accept = lut_req_valid_i && lut_req_ready_o;
  assign lut_req_in_bounds =
      int'(lut_req_addr_i) < LUT_BACKING_SECTION_BYTES;

  assign weight_rsp_valid_o = weight_rsp_valid_q;
  assign parameter_rsp_valid_o = parameter_rsp_valid_q;
  assign lut_rsp_valid_o = lut_rsp_valid_q;
  assign lut_rsp_data_o = lut_rd_byte_q;
  assign lut_rsp_bounds_error_o = lut_rsp_bounds_error_q;

  always_comb begin : p_weight_response_pack
    weight_rsp_data_o = '0;
    for (integer bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1) begin
      for (integer byte_index = 0; byte_index < SPAD_WORD_BYTES;
           byte_index = byte_index + 1) begin
        weight_rsp_data_o[(bank*SPAD_WORD_BYTES+byte_index)*8 +: 8] =
            weight_rd_byte_q[bank][byte_index];
      end
    end
  end

  always_comb begin : p_parameter_response_mux
    parameter_rsp_data_o = parameter_rd_record_q[parameter_rsp_bank_q];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    if (!rst_ni) begin
      weight_rsp_valid_q        <= 1'b0;
      parameter_rsp_valid_q     <= 1'b0;
      parameter_rsp_bank_q      <= '0;
      lut_rsp_valid_q           <= 1'b0;
      lut_rsp_bounds_error_q    <= 1'b0;
      weight_load_commit_o      <= 1'b0;
      parameter_load_commit_o   <= 1'b0;
      lut_load_commit_o         <= 1'b0;
      lut_load_bounds_error_o   <= 1'b0;
    end else if (flush_i) begin
      weight_rsp_valid_q        <= 1'b0;
      parameter_rsp_valid_q     <= 1'b0;
      parameter_rsp_bank_q      <= '0;
      lut_rsp_valid_q           <= 1'b0;
      lut_rsp_bounds_error_q    <= 1'b0;
      weight_load_commit_o      <= 1'b0;
      parameter_load_commit_o   <= 1'b0;
      lut_load_commit_o         <= 1'b0;
      lut_load_bounds_error_o   <= 1'b0;
    end else begin
      weight_load_commit_o    <= weight_load_accept &&
                                 (|weight_load_strb_i);
      parameter_load_commit_o <= parameter_load_accept;
      lut_load_commit_o       <= lut_load_accept && lut_load_in_bounds;
      lut_load_bounds_error_o <= lut_load_accept && !lut_load_in_bounds;

      if (weight_rsp_valid_q && weight_rsp_ready_i) begin
        weight_rsp_valid_q <= 1'b0;
      end
      if (weight_req_accept) begin
        weight_rsp_valid_q <= 1'b1;
      end

      if (parameter_rsp_valid_q && parameter_rsp_ready_i) begin
        parameter_rsp_valid_q <= 1'b0;
      end
      if (parameter_req_accept) begin
        parameter_rsp_valid_q <= 1'b1;
        parameter_rsp_bank_q  <= parameter_req_index_i[1:0];
      end

      if (lut_rsp_valid_q && lut_rsp_ready_i) begin
        lut_rsp_valid_q <= 1'b0;
      end
      if (lut_req_accept) begin
        lut_rsp_valid_q        <= 1'b1;
        lut_rsp_bounds_error_q <= !lut_req_in_bounds;
      end
    end
  end

  // Each physical SRAM is owned by one process.  The integration contract must
  // assert load_locked_i before runtime preflight/execute starts and keep all
  // loader valids quiescent until the job is complete.  A simultaneous accepted
  // loader write and runtime read is therefore a top-level protocol violation;
  // no SRAM collision mode is part of this unit's signed-off behavior.
  generate
    for (genvar bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1) begin : g_bank
      // An explicit 512x8 SRAM per bank/byte gives every array one whole-byte
      // write port and one synchronous read port. A procedural partial-word
      // write loop combined with a whole-word read dissolved the former W8
      // storage into flip-flops in Vivado. Neither SRAM nor read data resets.
      // At the accepting edge every byte's read register and response valid
      // update together; packing these registers adds no pipeline stage.
      for (genvar byte_index = 0; byte_index < SPAD_WORD_BYTES;
           byte_index = byte_index + 1) begin : g_weight_byte
        (* ram_style = "block" *)
        logic [7:0] mem [0:WEIGHT_ROWS-1];

        always_ff @(posedge clk_i) begin : p_weight_memory
          if (weight_req_accept) begin
            weight_rd_byte_q[bank][byte_index] <= mem[weight_req_row_i];
          end
          if (weight_load_accept && (weight_load_bank_i == bank) &&
              weight_load_strb_i[byte_index]) begin
            mem[weight_load_row_i] <= weight_load_data_i[byte_index*8 +: 8];
          end
        end
      end

      always_ff @(posedge clk_i) begin : p_parameter_bank
        if (parameter_req_accept &&
            (parameter_req_index_i[1:0] == bank)) begin
          parameter_rd_record_q[bank] <=
              parameter_mem[bank][parameter_req_index_i[10:2]];
        end
        if (parameter_load_accept && (parameter_load_bank_i == bank)) begin
          parameter_mem[bank][parameter_load_row_i] <= parameter_load_data_i;
        end
      end
    end
  endgenerate

  always_ff @(posedge clk_i) begin : p_lut_memory
    if (lut_req_accept && lut_req_in_bounds) begin
      lut_rd_byte_q <= lut_mem[lut_req_addr_i];
    end else if (lut_req_accept) begin
      lut_rd_byte_q <= '0;
    end
    if (lut_load_accept && lut_load_in_bounds) begin
      lut_mem[lut_load_addr_i] <= lut_load_data_i;
    end
  end

endmodule
