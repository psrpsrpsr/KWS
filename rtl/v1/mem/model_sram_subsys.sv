`timescale 1ns/1ps
`include "rtl/v1/include/kws_npu_impl.svh"

module model_sram_subsys #(
  parameter int unsigned IMPLEMENTATION_P = `KWS_NPU_IMPL_FPGA,
  parameter WEIGHT_INIT_FILE0 = "",
  parameter WEIGHT_INIT_FILE1 = "",
  parameter WEIGHT_INIT_FILE2 = "",
  parameter WEIGHT_INIT_FILE3 = "",
  parameter PARAM_INIT_FILE0  = "",
  parameter PARAM_INIT_FILE1  = "",
  parameter PARAM_INIT_FILE2  = "",
  parameter PARAM_INIT_FILE3  = "",
  parameter LUT_INIT_FILE     = ""
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // Four 32-bit weight banks at one common row form a 128-bit response.
  // Bank 0 occupies bits [31:0], bank 3 bits [127:96].
  input  logic                  weight_req_valid_i,
  output logic                  weight_req_ready_o,
  input  logic [8:0]            weight_req_row_i,
  output logic                  weight_rsp_valid_o,
  input  logic                  weight_rsp_ready_i,
  output logic [127:0]          weight_rsp_data_o,

  // Four 128-bit parameter records at one common row form a 512-bit response.
  // Record bank 0 occupies bits [127:0].
  input  logic                  param_req_valid_i,
  output logic                  param_req_ready_o,
  input  logic [8:0]            param_req_row_i,
  output logic                  param_rsp_valid_o,
  input  logic                  param_rsp_ready_i,
  output logic [511:0]          param_rsp_data_o,

  // Each lane has a private copy, so all four addresses may differ.
  input  logic                  lut_req_valid_i,
  output logic                  lut_req_ready_o,
  input  logic [3:0][7:0]       lut_req_addr_i,
  output logic                  lut_rsp_valid_o,
  input  logic                  lut_rsp_ready_i,
  output logic [3:0][7:0]       lut_rsp_data_o
);
  import kws_npu_pkg::*;

  logic [31:0]  weight_mem [0:ACT_BANKS-1][0:WEIGHT_BANK_DEPTH-1];
  logic [127:0] param_mem  [0:ACT_BANKS-1][0:PARAM_BANK_DEPTH-1];
  logic [7:0]   lut_mem    [0:ACT_BANKS-1][0:255];

  logic         weight_rsp_valid_q;
  logic [127:0] weight_rsp_data_q;
  logic         param_rsp_valid_q;
  logic [511:0] param_rsp_data_q;
  logic         lut_rsp_valid_q;
  logic [3:0][7:0] lut_rsp_data_q;

  generate
    if (IMPLEMENTATION_P == `KWS_NPU_IMPL_FPGA) begin : g_fpga_init
      initial begin : p_model_init
        if (WEIGHT_INIT_FILE0 != "") begin
          $readmemh(WEIGHT_INIT_FILE0, weight_mem[0]);
        end
        if (WEIGHT_INIT_FILE1 != "") begin
          $readmemh(WEIGHT_INIT_FILE1, weight_mem[1]);
        end
        if (WEIGHT_INIT_FILE2 != "") begin
          $readmemh(WEIGHT_INIT_FILE2, weight_mem[2]);
        end
        if (WEIGHT_INIT_FILE3 != "") begin
          $readmemh(WEIGHT_INIT_FILE3, weight_mem[3]);
        end

        if (PARAM_INIT_FILE0 != "") begin
          $readmemh(PARAM_INIT_FILE0, param_mem[0]);
        end
        if (PARAM_INIT_FILE1 != "") begin
          $readmemh(PARAM_INIT_FILE1, param_mem[1]);
        end
        if (PARAM_INIT_FILE2 != "") begin
          $readmemh(PARAM_INIT_FILE2, param_mem[2]);
        end
        if (PARAM_INIT_FILE3 != "") begin
          $readmemh(PARAM_INIT_FILE3, param_mem[3]);
        end

        if (LUT_INIT_FILE != "") begin
          $readmemh(LUT_INIT_FILE, lut_mem[0]);
          $readmemh(LUT_INIT_FILE, lut_mem[1]);
          $readmemh(LUT_INIT_FILE, lut_mem[2]);
          $readmemh(LUT_INIT_FILE, lut_mem[3]);
        end
      end
    end else if (IMPLEMENTATION_P == `KWS_NPU_IMPL_ASIC) begin : g_asic_init
      initial begin : p_reject_file_init
        if ((WEIGHT_INIT_FILE0 != "") || (WEIGHT_INIT_FILE1 != "") ||
            (WEIGHT_INIT_FILE2 != "") || (WEIGHT_INIT_FILE3 != "") ||
            (PARAM_INIT_FILE0 != "") || (PARAM_INIT_FILE1 != "") ||
            (PARAM_INIT_FILE2 != "") || (PARAM_INIT_FILE3 != "") ||
            (LUT_INIT_FILE != "")) begin
          $fatal(1,
                 "model_sram_subsys: ASIC implementation forbids INIT_FILE parameters");
        end
      end
    end else begin : g_bad_implementation
      initial begin
        $fatal(1, "model_sram_subsys: illegal IMPLEMENTATION_P=%0d",
               IMPLEMENTATION_P);
      end
    end
  endgenerate

  assign weight_req_ready_o = rst_ni &&
                              (!weight_rsp_valid_q || weight_rsp_ready_i);
  assign weight_rsp_valid_o = weight_rsp_valid_q;
  assign weight_rsp_data_o  = weight_rsp_data_q;

  assign param_req_ready_o = rst_ni &&
                             (!param_rsp_valid_q || param_rsp_ready_i);
  assign param_rsp_valid_o = param_rsp_valid_q;
  assign param_rsp_data_o  = param_rsp_data_q;

  assign lut_req_ready_o = rst_ni &&
                           (!lut_rsp_valid_q || lut_rsp_ready_i);
  assign lut_rsp_valid_o = lut_rsp_valid_q;
  assign lut_rsp_data_o  = lut_rsp_data_q;

  // Each interface has a one-entry holding register.  A request accepted at
  // edge N first presents rsp_valid/data during cycle N+1.  While rsp_ready is
  // low, valid and data remain stable.  Independent ports may operate in the
  // same cycle.
  always_ff @(posedge clk_i or negedge rst_ni) begin : p_weight_read
    integer bank;
    if (!rst_ni) begin
      weight_rsp_valid_q <= 1'b0;
      weight_rsp_data_q  <= '0;
    end else begin
      if (weight_rsp_valid_q && weight_rsp_ready_i) begin
        weight_rsp_valid_q <= 1'b0;
      end
      if (weight_req_valid_i && weight_req_ready_o) begin
        weight_rsp_valid_q <= 1'b1;
        for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
          weight_rsp_data_q[bank*32 +: 32] <=
              weight_mem[bank][weight_req_row_i];
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_param_read
    integer bank;
    if (!rst_ni) begin
      param_rsp_valid_q <= 1'b0;
      param_rsp_data_q  <= '0;
    end else begin
      if (param_rsp_valid_q && param_rsp_ready_i) begin
        param_rsp_valid_q <= 1'b0;
      end
      if (param_req_valid_i && param_req_ready_o) begin
        param_rsp_valid_q <= 1'b1;
        for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
          param_rsp_data_q[bank*128 +: 128] <=
              param_mem[bank][param_req_row_i];
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_lut_read
    integer lane;
    if (!rst_ni) begin
      lut_rsp_valid_q <= 1'b0;
      lut_rsp_data_q  <= '0;
    end else begin
      if (lut_rsp_valid_q && lut_rsp_ready_i) begin
        lut_rsp_valid_q <= 1'b0;
      end
      if (lut_req_valid_i && lut_req_ready_o) begin
        lut_rsp_valid_q <= 1'b1;
        for (lane = 0; lane < ACT_BANKS; lane = lane + 1) begin
          lut_rsp_data_q[lane] <= lut_mem[lane][lut_req_addr_i[lane]];
        end
      end
    end
  end

endmodule
