`timescale 1ns/1ps
// M-A2 Gap 2A (SCN-SUB-01): Full 34-step kws_soc_resource_ctrl race, recovery & isolation TB
// Covers:
//  1. Normal full CLAIM -> I2S config -> event subscribe (mixed supported/unsupported) -> START -> STOP -> 64b COUNT_LO/HI -> UNSUBSCRIBE -> RELEASE lifecycle
//  2. Reclaim race with in-flight CLAIM (step_q=1/2 no-op seq retire -> unclaimed_reclaim_q=1 -> step_q=4 verify unowned -> step_q=28)
//  3. Reclaim race with in-flight CLAIM where ownership STILL unexpectedly persists -> step_q=29 hardware isolation
//  4. Reclaim at step_q=0, step_q=1 (pre-offer), step_q=14 (subscribe rejected under reclaim -> step_q=18)
//  5. Early stop/quiesce during step_q=4..14, step_q=13 (pre-offer), step_q=15 (pre-offer), step_q=17 (running)
//  6. Early cancel leaving unsubscribed pending event -> step_q=22 -> step_q=31 (op=1 SUBSCRIBE then fallback op=4 FLUSH under reclaim) -> step_q=32
//  7. Reclaim racing in-flight RELEASE at step_q=25, step_q=26, step_q=27 (must retire response and exit cleanly via step_q=28)
//  8. Hardware isolation (step_q=29) on non-zero rsp_resp_i, CLAIM seq mismatch, ownership verify mismatch,
//     event fault bit[8]=1, unsubscribe error, RELEASE error, FLUSH error -> must NEVER fabricate done_o/idle_o until hard rst_ni=0
//  9. Seeded multi-iteration randomized req_ready/rsp_valid stall & race stress matrix.

module kws_resctrl_race_tb;
  import kws_soc_pkg::*;

  logic clk = 0;
  always #5 clk = ~clk;

  logic rst_ni = 0;
  logic begin_i = 0, run_i = 0, stop_i = 0, release_i = 0, quiesce_i = 0, reclaim_i = 0;
  logic [31:0] clkcfg_i = 32'h0000_0005;
  logic configured_o, started_o, stopped_o, done_o, idle_o;
  logic [31:0] source_seq_o, error_o;
  logic [63:0] source_count_o;
  logic req_valid_o, req_ready_i, req_write_o;
  logic [31:0] req_addr_o, req_data_o;
  logic rsp_valid_i, rsp_ready_o;
  logic [31:0] rsp_data_i;
  logic [1:0] rsp_resp_i;

  kws_soc_resource_ctrl #(.MANAGER_BASE(32'h1a107000), .I2S_PER_ID(3)) u_dut (
    .clk_i(clk), .rst_ni(rst_ni),
    .begin_i(begin_i), .run_i(run_i), .stop_i(stop_i),
    .release_i(release_i), .quiesce_i(quiesce_i), .reclaim_i(reclaim_i),
    .clkcfg_i(clkcfg_i),
    .configured_o(configured_o), .started_o(started_o), .stopped_o(stopped_o),
    .done_o(done_o), .idle_o(idle_o),
    .source_seq_o(source_seq_o), .error_o(error_o), .source_count_o(source_count_o),
    .req_valid_o(req_valid_o), .req_ready_i(req_ready_i), .req_write_o(req_write_o),
    .req_addr_o(req_addr_o), .req_data_o(req_data_o),
    .rsp_valid_i(rsp_valid_i), .rsp_ready_o(rsp_ready_o),
    .rsp_data_i(rsp_data_i), .rsp_resp_i(rsp_resp_i)
  );

  integer checks = 0;
  integer seed_val = 1;
  logic [31:0] lfsr = 32'h2468_ace1;

  task automatic check(input logic cond, input string msg);
    if (cond !== 1'b1) $fatal(1, "RESCTRL_RACE_FAIL: %s (step_q=%0d err=%h)", msg, u_dut.step_q, error_o);
    checks++;
  endtask

  typedef enum int {
    RC_NORMAL_MIXED = 0,
    RC_CLAIM_NOOP_RECLAIM_OK = 1,
    RC_CLAIM_NOOP_RECLAIM_STILL_OWNED_ISO = 2,
    RC_CLAIM_RES_ERR = 3,
    RC_CLAIM_SEQ_MISMATCH_ISO = 4,
    RC_CLAIM_UNOWNED_ISO = 5,
    RC_RECLAIM_AT_STEP0 = 6,
    RC_RECLAIM_AT_STEP1_PREOFFER = 7,
    RC_STOP_IN_CFG_STEP6 = 8,
    RC_QUIESCE_AT_STEP13_PREOFFER = 9,
    RC_SUB_FAIL_UNDER_RECLAIM = 10,
    RC_SUB_FAIL_NO_RECLAIM_ISO = 11,
    RC_STOP_AT_STEP15_PREOFFER = 12,
    RC_EVT_RECOVER_SUB_AND_FLUSH = 13,
    RC_EVT_RECOVER_FAIL_ISO = 14,
    RC_EVT_FAULT_BIT8_ISO = 15,
    RC_UNSUB_ERR_ISO = 16,
    RC_RELEASE_RACE_RECLAIM_S25 = 17,
    RC_RELEASE_RACE_RECLAIM_S26 = 18,
    RC_RELEASE_RACE_RECLAIM_S27 = 19,
    RC_RELEASE_ERR_ISO = 20,
    RC_BUS_SLVERR_ISO = 21,
    RC_RELEASE_PREOFFER_RECLAIM = 22
  } rc_scen_e;

  covergroup cg_resctrl_scenarios with function sample(rc_scen_e sc, bit stalled);
    option.per_instance = 1;
    cp_sc : coverpoint sc;
    cp_st : coverpoint stalled;
    cx_sc_st : cross cp_sc, cp_st;
  endgroup
  cg_resctrl_scenarios cov_rc = new();
  rc_scen_e cur_sc;
  bit cur_st;

  // Programmable mock bus responder
  localparam logic [31:0] MGR = 32'h1a107000;
  localparam logic [31:0] I2S = 32'h1a102200;

  bit stall_en = 0;
  logic [31:0] mgr_seq = 10;
  logic [31:0] mgr_owned = 0;
  logic [31:0] claim_res = 0;
  logic [31:0] rel_res = 0;
  logic [31:0] sub_res = 0;
  logic [31:0] unsub_res = 0;
  logic [31:0] recov_res = 0;
  logic [3:0]  evt_supp = 4'b0101;
  logic [3:0]  evt_sub  = 4'b0000;
  logic [3:0]  evt_pend = 4'b0000;
  logic [3:0]  evt_flt  = 4'b0000;
  logic [31:0] evt_sel_idx = 0;
  logic [31:0] i2s_running = 0;
  integer      stop_poll_rem = 0;
  logic [31:0] src_seq_val = 32'h0000_0077;
  logic [63:0] src_cnt_val = 64'h0000_0002_dead_beef;
  bit          claim_noop_mode = 0;
  bit          claim_bad_seq_mode = 0;
  bit          claim_keep_unowned = 0;
  bit          claim_force_owned_on_noop = 0;
  bit          rel_busy_once = 0;
  bit          rel_stay_owned_once = 0;
  bit          inject_bus_err_next = 0;
  bit          recov_sub_fail_once = 0;
  bit          recov_flush_fail = 0;

  logic req_pending = 0;
  logic req_p_write = 0;
  logic [31:0] req_p_addr = 0, req_p_data = 0;
  integer rsp_wait = 0;
  integer bus_txns = 0;

  assign req_ready_i = rst_ni && !req_pending && !rsp_valid_i && (!stall_en || lfsr[0]);

  always @(posedge clk) begin
    if (!rst_ni) begin
      lfsr <= 32'h2468_ace1 ^ seed_val;
      req_pending <= 0; rsp_valid_i <= 0; rsp_data_i <= 0; rsp_resp_i <= 0;
      rsp_wait <= 0;
    end else begin
      lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
      if (req_valid_o && req_ready_i) begin
        req_pending <= 1;
        req_p_write <= req_write_o;
        req_p_addr  <= req_addr_o;
        req_p_data  <= req_data_o;
        rsp_wait    <= stall_en ? {30'b0, lfsr[2:1]} : 0;
        bus_txns    <= bus_txns + 1;
      end
      if (req_pending) begin
        if (rsp_wait > 0) rsp_wait <= rsp_wait - 1;
        else begin
          req_pending <= 0;
          rsp_valid_i <= 1;
          rsp_data_i  <= 32'd0;
          rsp_resp_i  <= inject_bus_err_next ? 2'b10 : 2'b00;
          if (inject_bus_err_next) inject_bus_err_next <= 0;
          if (req_p_write) begin
            case (req_p_addr)
              MGR + 32'h80: begin // CLAIM
                if (claim_bad_seq_mode) mgr_seq <= mgr_seq + 32'd5;
                else if (!claim_noop_mode) begin
                  mgr_seq <= mgr_seq + 32'd1;
                  if (claim_res == 0 && !claim_keep_unowned) mgr_owned <= I2S_RESOURCE_MASK;
                end else if (claim_force_owned_on_noop) begin
                  mgr_owned <= I2S_RESOURCE_MASK;
                end
              end
              MGR + 32'h84: begin // RELEASE
                if (rel_res == 0 && !rel_stay_owned_once) mgr_owned <= 32'd0;
              end
              MGR + 32'h200: evt_sel_idx <= req_p_data - 32'd12;
              MGR + 32'h208: begin
                if (req_p_data == 32'd1) begin // SUBSCRIBE
                  if (sub_res == 0 && !recov_sub_fail_once) evt_sub[evt_sel_idx[1:0]] <= 1'b1;
                end else if (req_p_data == 32'd2) begin // UNSUBSCRIBE
                  if (unsub_res == 0) evt_sub[evt_sel_idx[1:0]] <= 1'b0;
                end else if (req_p_data == 32'd4) begin // FLUSH
                  if (!recov_flush_fail) evt_pend[evt_sel_idx[1:0]] <= 1'b0;
                end
              end
              I2S + 32'h50: begin i2s_running <= 1; src_seq_val <= src_seq_val + 1; end
              I2S + 32'h48: begin i2s_running <= (stop_poll_rem > 0) ? 1 : 0; end
              default: ;
            endcase
          end else begin
            case (req_p_addr)
              MGR + 32'h90: rsp_data_i <= mgr_seq;
              MGR + 32'h88: begin
                rsp_data_i <= mgr_owned;
                if (rel_stay_owned_once && u_dut.step_q == 27) begin
                  rel_stay_owned_once <= 0;
                  mgr_owned <= 0;
                end
              end
              MGR + 32'h8c: begin
                if (u_dut.step_q == 3) rsp_data_i <= claim_res;
                else begin
                  if (rel_busy_once) begin rsp_data_i <= 32'd1; rel_busy_once <= 0; end
                  else rsp_data_i <= rel_res;
                end
              end
              MGR + 32'h204: begin
                automatic int ei = evt_sel_idx[1:0];
                rsp_data_i <= {21'b0, evt_supp[ei], evt_sub[ei], evt_flt[ei], 7'b0, evt_pend[ei]};
                // If already subscribed during recovery check, simulate drain of pending event on next poll
                if (u_dut.step_q == 22 && evt_sub[ei] && evt_pend[ei]) evt_pend[ei] <= 1'b0;
              end
              MGR + 32'h20c: begin
                if (u_dut.step_q == 14) rsp_data_i <= sub_res;
                else if (u_dut.step_q == 24) rsp_data_i <= unsub_res;
                else if (u_dut.step_q == 32) begin
                  if (recov_sub_fail_once) begin
                    rsp_data_i <= 32'd3; // reject SUBSCRIBE under reclaim -> RTL must retry op=4 FLUSH!
                    recov_sub_fail_once <= 0;
                  end else if (recov_flush_fail) begin
                    rsp_data_i <= 32'd5;
                  end else begin
                    rsp_data_i <= recov_res;
                  end
                end
              end
              I2S + 32'h5c: rsp_data_i <= src_seq_val;
              I2S + 32'h54: begin
                rsp_data_i <= {31'b0, (stop_poll_rem > 0)};
                if (stop_poll_rem > 0) stop_poll_rem <= stop_poll_rem - 1;
              end
              I2S + I2S_COUNT_LO: rsp_data_i <= src_cnt_val[31:0];
              I2S + I2S_COUNT_HI: rsp_data_i <= src_cnt_val[63:32];
              default: rsp_data_i <= 32'd0;
            endcase
          end
        end
      end
      if (rsp_valid_i && rsp_ready_o) rsp_valid_i <= 0;
    end
  end

  task automatic reset_dut;
    @(negedge clk);
    rst_ni = 0; begin_i = 0; run_i = 0; stop_i = 0; release_i = 0; quiesce_i = 0; reclaim_i = 0;
    mgr_owned = 0; claim_res = 0; rel_res = 0; sub_res = 0; unsub_res = 0; recov_res = 0;
    evt_supp = 4'b0101; evt_sub = 4'b0000; evt_pend = 4'b0000; evt_flt = 4'b0000;
    i2s_running = 0; stop_poll_rem = 0;
    claim_noop_mode = 0; claim_bad_seq_mode = 0; claim_keep_unowned = 0; claim_force_owned_on_noop = 0;
    rel_busy_once = 0; rel_stay_owned_once = 0; inject_bus_err_next = 0;
    recov_sub_fail_once = 0; recov_flush_fail = 0;
    repeat(3) @(posedge clk);
    @(negedge clk); rst_ni = 1;
    @(posedge clk);
    check(idle_o === 1'b1, "idle after reset");
  endtask

  task automatic kick_begin;
    @(negedge clk); begin_i = 1; @(posedge clk); @(negedge clk); begin_i = 0;
  endtask

  task automatic verify_isolation(input string label);
    wait(u_dut.step_q == 29 && !u_dut.waiting_q);
    @(negedge clk);
    check(error_o == ERR_RESOURCE, {label, ": error_o == ERR_RESOURCE"});
    check(done_o == 1'b0 && idle_o == 1'b0, {label, ": isolated must not fabricate done/idle"});
    // Drive all controls while isolated — must remain silent & isolated until hard reset!
    stop_i = 1; release_i = 1; quiesce_i = 1; reclaim_i = 1;
    repeat(12) begin
      @(posedge clk);
      check(req_valid_o == 1'b0, {label, ": isolated no bus requests"});
      check(done_o == 1'b0 && idle_o == 1'b0 && u_dut.step_q == 29, {label, ": stays in step_q=29"});
    end
    reset_dut();
  endtask

  task automatic run_scenario(input rc_scen_e sc, input bit st);
    cur_sc = sc; cur_st = st;
    stall_en = st;
    reset_dut();
    case (sc)
      RC_NORMAL_MIXED: begin
        evt_supp = 4'b1010; stop_poll_rem = 2; rel_busy_once = 1; rel_stay_owned_once = 1;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1;
        wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1;
        wait(stopped_o);
        check(source_count_o === src_cnt_val, "64-bit stopped source count exact");
        @(negedge clk); stop_i = 0; release_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1 && mgr_owned == 0, "normal full lifecycle clean");
      end

      RC_CLAIM_NOOP_RECLAIM_OK: begin
        claim_noop_mode = 1;
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 1 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1; // Race reclaim with already-offered CLAIM!
        wait(done_o);
        check(error_o == ERR_NONE && stopped_o == 1'b1 && idle_o == 1'b1, "CLAIM no-op + reclaim verified unowned and exited cleanly");
      end

      RC_CLAIM_NOOP_RECLAIM_STILL_OWNED_ISO: begin
        claim_noop_mode = 1; claim_force_owned_on_noop = 1;
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 1 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        verify_isolation("CLAIM no-op still owned");
      end

      RC_CLAIM_RES_ERR: begin
        claim_res = 32'd2;
        kick_begin();
        wait(done_o);
        check(error_o == ERR_RESOURCE && stopped_o == 1'b1 && idle_o == 1'b1, "CLAIM non-zero result cleanly exits via step 28");
      end

      RC_CLAIM_SEQ_MISMATCH_ISO: begin
        claim_bad_seq_mode = 1;
        kick_begin();
        verify_isolation("CLAIM seq mismatch");
      end

      RC_CLAIM_UNOWNED_ISO: begin
        claim_keep_unowned = 1;
        kick_begin();
        verify_isolation("CLAIM OK but ownership missing");
      end

      RC_RECLAIM_AT_STEP0: begin
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 0 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && stopped_o == 1'b1 && idle_o == 1'b1, "reclaim at step 0 skips CLAIM cleanly");
      end

      RC_RECLAIM_AT_STEP1_PREOFFER: begin
        stall_en = 1;
        kick_begin();
        // Wait for step 0 response handshake, then assert reclaim_i on the very next cycle
        // (step_q=1 pre-offer) — note step 0 retires at posedge so step_q becomes 1 right after!
        @(posedge clk);
        while (!(u_dut.step_q == 0 && rsp_valid_i && rsp_ready_o)) @(posedge clk);
        @(negedge clk);
        reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && stopped_o == 1'b1 && idle_o == 1'b1, "reclaim pre-offer at step 1 exits cleanly");
      end

      RC_STOP_IN_CFG_STEP6: begin
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 6 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); stop_i = 1;
        wait(stopped_o);
        check(source_count_o === 64'd0, "stopped before started yields 0 count");
        @(negedge clk); stop_i = 0; release_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "early stop in cfg step 6 cleanly releases");
      end

      RC_QUIESCE_AT_STEP13_PREOFFER: begin
        evt_supp = 4'b1111;
        kick_begin();
        wait(u_dut.step_q == 13);
        @(negedge clk); quiesce_i = 1;
        wait(stopped_o);
        @(negedge clk); quiesce_i = 0; release_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "quiesce at step 13 cleanly releases");
      end

      RC_SUB_FAIL_UNDER_RECLAIM: begin
        evt_supp = 4'b0001; sub_res = 32'd4;
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 13 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(stopped_o);
        @(negedge clk); release_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "subscribe fail under reclaim transitions to step 18 and drains");
      end

      RC_SUB_FAIL_NO_RECLAIM_ISO: begin
        evt_supp = 4'b0001; sub_res = 32'd4;
        kick_begin();
        verify_isolation("subscribe fail without reclaim");
      end

      RC_STOP_AT_STEP15_PREOFFER: begin
        evt_supp = 4'b0000;
        kick_begin();
        wait(configured_o && u_dut.step_q == 15);
        @(negedge clk); stop_i = 1;
        wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "stop at step 15 pre-run cleanly releases");
      end

      RC_EVT_RECOVER_SUB_AND_FLUSH: begin
        // Event 0: unsubscribed pending without reclaim -> op=1 SUBSCRIBE -> fails under reclaim -> fallback op=4 FLUSH -> drains -> UNSUBSCRIBE
        evt_supp = 4'b0011;
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 6 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); stop_i = 1;
        wait(stopped_o);
        // Inject unsubscribed pending events on ch0 and ch1 before release!
        @(negedge clk); evt_sub = 4'b0000; evt_pend = 4'b0011; recov_sub_fail_once = 1;
        stop_i = 0; release_i = 1;
        // Wait for step 31 first recovery attempt (op=1) and inject reclaim so ch0 falls back to FLUSH (op=4)!
        @(posedge clk);
        while (!(u_dut.step_q == 31 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "unsubscribed pending event recovered via op=1 -> op=4 FLUSH");
      end

      RC_EVT_RECOVER_FAIL_ISO: begin
        evt_supp = 4'b0001;
        kick_begin();
        @(posedge clk);
        while (!(u_dut.step_q == 6 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); stop_i = 1;
        wait(stopped_o);
        @(negedge clk); evt_sub = 4'b0000; evt_pend = 4'b0001; recov_flush_fail = 1; reclaim_i = 1;
        stop_i = 0; release_i = 1;
        verify_isolation("FLUSH op=4 failure isolates");
      end

      RC_EVT_FAULT_BIT8_ISO: begin
        evt_supp = 4'b0001;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); evt_flt = 4'b0001; stop_i = 0; release_i = 1;
        verify_isolation("event fault bit8 isolates");
      end

      RC_UNSUB_ERR_ISO: begin
        evt_supp = 4'b0001; unsub_res = 32'd2;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        verify_isolation("UNSUBSCRIBE error isolates");
      end

      RC_RELEASE_RACE_RECLAIM_S25: begin
        evt_supp = 4'b0000;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        @(posedge clk);
        while (!(u_dut.step_q == 25 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "reclaim racing in-flight RELEASE at step 25 exits via step 28");
      end

      RC_RELEASE_RACE_RECLAIM_S26: begin
        evt_supp = 4'b0000; rel_busy_once = 1;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        @(posedge clk);
        while (!(u_dut.step_q == 26 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "reclaim at step 26 exits cleanly");
      end

      RC_RELEASE_RACE_RECLAIM_S27: begin
        evt_supp = 4'b0000; rel_stay_owned_once = 1;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        @(posedge clk);
        while (!(u_dut.step_q == 27 && req_valid_o && req_ready_i)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "reclaim at step 27 exits cleanly");
      end

      RC_RELEASE_ERR_ISO: begin
        evt_supp = 4'b0000; rel_res = 32'd3;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        verify_isolation("RELEASE error isolates");
      end

      RC_BUS_SLVERR_ISO: begin
        kick_begin();
        wait(u_dut.step_q == 5);
        @(negedge clk); inject_bus_err_next = 1;
        verify_isolation("bus SLVERR isolates");
      end

      RC_RELEASE_PREOFFER_RECLAIM: begin
        evt_supp = 4'b0000; stall_en = 1;
        kick_begin();
        wait(configured_o);
        @(negedge clk); run_i = 1; wait(started_o);
        @(negedge clk); run_i = 0; stop_i = 1; wait(stopped_o);
        @(negedge clk); stop_i = 0; release_i = 1;
        @(posedge clk);
        while (!(u_dut.step_q == 22 && u_dut.event_q == 2'd3 && rsp_valid_i && rsp_ready_o)) @(posedge clk);
        @(negedge clk); reclaim_i = 1;
        wait(done_o);
        check(error_o == ERR_NONE && idle_o == 1'b1, "pre-offer reclaim at step 25 exits cleanly");
      end
    endcase
    cov_rc.sample(sc, st);
  endtask

  // Watchdog to prevent infinite hang in case of unexpected wait mismatch
  initial begin
    #20ms;
    $fatal(1, "RESCTRL_RACE_TIMEOUT sc=%0d st=%0b step_q=%0d waiting=%0b offered=%0b done=%0b idle=%0b",
           cur_sc, cur_st, u_dut.step_q, u_dut.waiting_q, u_dut.offered_q, done_o, idle_o);
  end

  initial begin
    if ($value$plusargs("SEED=%d", seed_val)) begin end
    for (int s = 0; s <= int'(RC_RELEASE_PREOFFER_RECLAIM); s++) begin
      run_scenario(rc_scen_e'(s), 1'b0);
      run_scenario(rc_scen_e'(s), 1'b1);
    end
    $display("RESCTRL_RACE_SUMMARY cross_cov=%0.2f%% checks=%0d txns=%0d seed=%0d",
             cov_rc.get_inst_coverage(), checks, bus_txns, seed_val);
    check(cov_rc.get_inst_coverage() == 100.0, "resctrl 46-bin scenario x stall cross 100%");
    $display("KWS_RESCTRL_RACE_PASS checks=%0d txns=%0d", checks, bus_txns);
    $finish;
  end
endmodule
