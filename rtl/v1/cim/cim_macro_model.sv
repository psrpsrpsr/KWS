`timescale 1ns/1ps

// Replaceable functional model for the published cim_macro_top boundary.
// The v1.2 release point is N=64, M=8, R=18, ACC_W=24.  Parameters keep
// width derivation local to this replaceable boundary; the checked release
// configuration is asserted below so an unsupported physical point cannot be
// selected accidentally.
module cim_macro_model #(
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

  localparam int unsigned ICP_N          = N / 2;
  localparam int unsigned GLOBAL_ENTRIES = ICP_N * R;
  // 16-bit signed product plus log2(N) reduction growth.  One additional
  // magnitude bit also keeps the legacy unsigned debug mode well-defined.
  localparam int unsigned DOT_SUM_W      = 17 + $clog2(N);

  localparam logic [3:0] ERR_NONE          = 4'd0;
  localparam logic [3:0] ERR_RW_CONFLICT   = 4'd1;
  localparam logic [3:0] ERR_EPOCH_MISALIGN = 4'd2;
  localparam logic [3:0] ERR_ANA_EXEC      = 4'd3;
  localparam logic [3:0] ERR_PG_OVERLAP    = 4'd4;

  // Equivalent to W[oc][icp][row][byte], flattened as R rows x N signed
  // INT8 weights for each of the M output channels.
  logic [7:0] weight_mem [0:M-1][0:R-1][0:N-1];

  logic       compute_active_q;
  logic [$clog2(R)-1:0] active_row_q;
  logic       active_signed_q;
  logic [7:0] reuse_left_q;

  logic [2:0]  result_valid_pipe_q;
  logic [M*ACC_W-1:0] result_data_pipe_q [0:2];

  logic       global_accept_q;
  logic       global_read_q;
  logic [M*4-1:0] global_read_data_q;

  function automatic logic [ACC_W-1:0] dot_lane(
    input integer       oc,
    input logic [$clog2(R)-1:0] row,
    input logic [N*8-1:0]       activation,
    input logic         signed_mode
  );
    integer k;
    logic signed [DOT_SUM_W-1:0] total;
    logic signed [15:0] signed_product;
    logic        [15:0] unsigned_product;
    logic [7:0] xbyte;
    logic [7:0] wbyte;
    begin
      total = 0;
      signed_product   = '0;
      unsigned_product = '0;
      for (k = 0; k < N; k = k + 1) begin
        xbyte = activation[k*8 +: 8];
        wbyte = weight_mem[oc][row][k];
        if (signed_mode) begin
          signed_product = $signed(xbyte) * $signed(wbyte);
          total = total +
              $signed({{(DOT_SUM_W-16){signed_product[15]}}, signed_product});
        end else begin
          unsigned_product = $unsigned(xbyte) * $unsigned(wbyte);
          total = total +
              $signed({{(DOT_SUM_W-16){1'b0}}, unsigned_product});
        end
      end
      if (signed_mode) begin
        return {{(ACC_W-DOT_SUM_W){total[DOT_SUM_W-1]}}, total};
      end
      return {{(ACC_W-DOT_SUM_W){1'b0}}, total};
    end
  endfunction

  function automatic logic [1:0] mux4_slice(
    input logic [7:0] value,
    input logic [1:0] select
  );
    return {value[4 + select], value[select]};
  endfunction

  function automatic logic [M*4-1:0] make_gread_data(
    input integer     icp,
    input integer     row,
    input logic [1:0] select
  );
    logic [M*4-1:0] value;
    integer oc;
    begin
      value = '0;
      for (oc = 0; oc < M; oc = oc + 1) begin
        value[oc*4 +: 2] =
            mux4_slice(weight_mem[oc][row][2*icp], select);
        value[oc*4 + 2 +: 2] =
            mux4_slice(weight_mem[oc][row][2*icp + 1], select);
      end
      return value;
    end
  endfunction

  initial begin
    if ((N != 64) || (M != 8) || (R != 18) || (ACC_W != 24) ||
        ((N % 2) != 0) || (ACC_W < DOT_SUM_W)) begin
      $fatal(1,
             "cim_macro_model supports only N=64 M=8 R=18 ACC_W=24");
    end
  end

  assign compute_ready = !compute_active_q || (reuse_left_q == 8'd1);
  assign global_ready  = !cim_en;
  assign ALL_ALIGNED   = 1'b1;
  assign dbg_icp_epoch_aligned = 1'b1;
  assign dbg_icp_access_grant  = global_rw_en &&
                                  (int'(global_row_addr) < GLOBAL_ENTRIES) &&
                                  ((int'(global_row_addr) / R) ==
                                   int'(dbg_icp_sel)) &&
                                  !cim_en;

  always_ff @(posedge clk or negedge rst_n) begin : p_macro_model
    integer icp;
    integer row;
    logic   accepted_global;
    logic   sample_compute;
    logic [$clog2(R)-1:0] sample_row;
    logic       sample_signed;
    integer     oc;
    if (!rst_n) begin
      compute_active_q       <= 1'b0;
      active_row_q           <= '0;
      active_signed_q        <= 1'b1;
      reuse_left_q           <= '0;
      result_valid_pipe_q    <= '0;
      result_data_pipe_q[0]  <= '0;
      result_data_pipe_q[1]  <= '0;
      result_data_pipe_q[2]  <= '0;
      acc_out                <= '0;
      acc_valid              <= 1'b0;
      global_accept_q        <= 1'b0;
      global_read_q          <= 1'b0;
      global_read_data_q     <= '0;
      global_done            <= 1'b0;
      gread_valid            <= 1'b0;
      gread_data             <= '0;
      dbg_compute_done       <= 1'b0;
      ERR_CODE               <= ERR_NONE;
      ERR_VALID              <= 1'b0;
      dbg_icp_pg_sel_seen    <= 1'b0;
      dbg_icp_conflict_count <= '0;
    end else begin
      accepted_global = 1'b0;
      sample_compute  = 1'b0;
      sample_row      = active_row_q;
      sample_signed   = active_signed_q;

      ERR_VALID        <= 1'b0;
      ERR_CODE         <= ERR_NONE;
      dbg_compute_done <= 1'b0;

      // One macro-sampled cycle response pipeline for global operations.
      global_done <= global_accept_q;
      gread_valid <= global_accept_q && global_read_q;
      if (global_accept_q && global_read_q) begin
        gread_data <= global_read_data_q;
      end
      global_accept_q <= 1'b0;

      // Three macro-sampled cycles from a compute opportunity to acc_valid.
      acc_valid <= result_valid_pipe_q[2];
      if (result_valid_pipe_q[2]) begin
        acc_out <= result_data_pipe_q[2];
      end
      result_valid_pipe_q[2] <= result_valid_pipe_q[1];
      result_valid_pipe_q[1] <= result_valid_pipe_q[0];
      result_valid_pipe_q[0] <= 1'b0;
      result_data_pipe_q[2]  <= result_data_pipe_q[1];
      result_data_pipe_q[1]  <= result_data_pipe_q[0];

      if (global_rw_en) begin
        if (int'(global_row_addr) >= GLOBAL_ENTRIES) begin
          ERR_VALID <= 1'b1;
          ERR_CODE  <= ERR_ANA_EXEC;
        end else if (cim_en) begin
          // Fresh local load touches all ICPs, so any simultaneous global beat
          // conflicts in this adapter-supported operating profile.
          ERR_VALID <= 1'b1;
          ERR_CODE  <= ERR_RW_CONFLICT;
          if (dbg_icp_conflict_count != 8'hff) begin
            dbg_icp_conflict_count <= dbg_icp_conflict_count + 1'b1;
          end
        end else begin
          accepted_global = 1'b1;
          icp = int'(global_row_addr) / R;
          row = int'(global_row_addr) - icp*R;
          global_accept_q <= 1'b1;
          global_read_q   <= !global_rw_mode;
          if (global_rw_mode) begin
            for (oc = 0; oc < M; oc = oc + 1) begin
              if (!global_bwen[2*oc]) begin
                weight_mem[oc][row][2*icp] <=
                    global_wdata[(2*oc)*8 +: 8];
              end
              if (!global_bwen[2*oc + 1]) begin
                weight_mem[oc][row][2*icp + 1] <=
                    global_wdata[(2*oc + 1)*8 +: 8];
              end
            end
          end else begin
            global_read_data_q <= make_gread_data(icp, row, MUX_SEL);
          end
          if (icp == dbg_icp_sel) begin
            dbg_icp_pg_sel_seen <= 1'b1;
          end
        end
      end

      // This model implements the non-overlapped row schedule used by the v1
      // adapter.  A fresh request is accepted only while the prior row is idle.
      if (cim_en) begin
        if (compute_active_q) begin
          ERR_VALID <= 1'b1;
          ERR_CODE  <= ERR_PG_OVERLAP;
        end else if (int'(cim_row_addr) >= R) begin
          ERR_VALID <= 1'b1;
          ERR_CODE  <= ERR_EPOCH_MISALIGN;
        end else begin
          sample_compute   = 1'b1;
          sample_row       = cim_row_addr;
          sample_signed    = wsignd_cfg;
          active_row_q     <= cim_row_addr;
          active_signed_q  <= wsignd_cfg;
          reuse_left_q     <= reuse_count_cfg;
          compute_active_q <= (reuse_count_cfg != 0);
          dbg_icp_pg_sel_seen <= 1'b0;
          if (reuse_count_cfg == 0) begin
            dbg_compute_done <= 1'b1;
          end
        end
      end else if (compute_active_q) begin
        sample_compute = 1'b1;
        sample_row     = active_row_q;
        sample_signed  = active_signed_q;
        if (reuse_left_q <= 1) begin
          reuse_left_q     <= '0;
          compute_active_q <= 1'b0;
          dbg_compute_done <= 1'b1;
        end else begin
          reuse_left_q <= reuse_left_q - 1'b1;
        end
      end

      if (sample_compute) begin
        result_valid_pipe_q[0] <= 1'b1;
        for (oc = 0; oc < M; oc = oc + 1) begin
          result_data_pipe_q[0][oc*ACC_W +: ACC_W] <=
              dot_lane(oc, sample_row, xin, sample_signed);
        end
      end

      // Keep physical-only sidebands visible to lint without assigning them
      // behavioral power/test semantics.
      if (SD || SLP || (RT != 0) || (WT != 0) || (TM != 0)) begin
        // No functional state change at this release point.
      end
      if (accepted_global) begin
        // Named temporary is intentionally retained for waveform readability.
      end
    end
  end

endmodule
