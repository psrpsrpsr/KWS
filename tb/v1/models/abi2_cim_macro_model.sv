`timescale 1ns/1ps

// Verification-only functional model for the fixed N64/M8/R18/ACC24 pin ABI.
// It models the row/global programming convention used by
// abi2_cim_dense_engine; production RTL binds the same pins to Macro IP.
module abi2_cim_macro_model (
  input  logic         clk_i,
  input  logic         rst_ni,
  input  logic         cim_en_i,
  input  logic [4:0]   cim_row_addr_i,
  input  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] xin_i,
  input  logic         wsignd_cfg_i,
  input  logic [7:0]   reuse_count_cfg_i,
  output logic         compute_ready_o,
  output logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] acc_out_o,
  output logic         acc_valid_o,
  input  logic         global_rw_en_i,
  input  logic         global_rw_mode_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] global_row_addr_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] global_wdata_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] global_bwen_i,
  output logic         global_ready_o,
  output logic         global_done_o,
  output logic         err_valid_o,
  output logic [3:0]   err_code_o
);
  localparam int unsigned N = kws_macro_profile_pkg::CIM_N;
  localparam int unsigned M = kws_macro_profile_pkg::CIM_M;
  localparam int unsigned R = kws_macro_profile_pkg::CIM_R;

  logic signed [7:0] weight_q [0:M-1][0:N-1];
  logic [2:0] valid_pipe_q;
  logic [M*24-1:0] data_pipe_q [0:2];
  logic [3:0] ready_cycle_q;

  // Exercise the contract that cim_en may only pulse in a ready cycle.  The
  // stalls are deterministic so unit-test failures remain reproducible.
  assign compute_ready_o = (ready_cycle_q[1:0] != 2'b01);
  assign global_ready_o = 1'b1;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_model
    integer lane;
    integer k;
    integer icp;
    integer row;
    logic signed [31:0] total;
    logic signed [15:0] product;
    if (!rst_ni) begin
      valid_pipe_q <= '0;
      data_pipe_q[0] <= '0;
      data_pipe_q[1] <= '0;
      data_pipe_q[2] <= '0;
      acc_out_o <= '0;
      acc_valid_o <= 1'b0;
      global_done_o <= 1'b0;
      err_valid_o <= 1'b0;
      err_code_o <= '0;
      ready_cycle_q <= '0;
    end else begin
      ready_cycle_q <= ready_cycle_q + 1'b1;
      global_done_o <= 1'b0;
      err_valid_o <= 1'b0;
      err_code_o <= '0;

      acc_valid_o <= valid_pipe_q[2];
      if (valid_pipe_q[2]) acc_out_o <= data_pipe_q[2];
      valid_pipe_q[2] <= valid_pipe_q[1];
      valid_pipe_q[1] <= valid_pipe_q[0];
      valid_pipe_q[0] <= 1'b0;
      data_pipe_q[2] <= data_pipe_q[1];
      data_pipe_q[1] <= data_pipe_q[0];

      if (global_rw_en_i) begin
        icp = int'(global_row_addr_i) / R;
        row = int'(global_row_addr_i) - icp*R;
        global_done_o <= 1'b1;
        if (!global_rw_mode_i || (icp < 0) || (icp >= N/2) ||
            (row < 0) || (row >= R)) begin
          err_valid_o <= 1'b1;
          err_code_o <= 4'h1;
        end else begin
          for (lane = 0; lane < M; lane = lane + 1) begin
            if (!global_bwen_i[2*lane])
              weight_q[lane][2*icp] <=
                  global_wdata_i[(2*lane)*8 +: 8];
            if (!global_bwen_i[2*lane + 1])
              weight_q[lane][2*icp + 1] <=
                  global_wdata_i[(2*lane + 1)*8 +: 8];
          end
        end
      end

      if (cim_en_i) begin
        if (!compute_ready_o) begin
          err_valid_o <= 1'b1;
          err_code_o <= 4'h3;
        end else if ((cim_row_addr_i != 0) || !wsignd_cfg_i ||
            (reuse_count_cfg_i != 0)) begin
          err_valid_o <= 1'b1;
          err_code_o <= 4'h2;
        end else begin
          valid_pipe_q[0] <= 1'b1;
          for (lane = 0; lane < M; lane = lane + 1) begin
            total = '0;
            for (k = 0; k < N; k = k + 1) begin
              product = $signed(xin_i[k*8 +: 8]) *
                        $signed(weight_q[lane][k]);
              total = total + product;
            end
            data_pipe_q[0][lane*24 +: 24] <= total[23:0];
          end
        end
      end
    end
  end
endmodule
