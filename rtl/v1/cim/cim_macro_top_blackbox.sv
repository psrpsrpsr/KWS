`timescale 1ns/1ps

// Controlled synthesis-only placeholder for the delivered N64/M8/R18 Macro.
// It deliberately uses a different module name from the vendor
// cim_macro_top, so simulation-model, physical-view and black-box profiles
// can coexist in one source list without preprocessor coupling.
(* black_box = "yes" *)
module cim_macro_blackbox #(
  parameter int unsigned N     = kws_npu_pkg::CIM_N,
  parameter int unsigned M     = kws_npu_pkg::CIM_M,
  parameter int unsigned R     = kws_npu_pkg::CIM_R,
  parameter int unsigned ACC_W = kws_npu_pkg::CIM_ACC_W
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         cim_en,
  input  logic [$clog2(R)-1:0] cim_row_addr,
  input  logic         global_rw_en,
  input  logic         global_rw_mode,
  input  logic [$clog2((N/2)*R)-1:0] global_row_addr,
  input  logic [M*16-1:0] global_wdata,
  input  logic [M*2-1:0] global_bwen,
  input  logic [1:0]   MUX_SEL,
  input  logic         wsignd_cfg,
  input  logic [7:0]   reuse_count_cfg,
  input  logic [$clog2(N/2)-1:0] dbg_icp_sel,
  input  logic [N*8-1:0] xin,
  input  logic         SD,
  input  logic         SLP,
  input  logic [7:0]   RT,
  input  logic [7:0]   WT,
  input  logic [3:0]   TM,
  output logic [M*ACC_W-1:0] acc_out,
  output logic         acc_valid,
  output logic [M*4-1:0] gread_data,
  output logic         gread_valid,
  output logic         compute_ready,
  output logic         global_ready,
  output logic         dbg_compute_done,
  output logic         global_done,
  output logic         ALL_ALIGNED,
  output logic [3:0]   ERR_CODE,
  output logic         ERR_VALID,
  output logic         dbg_icp_epoch_aligned,
  output logic         dbg_icp_access_grant,
  output logic         dbg_icp_pg_sel_seen,
  output logic [7:0]   dbg_icp_conflict_count
);
endmodule
