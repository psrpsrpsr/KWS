`timescale 1ns/1ps

// Sparsity-Aware Fully Synthesizable Digital Compute-in-Memory Core (SA-SDCIM).
//
// Pin-compatible drop-in replacement for abi2_cim_macro_model / CIM Macro IP
// across both KWS hardware profiles (N32/M4 and N64/M8, R=18, ACC_W=24).
//
// R2 Microarchitecture (timing- & area-optimized for 100 MHz FPGA / ASIC):
//   1. Clock-Gated Standard-Cell Memory (SCM) weight array:
//        - USE_LATCH_SCM = 0: Per-ICP clock-enabled DFF SCM (FPGA/ASIC clean)
//        - USE_LATCH_SCM = 1: Per-ICP ICG + Standard-Cell Latch SCM (ASIC opt)
//   2. Write-port precomputed per-channel Booth non-zero bitmap
//      (w_ch_grp_nz_q[N][3:0]):
//        - Moves Booth non-zero detection from N*M launch-time decoders to
//          just 2*M write-port encoders, eliminating ~750 LUTs while keeping
//          exact joint (xin_nz[k] & w_ch_grp_nz[k][g]) group early-exit.
//   3. Multiplier-less Radix-4 Booth 2-stage folded pipeline
//      (ARCH_BASELINE_PAR = 0):
//        - Stage 1: pre-registered cur_grp_q -> Booth PP-Mux (with spatial
//                   zero-gating) -> structural 4:2 Compressor CSA tree ->
//                   pipeline registers (csa_s_q, csa_c_q).
//        - Stage 2: 16-bit CSA merge CPA -> positioned shift (2*g) ->
//                   24-bit accumulator CPA.
//        - Breaks the CSA-to-CPA critical path cleanly to close 100 MHz
//          while keeping exact signed W8 x A8 -> ACC24 bit equivalence.
//   4. Ablation baseline (ARCH_BASELINE_PAR = 1):
//        - Full N*M parallel signed 8x8 multipliers + adder tree (3-cycle pipe)
//          for controlled area/timing/power comparison.
module abi2_sdcim_core #(
  parameter bit ARCH_BASELINE_PAR = 1'b0,
  parameter bit SPARSE_OPT_EN     = 1'b1,
  parameter bit USE_LATCH_SCM     = 1'b0,
  parameter bit PERF_COUNTERS_EN  = 1'b1
) (
  input  logic                                            clk_i,
  input  logic                                            rst_ni,
  input  logic                                            cim_en_i,
  input  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] cim_row_addr_i,
  input  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]     xin_i,
  input  logic                                            wsignd_cfg_i,
  input  logic [7:0]                                      reuse_count_cfg_i,
  output logic                                            compute_ready_o,
  output logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] acc_out_o,
  output logic                                            acc_valid_o,
  input  logic                                            global_rw_en_i,
  input  logic                                            global_rw_mode_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] global_row_addr_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] global_wdata_i,
  input  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] global_bwen_i,
  output logic                                            global_ready_o,
  output logic                                            global_done_o,
  output logic                                            err_valid_o,
  output logic [3:0]                                      err_code_o
);
  localparam int unsigned N          = kws_macro_profile_pkg::CIM_N;
  localparam int unsigned M          = kws_macro_profile_pkg::CIM_M;
  localparam int unsigned R          = kws_macro_profile_pkg::CIM_R;
  localparam int unsigned ACC_W      = kws_macro_profile_pkg::CIM_ACC_W;
  localparam int unsigned ICP_COUNT  = kws_macro_profile_pkg::ICP_COUNT;
  localparam int unsigned ICP_W      = kws_macro_profile_pkg::ICP_INDEX_W;
  localparam int unsigned ROW_W      = kws_macro_profile_pkg::COMPUTE_ROW_W;
  localparam int unsigned GADDR_W    = kws_macro_profile_pkg::GLOBAL_ADDR_W;
  localparam int unsigned GDATA_W    = kws_macro_profile_pkg::GLOBAL_DATA_W;
  localparam int unsigned GBWEN_W    = kws_macro_profile_pkg::GLOBAL_BWEN_W;
  localparam int unsigned CSA_W      = 16;

  // Error codes matching abi2_cim_macro_model pin contract.
  localparam logic [3:0] ERR_GLOBAL_RW  = 4'h1;
  localparam logic [3:0] ERR_BAD_CFG    = 4'h2;
  localparam logic [3:0] ERR_NOT_READY  = 4'h3;

  // Helper: 4-bit Radix-4 Booth non-zero mask for one signed 8-bit weight.
  function automatic logic [3:0] booth_nz_mask(input logic [7:0] w);
    logic [2:0] t0, t1, t2, t3;
    begin
      t0 = {w[1], w[0], 1'b0};
      t1 = {w[3], w[2], w[1]};
      t2 = {w[5], w[4], w[3]};
      t3 = {w[7], w[6], w[5]};
      booth_nz_mask[0] = (t0 != 3'b000) && (t0 != 3'b111);
      booth_nz_mask[1] = (t1 != 3'b000) && (t1 != 3'b111);
      booth_nz_mask[2] = (t2 != 3'b000) && (t2 != 3'b111);
      booth_nz_mask[3] = (t3 != 3'b000) && (t3 != 3'b111);
    end
  endfunction

  // Helper: highest set bit index in 4-bit group mask (3 -> 2 -> 1 -> 0).
  function automatic logic [1:0] highest_grp(input logic [3:0] mask);
    begin
      if (mask[3])      highest_grp = 2'd3;
      else if (mask[2]) highest_grp = 2'd2;
      else if (mask[1]) highest_grp = 2'd1;
      else              highest_grp = 2'd0;
    end
  endfunction

  // --------------------------------------------------------------------------
  // 1. Divider-free global_row_addr_i -> (icp, row) range decoder (R = 18)
  // --------------------------------------------------------------------------
  logic               dec_addr_valid_c;
  logic [ICP_W-1:0]   dec_icp_c;
  logic [ROW_W-1:0]   dec_row_c;

  always_comb begin : p_addr_decode
    integer idx;
    dec_addr_valid_c = 1'b0;
    dec_icp_c        = '0;
    dec_row_c        = '0;
    for (idx = 0; idx < ICP_COUNT; idx = idx + 1) begin
      if ((int'(global_row_addr_i) >= (idx * R)) &&
          (int'(global_row_addr_i) <  ((idx + 1) * R))) begin
        dec_addr_valid_c = 1'b1;
        dec_icp_c        = ICP_W'(idx);
        dec_row_c        = ROW_W'(int'(global_row_addr_i) - (idx * R));
      end
    end
  end

  // --------------------------------------------------------------------------
  // 2. Clock-Gated Standard-Cell Memory (SCM) Weight Storage [M][N] x 8b
  // --------------------------------------------------------------------------
  logic [7:0] weight_mem [0:M-1][0:N-1];

  logic               core_idle_c;
  logic               wr_pipe_busy_q;
  logic               global_accept_valid_c;
  logic               global_accept_err_c;
  logic               global_write_row0_c;

  assign global_ready_o        = core_idle_c && !wr_pipe_busy_q;
  assign global_accept_valid_c = global_rw_en_i && global_ready_o &&
                                 global_rw_mode_i && dec_addr_valid_c;
  assign global_accept_err_c   = global_rw_en_i &&
                                 (!global_ready_o || !global_rw_mode_i ||
                                  !dec_addr_valid_c);
  assign global_write_row0_c   = global_accept_valid_c && (dec_row_c == '0);

  generate
    if (USE_LATCH_SCM) begin : gen_latch_scm
      logic [ICP_W-1:0]     wr_icp_q;
      logic [GDATA_W-1:0]   wr_wdata_q;
      logic [GBWEN_W-1:0]   wr_bwen_q;
      logic                 wr_row0_q;
      logic [ICP_COUNT-1:0] icp_gclk;

      always_ff @(posedge clk_i or negedge rst_ni) begin : p_latch_wr_stage
        if (!rst_ni) begin
          wr_pipe_busy_q <= 1'b0;
          wr_icp_q       <= '0;
          wr_wdata_q     <= '0;
          wr_bwen_q      <= '1;
          wr_row0_q      <= 1'b0;
        end else begin
          wr_pipe_busy_q <= global_accept_valid_c;
          if (global_accept_valid_c) begin
            wr_icp_q   <= dec_icp_c;
            wr_wdata_q <= global_wdata_i;
            wr_bwen_q  <= global_bwen_i;
            wr_row0_q  <= (dec_row_c == '0);
          end
        end
      end

      for (genvar g_icp = 0; g_icp < ICP_COUNT; g_icp = g_icp + 1) begin : gen_icp_latch
        logic icp_en_c;
        assign icp_en_c = wr_pipe_busy_q && wr_row0_q && (wr_icp_q == ICP_W'(g_icp));

        abi2_sdcim_icg u_icg (
          .clk_i     (clk_i),
          .en_i      (icp_en_c),
          .test_en_i (1'b0),
          .clk_o     (icp_gclk[g_icp])
        );

        for (genvar g_m = 0; g_m < M; g_m = g_m + 1) begin : gen_lane_latch
          always_latch begin : p_w_even_latch
            if (!rst_ni) begin
              weight_mem[g_m][2*g_icp] = 8'd0;
            end else if (icp_gclk[g_icp] && !wr_bwen_q[2*g_m]) begin
              weight_mem[g_m][2*g_icp] = wr_wdata_q[(2*g_m)*8 +: 8];
            end
          end

          always_latch begin : p_w_odd_latch
            if (!rst_ni) begin
              weight_mem[g_m][2*g_icp + 1] = 8'd0;
            end else if (icp_gclk[g_icp] && !wr_bwen_q[2*g_m + 1]) begin
              weight_mem[g_m][2*g_icp + 1] = wr_wdata_q[(2*g_m + 1)*8 +: 8];
            end
          end
        end
      end
    end else begin : gen_dff_scm
      assign wr_pipe_busy_q = 1'b0;

      for (genvar g_icp = 0; g_icp < ICP_COUNT; g_icp = g_icp + 1) begin : gen_icp_dff
        logic icp_wr_c;
        assign icp_wr_c = global_write_row0_c && (dec_icp_c == ICP_W'(g_icp));

        for (genvar g_m = 0; g_m < M; g_m = g_m + 1) begin : gen_lane_dff
          always_ff @(posedge clk_i or negedge rst_ni) begin : p_w_dff
            if (!rst_ni) begin
              weight_mem[g_m][2*g_icp]     <= 8'd0;
              weight_mem[g_m][2*g_icp + 1] <= 8'd0;
            end else if (icp_wr_c) begin
              if (!global_bwen_i[2*g_m]) begin
                weight_mem[g_m][2*g_icp] <= global_wdata_i[(2*g_m)*8 +: 8];
              end
              if (!global_bwen_i[2*g_m + 1]) begin
                weight_mem[g_m][2*g_icp + 1] <= global_wdata_i[(2*g_m + 1)*8 +: 8];
              end
            end
          end
        end
      end
    end
  endgenerate

  // --------------------------------------------------------------------------
  // 3. Write-Port Precomputed Per-Channel Booth Non-Zero Bitmap (N x 4b)
  //    Shared across M lanes at write time -> only 2*M small encoders!
  // --------------------------------------------------------------------------
  logic [3:0] w_ch_grp_nz_q [0:N-1];

  generate
    if (!ARCH_BASELINE_PAR && SPARSE_OPT_EN) begin : gen_wr_booth_nz
      logic [3:0] wr_nz_even_c;
      logic [3:0] wr_nz_odd_c;

      always_comb begin : p_wr_booth_nz_calc
        integer lane;
        logic [7:0] w_even_eff;
        logic [7:0] w_odd_eff;
        wr_nz_even_c = 4'b0000;
        wr_nz_odd_c  = 4'b0000;
        for (lane = 0; lane < M; lane = lane + 1) begin
          w_even_eff = (!global_bwen_i[2*lane]) ?
                       global_wdata_i[(2*lane)*8 +: 8] :
                       weight_mem[lane][{dec_icp_c, 1'b0}];
          w_odd_eff  = (!global_bwen_i[2*lane + 1]) ?
                       global_wdata_i[(2*lane + 1)*8 +: 8] :
                       weight_mem[lane][{dec_icp_c, 1'b1}];
          wr_nz_even_c = wr_nz_even_c | booth_nz_mask(w_even_eff);
          wr_nz_odd_c  = wr_nz_odd_c  | booth_nz_mask(w_odd_eff);
        end
      end

      always_ff @(posedge clk_i or negedge rst_ni) begin : p_wr_booth_nz_reg
        integer k;
        if (!rst_ni) begin
          for (k = 0; k < N; k = k + 1) begin
            w_ch_grp_nz_q[k] <= 4'b0000;
          end
        end else if (global_write_row0_c) begin
          w_ch_grp_nz_q[{dec_icp_c, 1'b0}] <= wr_nz_even_c;
          w_ch_grp_nz_q[{dec_icp_c, 1'b1}] <= wr_nz_odd_c;
        end
      end
    end else begin : gen_no_wr_booth_nz
      always_comb begin
        integer k;
        for (k = 0; k < N; k = k + 1) begin
          w_ch_grp_nz_q[k] = 4'b1111;
        end
      end
    end
  endgenerate

  // --------------------------------------------------------------------------
  // 4. Compute Engine: SA-SDCIM (default) vs. Parallel Multiplier Baseline
  // --------------------------------------------------------------------------
  logic compute_cfg_err_c;
  logic compute_rdy_err_c;
  logic compute_launch_c;

  assign compute_rdy_err_c = cim_en_i && !compute_ready_o;
  assign compute_cfg_err_c = cim_en_i && compute_ready_o &&
                             ((cim_row_addr_i != '0) || !wsignd_cfg_i ||
                              (reuse_count_cfg_i != 8'd0));
  assign compute_launch_c  = cim_en_i && compute_ready_o && !compute_cfg_err_c;

  // Performance & sparsity observability registers (readable in testbenches).
  logic [31:0] stat_compute_calls_q;
  logic [31:0] stat_booth_cycles_q;
  logic [31:0] stat_skipped_groups_q;
  logic [31:0] stat_zero_fastpaths_q;
  logic [31:0] stat_program_writes_q;

  generate
    if (ARCH_BASELINE_PAR) begin : gen_baseline_parallel
      logic [2:0]          valid_pipe_q;
      logic [M*ACC_W-1:0]  data_pipe_q [0:2];
      logic [M*ACC_W-1:0]  par_result_c;

      assign core_idle_c     = 1'b1;
      assign compute_ready_o = !wr_pipe_busy_q;

      always_comb begin : p_par_mac
        integer lane;
        integer k;
        logic signed [31:0] total;
        logic signed [15:0] prod;
        par_result_c = '0;
        for (lane = 0; lane < M; lane = lane + 1) begin
          total = '0;
          for (k = 0; k < N; k = k + 1) begin
            prod  = $signed(xin_i[k*8 +: 8]) * $signed(weight_mem[lane][k]);
            total = total + {{16{prod[15]}}, prod};
          end
          par_result_c[lane*ACC_W +: ACC_W] = total[ACC_W-1:0];
        end
      end

      always_ff @(posedge clk_i or negedge rst_ni) begin : p_par_ctrl
        if (!rst_ni) begin
          valid_pipe_q          <= 3'b000;
          data_pipe_q[0]        <= '0;
          data_pipe_q[1]        <= '0;
          data_pipe_q[2]        <= '0;
          acc_out_o             <= '0;
          acc_valid_o           <= 1'b0;
          global_done_o         <= 1'b0;
          err_valid_o           <= 1'b0;
          err_code_o            <= 4'h0;
          stat_compute_calls_q  <= 32'd0;
          stat_booth_cycles_q   <= 32'd0;
          stat_skipped_groups_q <= 32'd0;
          stat_zero_fastpaths_q <= 32'd0;
          stat_program_writes_q <= 32'd0;
        end else begin
          global_done_o <= USE_LATCH_SCM ? wr_pipe_busy_q :
                           (global_accept_valid_c || global_accept_err_c);
          if (USE_LATCH_SCM && global_accept_err_c) begin
            global_done_o <= 1'b1;
          end

          err_valid_o <= 1'b0;
          err_code_o  <= 4'h0;
          if (global_accept_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_GLOBAL_RW;
          end else if (compute_rdy_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_NOT_READY;
          end else if (compute_cfg_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_BAD_CFG;
          end

          acc_valid_o    <= valid_pipe_q[2];
          if (valid_pipe_q[2]) begin
            acc_out_o <= data_pipe_q[2];
          end
          valid_pipe_q[2] <= valid_pipe_q[1];
          valid_pipe_q[1] <= valid_pipe_q[0];
          valid_pipe_q[0] <= compute_launch_c;
          data_pipe_q[2]  <= data_pipe_q[1];
          data_pipe_q[1]  <= data_pipe_q[0];
          if (compute_launch_c) begin
            data_pipe_q[0] <= par_result_c;
          end

          if (PERF_COUNTERS_EN) begin
            if (global_accept_valid_c) begin
              stat_program_writes_q <= stat_program_writes_q + 32'd1;
            end
            if (compute_launch_c) begin
              stat_compute_calls_q <= stat_compute_calls_q + 32'd1;
              stat_booth_cycles_q  <= stat_booth_cycles_q + 32'd3;
            end
          end
        end
      end
    end else begin : gen_sa_sdcim
      // ----------------------------------------------------------------------
      // SA-SDCIM R2: 2-Stage Folded Radix-4 Booth Pipeline
      //   Stage 1: pre-registered cur_grp_q -> Booth PP + 4:2 CSA -> (csa_s_q, csa_c_q)
      //   Stage 2: 16-bit CSA merge -> shift (2*pipe_grp_q) -> 24-bit Accumulator
      // ----------------------------------------------------------------------
      typedef enum logic [0:0] {
        ST_IDLE    = 1'b0,
        ST_COMPUTE = 1'b1
      } fsm_state_e;

      fsm_state_e               state_q;
      logic [N*8-1:0]           xin_q;
      logic [N-1:0]             xin_nz_q;
      logic                     s1_active_q;
      logic [1:0]               cur_grp_q;
      logic [3:0]               rem_grp_q;

      // Stage 1 -> Stage 2 pipeline registers
      logic                     pipe_valid_q;
      logic [1:0]               pipe_grp_q;
      logic                     pipe_last_q;
      logic [CSA_W-1:0]         csa_s_q [0:M-1];
      logic [CSA_W-1:0]         csa_c_q [0:M-1];
      logic signed [ACC_W-1:0]  acc_q   [0:M-1];

      // Launch-time joint sparsity mask using precomputed w_ch_grp_nz_q
      logic [N-1:0] xin_nz_launch_c;
      logic [3:0]   active_grp_launch_c;
      logic [1:0]   first_grp_launch_c;
      logic [3:0]   rem_grp_launch_c;

      always_comb begin : p_launch_sparsity
        integer k;
        for (k = 0; k < N; k = k + 1) begin
          xin_nz_launch_c[k] = (xin_i[k*8 +: 8] != 8'd0);
        end

        if (SPARSE_OPT_EN) begin
          active_grp_launch_c = 4'b0000;
          for (k = 0; k < N; k = k + 1) begin
            if (xin_nz_launch_c[k]) begin
              active_grp_launch_c = active_grp_launch_c | w_ch_grp_nz_q[k];
            end
          end
        end else begin
          active_grp_launch_c = 4'b1111;
        end

        first_grp_launch_c = highest_grp(active_grp_launch_c);
        rem_grp_launch_c   = active_grp_launch_c & ~(4'b0001 << first_grp_launch_c);
      end

      // Next group pre-selection for Stage 1 (off the CSA critical path)
      logic [1:0] next_grp_c;
      logic [3:0] next_rem_c;
      logic       s1_is_last_c;

      always_comb begin : p_next_grp
        s1_is_last_c = (rem_grp_q == 4'b0000);
        next_grp_c   = highest_grp(rem_grp_q);
        next_rem_c   = rem_grp_q & ~(4'b0001 << next_grp_c);
      end

      // Stage 1 (Booth PP + 4:2 CSA Tree) & Stage 2 (CSA Merge + Shift-Accum)
      logic [CSA_W-1:0]        lane_root_s_c  [0:M-1];
      logic [CSA_W-1:0]        lane_root_c_c  [0:M-1];
      logic signed [ACC_W-1:0] lane_acc_next_c [0:M-1];

      for (genvar g_m = 0; g_m < M; g_m = g_m + 1) begin : gen_lane_compute
        logic [N*CSA_W-1:0] pp_flat_c;
        logic [N-1:0]       neg_bits_c;

        // Stage 1: Radix-4 Booth Partial-Product Generation (driven by pre-registered cur_grp_q)
        always_comb begin : p_booth_pp
          integer k;
          logic [7:0]        w_byte;
          logic [2:0]        trip;
          logic              is_zero;
          logic              is_two;
          logic              is_neg;
          logic              active_lane;
          logic [7:0]        x_byte;
          logic [CSA_W-1:0]  x_ext;
          logic [CSA_W-1:0]  mag_v;

          pp_flat_c  = '0;
          neg_bits_c = '0;

          if (s1_active_q) begin
            for (k = 0; k < N; k = k + 1) begin
              w_byte = weight_mem[g_m][k];
              unique case (cur_grp_q)
                2'd0:    trip = {w_byte[1], w_byte[0], 1'b0};
                2'd1:    trip = {w_byte[3], w_byte[2], w_byte[1]};
                2'd2:    trip = {w_byte[5], w_byte[4], w_byte[3]};
                default: trip = {w_byte[7], w_byte[6], w_byte[5]};
              endcase

              is_zero = (trip == 3'b000) || (trip == 3'b111);
              is_two  = (trip == 3'b011) || (trip == 3'b100);
              is_neg  = trip[2] && !is_zero;

              active_lane = SPARSE_OPT_EN ? (xin_nz_q[k] && !is_zero) : !is_zero;

              if (active_lane) begin
                x_byte = xin_q[k*8 +: 8];
                x_ext  = {{(CSA_W-8){x_byte[7]}}, x_byte};
                mag_v  = is_two ? {x_ext[CSA_W-2:0], 1'b0} : x_ext;
                pp_flat_c[k*CSA_W +: CSA_W] = is_neg ? ~mag_v : mag_v;
                neg_bits_c[k]               = is_neg;
              end else begin
                pp_flat_c[k*CSA_W +: CSA_W] = '0;
                neg_bits_c[k]               = 1'b0;
              end
            end
          end
        end

        abi2_sdcim_csa42_tree #(
          .N (N),
          .W (CSA_W)
        ) u_csa42_tree (
          .pp_flat_i  (pp_flat_c),
          .neg_bits_i (neg_bits_c),
          .root_s_o   (lane_root_s_c[g_m]),
          .root_c_o   (lane_root_c_c[g_m]),
          .sum_o      ()
        );

        // Stage 2: Resolve 16-bit CSA sum mod 2^16, sign-extend to 24-bit, shift, accumulate
        always_comb begin : p_stage2_accum
          logic signed [CSA_W-1:0] grp_sum_16;
          logic signed [ACC_W-1:0] sum_ext;
          logic signed [ACC_W-1:0] sum_shifted;
          grp_sum_16 = $signed(csa_s_q[g_m] + csa_c_q[g_m]);
          sum_ext    = {{(ACC_W-CSA_W){grp_sum_16[CSA_W-1]}}, grp_sum_16};
          unique case (pipe_grp_q)
            2'd0:    sum_shifted = sum_ext;
            2'd1:    sum_shifted = sum_ext <<< 2;
            2'd2:    sum_shifted = sum_ext <<< 4;
            default: sum_shifted = sum_ext <<< 6;
          endcase
          lane_acc_next_c[g_m] = acc_q[g_m] + sum_shifted;
        end
      end

      assign core_idle_c     = (state_q == ST_IDLE);
      assign compute_ready_o = (state_q == ST_IDLE) && !wr_pipe_busy_q;

      // Control FSM, Stage 1->2 pipeline, & accumulator registers
      always_ff @(posedge clk_i or negedge rst_ni) begin : p_sdcim_ctrl
        integer lane;
        integer skipped_cnt;
        if (!rst_ni) begin
          state_q               <= ST_IDLE;
          xin_q                 <= '0;
          xin_nz_q              <= '0;
          s1_active_q           <= 1'b0;
          cur_grp_q             <= 2'd0;
          rem_grp_q             <= 4'b0000;
          pipe_valid_q          <= 1'b0;
          pipe_grp_q            <= 2'd0;
          pipe_last_q           <= 1'b0;
          for (lane = 0; lane < M; lane = lane + 1) begin
            csa_s_q[lane] <= '0;
            csa_c_q[lane] <= '0;
            acc_q[lane]   <= '0;
          end
          acc_out_o             <= '0;
          acc_valid_o           <= 1'b0;
          global_done_o         <= 1'b0;
          err_valid_o           <= 1'b0;
          err_code_o            <= 4'h0;
          stat_compute_calls_q  <= 32'd0;
          stat_booth_cycles_q   <= 32'd0;
          stat_skipped_groups_q <= 32'd0;
          stat_zero_fastpaths_q <= 32'd0;
          stat_program_writes_q <= 32'd0;
        end else begin
          acc_valid_o   <= 1'b0;
          global_done_o <= USE_LATCH_SCM ? wr_pipe_busy_q :
                           (global_accept_valid_c || global_accept_err_c);
          if (USE_LATCH_SCM && global_accept_err_c) begin
            global_done_o <= 1'b1;
          end

          err_valid_o <= 1'b0;
          err_code_o  <= 4'h0;
          if (global_accept_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_GLOBAL_RW;
          end else if (compute_rdy_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_NOT_READY;
          end else if (compute_cfg_err_c) begin
            err_valid_o <= 1'b1;
            err_code_o  <= ERR_BAD_CFG;
          end

          if (PERF_COUNTERS_EN && global_accept_valid_c) begin
            stat_program_writes_q <= stat_program_writes_q + 32'd1;
          end

          unique case (state_q)
            ST_IDLE: begin
              s1_active_q  <= 1'b0;
              pipe_valid_q <= 1'b0;
              pipe_last_q  <= 1'b0;
              if (compute_launch_c) begin
                if (PERF_COUNTERS_EN) begin
                  stat_compute_calls_q <= stat_compute_calls_q + 32'd1;
                  skipped_cnt = (!active_grp_launch_c[0]) +
                                (!active_grp_launch_c[1]) +
                                (!active_grp_launch_c[2]) +
                                (!active_grp_launch_c[3]);
                  stat_skipped_groups_q <= stat_skipped_groups_q + 32'(skipped_cnt);
                end

                for (lane = 0; lane < M; lane = lane + 1) begin
                  acc_q[lane] <= '0;
                end

                if (SPARSE_OPT_EN && (active_grp_launch_c == 4'b0000)) begin
                  // 1-cycle zero-compute fast path: zero CSA tree switching.
                  acc_out_o   <= '0;
                  acc_valid_o <= 1'b1;
                  state_q     <= ST_IDLE;
                  if (PERF_COUNTERS_EN) begin
                    stat_zero_fastpaths_q <= stat_zero_fastpaths_q + 32'd1;
                  end
                end else begin
                  xin_q       <= xin_i;
                  xin_nz_q    <= xin_nz_launch_c;
                  s1_active_q <= 1'b1;
                  cur_grp_q   <= first_grp_launch_c;
                  rem_grp_q   <= rem_grp_launch_c;
                  state_q     <= ST_COMPUTE;
                end
              end
            end

            ST_COMPUTE: begin
              // Stage 1 -> Stage 2 advance
              pipe_valid_q <= s1_active_q;
              if (s1_active_q) begin
                if (PERF_COUNTERS_EN) begin
                  stat_booth_cycles_q <= stat_booth_cycles_q + 32'd1;
                end
                for (lane = 0; lane < M; lane = lane + 1) begin
                  csa_s_q[lane] <= lane_root_s_c[lane];
                  csa_c_q[lane] <= lane_root_c_c[lane];
                end
                pipe_grp_q  <= cur_grp_q;
                pipe_last_q <= s1_is_last_c;

                if (s1_is_last_c) begin
                  s1_active_q <= 1'b0;
                end else begin
                  cur_grp_q <= next_grp_c;
                  rem_grp_q <= next_rem_c;
                end
              end else begin
                pipe_last_q <= 1'b0;
              end

              // Stage 2 accumulation & completion
              if (pipe_valid_q) begin
                for (lane = 0; lane < M; lane = lane + 1) begin
                  acc_q[lane] <= lane_acc_next_c[lane];
                end
                if (pipe_last_q) begin
                  for (lane = 0; lane < M; lane = lane + 1) begin
                    acc_out_o[lane*ACC_W +: ACC_W] <= lane_acc_next_c[lane];
                  end
                  acc_valid_o  <= 1'b1;
                  pipe_valid_q <= 1'b0;
                  state_q      <= ST_IDLE;
                end
              end
            end

            default: begin
              state_q <= ST_IDLE;
            end
          endcase
        end
      end
    end
  endgenerate
endmodule
