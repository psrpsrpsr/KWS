`timescale 1ns/1ps

// Thin integration boundary for the delivered physical cim_macro_top IP.
// This file intentionally does not provide a behavioral fallback or a silent
// black box.  A synthesis/netlist build selecting the real implementation must
// also provide the vendor cim_macro_top view; simulation uses
// cim_macro_model through the top-level implementation parameter.
module cim_macro_real_wrapper #(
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
  input  logic [M*16-1:0]            global_wdata,
  input  logic [M*2-1:0]             global_bwen,
  input  logic [1:0]   MUX_SEL,
  input  logic         wsignd_cfg,
  input  logic [7:0]   reuse_count_cfg,
  input  logic [$clog2(N/2)-1:0] dbg_icp_sel,
  input  logic [N*8-1:0]         xin,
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

  initial begin
    if ((N != 64) || (M != 8) || (R != 18) || (ACC_W != 24)) begin
      $fatal(1,
             "cim_macro_real_wrapper requires N=64 M=8 R=18 ACC_W=24");
    end
  end

  cim_macro_top u_macro (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .cim_en                 (cim_en),
    .cim_row_addr           (cim_row_addr),
    .global_rw_en           (global_rw_en),
    .global_rw_mode         (global_rw_mode),
    .global_row_addr        (global_row_addr),
    .global_wdata           (global_wdata),
    .global_bwen            (global_bwen),
    .MUX_SEL                (MUX_SEL),
    .wsignd_cfg             (wsignd_cfg),
    .reuse_count_cfg        (reuse_count_cfg),
    .dbg_icp_sel            (dbg_icp_sel),
    .xin                    (xin),
    .SD                     (SD),
    .SLP                    (SLP),
    .RT                     (RT),
    .WT                     (WT),
    .TM                     (TM),
    .acc_out                (acc_out),
    .acc_valid              (acc_valid),
    .gread_data             (gread_data),
    .gread_valid            (gread_valid),
    .compute_ready          (compute_ready),
    .global_ready           (global_ready),
    .dbg_compute_done       (dbg_compute_done),
    .global_done            (global_done),
    .ALL_ALIGNED            (ALL_ALIGNED),
    .ERR_CODE               (ERR_CODE),
    .ERR_VALID              (ERR_VALID),
    .dbg_icp_epoch_aligned  (dbg_icp_epoch_aligned),
    .dbg_icp_access_grant   (dbg_icp_access_grant),
    .dbg_icp_pg_sel_seen    (dbg_icp_pg_sel_seen),
    .dbg_icp_conflict_count (dbg_icp_conflict_count)
  );

endmodule
