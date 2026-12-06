`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Multi-dimensional Cross Coverage & Concurrent Exception Stress TB (P3 + P4)
// Covers:
// 1. Writer x Transfer all-beat AXI faults (INIT_R, INIT_ID, INIT_B, POLL_R, POLL_PROTO,
//    DATA_B, PUB_B, FINAL_B, WRONG_BID, WRONG_RID, EARLY_RLAST, MISSING_RLAST_DRAIN)
//    crossed with stall profiles and concurrent ABORT across active phases.
// 2. Quiet Frame Gate high-frequency threshold chatter, hysteresis, simultaneous
//    full-FIFO pop+push, bad config rejection, and mid-stream flush.
// 3. Full abi2_kws_axi_top (with PER_CLK_GATING_ENABLE=1):
//    - Model reload (Gen 1 -> corrupt publish reject -> Gen 2 reload -> stale Gen 1 reject -> Gen 2 run)
//    - Mid-inference CIM Macro hardware error (macro_err_valid_i) isolation & recovery
//    - Mid-stream I2S hardware fault (i2s_fault_i) & live cooperative flush_i recovery
//    - CU WAIT_PER clock-wake stall & CSR finite-aperture SLVERR rejections

module str1_crv_cross_tb;
  import kws_soc_pkg::*;
  import kws_npu_abi2_pkg::*;

  logic clk = 0;
  logic i2s_clk = 0;
  always #5 clk = ~clk;
  always #17 i2s_clk = ~i2s_clk;

  integer checks = 0;
  integer neg_sva_mode = 0;
  integer neg_sb_mode = 0;
  integer seed_val = 1;
  integer top_long_samples = 16500;
  integer top_records_verified = 0;
  integer top_logits_bytes_verified = 0;

  task automatic check(input logic cond, input string msg);
    if (cond !== 1'b1) $fatal(1, "CRV_CROSS_FAIL: %s", msg);
    checks++;
  endtask

  // =========================================================================
  // Covergroups: Multi-dimensional Cross Coverage
  // =========================================================================
  typedef enum int {
    WF_NONE = 0,
    WF_INIT_RERR = 1,
    WF_INIT_ID = 2,
    WF_INIT_BERR = 3,
    WF_POLL_RERR = 4,
    WF_POLL_PROTO = 5,
    WF_DATA_BERR = 6,
    WF_PUB_BERR = 7,
    WF_FINAL_BERR = 8,
    WF_RING_FULL = 9,
    WF_BAD_PACKET = 10
  } writer_fault_e;

  typedef enum int {
    BP_NONE = 0,
    BP_STALLED = 1
  } bp_mode_e;

  typedef enum int {
    WPH_IDLE_RUN = 0,
    WPH_QUEUED = 1,
    WPH_DATA_INFLIGHT = 2,
    WPH_PUB_INFLIGHT = 3
  } writer_phase_e;

  typedef enum int {
    TERM_FINISH = 0,
    TERM_ABORT = 1
  } term_kind_e;

  typedef enum int {
    QG_WARMUP = 0,
    QG_ACTIVE = 1,
    QG_TAIL = 2,
    QG_SLEEP = 3
  } qg_state_e;

  typedef enum int {
    ACT_LOW = 0,
    ACT_HYST = 1,
    ACT_HIGH = 2
  } qg_act_e;

  typedef enum int {
    WRAP_GEN1_OK = 0,
    WRAP_BAD_PUBLISH_REJECT = 1,
    WRAP_GEN2_RELOAD_OK = 2,
    WRAP_STALE_GEN_REJECT = 3,
    WRAP_MACRO_ERR_RECOVER = 4,
    WRAP_I2S_FAULT_RECOVER = 5,
    WRAP_LIVE_FLUSH_RECOVER = 6,
    WRAP_FINITE_SLVERR = 7
  } wrapper_op_e;

  covergroup cg_writer_cross with function sample(writer_fault_e f, bp_mode_e bp);
    option.per_instance = 1;
    cp_fault : coverpoint f;
    cp_bp    : coverpoint bp;
    cx_fault_bp : cross cp_fault, cp_bp;
  endgroup

  covergroup cg_cancel_phase_cross with function sample(writer_phase_e ph, term_kind_e tk);
    option.per_instance = 1;
    cp_phase : coverpoint ph;
    cp_term  : coverpoint tk;
    cx_phase_term : cross cp_phase, cp_term;
  endgroup

  covergroup cg_qgate_chatter_cross with function sample(qg_state_e st, qg_act_e act, bp_mode_e bp);
    option.per_instance = 1;
    cp_state : coverpoint st;
    cp_act   : coverpoint act;
    cp_bp    : coverpoint bp;
    cx_state_act_bp : cross cp_state, cp_act, cp_bp;
  endgroup

  covergroup cg_wrapper_lifecycle with function sample(wrapper_op_e op);
    option.per_instance = 1;
    cp_op : coverpoint op;
  endgroup

  cg_writer_cross        cov_writer = new();
  cg_cancel_phase_cross  cov_cancel = new();
  cg_qgate_chatter_cross cov_qgate  = new();
  cg_wrapper_lifecycle   cov_wrap   = new();

  // =========================================================================
  // Section 1: Writer + AXI Transfer Fault & Cancel Cross Harness
  // =========================================================================
  localparam logic [63:0] W_MEM_BASE = 64'h1c010000;
  localparam logic [63:0] W_CTRL     = 64'h1c010080;
  localparam logic [63:0] W_RING     = 64'h1c011000;

  logic w_rst = 0;
  logic w_bvld = 0, w_bready, w_finish = 0, w_abort = 0;
  logic w_running, w_stop, w_idle, w_done, w_tsealed, w_ffailed, w_dready = 0;
  logic w_pub, w_press;
  logic [31:0] w_slots = 4, w_seq = 1, w_gen = 1, w_ext_err = 0, w_err, w_prod;
  logic w_lv = 0, w_lr, w_last = 0, w_startup = 0;
  logic [63:0] w_ld = 0;
  logic [31:0] w_win = 0;

  logic x_qv, x_qr, x_qw, x_rv, x_rr, x_idle;
  logic [63:0] x_qa;
  logic [4:0] x_qb;
  logic [1023:0] x_qd, x_rd;
  logic [127:0] x_qs;
  logic [1:0] x_rp;

  logic [63:0] x_awa, x_ara, x_wd, x_rdata = 0;
  logic [7:0] x_awlen, x_arlen, x_wstrb;
  logic x_awv, x_arv, x_wv, x_wl, x_br, x_rready;
  logic x_awr, x_arr, x_wr, x_bvalid = 0, x_rvalid = 0, x_rlast = 0;
  logic x_bid = 0, x_rid = 0;
  logic [1:0] x_bresp = 0, x_rresp = 0;

  kws_stream_result_writer #(.FIFO_BITS(3), .POLL_CYCLES(40)) u_w_dut (
    .clk_i(clk), .rst_ni(w_rst),
    .begin_valid_i(w_bvld), .begin_ready_o(w_bready),
    .ring_addr_i(W_RING), .control_addr_i(W_CTRL),
    .ring_slots_i(w_slots), .generation_i(w_gen), .task_seq_i(w_seq),
    .finish_i(w_finish), .abort_i(w_abort),
    .terminal_error_i(w_ext_err), .i2s_seq_i(32'h0000abcd),
    .samples_i(64'd16000), .retired_slots_i(64'd32000),
    .running_o(w_running), .stop_o(w_stop), .idle_o(w_idle),
    .done_valid_o(w_done), .terminal_sealed_o(w_tsealed), .done_ready_i(w_dready),
    .final_write_failed_o(w_ffailed),
    .result_published_o(w_pub), .result_pressure_o(w_press),
    .error_o(w_err), .producer_o(w_prod),
    .logits_valid_i(w_lv), .logits_ready_o(w_lr),
    .logits_data_i(w_ld), .logits_last_i(w_last),
    .window_end_i(w_win), .startup_i(w_startup),
    .req_valid_o(x_qv), .req_ready_i(x_qr), .req_write_o(x_qw),
    .req_addr_o(x_qa), .req_beats_o(x_qb), .req_data_o(x_qd), .req_strb_o(x_qs),
    .rsp_valid_i(x_rv), .rsp_ready_o(x_rr), .rsp_data_i(x_rd), .rsp_resp_i(x_rp)
  );

  kws_soc_axi_transfer u_x_dut (
    .clk_i(clk), .rst_ni(w_rst),
    .req_valid_i(x_qv), .req_ready_o(x_qr), .req_write_i(x_qw),
    .req_addr_i(x_qa), .req_beats_i(x_qb), .req_data_i(x_qd), .req_strb_i(x_qs),
    .rsp_valid_o(x_rv), .rsp_ready_i(x_rr), .rsp_data_o(x_rd), .rsp_resp_o(x_rp),
    .idle_o(x_idle),
    .awaddr_o(x_awa), .araddr_o(x_ara), .wdata_o(x_wd),
    .awlen_o(x_awlen), .arlen_o(x_arlen), .wstrb_o(x_wstrb),
    .awvalid_o(x_awv), .arvalid_o(x_arv), .wvalid_o(x_wv), .wlast_o(x_wl),
    .bready_o(x_br), .rready_o(x_rready),
    .awready_i(x_awr), .arready_i(x_arr), .wready_i(x_wr),
    .bvalid_i(x_bvalid), .rvalid_i(x_rvalid), .rlast_i(x_rlast),
    .bid_i(x_bid), .rid_i(x_rid), .bresp_i(x_bresp), .rresp_i(x_rresp), .rdata_i(x_rdata)
  );

  logic [63:0] w_mem [0:4095];
  function automatic integer wmi(input logic [63:0] a);
    return int'((a - W_MEM_BASE) >> 3);
  endfunction

  logic w_stall_en = 0;
  logic [31:0] lfsr = 32'h13579bdf;
  always @(posedge clk) begin
    if (!w_rst) lfsr <= 32'h13579bdf ^ (seed_val * 32'h9e3779b1);
    else lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
  end

  logic w_aw_act = 0, w_ar_act = 0;
  logic [63:0] w_wa = 0, w_ra = 0;
  integer w_wi = 0, w_wn = 0, w_ri = 0, w_rn = 0, w_bdel = 0, w_rdel = 0;
  integer w_wkind = 0, w_rkind = 0;
  writer_fault_e active_wfault = WF_NONE;
  logic inject_wrong_bid = 0, inject_wrong_rid = 0, inject_early_rlast = 0, inject_missing_rlast = 0;
  integer drain_extra_beats = 0;

  assign x_awr = w_rst && !w_aw_act && !x_bvalid && w_bdel == 0 && (!w_stall_en || lfsr[0]);
  assign x_wr  = w_rst && w_aw_act && (!w_stall_en || lfsr[1]);
  assign x_arr = w_rst && !w_ar_act && !x_rvalid && w_rdel == 0 && (!w_stall_en || lfsr[2]);

  always @(posedge clk) begin
    if (!w_rst) begin
      w_aw_act <= 0; w_ar_act <= 0; x_bvalid <= 0; x_rvalid <= 0;
      w_bdel <= 0; w_rdel <= 0; x_bid <= 0; x_rid <= 0; x_bresp <= 0; x_rresp <= 0;
      drain_extra_beats <= 0;
    end else begin
      if (x_awv && x_awr) begin
        w_aw_act <= 1; w_wa <= x_awa; w_wi <= 0; w_wn <= int'(x_awlen) + 1;
        if (x_awa == W_CTRL + 16) begin
          if (x_awlen == 0) w_wkind <= 2; // PUBLISH
          else if (u_w_dut.state_q == 4'd4) w_wkind <= 1; // INIT_ACK (accepted from INIT_PUB)
          else w_wkind <= 3; // FINAL_WAIT (accepted from FINAL_REQ)
        end else w_wkind <= 4; // DATA_REQ
      end
      if (x_wv && x_wr) begin
        w_mem[wmi(w_wa) + w_wi] <= x_wd;
        if (x_wl) begin
          w_aw_act <= 0;
          w_bdel <= w_stall_en ? int'(lfsr[4:3]) + 2 : 1;
          x_bid <= inject_wrong_bid;
          if ((active_wfault == WF_INIT_BERR  && w_wkind == 1) ||
              (active_wfault == WF_DATA_BERR  && w_wkind == 4) ||
              (active_wfault == WF_PUB_BERR   && w_wkind == 2) ||
              (active_wfault == WF_FINAL_BERR && w_wkind == 3))
            x_bresp <= 2'b10;
          else
            x_bresp <= 2'b00;
        end else w_wi <= w_wi + 1;
      end
      if (w_bdel > 0) begin
        w_bdel <= w_bdel - 1;
        if (w_bdel == 1) x_bvalid <= 1;
      end
      if (x_bvalid && x_br) begin
        x_bvalid <= 0; x_bid <= 0;
      end

      if (x_arv && x_arr) begin
        w_ar_act <= 1; w_ra <= x_ara; w_ri <= 0; w_rn <= int'(x_arlen) + 1;
        w_rkind <= (x_ara == W_CTRL) ? 1 : 2; // 1=INIT_REQ, 2=POLL_REQ
        w_rdel <= w_stall_en ? int'(lfsr[6:5]) + 1 : 0;
      end
      if (w_ar_act && !x_rvalid) begin
        if (w_rdel > 0) w_rdel <= w_rdel - 1;
        else begin
          x_rvalid <= 1;
          x_rdata  <= w_mem[wmi(w_ra) + w_ri];
          x_rid    <= inject_wrong_rid;
          if ((active_wfault == WF_INIT_RERR && w_rkind == 1) ||
              (active_wfault == WF_POLL_RERR && w_rkind == 2))
            x_rresp <= 2'b10;
          else
            x_rresp <= 2'b00;

          if (inject_early_rlast && w_rn > 1 && w_ri == 0)
            x_rlast <= 1;
          else if (inject_missing_rlast && w_ri == w_rn - 1 && drain_extra_beats == 0) begin
            x_rlast <= 0;
            drain_extra_beats <= 2;
          end else if (drain_extra_beats > 0) begin
            x_rlast <= (drain_extra_beats == 1);
          end else begin
            x_rlast <= (w_ri == w_rn - 1);
          end
        end
      end
      if (x_rvalid && x_rready) begin
        x_rvalid <= 0; x_rid <= 0;
        if (x_rlast) begin
          w_ar_act <= 0;
          drain_extra_beats <= 0;
        end else if (drain_extra_beats > 0) begin
          drain_extra_beats <= drain_extra_beats - 1;
          w_rdel <= w_stall_en ? 2 : 0;
        end else begin
          w_ri <= w_ri + 1;
          w_rdel <= w_stall_en ? 1 : 0;
        end
      end
    end
  end

  task automatic push_w_logit(input logic [31:0] win, input logic st, input logic bad_msb);
    @(negedge clk);
    w_win = bad_msb ? 32'h80000001 : win;
    w_startup = st; w_last = 0; w_lv = 1; w_ld = 64'h0102030405060708;
    do @(posedge clk); while (!w_lr);
    @(negedge clk);
    w_last = 1; w_ld = 64'h00000000090a0b0c;
    do @(posedge clk); while (!w_lr);
    @(negedge clk);
    w_lv = 0;
  endtask

  task automatic run_writer_fault_case(input writer_fault_e f, input bp_mode_e bp);
    logic [31:0] exp_err;
    @(negedge clk);
    w_stall_en = (bp == BP_STALLED);
    active_wfault = f;
    w_finish = 0; w_abort = 0; w_ext_err = 0;
    inject_wrong_bid = 0; inject_wrong_rid = 0; inject_early_rlast = 0; inject_missing_rlast = 0;
    w_slots = (f == WF_RING_FULL) ? 2 : 4;
    w_mem[wmi(W_CTRL)]   = (f == WF_INIT_ID) ? {w_seq + 32'd9, w_gen} : {w_seq, w_gen};
    w_mem[wmi(W_CTRL)+1] = 64'd0;
    check(w_idle && x_idle, "writer & xfer idle before fault case");

    w_bvld = 1;
    do @(posedge clk); while (!w_bready);
    @(negedge clk); w_bvld = 0;
    wait(w_running || w_done);
    if (f == WF_POLL_PROTO) w_mem[wmi(W_CTRL)+1] = 64'h00000000_00000099;

    if (f == WF_INIT_RERR || f == WF_INIT_ID || f == WF_INIT_BERR) begin
      wait(w_done);
      exp_err = (f == WF_INIT_ID) ? ERR_IDENTITY : ERR_AXI;
    end else begin
      if (f == WF_BAD_PACKET) begin
        push_w_logit(10, 1, 1);
        wait(w_err != 0);
        exp_err = ERR_PROTOCOL;
      end else if (f == WF_RING_FULL) begin
        push_w_logit(10, 1, 0);
        push_w_logit(11, 0, 0);
        wait(w_prod == 2);
        push_w_logit(12, 0, 0);
        wait(w_err != 0);
        exp_err = ERR_RING_FULL;
      end else if (f == WF_POLL_RERR || f == WF_POLL_PROTO) begin
        wait(w_err != 0);
        exp_err = (f == WF_POLL_PROTO) ? ERR_PROTOCOL : ERR_AXI;
      end else if (f == WF_DATA_BERR || f == WF_PUB_BERR) begin
        push_w_logit(20, 0, 0);
        wait(w_err != 0);
        exp_err = ERR_AXI;
      end else begin // WF_NONE or WF_FINAL_BERR
        push_w_logit(30, 1, 0);
        wait(w_prod == 1);
        exp_err = (f == WF_FINAL_BERR) ? ERR_AXI : ERR_NONE;
      end
      @(negedge clk); w_finish = 1;
      wait(w_done);
    end
    @(negedge clk);
    check(w_err == exp_err, $sformatf("writer fault=%0d bp=%0d err=%h exp=%h", f, bp, w_err, exp_err));
    if (f == WF_FINAL_BERR) check(w_ffailed == 1'b1, "final_write_failed_o asserted on FINAL_WAIT BRESP error");
    else check(w_ffailed == 1'b0, "final_write_failed_o clear otherwise");
    cov_writer.sample(f, bp);
    w_dready = 1; @(negedge clk); w_dready = 0;
    w_seq++;
  endtask

  task automatic run_cancel_phase_case(input writer_phase_e ph, input term_kind_e tk);
    @(negedge clk);
    w_stall_en = 1; active_wfault = WF_NONE;
    w_finish = 0; w_abort = 0; w_ext_err = 0; w_slots = 4;
    w_mem[wmi(W_CTRL)] = {w_seq, w_gen};
    w_mem[wmi(W_CTRL)+1] = 0;
    w_bvld = 1; do @(posedge clk); while (!w_bready); @(negedge clk); w_bvld = 0;
    wait(w_running);

    case (ph)
      WPH_IDLE_RUN: begin
        repeat(3) @(posedge clk);
      end
      WPH_QUEUED: begin
        push_w_logit(100, 1, 0);
        push_w_logit(101, 0, 0);
      end
      WPH_DATA_INFLIGHT: begin
        push_w_logit(110, 0, 0);
        wait(u_w_dut.state_q == 4'd9); // DATA_WAIT
      end
      WPH_PUB_INFLIGHT: begin
        push_w_logit(120, 0, 0);
        wait(u_w_dut.state_q == 4'd11); // PUBLISH_WAIT
      end
    endcase

    @(negedge clk);
    if (tk == TERM_ABORT) w_abort = 1;
    w_finish = 1;
    wait(w_done);
    @(negedge clk);
    if (tk == TERM_ABORT) check(w_err == ERR_ABORTED, "abort cause recorded");
    else check(w_err == ERR_NONE, "normal finish clean");
    cov_cancel.sample(ph, tk);
    w_dready = 1; @(negedge clk); w_dready = 0; w_abort = 0; w_finish = 0;
    w_seq++;
  endtask

  // =========================================================================
  // Section 2: Quiet Frame Gate High-Frequency Chatter & FIFO Full Cross
  // =========================================================================
  logic qg_rst = 0, qg_flush = 0;
  logic qg_iv = 0, qg_ir, qg_ilast = 0, qg_ov_en = 0;
  logic [63:0] qg_idata = 0, qg_odata;
  logic [31:0] qg_iframe = 0, qg_oframe;
  logic [1:0] qg_iact = 0;
  logic signed [13:0] qg_ton = -14'sd2200, qg_toff = -14'sd2240;
  logic qg_ovalid, qg_oready = 1, qg_ofirst, qg_olast, qg_orestore;
  logic qg_sleeping, qg_err, qg_pending;
  logic [31:0] qg_skipped, qg_kept, qg_restores;

  kws_quiet_frame_gate #(.FIFO_DEPTH(4), .WARM_FRAMES(4), .TAIL_FRAMES(3)) u_qg_dut (
    .clk_i(clk), .rst_ni(qg_rst), .flush_i(qg_flush),
    .input_valid_i(qg_iv), .input_ready_o(qg_ir),
    .input_data_i(qg_idata), .input_last_i(qg_ilast), .input_frame_i(qg_iframe),
    .input_override_i(qg_ov_en), .input_activity_i(qg_iact),
    .threshold_on_i(qg_ton), .threshold_off_i(qg_toff),
    .output_valid_o(qg_ovalid), .output_ready_i(qg_oready),
    .output_data_o(qg_odata), .output_first_o(qg_ofirst), .output_last_o(qg_olast),
    .output_frame_o(qg_oframe), .output_restore_o(qg_orestore),
    .sleeping_o(qg_sleeping), .error_o(qg_err), .pending_o(qg_pending),
    .skipped_frames_o(qg_skipped), .kept_frames_o(qg_kept), .restore_requests_o(qg_restores)
  );

  // Send a 5-beat frame whose 40 signed INT8 values sum exactly to target_score
  task automatic qg_send_frame(input logic [31:0] fno, input qg_act_e act);
    logic [7:0] code_byte;
    // 40 lanes:
    // ACT_HIGH: 40 * (-50) = -2000 >= -2200
    // ACT_HYST: 40 * (-55) = -2200? Wait: -55*39 + (-75) = -2220 (in [-2240, -2201])
    // ACT_LOW : 40 * (-60) = -2400 < -2240
    for (int beat = 0; beat < 5; beat++) begin
      @(negedge clk);
      qg_iframe = fno;
      qg_ilast  = (beat == 4);
      qg_iv     = 1;
      if (act == ACT_HIGH) code_byte = 8'sd0 - 8'd50; // -50
      else if (act == ACT_LOW) code_byte = 8'sd0 - 8'd60; // -60
      else code_byte = (beat == 4) ? (8'sd0 - 8'd58) : (8'sd0 - 8'd55); // 32*(-55)+8*(-58) = -1760-464 = -2224
      qg_idata = {8{code_byte}};
      do @(posedge clk); while (!qg_ir);
    end
    @(negedge clk);
    qg_iv = 0; qg_ilast = 0;
  endtask

  task automatic qg_push_and_drain(input int fno, input qg_act_e act, input int bp, input qg_state_e sample_st, input bit do_sample, input bit expect_wake = 0);
    qg_oready = (bp == 0);
    qg_send_frame(fno, act);
    @(posedge clk); // classify/push NBA edge
    @(negedge clk); // settle NBA updates (tail_count_q, sleeping_o, count_q, qg_ovalid)
    if (do_sample) cov_qgate.sample(sample_st, act, bp_mode_e'(bp));
    if (expect_wake) check(qg_ovalid && qg_orestore == 1'b1, "wake frame carries restore flag");
    qg_oready = 1;
    while (qg_ovalid) @(posedge clk);
    @(negedge clk);
  endtask

  task automatic run_qgate_chatter_matrix;
    for (int bp = 0; bp < 2; bp++) begin
      @(negedge clk);
      qg_rst = 1; qg_flush = 1; qg_oready = 1; @(posedge clk);
      @(negedge clk); qg_flush = 0;
      qg_ton = -14'sd2200; qg_toff = -14'sd2240; qg_ov_en = 0;
      begin : chatter_seq
        int f = 0;
        qg_act_e acts[3] = '{ACT_LOW, ACT_HYST, ACT_HIGH};
        // 1. Warmup (WARM_FRAMES=4): hit all 3 activities + 4th warmup frame
        for (int idx = 0; idx < 3; idx++)
          qg_push_and_drain(f++, acts[idx], bp, QG_WARMUP, 1'b1);
        qg_push_and_drain(f++, ACT_HIGH, bp, QG_WARMUP, 1'b0);
        check(!qg_sleeping && u_qg_dut.tail_count_q == 0, "entered QG_ACTIVE");

        // 2. QG_ACTIVE x {HIGH, HYST, LOW} -> LOW moves tail_count 0->1 (QG_TAIL)
        qg_push_and_drain(f++, ACT_HIGH, bp, QG_ACTIVE, 1'b1);
        qg_push_and_drain(f++, ACT_HYST, bp, QG_ACTIVE, 1'b1);
        qg_push_and_drain(f++, ACT_LOW,  bp, QG_ACTIVE, 1'b1);
        check(!qg_sleeping && u_qg_dut.tail_count_q == 1, "entered QG_TAIL");

        // 3. QG_TAIL x {LOW, HYST, HIGH} with rapid threshold chatter!
        qg_push_and_drain(f++, ACT_LOW,  bp, QG_TAIL, 1'b1);
        qg_push_and_drain(f++, ACT_HYST, bp, QG_TAIL, 1'b1); // resets tail_count to 0
        qg_push_and_drain(f++, ACT_LOW,  bp, QG_ACTIVE, 1'b0); // re-enter QG_TAIL (tail_count==1)
        qg_push_and_drain(f++, ACT_HIGH, bp, QG_TAIL, 1'b1); // resets tail_count to 0

        // Drive 4 consecutive LOW frames (tail_count 0->1->2->3, then 4th skips & sleeps!)
        for (int k = 0; k < 4; k++)
          qg_push_and_drain(f++, ACT_LOW, bp, QG_TAIL, 1'b0);
        check(qg_sleeping, "entered QG_SLEEP");

        // 4. QG_SLEEP x {LOW, HYST, HIGH}
        qg_push_and_drain(f++, ACT_LOW,  bp, QG_SLEEP, 1'b1);
        check(qg_sleeping, "LOW stays sleeping");
        qg_push_and_drain(f++, ACT_HYST, bp, QG_SLEEP, 1'b1);
        check(qg_sleeping, "HYSTERESIS stays sleeping without false wake");
        qg_push_and_drain(f++, ACT_HIGH, bp, QG_SLEEP, 1'b1, 1'b1);
        check(!qg_sleeping, "HIGH woke gate from sleep");
      end
    end

    // Simultaneous FIFO-full (count_q == 4) + pop&push + bad_config check
    @(negedge clk); qg_flush = 1; @(posedge clk); @(negedge clk); qg_flush = 0;
    qg_oready = 0;
    for (int k = 0; k < 4; k++) qg_send_frame(k, ACT_HIGH);
    repeat(2) @(posedge clk);
    check(u_qg_dut.count_q == 4, "quiet gate FIFO full");
    // Send 5th frame so complete_q holds while FIFO is full, then pop!
    qg_send_frame(4, ACT_HIGH);
    check(u_qg_dut.complete_q == 1'b1, "5th frame held in assembly slot");
    qg_oready = 1;
    while (qg_pending) @(posedge clk);
    check(!qg_err && qg_kept == 5, "simultaneous pop+push drained all 5 frames");

    // Bad threshold config (threshold_off > threshold_on) must assert error_o
    @(negedge clk); qg_flush = 1; @(posedge clk); @(negedge clk); qg_flush = 0;
    qg_ton = -14'sd2300; qg_toff = -14'sd2100;
    @(negedge clk); qg_iv = 1; qg_iframe = 0; qg_ilast = 0; qg_idata = 0;
    @(posedge clk); @(negedge clk); qg_iv = 0;
    @(posedge clk);
    check(qg_err == 1'b1, "inverted hysteresis thresholds flagged error_o");
  endtask

  // =========================================================================
  // Section 3: Full Wrapper (abi2_kws_axi_top) Multi-Model Reload & HW Faults
  // =========================================================================
  logic top_rst = 0, top_flush = 0;
  logic [11:0] s_awaddr = 0, s_araddr = 0;
  logic s_awvalid = 0, s_awready, s_wvalid = 0, s_wready, s_bvalid, s_bready = 0;
  logic s_arvalid = 0, s_arready, s_rvalid, s_rready = 0;
  logic [31:0] s_wdata = 0, s_rdata;
  logic [3:0] s_wstrb = 4'hf;
  logic [1:0] s_bresp, s_rresp;
  logic top_irq, top_busy;
  logic [3:0] top_phase;
  logic per_clk_ready = 0, per_sleep_ok, per_wake_req;

  logic [0:0] m_arid, m_awid;
  logic [63:0] m_araddr, m_rdata = 0, m_awaddr, m_wdata;
  logic [7:0] m_arlen, m_awlen, m_wstrb;
  logic [2:0] m_arsize, m_awsize, m_arprot, m_awprot;
  logic [1:0] m_arburst, m_awburst, m_rresp = 0, m_bresp = 0;
  logic m_arlock, m_awlock, m_arvalid, m_arready, m_rlast = 0, m_rvalid = 0, m_rready;
  logic m_awvalid, m_awready, m_wlast, m_wvalid, m_wready, m_bvalid = 0, m_bready;
  logic [3:0] m_arcache, m_awcache, m_arqos, m_awqos;

  logic macro_cim_en, macro_wsignd, macro_comp_rdy, macro_acc_vld;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_crow;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin;
  logic [7:0] macro_reuse;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc;
  logic macro_grw_en, macro_grw_mode, macro_grdy, macro_gdone;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_grow;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_gwdata;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_gbwen;
  logic inject_macro_err = 0;
  logic arm_b01_comp_err = 0, arm_b01_prog_err = 0, suppress_macro_rsp = 0;
  logic [3:0] inject_macro_code = 4'h5;
  logic model_macro_err;
  logic [3:0] model_macro_code;
  logic b01_comp_hit, b01_prog_hit, eff_macro_err;

  logic [31:0] cu_awaddr, cu_wdata, cu_araddr, cu_rdata = 0;
  logic [3:0] cu_wstrb;
  logic cu_awvalid, cu_awready = 1, cu_wvalid, cu_wready = 1, cu_bvalid = 0, cu_bready;
  logic cu_arvalid, cu_arready = 1, cu_rvalid = 0, cu_rready;
  logic [1:0] cu_bresp = 0, cu_rresp = 0;

  logic cu_be_ready, cu_be_audio_ready;
  logic [2:0] cu_be_cap;
  logic [31:0] cu_be_audio_cap, cu_model_gen;
  logic cu_res_valid, cu_res_ready = 0;
  logic [31:0] cu_res_seq, cu_res_id, cu_res_err, cu_res_bytes;
  logic [63:0] cu_res_faddr;

  logic cu_task_act = 0, cu_task_vld = 0, cu_task_rdy, cu_task_aud_vld = 0;
  logic [31:0] cu_task_seq = 0, cu_task_id = 0, cu_task_in_b = 0, cu_task_out_c = 0;
  logic [31:0] cu_task_rmask = 0, cu_task_flags = 0, cu_task_gen = 0, cu_task_desc_b = 0;
  logic [63:0] cu_task_in_a = 0, cu_task_out_a = 0, cu_task_desc_a = 0;

  logic cu_evt_vld = 0, cu_evt_rdy;
  logic [7:0] cu_evt_id = 0;
  logic cu_quiesce = 0, cu_reclaim = 0, cu_quiesce_ack, cu_abort = 0, cu_abort_ack, cu_idle, cu_soc_fault = 0;

  logic [31:0] i2s_data = 0, i2s_seq = 1;
  logic i2s_chan = 0, i2s_vld = 0, i2s_rdy, i2s_act = 0, i2s_flt = 0, i2s_att;

  abi2_kws_axi_top #(
    .I2S_PER_ID(3),
    .PER_CLK_GATING_ENABLE(1'b1),
    .PER_ATTR_CONFIG_VALID(1'b1),
    .PER_CG_MASK(32'h0000_00ff),
    .PER_RESOURCE_MASK(16'h00ff),
    .UDMA_ACTIVE_SLOT_MASK(32'h0000_00ff)
  ) u_top (
    .clk_i(clk), .rst_ni(top_rst), .flush_i(top_flush),
    .s_axil_awaddr(s_awaddr), .s_axil_awprot(3'b0), .s_axil_awvalid(s_awvalid), .s_axil_awready(s_awready),
    .s_axil_wdata(s_wdata), .s_axil_wstrb(s_wstrb), .s_axil_wvalid(s_wvalid), .s_axil_wready(s_wready),
    .s_axil_bresp(s_bresp), .s_axil_bvalid(s_bvalid), .s_axil_bready(s_bready),
    .s_axil_araddr(s_araddr), .s_axil_arprot(3'b0), .s_axil_arvalid(s_arvalid), .s_axil_arready(s_arready),
    .s_axil_rdata(s_rdata), .s_axil_rresp(s_rresp), .s_axil_rvalid(s_rvalid), .s_axil_rready(s_rready),
    .irq_o(top_irq), .busy_o(top_busy), .phase_o(top_phase),
    .cu_per_clk_ready_i(per_clk_ready), .cu_per_sleep_ok_o(per_sleep_ok), .cu_per_wake_req_o(per_wake_req),
    .m_axi_arid(m_arid), .m_axi_araddr(m_araddr), .m_axi_arlen(m_arlen), .m_axi_arsize(m_arsize),
    .m_axi_arburst(m_arburst), .m_axi_arlock(m_arlock), .m_axi_arcache(m_arcache), .m_axi_arprot(m_arprot),
    .m_axi_arqos(m_arqos), .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready),
    .m_axi_rid(1'b0), .m_axi_rdata(m_rdata), .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast),
    .m_axi_rvalid(m_rvalid), .m_axi_rready(m_rready),
    .m_axi_awid(m_awid), .m_axi_awaddr(m_awaddr), .m_axi_awlen(m_awlen), .m_axi_awsize(m_awsize),
    .m_axi_awburst(m_awburst), .m_axi_awlock(m_awlock), .m_axi_awcache(m_awcache), .m_axi_awprot(m_awprot),
    .m_axi_awqos(m_awqos), .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready),
    .m_axi_wdata(m_wdata), .m_axi_wstrb(m_wstrb), .m_axi_wlast(m_wlast), .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready),
    .m_axi_bid(1'b0), .m_axi_bresp(m_bresp), .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready),
    .trace_exec_write_valid_o(), .trace_descriptor_index_o(), .trace_buffer_o(),
    .trace_lane_valid_o(), .trace_addr_o(), .trace_data_o(),
    .macro_cim_en_o(macro_cim_en), .macro_cim_row_addr_o(macro_crow), .macro_xin_o(macro_xin),
    .macro_wsignd_cfg_o(macro_wsignd), .macro_reuse_count_cfg_o(macro_reuse),
    .macro_compute_ready_i(macro_comp_rdy), .macro_acc_out_i(macro_acc), .macro_acc_valid_i(macro_acc_vld && !suppress_macro_rsp),
    .macro_global_rw_en_o(macro_grw_en), .macro_global_rw_mode_o(macro_grw_mode),
    .macro_global_row_addr_o(macro_grow), .macro_global_wdata_o(macro_gwdata), .macro_global_bwen_o(macro_gbwen),
    .macro_global_ready_i(macro_grdy), .macro_global_done_i(macro_gdone && !suppress_macro_rsp),
    .macro_err_valid_i(eff_macro_err), .macro_err_code_i((inject_macro_err || b01_comp_hit || b01_prog_hit) ? inject_macro_code : model_macro_code),
    .cu_awaddr_o(cu_awaddr), .cu_awvalid_o(cu_awvalid), .cu_awready_i(cu_awready),
    .cu_wdata_o(cu_wdata), .cu_wstrb_o(cu_wstrb), .cu_wvalid_o(cu_wvalid), .cu_wready_i(cu_wready),
    .cu_bresp_i(cu_bresp), .cu_bvalid_i(cu_bvalid), .cu_bready_o(cu_bready),
    .cu_araddr_o(cu_araddr), .cu_arvalid_o(cu_arvalid), .cu_arready_i(cu_arready),
    .cu_rdata_i(cu_rdata), .cu_rresp_i(cu_rresp), .cu_rvalid_i(cu_rvalid), .cu_rready_o(cu_rready),
    .cu_backend_ready_o(cu_be_ready), .cu_backend_cap_o(cu_be_cap),
    .cu_backend_audio_ready_o(cu_be_audio_ready), .cu_backend_audio_cap_o(cu_be_audio_cap),
    .cu_model_generation_o(cu_model_gen),
    .cu_result_valid_o(cu_res_valid), .cu_result_ready_i(cu_res_ready),
    .cu_result_seq_o(cu_res_seq), .cu_result_id_o(cu_res_id), .cu_result_error_o(cu_res_err),
    .cu_result_bytes_o(cu_res_bytes), .cu_result_fault_addr_o(cu_res_faddr),
    .cu_task_active_i(cu_task_act), .cu_task_valid_i(cu_task_vld), .cu_task_ready_o(cu_task_rdy),
    .cu_task_seq_i(cu_task_seq), .cu_task_id_i(cu_task_id),
    .cu_task_input_addr_i(cu_task_in_a), .cu_task_output_addr_i(cu_task_out_a),
    .cu_task_input_bytes_i(cu_task_in_b), .cu_task_output_capacity_i(cu_task_out_c),
    .cu_task_resource_mask_i(cu_task_rmask), .cu_task_flags_i(cu_task_flags),
    .cu_task_generation_i(cu_task_gen), .cu_task_audio_valid_i(cu_task_aud_vld),
    .cu_task_audio_desc_addr_i(cu_task_desc_a), .cu_task_audio_desc_bytes_i(cu_task_desc_b),
    .cu_evt_valid_i(cu_evt_vld), .cu_evt_id_i(cu_evt_id), .cu_evt_ready_o(cu_evt_rdy),
    .cu_quiesce_req_i(cu_quiesce), .cu_reclaim_req_i(cu_reclaim), .cu_quiesce_ack_o(cu_quiesce_ack),
    .cu_abort_req_i(cu_abort), .cu_abort_ack_o(cu_abort_ack), .cu_idle_o(cu_idle), .cu_soc_fault_i(cu_soc_fault),
    .i2s_clk_i(i2s_clk), .i2s_data_i(i2s_data), .i2s_channel_i(i2s_chan),
    .i2s_seq_i(i2s_seq), .i2s_valid_i(i2s_vld), .i2s_ready_o(i2s_rdy),
    .i2s_active_i(i2s_act), .i2s_fault_i(i2s_flt), .i2s_attached_o(i2s_att)
  );

  abi2_cim_macro_model u_macro (
    .clk_i(clk), .rst_ni(top_rst),
    .cim_en_i(macro_cim_en), .cim_row_addr_i(macro_crow), .xin_i(macro_xin),
    .wsignd_cfg_i(macro_wsignd), .reuse_count_cfg_i(macro_reuse),
    .compute_ready_o(macro_comp_rdy), .acc_out_o(macro_acc), .acc_valid_o(macro_acc_vld),
    .global_rw_en_i(macro_grw_en), .global_rw_mode_i(macro_grw_mode),
    .global_row_addr_i(macro_grow), .global_wdata_i(macro_gwdata), .global_bwen_i(macro_gbwen),
    .global_ready_o(macro_grdy), .global_done_o(macro_gdone),
    .err_valid_o(model_macro_err), .err_code_o(model_macro_code)
  );

  assign b01_comp_hit = arm_b01_comp_err &&
                        (u_top.u_core.u_execute.u_cim.state_q == u_top.u_core.u_execute.u_cim.ST_COMPUTE_READY) &&
                        macro_comp_rdy;
  assign b01_prog_hit = arm_b01_prog_err &&
                        (u_top.u_core.u_execute.u_cim.state_q == u_top.u_core.u_execute.u_cim.ST_PROG_PULSE);
  assign eff_macro_err = inject_macro_err || b01_comp_hit || b01_prog_hit || model_macro_err;

  always @(posedge clk) begin
    if (!top_rst) begin
      arm_b01_comp_err <= 0;
      arm_b01_prog_err <= 0;
      suppress_macro_rsp <= 0;
    end else begin
      if (b01_comp_hit) begin arm_b01_comp_err <= 0; suppress_macro_rsp <= 1; end
      if (b01_prog_hit) begin arm_b01_prog_err <= 0; suppress_macro_rsp <= 1; end
      if (cu_res_valid && cu_res_ready) suppress_macro_rsp <= 0;
    end
  end

  // PER root clock gate responder: simulates 3-cycle wakeup delay after per_wake_req
  integer per_wake_cnt = 0;
  integer per_wakes_seen = 0;
  always @(posedge clk) begin
    if (!top_rst) begin per_clk_ready <= 0; per_wake_cnt <= 0; end
    else if (per_wake_req) begin
      if (per_wake_cnt < 3) per_wake_cnt <= per_wake_cnt + 1;
      else begin
        if (!per_clk_ready) per_wakes_seen <= per_wakes_seen + 1;
        per_clk_ready <= 1;
      end
    end else begin
      per_clk_ready <= 0; per_wake_cnt <= 0;
    end
  end

  // Top L2 memory & CU peripheral responder (with optional seeded AXI backpressure)
  bit top_axi_bp_en = 0;
  logic [31:0] top_lfsr = 32'h1357_9bdf;
  logic [63:0] top_mem [0:8191];
  logic m_aw_act = 0, m_ar_act = 0;
  logic [63:0] m_wa = 0, m_ra = 0;
  integer m_wi = 0, m_wn = 0, m_ri = 0, m_rn = 0;
  logic top_bp_gate;
  assign top_bp_gate = !top_axi_bp_en || (top_lfsr[1:0] != 2'b00);
  assign m_awready = top_rst && !m_aw_act && !m_bvalid && top_bp_gate;
  assign m_wready  = top_rst && m_aw_act && top_bp_gate;
  assign m_arready = top_rst && !m_ar_act && !m_rvalid && top_bp_gate;

  always @(posedge clk) begin
    if (!top_rst) begin
      m_aw_act <= 0; m_ar_act <= 0; m_bvalid <= 0; m_rvalid <= 0;
      top_lfsr <= 32'h1357_9bdf ^ seed_val;
    end else begin
      top_lfsr <= {top_lfsr[30:0], top_lfsr[31] ^ top_lfsr[21] ^ top_lfsr[1] ^ top_lfsr[0]};
      if (m_awvalid && m_awready) begin m_aw_act <= 1; m_wa <= m_awaddr; m_wi <= 0; m_wn <= int'(m_awlen) + 1; end
      if (m_wvalid && m_wready) begin
        for (int b = 0; b < 8; b++)
          if (m_wstrb[b]) top_mem[((m_wa - 64'h1c010000) >> 3) + m_wi][b*8+:8] <= m_wdata[b*8+:8];
        if (m_wlast) begin m_aw_act <= 0; m_bvalid <= 1; m_bresp <= 2'b00; end
        else m_wi <= m_wi + 1;
      end
      if (m_bvalid && m_bready) m_bvalid <= 0;
      if (m_arvalid && m_arready) begin m_ar_act <= 1; m_ra <= m_araddr; m_ri <= 0; m_rn <= int'(m_arlen) + 1; end
      if (m_ar_act && !m_rvalid && top_bp_gate) begin
        m_rvalid <= 1;
        m_rdata <= top_mem[((m_ra - 64'h1c010000) >> 3) + m_ri];
        m_rlast <= (m_ri == m_rn - 1);
      end
      if (m_rvalid && m_rready) begin
        m_rvalid <= 0;
        if (m_rlast) m_ar_act <= 0; else m_ri <= m_ri + 1;
      end
    end
  end

  logic [31:0] mgr_seq = 5, mgr_grant = 0, evt_idx = 0, evt_mask = 0;
  logic src_run = 0, src_stop = 0, src_done = 0;
  logic [31:0] src_cnt = 0, src_seq = 99;
  logic cu_aw_seen = 0, cu_w_seen = 0;
  logic [31:0] cu_aw_lat = 0, cu_w_lat = 0;

  always @(posedge clk) begin
    if (!top_rst) begin
      cu_bvalid <= 0; cu_rvalid <= 0; cu_aw_seen <= 0; cu_w_seen <= 0;
      mgr_grant <= 0; evt_mask <= 0; src_run <= 0; src_stop <= 0; i2s_act <= 0;
    end else begin
      if (cu_awvalid && cu_awready) begin cu_aw_seen <= 1; cu_aw_lat <= cu_awaddr; end
      if (cu_wvalid && cu_wready) begin cu_w_seen <= 1; cu_w_lat <= cu_wdata; end
      if ((cu_aw_seen || (cu_awvalid && cu_awready)) && (cu_w_seen || (cu_wvalid && cu_wready))) begin
        logic [31:0] a, d;
        a = cu_aw_seen ? cu_aw_lat : cu_awaddr;
        d = cu_w_seen  ? cu_w_lat  : cu_wdata;
        cu_aw_seen <= 0; cu_w_seen <= 0; cu_bvalid <= 1;
        case (a)
          32'h1a107080: begin mgr_grant <= d; mgr_seq <= mgr_seq + 1; end
          32'h1a107084: mgr_grant <= 0;
          32'h1a107200: evt_idx <= d;
          32'h1a107208: if (d == 1) evt_mask[evt_idx - 12] <= 1; else evt_mask[evt_idx - 12] <= 0;
          32'h1a102250: begin src_run <= 1; src_stop <= 0; i2s_act <= 1; src_seq <= src_seq + 1; end
          32'h1a102248: begin src_stop <= 1; src_run <= 0; end
          default: ;
        endcase
      end
      if (cu_bvalid && cu_bready) cu_bvalid <= 0;
      if (cu_arvalid && cu_arready) begin
        cu_rvalid <= 1; cu_rdata <= 0;
        case (cu_araddr)
          32'h1a107090: cu_rdata <= mgr_seq;
          32'h1a107088: cu_rdata <= mgr_grant;
          32'h1a10708c, 32'h1a10720c, 32'h1a102260: cu_rdata <= 0;
          32'h1a107204: cu_rdata <= 32'h400 | (evt_mask[evt_idx - 12] ? 32'h200 : 32'h0);
          32'h1a102254: cu_rdata <= {31'b0, i2s_act};
          32'h1a102258: cu_rdata <= src_cnt;
          32'h1a10225c: cu_rdata <= src_seq;
          default: ;
        endcase
      end
      if (cu_rvalid && cu_rready) cu_rvalid <= 0;
      if (src_stop && src_done) i2s_act <= 0;
    end
  end

  task automatic axil_w(input logic [11:0] addr, input logic [31:0] val, input logic [1:0] exp_resp = 2'b00);
    @(negedge clk);
    s_awaddr = addr; s_awvalid = 1; s_wdata = val; s_wvalid = 1; s_wstrb = 4'hf;
    fork
      begin do @(posedge clk); while (!s_awready); @(negedge clk); s_awvalid = 0; end
      begin do @(posedge clk); while (!s_wready);  @(negedge clk); s_wvalid  = 0; end
    join
    s_bready = 1;
    do @(posedge clk); while (!s_bvalid);
    check(s_bresp === exp_resp, $sformatf("AXIL write addr=%h resp=%b exp=%b", addr, s_bresp, exp_resp));
    @(negedge clk); s_bready = 0;
  endtask

  task automatic axil_r(input logic [11:0] addr, output logic [31:0] val, input logic [1:0] exp_resp = 2'b00);
    @(negedge clk);
    s_araddr = addr; s_arvalid = 1;
    do @(posedge clk); while (!s_arready);
    @(negedge clk); s_arvalid = 0; s_rready = 1;
    do @(posedge clk); while (!s_rvalid);
    check(s_rresp === exp_resp, $sformatf("AXIL read addr=%h resp=%b exp=%b", addr, s_rresp, exp_resp));
    val = s_rdata;
    @(negedge clk); s_rready = 0;
  endtask

  string fixture;
  logic [31:0] wb0[512], wb1[512], wb2[512], wb3[512];
  logic [127:0] pb0[512], pb1[512], pb2[512], pb3[512];
  logic [7:0] lutb[3072];
  logic [15:0] pcm_samples[64000];
  logic [7:0] gold_logits[0:24000];

  task automatic portal_load_model(input bit incomplete);
    logic [31:0] w, rd;
    logic [127:0] p;
    axil_w(12'h800, 1);
    axil_w(CSR_MODEL_CONTROL, CSR_MODEL_BEGIN);
    axil_w(12'h808, MODEL_ID);
    axil_w(12'h80c, NUMERIC_PROFILE_W8A8_SYM_RNE);
    axil_w(12'h810, MODEL_PARAMETER_RECORDS);
    axil_w(12'h814, MODEL_LUT_BYTES);
    axil_w(12'h828, 15);
    for (int row = 0; row < (incomplete ? 8 : 512); row++) begin
      for (int bank = 0; bank < 4; bank++) begin
        case (bank)
          0: begin w = wb0[row]; p = pb0[row]; end
          1: begin w = wb1[row]; p = pb1[row]; end
          2: begin w = wb2[row]; p = pb2[row]; end
          3: begin w = wb3[row]; p = pb3[row]; end
        endcase
        axil_w(12'h820, row * 4 + bank);
        axil_w(12'h824, w);
        axil_w(12'h82c, 1);
        if (row * 4 + bank < MODEL_PARAMETER_RECORDS) begin
          axil_w(12'h830, row * 4 + bank);
          for (int j = 0; j < 4; j++) axil_w(12'h834 + j * 4, p[j*32+:32]);
          axil_w(12'h844, 1);
        end
      end
    end
    if (!incomplete) begin
      for (int i = 0; i < MODEL_LUT_BYTES; i++) begin
        axil_w(12'h848, i); axil_w(12'h84c, {24'b0, lutb[i]}); axil_w(12'h850, 1);
      end
      axil_w(12'h800, 2);
      for (int i = 0; i < 8; i++) axil_w(CSR_IMAGE_SHA_BASE + i * 4, MODEL_IMAGE_SHA256[i*32+:32]);
      axil_w(CSR_MODEL_CONTROL, CSR_MODEL_PUBLISH, 2'b00);
      axil_r(CSR_MODEL_STATUS, rd);
      check(rd[0] && rd[2], "model published ok");
    end else begin
      for (int i = 0; i < 8; i++) axil_w(CSR_IMAGE_SHA_BASE + i * 4, MODEL_IMAGE_SHA256[i*32+:32]);
      axil_w(CSR_MODEL_CONTROL, CSR_MODEL_PUBLISH, 2'b10); // Must reject incomplete load!
    end
  endtask

  task automatic setup_str1_desc(input logic [31:0] seq_v, input logic [31:0] gen_v, input logic [31:0] samp_lim);
    logic [1023:0] d = '0;
    d[DESC_W_MAGIC*32+:32]       = DESC_MAGIC;
    d[DESC_W_VERSION*32+:32]     = STR1_SESSION_ABI_VERSION;
    d[DESC_W_BYTES*32+:32]       = DESC_BYTES;
    d[DESC_W_MODEL*32+:32]       = MODEL_ID;
    d[DESC_W_PROGRAM*32+:32]     = PROGRAM_ID;
    d[DESC_W_GENERATION*32+:32]  = gen_v;
    d[DESC_W_SAMPLE_RATE*32+:32] = SAMPLE_RATE;
    d[DESC_W_RING_LO*32+:32]     = 32'h1c011000;
    d[DESC_W_RING_SLOTS*32+:32]  = 32'd16;
    d[DESC_W_CONTROL_LO*32+:32]  = 32'h1c010080;
    d[DESC_W_SAMPLE_LIMIT*32+:32]= samp_lim;
    for (int i = 0; i < 16; i++) top_mem[i] = d[i*64+:64];
    top_mem[16] = {seq_v, gen_v};
    top_mem[17] = 64'd0;
    top_mem[18] = 64'd0;
  endtask

  task automatic submit_cu_task(input logic [31:0] seq_v, input logic [31:0] gen_v, input logic [31:0] flags_v);
    @(negedge clk);
    cu_task_seq = seq_v; cu_task_id = seq_v + 100; cu_task_gen = gen_v;
    cu_task_flags = flags_v; cu_task_aud_vld = (flags_v == TASK_FLAG_STREAM);
    cu_task_desc_a = 64'h1c010000; cu_task_desc_b = DESC_BYTES;
    cu_task_rmask = I2S_RESOURCE_MASK;
    cu_task_in_b = 0; cu_task_out_c = 0;
    cu_task_vld = 1; cu_task_act = 1;
    do @(posedge clk); while (!cu_task_rdy);
    @(negedge clk); cu_task_vld = 0;
  endtask

  task automatic wait_cu_result(input logic [31:0] exp_err);
    wait(cu_res_valid);
    @(negedge clk);
    check(cu_res_err == exp_err, $sformatf("CU result error got=%h exp=%h", cu_res_err, exp_err));
    check(cu_idle, "CU idle when result offered");
    cu_res_ready = 1; @(negedge clk); cu_res_ready = 0; cu_task_act = 0;
  endtask

  // Independent Frame-by-Frame Scoreboard for u_top STR1 1.2 compact 16B ring records
  task automatic verify_top_ring_records(
    input logic [31:0] exp_seq,
    input logic [31:0] exp_gen,
    input int num_samples,
    input bit inject_1bit_corrupt
  );
    int expected_recs;
    logic [31:0] prod_val, status_val, err_val;
    logic [63:0] w0, w1;
    logic [31:0] meta_w;
    logic [7:0] got_byte, exp_byte;
    int slot_idx;

    expected_recs = (num_samples >= 16224) ? (((num_samples - 224) / 160) + 1 - 100) : 0;
    // Control block at 0x1c010080 -> top_mem[16..23]
    check(top_mem[16] === {exp_seq, exp_gen}, "u_top control generation/sequence match");
    prod_val   = top_mem[18][31:0];
    status_val = top_mem[18][63:32];
    err_val    = top_mem[21][63:32];
    check(status_val == STATUS_STOPPED, "u_top control terminal STATUS_STOPPED");
    check(err_val == ERR_NONE, "u_top control terminal ERR_NONE");
    check(int'(prod_val) == expected_recs,
          $sformatf("u_top producer count got=%0d exp=%0d", prod_val, expected_recs));
    check(expected_recs > 0, "u_top numerical scoreboard verified non-zero published frames");

    if (inject_1bit_corrupt) begin
      // Negative mutation self-test: flip 1 LSB of logit[0] in slot 0 and confirm scoreboard catches it!
      top_mem[512][0] = ~top_mem[512][0];
    end

    for (int n = 0; n < expected_recs; n++) begin
      slot_idx = n % 16;
      w0 = top_mem[512 + 2 * slot_idx];
      w1 = top_mem[512 + 2 * slot_idx + 1];
      meta_w = w1[63:32];
      check(meta_w[30:0] === 31'(100 + n),
            $sformatf("u_top record[%0d] window_end got=%0d exp=%0d", n, meta_w[30:0], 100 + n));
      check(meta_w[31] === (n < 116),
            $sformatf("u_top record[%0d] startup got=%0b exp=%0b", n, meta_w[31], (n < 116)));
      for (int b = 0; b < 12; b++) begin
        got_byte = (b < 8) ? w0[b*8+:8] : w1[(b-8)*8+:8];
        exp_byte = gold_logits[n * 12 + b];
        if (got_byte !== exp_byte) begin
          $fatal(1, "SB_LOGIT_MISMATCH rec=%0d class=%0d got=0x%02h exp=0x%02h", n, b, got_byte, exp_byte);
        end
        checks++;
        top_logits_bytes_verified++;
      end
      top_records_verified++;
    end
  endtask

  task automatic run_top_session(
    input logic [31:0] seq_v,
    input logic [31:0] gen_v,
    input int num_samples,
    input int fault_mode, // 0=normal, 1=macro_err, 2=i2s_fault, 3=live_flush
    input logic [31:0] exp_err,
    input bit enable_axi_bp = 1'b0
  );
    logic [31:0] cons_idx = 0;
    src_cnt = 0;
    src_done = 0;
    top_axi_bp_en = enable_axi_bp;
    setup_str1_desc(seq_v, gen_v, (fault_mode == 0) ? num_samples : 0);
    submit_cu_task(seq_v, gen_v, TASK_FLAG_STREAM);
    fork
      begin
        wait(src_run);
        src_done = 0; src_cnt = 0;
        for (int n = 0; n < num_samples * 2; n++) begin
          if (src_stop || top_flush) break;
          @(negedge i2s_clk);
          i2s_seq = src_seq; i2s_chan = n[0];
          i2s_data = n[0] ? 32'hdeadbeef : {16'd0, pcm_samples[n >> 1]};
          i2s_vld = 1;
          do @(posedge i2s_clk); while (!i2s_rdy && !src_stop && !top_flush);
          if (i2s_vld && i2s_rdy) src_cnt++;
          @(negedge i2s_clk); i2s_vld = 0;
        end
        repeat(4) @(negedge i2s_clk);
        src_done = 1;
      end
      begin
        // Active consumer tracker for long numerical sessions (>16 slots) so ring never overflows
        if (fault_mode == 0 && num_samples >= 16224) begin
          while (!cu_res_valid) begin
            @(posedge clk);
            if (top_mem[18][31:0] > cons_idx) begin
              // Verify slot in real time before advancing consumer so wrap-around slots are never lost!
              int r_idx;
              int slot_i;
              logic [63:0] rw0, rw1;
              logic [31:0] rmeta;
              logic [7:0] gb, eb;
              while (cons_idx < top_mem[18][31:0]) begin
                r_idx = int'(cons_idx);
                slot_i = r_idx % 16;
                rw0 = top_mem[512 + 2 * slot_i];
                rw1 = top_mem[512 + 2 * slot_i + 1];
                rmeta = rw1[63:32];
                check(rmeta[30:0] === 31'(100 + r_idx), "live SB window_end");
                check(rmeta[31] === (r_idx < 116), "live SB startup");
                if (neg_sb_mode == 1 && r_idx == 0) rw0[0] = ~rw0[0];
                for (int b = 0; b < 12; b++) begin
                  gb = (b < 8) ? rw0[b*8+:8] : rw1[(b-8)*8+:8];
                  eb = gold_logits[r_idx * 12 + b];
                  if (gb !== eb) begin
                    $fatal(1, "SB_LOGIT_MISMATCH rec=%0d class=%0d got=0x%02h exp=0x%02h", r_idx, b, gb, eb);
                  end
                  checks++;
                  top_logits_bytes_verified++;
                end
                top_records_verified++;
                cons_idx = cons_idx + 1;
                top_mem[17][31:0] = cons_idx;
              end
            end
          end
        end
      end
      begin
        if (fault_mode == 1) begin
          // B01-A exact reproducer: 1-cycle macro_err_valid_i on the exact cycle of ST_COMPUTE_READY!
          @(negedge clk); arm_b01_comp_err <= 1;
          wait(!arm_b01_comp_err);
        end else if (fault_mode == 4) begin
          // B01-B exact reproducer: 1-cycle macro_err_valid_i on the exact cycle of ST_PROG_PULSE!
          @(negedge clk); arm_b01_prog_err <= 1;
          wait(!arm_b01_prog_err);
        end else if (fault_mode == 2) begin
          wait(src_run && src_cnt >= 80);
          @(negedge clk); i2s_flt = 1;
          repeat(3) @(posedge clk);
          @(negedge clk); i2s_flt = 0;
        end else if (fault_mode == 3) begin
          wait(src_run && src_cnt >= 80);
          @(negedge clk); top_flush = 1;
          wait(cu_res_valid);
          @(negedge clk); top_flush = 0;
        end
      end
      begin
        wait_cu_result(exp_err);
      end
    join
    if (fault_mode == 0 && num_samples >= 16224) begin
      // Drain any final record published right before cu_res_valid
      while (cons_idx < top_mem[18][31:0]) begin
        int r_idx = int'(cons_idx);
        int slot_i = r_idx % 16;
        logic [63:0] rw0 = top_mem[512 + 2 * slot_i];
        logic [63:0] rw1 = top_mem[512 + 2 * slot_i + 1];
        logic [31:0] rmeta = rw1[63:32];
        check(rmeta[30:0] === 31'(100 + r_idx), "tail SB window_end");
        check(rmeta[31] === (r_idx < 116), "tail SB startup");
        if (neg_sb_mode == 1 && r_idx == 0) rw0[0] = ~rw0[0];
        for (int b = 0; b < 12; b++) begin
          logic [7:0] gb = (b < 8) ? rw0[b*8+:8] : rw1[(b-8)*8+:8];
          logic [7:0] eb = gold_logits[r_idx * 12 + b];
          if (gb !== eb) $fatal(1, "SB_LOGIT_MISMATCH rec=%0d class=%0d got=0x%02h exp=0x%02h", r_idx, b, gb, eb);
          checks++;
          top_logits_bytes_verified++;
        end
        top_records_verified++;
        cons_idx = cons_idx + 1;
        top_mem[17][31:0] = cons_idx;
      end
      check(int'(top_mem[18][31:0]) == (((num_samples - 224) / 160) + 1 - 100),
            "long session exact published record count");
      check(top_mem[16] === {seq_v, gen_v}, "long session control identity");
      check(top_mem[18][63:32] === STATUS_STOPPED, "long session STATUS_STOPPED");
    end
    top_axi_bp_en = 1'b0;
  endtask

  // =========================================================================
  // Master Test Sequence
  // =========================================================================
  initial begin
    string p;
    if (!$value$plusargs("FIXTURE=%s", fixture))
      fixture = "build/kws_v3/stream_r1";
    if ($value$plusargs("SVA_NEG_TEST=%d", neg_sva_mode)) begin end
    if ($value$plusargs("SB_NEG_TEST=%d", neg_sb_mode)) begin end
    if ($value$plusargs("SEED=%d", seed_val)) begin end
    if ($value$plusargs("TOP_LONG_SAMPLES=%d", top_long_samples)) begin end

    p = $sformatf("%s/model/weight_bank0.mem", fixture); $readmemh(p, wb0);
    p = $sformatf("%s/model/weight_bank1.mem", fixture); $readmemh(p, wb1);
    p = $sformatf("%s/model/weight_bank2.mem", fixture); $readmemh(p, wb2);
    p = $sformatf("%s/model/weight_bank3.mem", fixture); $readmemh(p, wb3);
    p = $sformatf("%s/model/param_bank0.mem", fixture);  $readmemh(p, pb0);
    p = $sformatf("%s/model/param_bank1.mem", fixture);  $readmemh(p, pb1);
    p = $sformatf("%s/model/param_bank2.mem", fixture);  $readmemh(p, pb2);
    p = $sformatf("%s/model/param_bank3.mem", fixture);  $readmemh(p, pb3);
    p = $sformatf("%s/model/lut.mem", fixture);          $readmemh(p, lutb);
    p = $sformatf("%s/pcm_fixture/pcm.mem", fixture);    $readmemh(p, pcm_samples);
    p = $sformatf("%s/pcm_fixture/logits.mem", fixture); $readmemh(p, gold_logits);

    repeat(5) @(negedge clk);
    w_rst = 1; qg_rst = 1; top_rst = 1;

    // Optional negative SVA self-test: prove bound SVA catches illegal pulse!
    if (neg_sva_mode == 1) begin
      @(negedge clk);
      force u_w_dut.result_pressure_o = 1'b1;
      repeat(3) @(posedge clk);
      $fatal(1, "SVA_NEG_MISSED");
    end

    // 1. Execute full 11 x 2 = 22 Writer Fault x Backpressure Cross Matrix
    for (int f = 0; f <= int'(WF_BAD_PACKET); f++) begin
      run_writer_fault_case(writer_fault_e'(f), BP_NONE);
      run_writer_fault_case(writer_fault_e'(f), BP_STALLED);
    end

    $display("STEP 1B: protocol corner cases start t=%0t", $time);
    // Execute AXI transfer protocol corner cases: wrong BID, wrong RID, early RLAST, missing RLAST drain
    @(negedge clk);
    w_stall_en = 1; active_wfault = WF_NONE;
    w_mem[wmi(W_CTRL)] = {w_seq, w_gen}; w_mem[wmi(W_CTRL)+1] = 0;
    inject_wrong_rid = 1;
    w_bvld = 1; do @(posedge clk); while (!w_bready); @(negedge clk); w_bvld = 0;
    wait(w_done); @(negedge clk); check(w_err == ERR_AXI, "wrong RID flagged ERR_AXI");
    w_dready = 1; @(negedge clk); w_dready = 0; inject_wrong_rid = 0; w_seq++;
    $display("STEP 1B.1: wrong RID done");

    inject_early_rlast = 1;
    w_mem[wmi(W_CTRL)] = {w_seq, w_gen};
    w_bvld = 1; do @(posedge clk); while (!w_bready); @(negedge clk); w_bvld = 0;
    wait(w_done); @(negedge clk); check(w_err == ERR_AXI, "early RLAST flagged ERR_AXI");
    w_dready = 1; @(negedge clk); w_dready = 0; inject_early_rlast = 0; w_seq++;
    $display("STEP 1B.2: early RLAST done");

    inject_missing_rlast = 1;
    w_mem[wmi(W_CTRL)] = {w_seq, w_gen};
    w_bvld = 1; do @(posedge clk); while (!w_bready); @(negedge clk); w_bvld = 0;
    wait(w_done); @(negedge clk); check(w_err == ERR_AXI && x_idle, "missing RLAST drained via READ_DRAIN and flagged ERR_AXI");
    w_dready = 1; @(negedge clk); w_dready = 0; inject_missing_rlast = 0; w_seq++;
    $display("STEP 1B.3: missing RLAST done");

    inject_wrong_bid = 1;
    w_mem[wmi(W_CTRL)] = {w_seq, w_gen};
    w_bvld = 1; do @(posedge clk); while (!w_bready); @(negedge clk); w_bvld = 0;
    wait(w_done); @(negedge clk); check(w_err == ERR_AXI, "wrong BID flagged ERR_AXI");
    w_dready = 1; @(negedge clk); w_dready = 0; inject_wrong_bid = 0; w_seq++;
    $display("STEP 2: cancel phase cross start");

    // 2. Execute 4 x 2 = 8 Writer Phase x Cancel/Finish Cross Matrix
    for (int ph = 0; ph <= int'(WPH_PUB_INFLIGHT); ph++) begin
      run_cancel_phase_case(writer_phase_e'(ph), TERM_FINISH);
      run_cancel_phase_case(writer_phase_e'(ph), TERM_ABORT);
      $display("STEP 2.%0d: cancel phase done", ph);
    end

    $display("STEP 3: qgate chatter start");
    // 3. Execute 4 x 3 x 2 = 24 Quiet Gate State x Activity x Backpressure Chatter Cross Matrix
    run_qgate_chatter_matrix();
    $display("STEP 4: wrapper lifecycle start");

    // 4. Execute Full Wrapper Multi-Model Reload, Finite SLVERR, PER Wake & Hardware Fault Matrix
    begin
      logic [31:0] rd;
      // Finite aperture & legacy start must return SLVERR in V3
      axil_w(12'h004, 32'd1, 2'b10);
      axil_w(12'h100, 32'hdeadbeef, 2'b10);
      axil_r(12'h100, rd, 2'b10);
      cov_wrap.sample(WRAP_FINITE_SLVERR);

      // Load Model Gen 1 & run short STR1 session (320 samples -> 1st FE frame + NPU inference)
      portal_load_model(1'b0);
      check(cu_model_gen == 32'd1, "generation == 1");
      run_top_session(32'd21, 32'd1, 320, 0, ERR_NONE);
      check(per_wakes_seen > 0, "CU WAIT_PER woke gated PER domain");
      cov_wrap.sample(WRAP_GEN1_OK);

      // Corrupt/incomplete model reload must be rejected with SLVERR and invalidate published
      portal_load_model(1'b1);
      check(!cu_be_audio_ready, "corrupt reload invalidated audio_ready");
      cov_wrap.sample(WRAP_BAD_PUBLISH_REJECT);

      // Full reload -> Generation 2!
      portal_load_model(1'b0);
      check(cu_model_gen == 32'd2 && cu_be_audio_ready, "generation rolled to 2");
      // Stale Gen 1 task must fail immediately with ERR_IDENTITY without claiming I2S
      setup_str1_desc(32'd22, 32'd1, 320);
      submit_cu_task(32'd22, 32'd1, TASK_FLAG_STREAM);
      wait_cu_result(ERR_IDENTITY);
      check(mgr_grant == 0, "stale generation did not claim I2S");
      cov_wrap.sample(WRAP_STALE_GEN_REJECT);

      // B-01a & B-01b: Inject exact same-cycle 1-pulse CIM Macro compute & program faults!
      run_top_session(32'd23, 32'd2, 600, 1, ERR_CORE);
      check(mgr_grant == 0 && !i2s_act, "B-01a same-cycle compute macro_err drained & released I2S");
      run_top_session(32'd24, 32'd2, 600, 4, ERR_CORE);
      check(mgr_grant == 0 && !i2s_act, "B-01b same-cycle program macro_err drained & released I2S");
      cov_wrap.sample(WRAP_MACRO_ERR_RECOVER);

      // Inject I2S fault mid-stream -> clean ERR_PCM & resource release!
      run_top_session(32'd25, 32'd2, 600, 2, ERR_PCM);
      check(mgr_grant == 0 && !i2s_act, "I2S fault released I2S cleanly");
      cov_wrap.sample(WRAP_I2S_FAULT_RECOVER);

      // B-02a: Inject live flush_i mid-stream -> cooperative ERR_ABORTED, resource release,
      // AND published model + generation=2 MUST SURVIVE INTACT (D08 contract)!
      run_top_session(32'd26, 32'd2, 600, 3, ERR_ABORTED);
      check(mgr_grant == 0 && !i2s_act, "live flush_i aborted cooperatively and released I2S");
      axil_r(CSR_MODEL_STATUS, rd);
      check(rd[0] && rd[2] && cu_be_audio_ready && cu_model_gen == 32'd2,
            "B-02a fixed: published model & generation=2 survive live flush_i without reload");
      cov_wrap.sample(WRAP_LIVE_FLUSH_RECOVER);

      // Immediately run Generation 2 normal session WITHOUT reloading 44KB model SRAM;
      // when top_long_samples >= 16224, verifies frame-by-frame A8 logits + window_end + startup
      // against independent golden under seeded AXI backpressure!
      run_top_session(32'd27, 32'd2, top_long_samples, 0, ERR_NONE, 1'b1);
      if (top_long_samples >= 16224) begin
        check(top_records_verified > 0 && top_logits_bytes_verified == top_records_verified * 12,
              "M-A2 Gap 1: u_top frame-by-frame golden A8 logits scoreboard verified");
      end
      cov_wrap.sample(WRAP_GEN2_RELOAD_OK);

      // B-02b: Idle flush_i during incomplete CSR_MODEL_BEGIN must clear loading_q and reject publish!
      axil_w(CSR_MODEL_CONTROL, CSR_MODEL_BEGIN, 2'b00);
      axil_r(CSR_MODEL_STATUS, rd);
      check(rd[1] == 1'b1 && rd[0] == 1'b0, "CSR_MODEL_BEGIN entered loading_q=1, published=0");
      @(negedge clk); top_flush = 1; @(posedge clk); @(negedge clk); top_flush = 0;
      axil_r(CSR_MODEL_STATUS, rd);
      check(rd[1] == 1'b0 && rd[0] == 1'b0, "B-02b: idle safe_flush cleared incomplete loading_q");
      axil_w(CSR_MODEL_CONTROL, CSR_MODEL_PUBLISH, 2'b10);
    end

    $display("CRV_CROSS_SUMMARY writer_cross=%0.2f%% cancel_cross=%0.2f%% qgate_cross=%0.2f%% wrapper_ops=%0.2f%%",
             cov_writer.get_inst_coverage(), cov_cancel.get_inst_coverage(),
             cov_qgate.get_inst_coverage(), cov_wrap.get_inst_coverage());
    check(cov_writer.get_inst_coverage() == 100.0, "writer cross 100%");
    check(cov_cancel.get_inst_coverage() == 100.0, "cancel cross 100%");
    check(cov_qgate.get_inst_coverage()  == 100.0, "qgate cross 100%");
    check(cov_wrap.get_inst_coverage()   == 100.0, "wrapper ops 100%");
    $display("STR1_CRV_CROSS_PASS seed=%0d checks=%0d per_wakes=%0d top_records=%0d top_logits_bytes=%0d",
             seed_val, checks, per_wakes_seen, top_records_verified, top_logits_bytes_verified);
    $finish;
  end

  initial begin
    #400000000;
    $fatal(1, "CRV_CROSS_WATCHDOG top_state=%0d sess_state=%0d res_step=%0d",
           u_top.task_state_q, u_top.u_session.state_q, u_top.u_session.u_resource.step_q);
  end
endmodule
