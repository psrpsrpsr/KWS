`timescale 1ns/1ps

// HDL Interface: N32/M4 Analog-CIM Macro Pin Interface with Controllable Backpressure & Fault Hooks.
interface kws_v3_macro_if (input logic clk_i);
  import kws_macro_profile_pkg::*;

  logic                       rst_ni;
  logic                       cim_en_o;
  logic [COMPUTE_ROW_W-1:0]   cim_row_addr_o;
  logic [XIN_WIDTH-1:0]       xin_o;
  logic                       wsignd_cfg_o;
  logic [7:0]                 reuse_count_cfg_o;
  logic                       compute_ready_i;
  logic [ACC_OUT_WIDTH-1:0]   acc_out_i;
  logic                       acc_valid_i;

  logic                       global_rw_en_o;
  logic                       global_rw_mode_o;
  logic [GLOBAL_ADDR_W-1:0]   global_row_addr_o;
  logic [GLOBAL_DATA_W-1:0]   global_wdata_o;
  logic [GLOBAL_BWEN_W-1:0]   global_bwen_o;
  logic                       global_ready_i;
  logic                       global_done_i;

  logic                       err_valid_i;
  logic [3:0]                 err_code_i;

  // Raw outputs from behavioral golden macro model before UVC fault/backpressure muxing
  logic                       model_compute_ready;
  logic [ACC_OUT_WIDTH-1:0]   model_acc_out;
  logic                       model_acc_valid;
  logic                       model_global_ready;
  logic                       model_global_done;
  logic                       model_err_valid;
  logic [3:0]                 model_err_code;

  // UVC driver controls
  logic                       drv_stall_compute = 1'b0;
  logic                       drv_stall_global  = 1'b0;
  logic                       drv_suppress_rsp  = 1'b0;
  logic                       drv_inject_err    = 1'b0;
  logic [3:0]                 drv_inject_code   = 4'h0;

  assign compute_ready_i = model_compute_ready && !drv_stall_compute;
  assign global_ready_i  = model_global_ready  && !drv_stall_global;
  assign acc_out_i       = model_acc_out;
  assign acc_valid_i     = model_acc_valid     && !drv_suppress_rsp;
  assign global_done_i   = model_global_done   && !drv_suppress_rsp;
  assign err_valid_i     = drv_inject_err || model_err_valid;
  assign err_code_i      = drv_inject_err ? drv_inject_code : model_err_code;

  clocking mon_cb @(posedge clk_i);
    default input #1step;
    input rst_ni;
    input cim_en_o, cim_row_addr_o, wsignd_cfg_o, reuse_count_cfg_o;
    input compute_ready_i, acc_out_i, acc_valid_i;
    input global_rw_en_o, global_rw_mode_o, global_row_addr_o, global_bwen_o;
    input global_ready_i, global_done_i;
    input err_valid_i, err_code_i;
  endclocking
endinterface
