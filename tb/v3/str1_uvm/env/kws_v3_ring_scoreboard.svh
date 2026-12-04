// =============================================================================
// UVM Scoreboard: End-to-End STR1 16B Compact Ring & Session Summary Scoreboard
// - Pairs expected & actual streams in either arrival order using deep copies.
// - Verifies all 12 signed INT8 logits, startup flag, and 31-bit source window_end.
// - Enforces nonzero check count and zero pending queues at completion.
// - Supports +UVM_SB_NEG_TEST=1 negative mutation self-verification!
// =============================================================================

`uvm_analysis_imp_decl(_sb_exp_rec)
`uvm_analysis_imp_decl(_sb_act_rec)
`uvm_analysis_imp_decl(_sb_exp_sum)
`uvm_analysis_imp_decl(_sb_act_sum)

class kws_v3_ring_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(kws_v3_ring_scoreboard)

  uvm_analysis_imp_sb_exp_rec #(kws_v3_ring_record_txn,     kws_v3_ring_scoreboard) exp_rec_imp;
  uvm_analysis_imp_sb_act_rec #(kws_v3_ring_record_txn,     kws_v3_ring_scoreboard) act_rec_imp;
  uvm_analysis_imp_sb_exp_sum #(kws_v3_session_summary_txn, kws_v3_ring_scoreboard) exp_sum_imp;
  uvm_analysis_imp_sb_act_sum #(kws_v3_session_summary_txn, kws_v3_ring_scoreboard) act_sum_imp;

  kws_v3_session_collector collector_ref;
  bit sb_neg_test = 1'b0;
  bit neg_injected = 1'b0;

  typedef longint unsigned rec_key_t;
  kws_v3_ring_record_txn     exp_rec_q [rec_key_t];
  kws_v3_ring_record_txn     act_rec_q [rec_key_t];
  kws_v3_session_summary_txn exp_sum_q [logic [31:0]];
  kws_v3_session_summary_txn act_sum_q [logic [31:0]];

  int unsigned matched_records   = 0;
  int unsigned matched_summaries = 0;
  int unsigned total_checks      = 0;
  int unsigned mismatches        = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    exp_rec_imp = new("exp_rec_imp", this);
    act_rec_imp = new("act_rec_imp", this);
    exp_sum_imp = new("exp_sum_imp", this);
    act_sum_imp = new("act_sum_imp", this);
  endfunction

  static function rec_key_t make_key(logic [31:0] seq_v, logic [31:0] idx_v);
    return {seq_v, idx_v};
  endfunction

  function void sb_check(bit ok, string id_tag, string msg);
    total_checks++;
    if (!ok) begin
      mismatches++;
      `uvm_error(id_tag, msg)
    end
  endfunction

  function void compare_record_pair(kws_v3_ring_record_txn exp_r, kws_v3_ring_record_txn act_r);
    sb_check(exp_r.window_end === act_r.window_end, "SB_REC_FRAME",
      $sformatf("seq=%0d idx=%0d window_end got=%0d exp=%0d",
                act_r.task_seq, act_r.producer_idx, act_r.window_end, exp_r.window_end));
    sb_check(exp_r.startup === act_r.startup, "SB_REC_STARTUP",
      $sformatf("seq=%0d idx=%0d startup got=%0b exp=%0b",
                act_r.task_seq, act_r.producer_idx, act_r.startup, exp_r.startup));
    for (int k = 0; k < 12; k++) begin
      sb_check(exp_r.logits[k] === act_r.logits[k], "SB_REC_LOGIT",
        $sformatf("seq=%0d idx=%0d logit[%0d] got=%0d exp=%0d",
                  act_r.task_seq, act_r.producer_idx, k, act_r.logits[k], exp_r.logits[k]));
    end
    matched_records++;
  endfunction

  function void compare_summary_pair(kws_v3_session_summary_txn exp_s, kws_v3_session_summary_txn act_s);
    sb_check(exp_s.task_id === act_s.task_id, "SB_SUM_ID",
      $sformatf("seq=%0d task_id got=%0d exp=%0d", act_s.task_seq, act_s.task_id, exp_s.task_id));
    if (exp_s.check_exact_error) begin
      sb_check(exp_s.result_error === act_s.result_error, "SB_SUM_ERR",
        $sformatf("seq=%0d result_error got=0x%08h exp=0x%08h",
                  act_s.task_seq, act_s.result_error, exp_s.result_error));
    end
    if (exp_s.check_published_count) begin
      sb_check(exp_s.published_count === act_s.published_count, "SB_SUM_COUNT",
        $sformatf("seq=%0d published_count got=%0d exp=%0d",
                  act_s.task_seq, act_s.published_count, exp_s.published_count));
    end
    matched_summaries++;
  endfunction

  virtual function void write_sb_exp_rec(kws_v3_ring_record_txn t);
    kws_v3_ring_record_txn c;
    rec_key_t key = make_key(t.task_seq, t.producer_idx);
    $cast(c, t.clone());
    if (sb_neg_test && !neg_injected) begin
      c.logits[0] = c.logits[0] ^ 8'sd127; // Deliberate 1-byte corruption for negative self-test!
      neg_injected = 1'b1;
    end
    if (act_rec_q.exists(key)) begin
      kws_v3_ring_record_txn act_c = act_rec_q[key];
      act_rec_q.delete(key);
      compare_record_pair(c, act_c);
    end else begin
      if (exp_rec_q.exists(key))
        sb_check(0, "SB_DUP_EXP_REC", $sformatf("Duplicate expected record seq=%0d idx=%0d", c.task_seq, c.producer_idx));
      exp_rec_q[key] = c;
    end
  endfunction

  virtual function void write_sb_act_rec(kws_v3_ring_record_txn t);
    kws_v3_ring_record_txn c;
    rec_key_t key = make_key(t.task_seq, t.producer_idx);
    $cast(c, t.clone());
    if (collector_ref != null) collector_ref.note_actual_record(c.task_seq);

    // If this session was not planned as a clean deterministic stream (e.g. mid-stream abort),
    // still verify knownness/no-X on published record without requiring exact post-fault count!
    if (collector_ref != null && collector_ref.expect_clean_by_seq.exists(c.task_seq) &&
        !collector_ref.expect_clean_by_seq[c.task_seq]) begin
      for (int k = 0; k < 12; k++)
        sb_check(!$isunknown(c.logits[k]), "SB_ACT_KNOWN", "Published record before cancel contains X/Z");
      return;
    end

    if (exp_rec_q.exists(key)) begin
      kws_v3_ring_record_txn exp_c = exp_rec_q[key];
      exp_rec_q.delete(key);
      compare_record_pair(exp_c, c);
    end else begin
      if (act_rec_q.exists(key))
        sb_check(0, "SB_DUP_ACT_REC", $sformatf("Duplicate actual record seq=%0d idx=%0d", c.task_seq, c.producer_idx));
      act_rec_q[key] = c;
    end
  endfunction

  virtual function void write_sb_exp_sum(kws_v3_session_summary_txn t);
    kws_v3_session_summary_txn c;
    $cast(c, t.clone());
    if (act_sum_q.exists(c.task_seq)) begin
      kws_v3_session_summary_txn act_c = act_sum_q[c.task_seq];
      act_sum_q.delete(c.task_seq);
      compare_summary_pair(c, act_c);
    end else begin
      exp_sum_q[c.task_seq] = c;
    end
  endfunction

  virtual function void write_sb_act_sum(kws_v3_session_summary_txn t);
    kws_v3_session_summary_txn c;
    $cast(c, t.clone());
    if (exp_sum_q.exists(c.task_seq)) begin
      kws_v3_session_summary_txn exp_c = exp_sum_q[c.task_seq];
      exp_sum_q.delete(c.task_seq);
      compare_summary_pair(exp_c, c);
    end else begin
      act_sum_q[c.task_seq] = c;
    end
  endfunction

  function int unsigned pending_count();
    return exp_rec_q.num() + act_rec_q.num() + exp_sum_q.num() + act_sum_q.num();
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    sb_check(total_checks > 0, "SB_ZERO_CHECKS", "Scoreboard executed zero checks!");
    sb_check(exp_rec_q.num() == 0, "SB_PEND_EXP_REC",
      $sformatf("Unmatched expected ring records remaining: %0d", exp_rec_q.num()));
    sb_check(act_rec_q.num() == 0, "SB_PEND_ACT_REC",
      $sformatf("Unexpected/unmatched actual ring records remaining: %0d", act_rec_q.num()));
    sb_check(exp_sum_q.num() == 0, "SB_PEND_EXP_SUM",
      $sformatf("Unmatched expected session summaries remaining: %0d", exp_sum_q.num()));
    sb_check(act_sum_q.num() == 0, "SB_PEND_ACT_SUM",
      $sformatf("Unmatched actual session summaries remaining: %0d", act_sum_q.num()));
  endfunction
endclass
