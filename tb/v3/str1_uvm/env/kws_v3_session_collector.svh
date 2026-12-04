// =============================================================================
// UVM Component: Architectural Session Request & Actual Summary Collector
// Uses distinct typed uvm_analysis_imp_* ports per uvm-functional-verification.
// =============================================================================

`uvm_analysis_imp_decl(_sc_axil)
`uvm_analysis_imp_decl(_sc_cu)
`uvm_analysis_imp_decl(_sc_axi)

class kws_v3_session_collector extends uvm_component;
  `uvm_component_utils(kws_v3_session_collector)

  uvm_analysis_imp_sc_axil #(abi2_uvm_axil_observation, kws_v3_session_collector) axil_imp;
  uvm_analysis_imp_sc_cu   #(kws_v3_cu_obs_item,        kws_v3_session_collector) cu_imp;
  uvm_analysis_imp_sc_axi  #(abi2_uvm_axi_observation,  kws_v3_session_collector) axi_imp;

  uvm_analysis_port #(kws_v3_str1_req_txn)        req_ap;
  uvm_analysis_port #(kws_v3_session_summary_txn) actual_sum_ap;

  abi2_uvm_byte_memory frozen_desc_mem;

  // Architectural shadow of model portal state (including B-02 D08 flush retention)
  bit          shadow_published  = 1'b0;
  logic [31:0] shadow_generation = 32'd0;

  // Test-supplied expectation hints per task_seq for fault-injected sessions
  bit          expect_clean_by_seq    [logic [31:0]];
  int unsigned exp_records_by_seq     [logic [31:0]];
  int unsigned rec_offset_by_seq      [logic [31:0]];
  logic [31:0] exp_err_by_seq         [logic [31:0]];
  bit          has_exp_err_by_seq     [logic [31:0]];
  int unsigned act_records_by_seq     [logic [31:0]];

  int unsigned collected_requests  = 0;
  int unsigned collected_summaries = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    axil_imp      = new("axil_imp", this);
    cu_imp        = new("cu_imp", this);
    axi_imp       = new("axi_imp", this);
    req_ap        = new("req_ap", this);
    actual_sum_ap = new("actual_sum_ap", this);
  endfunction

  function void register_session_plan(
    logic [31:0] seq_v,
    bit          clean_stream,
    int unsigned exp_recs,
    logic [31:0] exp_err,
    bit          check_err = 1'b1,
    int unsigned rec_off = 0
  );
    expect_clean_by_seq[seq_v] = clean_stream;
    exp_records_by_seq[seq_v]  = exp_recs;
    rec_offset_by_seq[seq_v]   = rec_off;
    exp_err_by_seq[seq_v]      = exp_err;
    has_exp_err_by_seq[seq_v]  = check_err;
    act_records_by_seq[seq_v]  = 0;
  endfunction

  function void note_actual_record(logic [31:0] seq_v);
    if (!act_records_by_seq.exists(seq_v)) act_records_by_seq[seq_v] = 0;
    act_records_by_seq[seq_v]++;
  endfunction

  virtual function void write_sc_axil(abi2_uvm_axil_observation obs);
    if (obs.event_kind == AXIL_RESET) begin
      // Note: hard rst_ni clears model; live/idle flush_i preserves published & generation (B-02)
      return;
    end
    if (obs.event_kind == AXIL_RESPONSE_HANDSHAKE && obs.write && obs.rsp == 2'b00) begin
      if (obs.addr >= 12'h800 && obs.addr <= 12'h850) begin
        shadow_published = 1'b0;
      end else if ({20'b0, obs.addr} == kws_soc_pkg::CSR_MODEL_CONTROL) begin
        if (obs.data == kws_soc_pkg::CSR_MODEL_BEGIN) begin
          shadow_published = 1'b0;
        end else if (obs.data == kws_soc_pkg::CSR_MODEL_PUBLISH) begin
          shadow_published  = 1'b1;
          shadow_generation = shadow_generation + 32'd1;
        end
      end
    end
  endfunction

  virtual function void write_sc_cu(kws_v3_cu_obs_item obs);
    if (obs.kind == CU_OBS_RESET) begin
      shadow_published  = 1'b0;
      shadow_generation = 32'd0;
      return;
    end

    if (obs.kind == CU_OBS_TASK_ACCEPT) begin
      kws_v3_str1_req_txn req = kws_v3_str1_req_txn::type_id::create("str1_req_txn");
      req.task_seq                = obs.task_seq;
      req.task_id                 = obs.task_id;
      req.task_generation         = obs.generation;
      req.active_model_generation = shadow_generation;
      req.model_published         = shadow_published;
      req.audio_valid             = obs.audio_valid;
      req.task_flags              = obs.flags;
      req.desc_addr               = obs.desc_addr;
      req.desc_bytes              = obs.desc_bytes;
      req.desc_read_ok            = (frozen_desc_mem != null);

      if (frozen_desc_mem != null) begin
        for (int b = 0; b < 128; b++)
          req.raw_descriptor[b*8+:8] = frozen_desc_mem.read_byte(obs.desc_addr + b);
        req.ring_addr    = {32'd0, req.raw_descriptor[kws_soc_pkg::DESC_W_RING_LO*32+:32]};
        req.ring_slots   = req.raw_descriptor[kws_soc_pkg::DESC_W_RING_SLOTS*32+:32];
        req.control_addr = {32'd0, req.raw_descriptor[kws_soc_pkg::DESC_W_CONTROL_LO*32+:32]};
        req.sample_limit = req.raw_descriptor[kws_soc_pkg::DESC_W_SAMPLE_LIMIT*32+:32];
      end

      req.expect_clean_numerical_stream = expect_clean_by_seq.exists(obs.task_seq) ? expect_clean_by_seq[obs.task_seq] : 1'b0;
      req.expected_record_count         = exp_records_by_seq.exists(obs.task_seq)  ? exp_records_by_seq[obs.task_seq]  : 0;
      req.fixture_record_offset         = rec_offset_by_seq.exists(obs.task_seq)   ? rec_offset_by_seq[obs.task_seq]   : 0;
      collected_requests++;
      req_ap.write(req);
    end else if (obs.kind == CU_OBS_RESULT) begin
      kws_v3_session_summary_txn sum = kws_v3_session_summary_txn::type_id::create("act_sum_txn");
      sum.task_seq              = obs.task_seq;
      sum.task_id               = obs.task_id;
      sum.result_error          = obs.result_error;
      sum.check_exact_error     = 1'b1;
      sum.published_count       = act_records_by_seq.exists(obs.task_seq) ? act_records_by_seq[obs.task_seq] : 0;
      sum.check_published_count = expect_clean_by_seq.exists(obs.task_seq) ? expect_clean_by_seq[obs.task_seq] : 1'b0;
      collected_summaries++;
      actual_sum_ap.write(sum);
    end
  endfunction

  virtual function void write_sc_axi(abi2_uvm_axi_observation obs);
    // Reserved for additional bus-level correlation if needed
  endfunction
endclass
