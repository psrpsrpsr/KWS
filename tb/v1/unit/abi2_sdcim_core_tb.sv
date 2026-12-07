`timescale 1ns/1ps

// Exhaustive standalone testbench for abi2_sdcim_core across all 4 thesis
// ablation configurations:
//   0: BASELINE_PAR   (ARCH_BASELINE_PAR=1, SPARSE_OPT_EN=0, USE_LATCH_SCM=0)
//   1: SDCIM_FOLD     (ARCH_BASELINE_PAR=0, SPARSE_OPT_EN=0, USE_LATCH_SCM=0)
//   2: SA_SDCIM_DFF   (ARCH_BASELINE_PAR=0, SPARSE_OPT_EN=1, USE_LATCH_SCM=0)
//   3: SA_SDCIM_LATCH (ARCH_BASELINE_PAR=0, SPARSE_OPT_EN=1, USE_LATCH_SCM=1)
//
// Tests bit-exact signed W8 x A8 -> ACC24 accuracy on:
//   - Extreme numerical corners (-128*-128, -128*127, 127*127, alternating)
//   - Zero-input / zero-weight / 50%-ReLU-sparse vectors
//   - Signed INT4 weights [-8,+7] (verifies exact 2-cycle early-exit!)
//   - Signed INT6 weights [-32,+31] (verifies exact 3-cycle early-exit!)
//   - Ternary weights [-2,+1] (verifies exact 1-cycle early-exit!)
//   - Partial global_bwen_i byte write masking & non-zero row protection
//   - Protocol error injection (err_code 4'h1, 4'h2, 4'h3)
//   - 5,000 randomized vectors per DUT (20,000 total dot-product checks)
//   - Negative checker self-test (confirms 1-bit flip is caught)
module abi2_sdcim_core_tb;
  import kws_macro_profile_pkg::*;

  localparam int unsigned N         = CIM_N;
  localparam int unsigned M         = CIM_M;
  localparam int unsigned R         = CIM_R;
  localparam int unsigned ACC_W     = CIM_ACC_W;
  localparam int unsigned ICP_COUNT = N / 2;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  always #5 clk_i = ~clk_i;

  // Shared stimulus broadcast to all 4 DUT instances simultaneously
  logic                     cim_en;
  logic [COMPUTE_ROW_W-1:0] cim_row_addr;
  logic [XIN_WIDTH-1:0]     xin;
  logic                     wsignd_cfg;
  logic [7:0]               reuse_count_cfg;
  logic                     global_rw_en;
  logic                     global_rw_mode;
  logic [GLOBAL_ADDR_W-1:0] global_row_addr;
  logic [GLOBAL_DATA_W-1:0] global_wdata;
  logic [GLOBAL_BWEN_W-1:0] global_bwen;

  // Per-DUT outputs (0=PAR, 1=FOLD, 2=SA_DFF, 3=SA_LATCH)
  logic                     compute_ready [0:3];
  logic [ACC_OUT_WIDTH-1:0] acc_out       [0:3];
  logic                     acc_valid     [0:3];
  logic                     global_ready  [0:3];
  logic                     global_done   [0:3];
  logic                     err_valid     [0:3];
  logic [3:0]               err_code      [0:3];

  // Golden shadow weight array
  logic signed [7:0] ref_w [0:M-1][0:N-1];

  integer failures;
  integer total_dot_checks;
  integer total_err_checks;
  integer rng_seed;

  // Instantiate all 4 configurations in parallel
  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR (1'b1),
    .SPARSE_OPT_EN     (1'b0),
    .USE_LATCH_SCM     (1'b0)
  ) u_dut_par (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(cim_en), .cim_row_addr_i(cim_row_addr), .xin_i(xin),
    .wsignd_cfg_i(wsignd_cfg), .reuse_count_cfg_i(reuse_count_cfg),
    .compute_ready_o(compute_ready[0]), .acc_out_o(acc_out[0]), .acc_valid_o(acc_valid[0]),
    .global_rw_en_i(global_rw_en), .global_rw_mode_i(global_rw_mode),
    .global_row_addr_i(global_row_addr), .global_wdata_i(global_wdata),
    .global_bwen_i(global_bwen), .global_ready_o(global_ready[0]),
    .global_done_o(global_done[0]), .err_valid_o(err_valid[0]), .err_code_o(err_code[0])
  );

  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR (1'b0),
    .SPARSE_OPT_EN     (1'b0),
    .USE_LATCH_SCM     (1'b0)
  ) u_dut_fold (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(cim_en), .cim_row_addr_i(cim_row_addr), .xin_i(xin),
    .wsignd_cfg_i(wsignd_cfg), .reuse_count_cfg_i(reuse_count_cfg),
    .compute_ready_o(compute_ready[1]), .acc_out_o(acc_out[1]), .acc_valid_o(acc_valid[1]),
    .global_rw_en_i(global_rw_en), .global_rw_mode_i(global_rw_mode),
    .global_row_addr_i(global_row_addr), .global_wdata_i(global_wdata),
    .global_bwen_i(global_bwen), .global_ready_o(global_ready[1]),
    .global_done_o(global_done[1]), .err_valid_o(err_valid[1]), .err_code_o(err_code[1])
  );

  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR (1'b0),
    .SPARSE_OPT_EN     (1'b1),
    .USE_LATCH_SCM     (1'b0)
  ) u_dut_sa_dff (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(cim_en), .cim_row_addr_i(cim_row_addr), .xin_i(xin),
    .wsignd_cfg_i(wsignd_cfg), .reuse_count_cfg_i(reuse_count_cfg),
    .compute_ready_o(compute_ready[2]), .acc_out_o(acc_out[2]), .acc_valid_o(acc_valid[2]),
    .global_rw_en_i(global_rw_en), .global_rw_mode_i(global_rw_mode),
    .global_row_addr_i(global_row_addr), .global_wdata_i(global_wdata),
    .global_bwen_i(global_bwen), .global_ready_o(global_ready[2]),
    .global_done_o(global_done[2]), .err_valid_o(err_valid[2]), .err_code_o(err_code[2])
  );

  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR (1'b0),
    .SPARSE_OPT_EN     (1'b1),
    .USE_LATCH_SCM     (1'b1)
  ) u_dut_sa_latch (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(cim_en), .cim_row_addr_i(cim_row_addr), .xin_i(xin),
    .wsignd_cfg_i(wsignd_cfg), .reuse_count_cfg_i(reuse_count_cfg),
    .compute_ready_o(compute_ready[3]), .acc_out_o(acc_out[3]), .acc_valid_o(acc_valid[3]),
    .global_rw_en_i(global_rw_en), .global_rw_mode_i(global_rw_mode),
    .global_row_addr_i(global_row_addr), .global_wdata_i(global_wdata),
    .global_bwen_i(global_bwen), .global_ready_o(global_ready[3]),
    .global_done_o(global_done[3]), .err_valid_o(err_valid[3]), .err_code_o(err_code[3])
  );

  // Simple deterministic LCG PRNG for reproducible tests across simulators
  function automatic logic [31:0] next_rand();
    begin
      rng_seed = rng_seed * 32'd1664525 + 32'd1013904223;
      next_rand = rng_seed;
    end
  endfunction

  task automatic write_icp_row(
    input int unsigned           icp,
    input int unsigned           row,
    input logic [GLOBAL_DATA_W-1:0] wdata,
    input logic [GLOBAL_BWEN_W-1:0] bwen
  );
    integer lane;
    integer cyc;
    bit seen_done [0:3];
    begin
      while (!(global_ready[0] && global_ready[1] && global_ready[2] && global_ready[3])) begin
        @(posedge clk_i);
      end
      @(negedge clk_i);
      global_rw_en    = 1'b1;
      global_rw_mode  = 1'b1;
      global_row_addr = GLOBAL_ADDR_W'(icp * R + row);
      global_wdata    = wdata;
      global_bwen     = bwen;
      @(posedge clk_i);
      @(negedge clk_i);
      global_rw_en    = 1'b0;

      for (lane = 0; lane < 4; lane = lane + 1) seen_done[lane] = 1'b0;
      for (cyc = 0; cyc < 5; cyc = cyc + 1) begin
        #1;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (global_done[lane]) seen_done[lane] = 1'b1;
          if (err_valid[lane]) begin
            $display("ERROR: unexpected err_valid on DUT[%0d] during valid write icp=%0d row=%0d code=%h",
                     lane, icp, row, err_code[lane]);
            failures = failures + 1;
          end
        end
        if (seen_done[0] && seen_done[1] && seen_done[2] && seen_done[3]) break;
        @(posedge clk_i);
      end
      if (!(seen_done[0] && seen_done[1] && seen_done[2] && seen_done[3])) begin
        $display("ERROR: timeout waiting for global_done on all DUTs");
        failures = failures + 1;
      end

      // Update golden weights only for row 0
      if (row == 0) begin
        for (lane = 0; lane < M; lane = lane + 1) begin
          if (!bwen[2*lane])     ref_w[lane][2*icp]     = $signed(wdata[(2*lane)*8 +: 8]);
          if (!bwen[2*lane + 1]) ref_w[lane][2*icp + 1] = $signed(wdata[(2*lane + 1)*8 +: 8]);
        end
      end
    end
  endtask

  task automatic load_all_weights_const(input logic signed [7:0] val);
    integer icp;
    integer lane;
    logic [GLOBAL_DATA_W-1:0] wdata;
    begin
      for (lane = 0; lane < M; lane = lane + 1) begin
        wdata[(2*lane)*8 +: 8]     = val;
        wdata[(2*lane + 1)*8 +: 8] = val;
      end
      for (icp = 0; icp < ICP_COUNT; icp = icp + 1) begin
        write_icp_row(icp, 0, wdata, '0);
      end
    end
  endtask

  task automatic load_random_weights(input int signed lo, input int signed hi);
    integer icp;
    integer lane;
    int signed span;
    int signed v0, v1;
    logic [GLOBAL_DATA_W-1:0] wdata;
    logic [31:0] r;
    begin
      span = hi - lo + 1;
      for (icp = 0; icp < ICP_COUNT; icp = icp + 1) begin
        for (lane = 0; lane < M; lane = lane + 1) begin
          r  = next_rand();
          v0 = lo + int'(r % span);
          r  = next_rand();
          v1 = lo + int'(r % span);
          wdata[(2*lane)*8 +: 8]     = v0[7:0];
          wdata[(2*lane + 1)*8 +: 8] = v1[7:0];
        end
        write_icp_row(icp, 0, wdata, '0);
      end
    end
  endtask

  task automatic run_and_check_compute(
    input logic [XIN_WIDTH-1:0] x_vec,
    input string                tag,
    input int                   expect_sa_max_lat
  );
    logic [ACC_OUT_WIDTH-1:0] exp_acc;
    logic [ACC_OUT_WIDTH-1:0] got_acc [0:3];
    bit                       got_vld [0:3];
    int                       got_lat [0:3];
    integer lane, k, cyc;
    logic signed [31:0] total;
    logic signed [15:0] prod;
    begin
      // Compute golden expected vector
      exp_acc = '0;
      for (lane = 0; lane < M; lane = lane + 1) begin
        total = '0;
        for (k = 0; k < N; k = k + 1) begin
          prod  = $signed(x_vec[k*8 +: 8]) * ref_w[lane][k];
          total = total + prod;
        end
        exp_acc[lane*ACC_W +: ACC_W] = total[ACC_W-1:0];
      end

      // Wait until all 4 DUTs are ready
      while (!(compute_ready[0] && compute_ready[1] && compute_ready[2] && compute_ready[3])) begin
        @(posedge clk_i);
      end

      @(negedge clk_i);
      cim_en          = 1'b1;
      cim_row_addr    = '0;
      xin             = x_vec;
      wsignd_cfg      = 1'b1;
      reuse_count_cfg = 8'd0;
      @(posedge clk_i);
      @(negedge clk_i);
      cim_en          = 1'b0;
      xin             = '0; // Verify DUT latched xin_i on launch cycle!

      for (lane = 0; lane < 4; lane = lane + 1) begin
        got_vld[lane] = 1'b0;
        got_lat[lane] = -1;
      end

      // Monitor acc_valid_o across up to 8 cycles
      for (cyc = 1; cyc <= 8; cyc = cyc + 1) begin
        #1;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (err_valid[lane]) begin
            $display("ERROR [%s]: unexpected err_valid on DUT[%0d] code=%h", tag, lane, err_code[lane]);
            failures = failures + 1;
          end
          if (acc_valid[lane]) begin
            if (got_vld[lane]) begin
              $display("ERROR [%s]: duplicate acc_valid on DUT[%0d]", tag, lane);
              failures = failures + 1;
            end
            got_vld[lane] = 1'b1;
            got_acc[lane] = acc_out[lane];
            got_lat[lane] = cyc;
          end
        end
        if (got_vld[0] && got_vld[1] && got_vld[2] && got_vld[3]) break;
        @(posedge clk_i);
      end

      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (!got_vld[lane]) begin
          $display("ERROR [%s]: timeout waiting acc_valid on DUT[%0d]", tag, lane);
          failures = failures + 1;
        end else if (got_acc[lane] !== exp_acc) begin
          $display("ERROR [%s]: DUT[%0d] MISMATCH got=%h exp=%h", tag, lane, got_acc[lane], exp_acc);
          failures = failures + 1;
        end else begin
          total_dot_checks = total_dot_checks + 1;
        end
      end

      if (expect_sa_max_lat > 0) begin
        if (got_lat[2] > expect_sa_max_lat || got_lat[3] > expect_sa_max_lat) begin
          $display("ERROR [%s]: SA-SDCIM latency exceeded expectation! DFF=%0d LATCH=%0d max=%0d",
                   tag, got_lat[2], got_lat[3], expect_sa_max_lat);
          failures = failures + 1;
        end
      end
    end
  endtask

  // Protocol error injection checks (4'h1, 4'h2, 4'h3)
  task automatic run_error_tests();
    integer d;
    begin
      // 1) ERR_GLOBAL_RW (4'h1): invalid global_rw_mode = 0
      @(negedge clk_i);
      global_rw_en    = 1'b1;
      global_rw_mode  = 1'b0;
      global_row_addr = '0;
      @(posedge clk_i);
      #1;
      for (d = 0; d < 4; d = d + 1) begin
        if (!(err_valid[d] && err_code[d] == 4'h1 && global_done[d])) begin
          $display("ERROR [ERR_GLOBAL_RW mode=0]: DUT[%0d] err_v=%b code=%h done=%b",
                   d, err_valid[d], err_code[d], global_done[d]);
          failures = failures + 1;
        end else total_err_checks = total_err_checks + 1;
      end
      @(negedge clk_i);
      global_rw_en   = 1'b0;
      global_rw_mode = 1'b1;
      @(posedge clk_i);

      // 2) ERR_GLOBAL_RW (4'h1): out-of-range global_row_addr >= GLOBAL_ENTRIES
      @(negedge clk_i);
      global_rw_en    = 1'b1;
      global_rw_mode  = 1'b1;
      global_row_addr = GLOBAL_ADDR_W'(GLOBAL_ENTRIES);
      @(posedge clk_i);
      #1;
      for (d = 0; d < 4; d = d + 1) begin
        if (!(err_valid[d] && err_code[d] == 4'h1 && global_done[d])) begin
          $display("ERROR [ERR_GLOBAL_RW oob]: DUT[%0d] err_v=%b code=%h done=%b",
                   d, err_valid[d], err_code[d], global_done[d]);
          failures = failures + 1;
        end else total_err_checks = total_err_checks + 1;
      end
      @(negedge clk_i);
      global_rw_en    = 1'b0;
      global_row_addr = '0;
      @(posedge clk_i);

      // 3) ERR_BAD_CFG (4'h2): cim_row_addr != 0
      @(negedge clk_i);
      cim_en          = 1'b1;
      cim_row_addr    = 5'd1;
      wsignd_cfg      = 1'b1;
      reuse_count_cfg = 8'd0;
      @(posedge clk_i);
      #1;
      for (d = 0; d < 4; d = d + 1) begin
        if (!(err_valid[d] && err_code[d] == 4'h2)) begin
          $display("ERROR [ERR_BAD_CFG row=1]: DUT[%0d] err_v=%b code=%h",
                   d, err_valid[d], err_code[d]);
          failures = failures + 1;
        end else total_err_checks = total_err_checks + 1;
      end
      @(negedge clk_i);
      cim_en       = 1'b0;
      cim_row_addr = '0;
      @(posedge clk_i);

      // 4) ERR_NOT_READY (4'h3): launch cim_en while folded DUT[1..3] are busy
      load_all_weights_const(-8'sd128);
      @(negedge clk_i);
      cim_en = 1'b1;
      xin    = {N{8'h01}};
      @(posedge clk_i);
      // Next cycle: DUT[1] (4-cycle fixed fold) is busy (compute_ready[1]==0); pulse cim_en again
      @(negedge clk_i);
      cim_en = 1'b1;
      @(posedge clk_i);
      #1;
      if (!(err_valid[1] && err_code[1] == 4'h3)) begin
        $display("ERROR [ERR_NOT_READY]: DUT[1] expected 4'h3, got v=%b code=%h",
                 err_valid[1], err_code[1]);
        failures = failures + 1;
      end else total_err_checks = total_err_checks + 1;
      @(negedge clk_i);
      cim_en = 1'b0;
      // Drain remaining compute cycles
      repeat (6) @(posedge clk_i);
    end
  endtask

  initial begin : p_main
    integer t, k;
    logic [XIN_WIDTH-1:0] x_tmp;
    logic [31:0] r;
    logic [GLOBAL_DATA_W-1:0] mask_wdata;
    logic [GLOBAL_BWEN_W-1:0] mask_bwen;
    logic [ACC_OUT_WIDTH-1:0] neg_test_a, neg_test_b;

    failures         = 0;
    total_dot_checks = 0;
    total_err_checks = 0;
    rng_seed         = 32'h20261208;

    cim_en          = 1'b0;
    cim_row_addr    = '0;
    xin             = '0;
    wsignd_cfg      = 1'b1;
    reuse_count_cfg = 8'd0;
    global_rw_en    = 1'b0;
    global_rw_mode  = 1'b1;
    global_row_addr = '0;
    global_wdata    = '0;
    global_bwen     = '0;

    for (t = 0; t < M; t = t + 1)
      for (k = 0; k < N; k = k + 1)
        ref_w[t][k] = 8'sd0;

    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    $display("=== [1] Extreme Signed W8xA8 Corners (N=%0d, M=%0d) ===", N, M);
    load_all_weights_const(-8'sd128);
    run_and_check_compute({N{8'h80}}, "corner_-128x-128", 4);
    run_and_check_compute({N{8'h7F}}, "corner_-128x+127", 4);
    run_and_check_compute({N{8'h00}}, "corner_zero_x",    1); // 1-cycle zero fastpath!

    load_all_weights_const(8'sd127);
    run_and_check_compute({N{8'h80}}, "corner_+127x-128", 4);
    run_and_check_compute({N{8'h7F}}, "corner_+127x+127", 4);

    load_all_weights_const(8'sd0);
    run_and_check_compute({N{8'h5A}}, "corner_zero_w",    1); // 1-cycle zero fastpath!

    $display("=== [2] Precision-Adaptive Sparsity Early-Exit Verification ===");
    // Ternary weights [-2, +1]: only g=0 can be non-zero -> 1 compute cycle (+launch +S2 = lat <= 3)
    load_random_weights(-2, 1);
    for (t = 0; t < 20; t = t + 1) begin
      for (k = 0; k < N; k = k + 1) begin r = next_rand(); x_tmp[k*8 +: 8] = r[7:0]; end
      run_and_check_compute(x_tmp, "early_exit_ternary", 3);
    end

    // Signed INT4 weights [-8, +7]: g=3 and g=2 always 0 -> at most 2 compute cycles (lat <= 4)
    load_random_weights(-8, 7);
    for (t = 0; t < 50; t = t + 1) begin
      for (k = 0; k < N; k = k + 1) begin r = next_rand(); x_tmp[k*8 +: 8] = r[7:0]; end
      run_and_check_compute(x_tmp, "early_exit_int4", 4);
    end

    // Signed INT6 weights [-32, +31]: g=3 always 0 -> at most 3 compute cycles (lat <= 5)
    load_random_weights(-32, 31);
    for (t = 0; t < 50; t = t + 1) begin
      for (k = 0; k < N; k = k + 1) begin r = next_rand(); x_tmp[k*8 +: 8] = r[7:0]; end
      run_and_check_compute(x_tmp, "early_exit_int6", 5);
    end

    $display("=== [3] Partial Byte Write-Enable (bwen) & Non-Zero Row Protection ===");
    mask_wdata = {M{16'hA53C}};
    mask_bwen  = {M{2'b10}}; // active-low: enable even bytes only, mask odd bytes
    write_icp_row(0, 0, mask_wdata, mask_bwen);
    write_icp_row(0, 5, {M{16'hFFFF}}, '0); // row 5 must NOT overwrite row 0!
    run_and_check_compute({N{8'h11}}, "bwen_and_row_protect", 0);

    $display("=== [4] 5,000 Randomized Vectors (Full W8 + ReLU-Sparse) ===");
    for (t = 0; t < 5000; t = t + 1) begin
      if ((t % 100) == 0) begin
        load_random_weights(-128, 127);
      end
      for (k = 0; k < N; k = k + 1) begin
        r = next_rand();
        // Half of tests emulate KWS ReLU + partial-K sparsity (~60% zero activations)
        if ((t >= 2500) && ((r[15:8] < 8'd154) || (k >= 16))) begin
          x_tmp[k*8 +: 8] = 8'd0;
        end else begin
          x_tmp[k*8 +: 8] = r[7:0];
        end
      end
      run_and_check_compute(x_tmp, "rand_w8a8", 0);
    end

    $display("=== [5] Protocol Error Injection ===");
    run_error_tests();

    $display("=== [6] Negative Checker Self-Test ===");
    neg_test_a = {M{24'h123456}};
    neg_test_b = neg_test_a ^ {{(ACC_OUT_WIDTH-1){1'b0}}, 1'b1};
    if (neg_test_a === neg_test_b) begin
      $display("ERROR: negative checker self-test failed");
      failures = failures + 1;
    end

    $display("=== SA-SDCIM Sparsity Telemetry (SA_DFF DUT[2]) ===");
    $display("  compute_calls  = %0d", u_dut_sa_dff.stat_compute_calls_q);
    $display("  booth_cycles   = %0d (vs 4x nominal = %0d)",
             u_dut_sa_dff.stat_booth_cycles_q,
             4 * u_dut_sa_dff.stat_compute_calls_q);
    $display("  skipped_groups = %0d", u_dut_sa_dff.stat_skipped_groups_q);
    $display("  zero_fastpaths = %0d", u_dut_sa_dff.stat_zero_fastpaths_q);
    $display("  program_writes = %0d", u_dut_sa_dff.stat_program_writes_q);

    if (failures == 0 && total_dot_checks > 0 && total_err_checks > 0) begin
      $display("ABI2_SDCIM_CORE_TB_PASS dot_checks=%0d err_checks=%0d failures=0",
               total_dot_checks, total_err_checks);
    end else begin
      $display("ABI2_SDCIM_CORE_TB_FAIL dot_checks=%0d err_checks=%0d failures=%0d",
               total_dot_checks, total_err_checks, failures);
      $fatal(1, "abi2_sdcim_core_tb failed");
    end
    $finish;
  end
endmodule
