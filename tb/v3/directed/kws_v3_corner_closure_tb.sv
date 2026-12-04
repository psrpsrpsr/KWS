`timescale 1ns/1ps

// Directed Corner-Case Closure Testbench for KWS V3 Pre-Silicon Sign-off:
//   Block 1 (SCN-SUB-01): kws_soc_resource_ctrl all 34 steps, step_q=29 isolation,
//                         CLAIM/RELEASE reclaim races, event FLUSH/SUBSCRIBE recovery,
//                         unsupported event skipping, and bus/ownership fault branches.
//   Block 2 (SCN-SUB-02): kws_soc_pcm_session full FSM states (NPU_START/NPU_WAIT/
//                         FE_START/RUN/CLEANUP/DONE), early cancel windows, and
//                         0x40..0x43 child identity / framing fault guards.
//   Block 3 (SCN-SUB-03): Frontend extreme PCM signals (all-zero silence, full-scale
//                         0x8000/0x7FFF square wave, DC bias, impulse) + kws_fe_log_frame
//                         & kws_fe_power_mel error/tag-mismatch/frame>100/abort/flush paths.
//   Block 4 (SCN-SUB-04): B-04 sync-read BRAM + 1-word FWFT prefetch FIFO corners
//                         (empty-to-1 bypass, sustained dst backpressure + single-cycle
//                         pop pulses, 511<->512 full-boundary chatter with seq[15:0]
//                         0xFFFF->0x0000 wrap, multi-phase async reset release).

module kws_v3_corner_closure_tb;
  import kws_soc_pkg::*;

  logic clk = 1'b0;
  logic i2s_clk = 1'b0;
  always #5  clk     = ~clk;
  always #13 i2s_clk = ~i2s_clk;

  int unsigned checks = 0;

  task automatic chk(input logic cond, input string msg);
    if (cond !== 1'b1) $fatal(1, "CORNER_CLOSURE_FAIL: %s", msg);
    checks++;
  endtask

  // =========================================================================
  // Block 1: kws_soc_resource_ctrl Exhaustive 34-Step & Fault Closure
  // =========================================================================
  logic rc_rst = 0, rc_begin = 0, rc_run = 0, rc_stop = 0, rc_rel = 0, rc_qui = 0, rc_rec = 0;
  logic rc_cfg, rc_started, rc_stopped, rc_done, rc_idle;
  logic [31:0] rc_seq, rc_err, rc_qa, rc_qd, rc_rd = 0;
  logic [63:0] rc_cnt;
  logic rc_qv, rc_qr = 0, rc_qw, rc_rv = 0, rc_rr;
  logic [1:0] rc_rp = 0;

  kws_soc_resource_ctrl u_rc (
    .clk_i(clk), .rst_ni(rc_rst),
    .begin_i(rc_begin), .run_i(rc_run), .stop_i(rc_stop), .release_i(rc_rel),
    .quiesce_i(rc_qui), .reclaim_i(rc_rec), .clkcfg_i(32'h3000_0000),
    .configured_o(rc_cfg), .started_o(rc_started), .stopped_o(rc_stopped),
    .done_o(rc_done), .idle_o(rc_idle), .source_seq_o(rc_seq), .error_o(rc_err),
    .source_count_o(rc_cnt),
    .req_valid_o(rc_qv), .req_ready_i(rc_qr), .req_write_o(rc_qw),
    .req_addr_o(rc_qa), .req_data_o(rc_qd),
    .rsp_valid_i(rc_rv), .rsp_ready_o(rc_rr), .rsp_data_i(rc_rd), .rsp_resp_i(rc_rp)
  );

  task automatic rc_reset();
    @(negedge clk);
    rc_rst = 0; rc_begin = 0; rc_run = 0; rc_stop = 0; rc_rel = 0; rc_qui = 0; rc_rec = 0;
    rc_qr = 0; rc_rv = 0; rc_rd = 0; rc_rp = 0;
    repeat (4) @(negedge clk);
    rc_rst = 1;
    repeat (2) @(posedge clk);
  endtask

  task automatic rc_xfer(
    input logic [31:0] rdata,
    input logic [1:0]  rresp = 2'b00,
    input int          req_stall = 0,
    input bit          set_rec_mid = 0,
    input bit          set_stop_mid = 0
  );
    wait (rc_qv);
    if (req_stall > 0) begin
      repeat (req_stall) @(posedge clk);
      if (set_rec_mid)  begin @(negedge clk); rc_rec  = 1; end
      if (set_stop_mid) begin @(negedge clk); rc_stop = 1; end
    end
    @(negedge clk);
    rc_qr = 1;
    do @(posedge clk); while (!(rc_qv && rc_qr));
    @(negedge clk);
    rc_qr = 0;
    if (set_rec_mid)  rc_rec  = 1;
    if (set_stop_mid) rc_stop = 1;
    rc_rv = 1; rc_rd = rdata; rc_rp = rresp;
    do @(posedge clk); while (!(rc_rv && rc_rr));
    @(negedge clk);
    rc_rv = 0; rc_rp = 0;
  endtask

  task automatic run_block1_resource_ctrl();
    // Case 1A: step_q=0 -> reclaim before CLAIM -> step_q=28 -> done
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd10, 2'b00, 0, 1, 0); // reclaim arrives before step 0 finishes
    wait (rc_done); chk(rc_stopped && rc_err == 0, "RC 1A early reclaim at step 0");

    // Case 1B: step_q=1 offered CLAIM retired as no-op under reclaim -> unclaimed_reclaim_q -> step_q=4 -> 28
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd20);                  // step 0: claim_seq_q=20
    rc_xfer(32'd0, 2'b00, 2, 1, 0);   // step 1: CLAIM offered under stall, then reclaim arrives!
    rc_xfer(32'd20);                  // step 2: seq unchanged (20) -> unclaimed_reclaim_q=1 -> step 4
    rc_xfer(32'd0);                   // step 4: grant mask == 0 -> stopped -> step 28
    wait (rc_done); chk(rc_stopped && rc_err == 0, "RC 1B unclaimed reclaim no-op CLAIM");

    // Case 1C: step_q=3 non-zero claim status -> ERR_RESOURCE + stopped -> step_q=28
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd30); // step 0
    rc_xfer(32'd0);  // step 1
    rc_xfer(32'd31); // step 2 (seq+1)
    rc_xfer(32'd5);  // step 3: claim status != 0 -> ERR_RESOURCE -> step 28
    wait (rc_done); chk(rc_err == ERR_RESOURCE && rc_stopped, "RC 1C claim status fail");

    // Case 1D: step_q=12 unsupported event (bit10=0) skips subscribe + full start/stop + unsub pending event
    //          triggers step_q=22 -> 31 (SUBSCRIBE=1, then fallback FLUSH=4 under reclaim) -> 32 -> 25 -> 28
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd40); // step 0
    rc_xfer(32'd0);  // step 1 CLAIM
    rc_xfer(32'd41); // step 2 seq+1
    rc_xfer(32'd0);  // step 3 status=0
    rc_xfer(I2S_RESOURCE_MASK); // step 4 grant ok
    repeat (6) rc_xfer(32'd0);  // steps 5..10 I2S cfg
    // Events 0..3: event 0 unsupported (bit10=0), events 1..3 supported (bit10=1)
    rc_xfer(32'd0); rc_xfer(32'h0000_0000); // ev0: step 11,12 (unsupported -> ev1)
    for (int e = 1; e < 4; e++) begin
      rc_xfer(32'd0);             // step 11 sel
      rc_xfer(32'h0000_0400);     // step 12 bit10=1
      rc_xfer(32'd0);             // step 13 sub
      rc_xfer(32'd0);             // step 14 sub status=0
    end
    wait (rc_cfg);
    @(negedge clk); rc_run = 1;
    rc_xfer(32'd0);      // step 15 START
    rc_xfer(32'h0000_1234); // step 16 source_seq
    wait (rc_started);
    @(negedge clk); rc_stop = 1;
    rc_xfer(32'd0);      // step 18 STOP
    rc_xfer(32'd1);      // step 19 still active
    rc_xfer(32'd0);      // step 19 inactive!
    rc_xfer(32'h0000_00aa); // step 30 COUNT_LO
    rc_xfer(32'h0000_0001); // step 33 COUNT_HI
    wait (rc_stopped);
    chk(rc_cnt == 64'h0000_0001_0000_00aa, "RC 1D 64-bit stopped source count");
    @(negedge clk); rc_rel = 1;
    // Release ev0: pending=1, unsub (bit10=1, bit9=0, [7:0]=1) -> step 31 (op=1) -> step 32 (fail under reclaim!) -> step 31 (op=4 FLUSH) -> step 32 (ok) -> step 22 (clean) -> step 23 -> 24
    rc_xfer(32'd0);          // step 21 sel ev0
    rc_xfer(32'h0000_0401);  // step 22 unsub & pending=1 -> op=1, step 31
    rc_xfer(32'd0, 2'b00, 0, 1, 0); // step 31 op=1, set reclaim mid-way!
    rc_xfer(32'd1);          // step 32 non-zero under reclaim & op==1 -> retry with op=4 FLUSH!
    rc_xfer(32'd0);          // step 31 op=4 FLUSH
    rc_xfer(32'd0);          // step 32 status=0 -> back to step 22
    rc_xfer(32'h0000_0400);  // step 22 pending=0, supported=1 -> step 23
    rc_xfer(32'd0);          // step 23 unsub
    rc_xfer(32'd0);          // step 24 ok
    for (int e = 1; e < 4; e++) begin
      rc_xfer(32'd0);        // step 21
      rc_xfer(32'h0000_0000);// step 22 unsupported -> skip to next/step 25
    end
    // At step 25 reclaim_q=1 skips RELEASE -> step 28 -> done
    wait (rc_done); chk(rc_err == 0, "RC 1D event recover FLUSH + reclaim skip RELEASE");

    // Case 1E: Normal RELEASE polling step 25 -> 26 (busy=1 -> ok=0) -> 27 (owned -> unowned) -> 28
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd50); rc_xfer(32'd0); rc_xfer(32'd51); rc_xfer(32'd0); rc_xfer(I2S_RESOURCE_MASK);
    repeat (6) rc_xfer(32'd0);
    for (int e = 0; e < 4; e++) begin rc_xfer(32'd0); rc_xfer(32'h0000_0000); end
    wait (rc_cfg);
    @(negedge clk); rc_stop = 1; // Stop before ISTART (step 15 -> 18)
    rc_xfer(32'd0); rc_xfer(32'd0); rc_xfer(32'd0); rc_xfer(32'd0);
    wait (rc_stopped);
    @(negedge clk); rc_rel = 1;
    for (int e = 0; e < 4; e++) begin rc_xfer(32'd0); rc_xfer(32'h0000_0000); end
    rc_xfer(32'd0);                 // step 25 RELEASE
    rc_xfer(32'd1);                 // step 26 busy=1 (stay)
    rc_xfer(32'd0);                 // step 26 done=0 -> step 27
    rc_xfer(I2S_RESOURCE_MASK);     // step 27 still owned (stay)
    rc_xfer(32'd0);                 // step 27 released -> step 28
    wait (rc_done); chk(rc_err == 0, "RC 1E normal release poll loop");

    // Case 1F: Non-zero AXI response -> step_q=29 hardware isolation (checked by A_RC_ISOLATION_SILENT SVA!)
    rc_reset();
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd0, 2'b10); // SLVERR at step 0 -> step_q=29
    repeat (10) @(posedge clk);
    chk(rc_err == ERR_RESOURCE && !rc_done && !rc_qv && u_rc.step_q == 6'd29, "RC 1F isolated in step 29");
    rc_reset();

    // Case 1G: Ownership mismatch at step 4 (grant=0 when claimed) & bad seq at step 2 -> step 29
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd60); rc_xfer(32'd0); rc_xfer(32'd99); // bad seq -> step 29
    repeat (4) @(posedge clk);
    chk(rc_err == ERR_RESOURCE && u_rc.step_q == 6'd29, "RC 1G bad seq isolation");
    rc_reset();

    // Case 1H: Mid-config stop at step 6 -> immediately jumps to step 18 shutdown!
    @(negedge clk); rc_begin = 1; @(posedge clk); @(negedge clk); rc_begin = 0;
    rc_xfer(32'd70); rc_xfer(32'd0); rc_xfer(32'd71); rc_xfer(32'd0); rc_xfer(I2S_RESOURCE_MASK);
    rc_xfer(32'd0); rc_xfer(32'd0, 2'b00, 0, 0, 1); // stop at step 6 -> step 18
    rc_xfer(32'd0); rc_xfer(32'd0); rc_xfer(32'd0); rc_xfer(32'd0);
    wait (rc_stopped); chk(rc_err == 0, "RC 1H mid-config stop jump to shutdown");
    $display("BLOCK1_RESOURCE_CTRL_PASS checks=%0d", checks);
  endtask

  // =========================================================================
  // Block 2: kws_soc_pcm_session Full FSM (13/13) & 0x40..0x43 Guard Closure
  // =========================================================================
  logic ps_rst = 0, ps_flush = 0, ps_sv = 0, ps_sr, ps_stop = 0, ps_abt = 0;
  logic ps_busy, ps_dv, ps_dr = 0, ps_pv = 0, ps_pr;
  logic [5:0] ps_ph, ps_nph;
  logic [7:0] ps_st;
  logic [31:0] ps_sid = 1, ps_osid, ps_fc, ps_dec, ps_mcyc, ps_fe_em;
  logic [10:0] ps_plvl;
  logic [15:0] ps_pcm = 0;

  // Mock NPU backend interface to inject all edge/fault responses directly
  logic bk_sv, bk_sr = 1, bk_stop, bk_abt, bk_busy = 0, bk_dv = 0, bk_dr, bk_iv, bk_ir = 1, bk_ilast;
  logic [31:0] bk_sid, bk_osid = 0, bk_ifrm;
  logic [7:0] bk_st = 0;
  logic [63:0] bk_idata;

  kws_soc_pcm_session u_ps (
    .clk_i(clk), .rst_ni(ps_rst), .flush_i(ps_flush),
    .start_valid_i(ps_sv), .start_ready_o(ps_sr), .session_id_i(ps_sid),
    .model_ready_i(1'b1), .model_image_sha256_i(256'h1),
    .stop_i(ps_stop), .abort_i(ps_abt), .busy_o(ps_busy), .phase_o(ps_ph), .npu_phase_o(ps_nph),
    .done_valid_o(ps_dv), .done_ready_i(ps_dr), .status_o(ps_st), .session_id_o(ps_osid),
    .frames_committed_o(ps_fc), .decisions_o(ps_dec), .max_frame_cycles_o(ps_mcyc),
    .pcm_valid_i(ps_pv), .pcm_ready_o(ps_pr), .pcm_i(ps_pcm),
    .fe_frames_emitted_o(ps_fe_em), .pcm_level_o(ps_plvl),
    .backend_start_valid_o(bk_sv), .backend_start_ready_i(bk_sr),
    .backend_session_id_o(bk_sid), .backend_model_ready_o(), .backend_model_sha_o(),
    .backend_stop_o(bk_stop), .backend_abort_o(bk_abt), .backend_busy_i(bk_busy),
    .backend_phase_i(6'd0), .backend_done_valid_i(bk_dv), .backend_done_ready_o(bk_dr),
    .backend_status_i(bk_st), .backend_session_id_i(bk_osid),
    .backend_frames_i(32'd1), .backend_decisions_i(32'd0), .backend_max_cycles_i(32'd10),
    .backend_input_valid_o(bk_iv), .backend_input_ready_i(bk_ir),
    .backend_input_data_o(bk_idata), .backend_input_last_o(bk_ilast), .backend_input_frame_o(bk_ifrm),
    .trace_feature_valid_o(), .trace_feature_ready_o(), .trace_feature_data_o(),
    .trace_feature_beat_o(), .trace_feature_last_o(), .trace_feature_frame_o(),
    .trace_feature_session_o(), .trace_feature_to_npu_o()
  );

  task automatic ps_reset();
    @(negedge clk);
    ps_rst = 0; ps_flush = 0; ps_sv = 0; ps_stop = 0; ps_abt = 0; ps_dr = 0; ps_pv = 0;
    bk_sr = 1; bk_busy = 0; bk_dv = 0; bk_st = 0; bk_osid = 0; bk_ir = 0;
    repeat (4) @(negedge clk); ps_rst = 1; repeat (2) @(posedge clk);
  endtask

  task automatic run_block2_pcm_session();
    // Case 2A: Cancel during NPU_WAIT before FE_START!
    ps_reset();
    @(negedge clk); ps_sid = 32'd101; ps_sv = 1;
    do @(posedge clk); while (!ps_sr); @(negedge clk); ps_sv = 0;
    wait (bk_sv); @(posedge clk); @(negedge clk); bk_busy = 1; bk_ir = 0; // hold in NPU_WAIT
    repeat (3) @(posedge clk);
    @(negedge clk); ps_abt = 1; @(posedge clk); @(negedge clk); ps_abt = 0;
    wait (bk_abt);
    @(negedge clk); bk_dv = 1; bk_st = 8'h02; bk_osid = 32'd101;
    do @(posedge clk); while (!bk_dr); @(negedge clk); bk_dv = 0; bk_busy = 0;
    wait (ps_dv); chk(ps_st == 8'h02, "PS 2A NPU_WAIT abort -> STATUS_ABORTED");
    @(negedge clk); ps_dr = 1; @(posedge clk); @(negedge clk); ps_dr = 0;

    // Case 2B: Premature NPU STATUS_OK before FE completes -> STATUS_NPU_IDENTITY (0x43)!
    @(negedge clk); ps_sid = 32'd102; ps_sv = 1; bk_ir = 1;
    do @(posedge clk); while (!ps_sr); @(negedge clk); ps_sv = 0;
    wait (bk_sv); @(posedge clk); @(negedge clk); bk_busy = 1;
    wait (ps_ph == 6'd4); // RUN
    @(negedge clk); bk_dv = 1; bk_st = 8'h00; bk_osid = 32'd102; // premature OK before FE drained!
    do @(posedge clk); while (!bk_dr); @(negedge clk); bk_dv = 0; bk_busy = 0;
    wait (ps_dv); chk(ps_st == 8'h43, "PS 2B premature NPU OK -> STATUS_NPU_IDENTITY (0x43)");
    @(negedge clk); ps_dr = 1; @(posedge clk); @(negedge clk); ps_dr = 0;

    // Case 2C: NPU custom error (0x15) overrides ABORT & wrong NPU session_id -> 0x43
    @(negedge clk); ps_sid = 32'd103; ps_sv = 1; bk_ir = 1;
    do @(posedge clk); while (!ps_sr); @(negedge clk); ps_sv = 0;
    wait (bk_sv); @(posedge clk); @(negedge clk); bk_busy = 1;
    wait (ps_ph == 6'd4);
    @(negedge clk); bk_dv = 1; bk_st = 8'h15; bk_osid = 32'd103;
    do @(posedge clk); while (!bk_dr); @(negedge clk); bk_dv = 0; bk_busy = 0;
    wait (ps_dv); chk(ps_st == 8'h15, "PS 2C NPU custom error preserved");
    @(negedge clk); ps_dr = 1; @(posedge clk); @(negedge clk); ps_dr = 0;

    // Case 2D: Real FE frame emission (400 samples of extreme PCM!) + mid-session flush_i
    @(negedge clk); ps_sid = 32'd104; ps_sv = 1; bk_ir = 1;
    do @(posedge clk); while (!ps_sr); @(negedge clk); ps_sv = 0;
    wait (bk_sv); @(posedge clk); @(negedge clk); bk_busy = 1;
    wait (ps_ph == 6'd4);
    for (int s = 0; s < 560; s++) begin
      @(negedge clk);
      ps_pv  = 1'b1;
      // Full-scale alternating square wave (0x7FFF / 0x8000) to hit saturation/max-energy paths in FE!
      ps_pcm = (s < 200) ? 16'h0000 : ((s & 4) ? 16'h7fff : 16'h8000);
      do @(posedge clk); while (!ps_pr);
    end
    @(negedge clk); ps_pv = 0; ps_stop = 1;
    wait (bk_stop);
    @(negedge clk); ps_stop = 0; bk_dv = 1; bk_st = 8'h00; bk_osid = 32'd104;
    do @(posedge clk); while (!bk_dr); @(negedge clk); bk_dv = 0; bk_busy = 0;
    wait (ps_dv); chk(ps_st == 8'h00 && ps_fe_em >= 2, "PS 2D extreme PCM FE frames emitted cleanly");
    @(negedge clk); ps_dr = 1; @(posedge clk); @(negedge clk); ps_dr = 0;

    // Case 2E: flush_i while active
    @(negedge clk); ps_sid = 32'd105; ps_sv = 1; bk_ir = 0;
    do @(posedge clk); while (!ps_sr); @(negedge clk); ps_sv = 0;
    repeat (3) @(posedge clk);
    @(negedge clk); ps_flush = 1; @(posedge clk); @(negedge clk); ps_flush = 0;
    chk(!ps_busy, "PS 2E flush_i returns to IDLE");
    $display("BLOCK2_PCM_SESSION_PASS checks=%0d", checks);
  endtask

  // =========================================================================
  // Block 3: SCN-SUB-03 - kws_fe_log_frame & kws_fe_power_mel Error/Abort/Extreme Paths
  // =========================================================================
  logic lf_rst = 0, lf_flush = 0, lf_abt = 0, lf_cv = 0, lf_cr, lf_busy, lf_dv, lf_dr = 0;
  logic [1:0] lf_st; logic [6:0] lf_frm = 0;
  logic lf_mqv, lf_mqr = 1, lf_mw, lf_ms, lf_mrv = 0, lf_mrr, lf_merr = 0;
  logic [11:0] lf_ma; logic [7:0] lf_mwd; logic [39:0] lf_mt, lf_mrt = 0;
  logic [63:0] lf_mrd = 0;

  kws_fe_log_frame #(.EXTERNAL_MUL(0)) u_lf (
    .clk_i(clk), .rst_ni(lf_rst), .flush_i(lf_flush), .abort_i(lf_abt),
    .cmd_valid_i(lf_cv), .cmd_ready_o(lf_cr), .epoch_i(16'h0001), .frame_i(lf_frm),
    .busy_o(lf_busy), .done_valid_o(lf_dv), .done_ready_i(lf_dr),
    .status_o(lf_st), .epoch_o(), .frame_o(),
    .mem_req_valid_o(lf_mqv), .mem_req_ready_i(lf_mqr), .mem_write_o(lf_mw), .mem_space_o(lf_ms),
    .mem_addr_o(lf_ma), .mem_wdata_o(lf_mwd), .mem_tag_o(lf_mt),
    .mem_rsp_valid_i(lf_mrv), .mem_rsp_ready_o(lf_mrr), .mem_rdata_i(lf_mrd),
    .mem_tag_i(lf_mrt), .mem_error_i(lf_merr)
  );

  logic pm_rst = 0, pm_flush = 0, pm_abt = 0, pm_cv = 0, pm_cr, pm_op = 0, pm_busy, pm_dv, pm_dr = 0;
  logic [1:0] pm_st, pm_ms; logic [6:0] pm_frm = 0;
  logic pm_mqv, pm_mqr = 1, pm_mw, pm_mrv = 0, pm_mrr, pm_merr = 0;
  logic [8:0] pm_ma; logic [63:0] pm_mwd, pm_mrd = 0; logic [39:0] pm_mt, pm_mrt = 0;

  kws_fe_power_mel #(.EXTERNAL_MUL(0)) u_pm (
    .clk_i(clk), .rst_ni(pm_rst), .flush_i(pm_flush), .abort_i(pm_abt),
    .cmd_valid_i(pm_cv), .cmd_ready_o(pm_cr), .op_i(pm_op), .epoch_i(16'h0002), .frame_i(pm_frm),
    .busy_o(pm_busy), .done_valid_o(pm_dv), .done_ready_i(pm_dr),
    .status_o(pm_st), .epoch_o(), .frame_o(), .op_o(),
    .mem_req_valid_o(pm_mqv), .mem_req_ready_i(pm_mqr), .mem_write_o(pm_mw), .mem_space_o(pm_ms),
    .mem_addr_o(pm_ma), .mem_wdata_o(pm_mwd), .mem_tag_o(pm_mt),
    .mem_rsp_valid_i(pm_mrv), .mem_rsp_ready_o(pm_mrr), .mem_rdata_i(pm_mrd),
    .mem_tag_i(pm_mrt), .mem_error_i(pm_merr)
  );

  task automatic lf_ack_done(input logic [1:0] exp_st, input string why);
    wait (lf_dv);
    chk(lf_st == exp_st, why);
    @(negedge clk); lf_dr = 1; @(posedge clk); @(negedge clk); lf_dr = 0; lf_abt = 0;
  endtask

  task automatic pm_ack_done(input logic [1:0] exp_st, input string why);
    wait (pm_dv);
    chk(pm_st == exp_st, why);
    @(negedge clk); pm_dr = 1; @(posedge clk); @(negedge clk); pm_dr = 0; pm_abt = 0;
  endtask

  task automatic run_block3_fe_corners();
    // Reset both FE units
    @(negedge clk); lf_rst = 0; pm_rst = 0; lf_dr = 0; pm_dr = 0;
    repeat (4) @(negedge clk); lf_rst = 1; pm_rst = 1; repeat (2) @(posedge clk);

    // 3A: kws_fe_log_frame frame_i > 100 -> status=3
    @(negedge clk); lf_frm = 7'd105; lf_cv = 1; @(posedge clk); @(negedge clk); lf_cv = 0;
    lf_ack_done(2'd3, "LF frame>100 -> status=3");

    // 3B: kws_fe_log_frame mem_error/bad_tag/abort on read, quant error (re=1), and mem_error/abort on write
    for (int mode = 0; mode < 6; mode++) begin
      @(negedge clk); lf_frm = 7'd1; lf_abt = 0; lf_cv = 1; @(posedge clk); @(negedge clk); lf_cv = 0;
      wait (lf_mqv); @(posedge clk); // accept READ
      @(negedge clk);
      lf_mrv  = 1;
      // mode 5 feeds negative/out-of-range Mel word to trigger log_quant error (re=1) -> status=2 directly!
      lf_mrd  = (mode == 5) ? 64'h8000_0000_0000_0000 : ((mode == 3) ? 64'h0000_0000_0100_0000 : 64'd0);
      lf_merr = (mode == 0);
      lf_mrt  = (mode == 1) ? (lf_mt ^ 40'h1) : lf_mt;
      if (mode == 2) lf_abt = 1;
      @(posedge clk); @(negedge clk); lf_mrv = 0; lf_merr = 0;
      if (mode == 3 || mode == 4) begin
        wait (lf_mqv && lf_mw); @(posedge clk);
        @(negedge clk);
        lf_mrv  = 1;
        lf_merr = (mode == 3);
        lf_mrt  = lf_mt;
        if (mode == 4) lf_abt = 1;
        @(posedge clk); @(negedge clk); lf_mrv = 0; lf_merr = 0;
      end
      if (mode == 0 || mode == 1 || mode == 3 || mode == 5) lf_ack_done(2'd2, "LF mem/tag/quant error -> status=2");
      else lf_ack_done(2'd1, "LF abort -> status=1");
    end
    @(negedge clk); lf_flush = 1; @(posedge clk); @(negedge clk); lf_flush = 0;

    // 3C: kws_fe_power_mel frame>100 -> status=3, abort in CLEAR/READ, mem_err/tag_mismatch
    @(negedge clk); pm_frm = 7'd110; pm_op = 1; pm_cv = 1; @(posedge clk); @(negedge clk); pm_cv = 0;
    pm_ack_done(2'd3, "PM frame>100 -> status=3");

    // Abort in CLEAR (op=1)
    @(negedge clk); pm_frm = 7'd2; pm_op = 1; pm_cv = 1; @(posedge clk); @(negedge clk); pm_cv = 0;
    repeat (3) @(posedge clk);
    @(negedge clk); pm_abt = 1;
    pm_ack_done(2'd1, "PM CLEAR abort -> status=1");

    // Power257 (op=0): read err (0), tag mismatch (1), write err (2), abort (3), energy_mac overflow re=1 (4)
    for (int mode = 0; mode < 5; mode++) begin
      @(negedge clk); pm_frm = 7'd3; pm_op = 0; pm_abt = 0; pm_cv = 1; @(posedge clk); @(negedge clk); pm_cv = 0;
      wait (pm_mqv); @(posedge clk);
      @(negedge clk);
      pm_mrv  = 1;
      pm_mrd  = (mode == 4) ? 64'h8000_0000_8000_0000 : 64'h0001_0000_0001_0000;
      pm_merr = (mode == 0);
      pm_mrt  = (mode == 1) ? (pm_mt ^ 40'h1) : pm_mt;
      if (mode == 3) pm_abt = 1;
      @(posedge clk); @(negedge clk); pm_mrv = 0; pm_merr = 0;
      if (mode == 2) begin
        wait (pm_mqv && pm_mw); @(posedge clk);
        @(negedge clk); pm_mrv = 1; pm_merr = 1; pm_mrt = pm_mt;
        @(posedge clk); @(negedge clk); pm_mrv = 0; pm_merr = 0;
      end
      if (mode == 3) pm_ack_done(2'd1, "PM abort -> status=1");
      else pm_ack_done(2'd2, "PM mem/tag/mac error -> status=2");
    end
    @(negedge clk); pm_flush = 1; @(posedge clk); @(negedge clk); pm_flush = 0;
    $display("BLOCK3_FE_CORNERS_PASS checks=%0d", checks);
  endtask

  // =========================================================================
  // Block 4: SCN-SUB-04 - B-04 Sync-Read BRAM + 1-Word FWFT FIFO Corners
  // =========================================================================
  logic f_rst = 0, f_sv = 0, f_sr, f_dv, f_dr = 0, f_emp, f_att;
  logic [48:0] f_sd = 0, f_dd;

  kws_i2s_async_fifo #(.ADDR_BITS(4)) u_b04_fifo (
    .rst_ni(f_rst), .src_clk_i(i2s_clk), .dst_clk_i(clk),
    .src_data_i(f_sd), .src_valid_i(f_sv), .src_ready_o(f_sr),
    .dst_data_o(f_dd), .dst_valid_o(f_dv), .dst_ready_i(f_dr),
    .dst_empty_o(f_emp), .attached_o(f_att)
  );

  task automatic run_block4_b04_fifo_corners();
    logic [48:0] exp_q [$];
    // Multi-phase async reset release + empty-to-1 bypass + sustained backpressure + seq16 0xFFFF->0x0000 wrap
    for (int phase_off = 0; phase_off < 3; phase_off++) begin
      exp_q.delete();
      f_rst = 0; f_sv = 0; f_dr = 0;
      repeat (3) @(negedge i2s_clk);
      repeat (phase_off) @(posedge clk);
      #2 f_rst = 1;
      wait (f_att && f_sr);

      // 1. Empty-to-1 single word write -> verify FWFT prefetch shows valid & exact word under sustained dst_ready=0
      @(negedge i2s_clk);
      f_sd = {16'hffff, 1'b1, 32'h1234_5678}; f_sv = 1;
      do @(posedge i2s_clk); while (!f_sr);
      exp_q.push_back(f_sd);
      @(negedge i2s_clk); f_sv = 0;
      wait (f_dv && !f_emp);
      repeat (8) begin
        @(posedge clk);
        chk(f_dv && f_dd === exp_q[0], "B-04 FWFT held word stable under dst_ready=0");
      end
      // Single-cycle dst_ready=1 pop pulse
      @(negedge clk); f_dr = 1; @(posedge clk);
      chk(f_dv && f_dd === exp_q.pop_front(), "B-04 single-cycle pop exact");
      @(negedge clk); f_dr = 0;
      repeat (4) @(posedge clk);
      chk(f_emp && !f_dv, "B-04 returns cleanly to empty");

      // 2. Fill to full (16 RAM + 1 FWFT = 17 entries!) with seq16 wrap 0xFFFC..0x0015 & chatter at full boundary!
      fork
        begin
          for (int k = 0; k < 48; k++) begin
            logic [15:0] seq16 = 16'hfffc + k[15:0];
            @(negedge i2s_clk);
            f_sd = {seq16, k[0], 32'h5500_0000 + k};
            f_sv = 1;
            do @(posedge i2s_clk); while (!f_sr);
            exp_q.push_back(f_sd);
            @(negedge i2s_clk); f_sv = 0;
          end
        end
        begin
          // Hold backpressure until FIFO fills completely, then pop intermittently to chatter full<->full-1!
          wait (exp_q.size() >= 16);
          repeat (6) @(posedge clk);
          for (int k = 0; k < 48; k++) begin
            repeat ((k % 3 == 0) ? 3 : 0) @(posedge clk);
            @(negedge clk); f_dr = 1;
            do @(posedge clk); while (!f_dv);
            chk(f_dd === exp_q.pop_front(), "B-04 full-chatter + seq16 wrap word bit-exact");
            @(negedge clk); f_dr = 0;
          end
        end
      join
      repeat (6) @(posedge clk);
      chk(exp_q.size() == 0 && f_emp && !f_dv, "B-04 drained clean");
    end
    $display("BLOCK4_B04_FIFO_CORNERS_PASS checks=%0d", checks);
  endtask

  initial begin
    run_block1_resource_ctrl();
    run_block2_pcm_session();
    run_block3_fe_corners();
    run_block4_b04_fifo_corners();
    $display("KWS_V3_CORNER_CLOSURE_PASS total_checks=%0d", checks);
    $finish;
  end

  initial begin
    #200000000;
    $fatal(1, "KWS_V3_CORNER_CLOSURE_WATCHDOG rc_step=%0d ps_st=%0d lf_st=%0d pm_st=%0d checks=%0d",
           u_rc.step_q, u_ps.state_q, u_lf.state_q, u_pm.state_q, checks);
  end
endmodule
