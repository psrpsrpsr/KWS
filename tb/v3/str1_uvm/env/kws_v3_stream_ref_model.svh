// =============================================================================
// UVM Component: Independent STR1 Stream Reference Model (Oracle)
// Derives expected compact 16B records & terminal summary strictly from
// accepted kws_v3_str1_req_txn and read-only frozen kws_v3_stream_fixture_obj.
// =============================================================================

`uvm_analysis_imp_decl(_rm_req)

class kws_v3_stream_ref_model extends uvm_component;
  `uvm_component_utils(kws_v3_stream_ref_model)

  uvm_analysis_imp_rm_req #(kws_v3_str1_req_txn, kws_v3_stream_ref_model) req_imp;
  uvm_analysis_port       #(kws_v3_ring_record_txn)                       expected_rec_ap;
  uvm_analysis_port       #(kws_v3_session_summary_txn)                   expected_sum_ap;

  kws_v3_stream_fixture_obj active_fixture;
  kws_v3_session_collector  collector_ref;

  int unsigned predicted_records   = 0;
  int unsigned predicted_summaries = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    req_imp         = new("req_imp", this);
    expected_rec_ap = new("expected_rec_ap", this);
    expected_sum_ap = new("expected_sum_ap", this);
  endfunction

  virtual function void write_rm_req(kws_v3_str1_req_txn req);
    kws_v3_session_summary_txn exp_sum = kws_v3_session_summary_txn::type_id::create("exp_sum_txn");
    exp_sum.task_seq = req.task_seq;
    exp_sum.task_id  = req.task_id;

    // Independent architectural pre-checks before numerical stream prediction
    if (!req.model_published || req.task_generation != req.active_model_generation) begin
      exp_sum.result_error          = kws_soc_pkg::ERR_IDENTITY;
      exp_sum.check_exact_error     = 1'b1;
      exp_sum.published_count       = 0;
      exp_sum.check_published_count = 1'b1;
    end else if (!req.audio_valid || req.task_flags != kws_soc_pkg::TASK_FLAG_STREAM ||
                 req.desc_bytes != kws_soc_pkg::DESC_BYTES) begin
      exp_sum.result_error          = kws_soc_pkg::ERR_DESCRIPTOR;
      exp_sum.check_exact_error     = 1'b1;
      exp_sum.published_count       = 0;
      exp_sum.check_published_count = 1'b1;
    end else if (req.expect_clean_numerical_stream) begin
      if (active_fixture == null)
        `uvm_fatal("REF_NO_FIXTURE", "Clean numerical stream requested without frozen fixture")
      exp_sum.result_error          = kws_soc_pkg::ERR_NONE;
      exp_sum.check_exact_error     = 1'b1;
      exp_sum.published_count       = req.expected_record_count;
      exp_sum.check_published_count = 1'b1;

      for (int unsigned r = 0; r < req.expected_record_count; r++) begin
        int unsigned g_idx = req.fixture_record_offset + r;
        kws_v3_ring_record_txn rec = kws_v3_ring_record_txn::type_id::create("exp_ring_rec");
        rec.task_seq     = req.task_seq;
        rec.producer_idx = r;
        rec.window_end   = active_fixture.gold_frames[g_idx][30:0];
        rec.startup      = active_fixture.gold_startup[g_idx];
        for (int b = 0; b < 12; b++)
          rec.logits[b] = signed'(active_fixture.gold_logits[g_idx * 12 + b]);
        predicted_records++;
        expected_rec_ap.write(rec);
      end
    end else begin
      // Fault-injected / cancelled session: use registered architectural error contract
      exp_sum.check_exact_error     = (collector_ref != null) && collector_ref.has_exp_err_by_seq.exists(req.task_seq) ?
                                      collector_ref.has_exp_err_by_seq[req.task_seq] : 1'b0;
      exp_sum.result_error          = (collector_ref != null) && collector_ref.exp_err_by_seq.exists(req.task_seq) ?
                                      collector_ref.exp_err_by_seq[req.task_seq] : 32'd0;
      exp_sum.published_count       = 0;
      exp_sum.check_published_count = 1'b0;
    end

    predicted_summaries++;
    expected_sum_ap.write(exp_sum);
  endfunction
endclass
