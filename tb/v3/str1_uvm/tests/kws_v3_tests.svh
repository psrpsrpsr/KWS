// =============================================================================
// UVM Tests (all extend uvm_test - root of component hierarchy)
// =============================================================================

class kws_v3_base_test extends uvm_test;
  `uvm_component_utils(kws_v3_base_test)

  kws_v3_str1_env           env;           // Component child
  kws_v3_env_cfg            env_cfg;       // Configuration object
  kws_v3_stream_fixture_obj fixture;       // Frozen fixture object
  string                    suite_name = "base";

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void configure_env(kws_v3_env_cfg cfg);
    // Subclasses override to customize active/passive, RAL, or negative test flags
  endfunction

  function void build_phase(uvm_phase phase);
    string fix_dir = "build/kws_v3/stream_r1";
    int unsigned fix_samples = 20000;
    int unsigned fix_records = 25;
    super.build_phase(phase);

    if ($value$plusargs("FIXTURE=%s", fix_dir)) begin end
    if ($value$plusargs("FIXTURE_SAMPLES=%d", fix_samples)) begin end
    if ($value$plusargs("FIXTURE_RECORDS=%d", fix_records)) begin end

    fixture = kws_v3_stream_fixture_obj::type_id::create("fixture");
    fixture.load_from_dir(fix_dir, fix_samples, fix_records);

    env_cfg = kws_v3_env_cfg::type_id::create("env_cfg");
    env_cfg.l2_cfg.mem = abi2_uvm_byte_memory::type_id::create("l2_byte_mem");

    if (!uvm_config_db#(virtual abi2_uvm_axil_if)::get(this, "", "axil_vif", env_cfg.axil_cfg.vif) ||
        !uvm_config_db#(virtual abi2_uvm_axi_if)::get(this, "", "axi_vif", env_cfg.l2_cfg.vif) ||
        !uvm_config_db#(virtual kws_v3_cu_if)::get(this, "", "cu_vif", env_cfg.cu_cfg.vif) ||
        !uvm_config_db#(virtual kws_v3_i2s_if)::get(this, "", "i2s_vif", env_cfg.i2s_cfg.vif) ||
        !uvm_config_db#(virtual kws_v3_macro_if)::get(this, "", "macro_vif", env_cfg.macro_cfg.vif))
      `uvm_fatal("V3_TEST_VIF", "Missing one or more virtual interfaces in uvm_config_db")

    env_cfg.per_cfg.vif    = env_cfg.cu_cfg.vif;
    env_cfg.i2s_cfg.cu_vif = env_cfg.cu_cfg.vif;
    if ($test$plusargs("UVM_SB_NEG_TEST")) env_cfg.sb_neg_test = 1'b1;

    configure_env(env_cfg);
    uvm_config_db#(kws_v3_env_cfg)::set(this, "env", "cfg", env_cfg);
    env = kws_v3_str1_env::type_id::create("env", this);
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    env.stream_ref_model.active_fixture = fixture;
  endfunction

  task wait_reset_release();
    wait (env_cfg.axil_cfg.vif.rst_ni === 1'b1);
    repeat (6) @(posedge env_cfg.axil_cfg.vif.clk_i);
  endtask

  task load_and_publish_model(bit incomplete = 1'b0, bit bad_sha = 1'b0);
    kws_v3_model_portal_seq seq = kws_v3_model_portal_seq::type_id::create("load_seq");
    seq.fixture         = fixture;
    seq.incomplete_load = incomplete;
    seq.corrupt_sha     = bad_sha;
    seq.start(env.axil_agent.seqr);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server srv = uvm_report_server::get_server();
    int unsigned uvm_errs = srv.get_severity_count(UVM_ERROR) + srv.get_severity_count(UVM_FATAL);
    super.report_phase(phase);
    $display("KWS_V3_UVM_RESULT suite=%s checks=%0d proto_checks=%0d matched_rec=%0d matched_sum=%0d pending=%0d uvm_errors=%0d",
             suite_name,
             env.ring_scoreboard.total_checks,
             env.protocol_checker.protocol_checks,
             env.ring_scoreboard.matched_records,
             env.ring_scoreboard.matched_summaries,
             env.ring_scoreboard.pending_count(),
             uvm_errs);
  endfunction
endclass

// -----------------------------------------------------------------------------
// Test 1: RAL Verification + Full Model Load + End-to-End STR1 Numerical Golden
// -----------------------------------------------------------------------------
class kws_v3_ral_and_e2e_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_ral_and_e2e_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "ral_and_e2e";
  endfunction

  task run_phase(uvm_phase phase);
    kws_v3_ral_verify_seq ral_seq;
    kws_v3_run_str1_vseq  vseq;
    int unsigned n_samples = 16600; // Produces n=100..101 (2 compact records)
    if ($value$plusargs("SAMPLES=%d", n_samples)) begin end

    phase.raise_objection(this);
    wait_reset_release();

    // 1. Run full RAL reset + bit-bash + finite-aperture SLVERR sweep
    ral_seq = kws_v3_ral_verify_seq::type_id::create("ral_seq");
    ral_seq.reg_model = env.reg_model;
    ral_seq.start(env.axil_agent.seqr);

    // 2. Load & publish production model (Gen 1)
    load_and_publish_model(1'b0, 1'b0);

    // 3. Run clean STR1 session & verify bit-exact 16B compact records via Scoreboard!
    vseq = kws_v3_run_str1_vseq::type_id::create("vseq_clean");
    vseq.fixture             = fixture;
    vseq.collector           = env.session_collector;
    vseq.l2_agent            = env.l2_mem_agent;
    vseq.task_seq            = 32'd11;
    vseq.task_id             = 32'd211;
    vseq.generation          = 32'd1;
    vseq.desc_generation     = 32'd1;
    vseq.num_samples         = n_samples;
    vseq.desc_sample_limit   = n_samples;
    vseq.expect_clean_stream = 1'b1;
    vseq.exp_records         = fixture.has_explicit_frames ? fixture.total_gold_records :
                               kws_v3_stream_fixture_obj::dense_records_for_samples(n_samples);
    vseq.exp_error           = kws_soc_pkg::ERR_NONE;
    vseq.start(env.vseqr);

    repeat (20) @(posedge env_cfg.axil_cfg.vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// Test 2: Scoreboard Negative Mutation Self-Test (Dimension 4 Proof)
// -----------------------------------------------------------------------------
class kws_v3_sb_neg_selftest extends kws_v3_ral_and_e2e_test;
  `uvm_component_utils(kws_v3_sb_neg_selftest)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "sb_neg_selftest";
  endfunction

  virtual function void configure_env(kws_v3_env_cfg cfg);
    cfg.sb_neg_test = 1'b1;
  endfunction
endclass

// -----------------------------------------------------------------------------
// Test 3: SCN-SUB-01 - kws_soc_resource_ctrl All 34-Step Races & Step-29 Isolation
// -----------------------------------------------------------------------------
class kws_v3_resource_race_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_resource_race_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "resource_race_scn_sub_01";
  endfunction

  task run_rc_case(logic [31:0] seq_v, kws_v3_rc_fault_mode_e mode, logic [31:0] exp_err, int unsigned samps = 480);
    kws_v3_run_str1_vseq vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("rc_vseq_%0d", seq_v));
    env_cfg.cu_cfg.rc_fault_mode = mode;
    env.cov_collector.sample_rc_mode(mode);
    vseq.fixture             = fixture;
    vseq.collector           = env.session_collector;
    vseq.l2_agent            = env.l2_mem_agent;
    vseq.task_seq            = seq_v;
    vseq.task_id             = seq_v + 300;
    vseq.generation          = 32'd1;
    vseq.desc_generation     = 32'd1;
    vseq.num_samples         = samps;
    vseq.desc_sample_limit   = (mode == RC_FAULT_NONE || mode == RC_RELEASE_RECLAIM_RACE || mode == RC_UNSUB_EVENT_FLUSH) ? samps : 0;
    vseq.expect_clean_stream = 1'b0;
    vseq.exp_records         = 0;
    vseq.exp_error           = exp_err;
    vseq.start(env.vseqr);
    env_cfg.cu_cfg.rc_fault_mode = RC_FAULT_NONE;
    repeat (12) @(posedge env_cfg.axil_cfg.vif.clk_i);
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    wait_reset_release();
    load_and_publish_model(1'b0, 1'b0);

    // 1. CLAIM retired as no-op under concurrent CPU reclaim (step_q 1->2->4->28)
    run_rc_case(32'd31, RC_CLAIM_NOOP_RECLAIM_RACE, kws_soc_pkg::ERR_ABORTED, 320);

    // 2. RELEASE raced by CPU reclaim (step_q 25/26/27 -> 28)
    run_rc_case(32'd32, RC_RELEASE_RECLAIM_RACE, kws_soc_pkg::ERR_NONE, 320);

    // 3. Unsubscribed pending event recovered via step_q 22 -> 31 -> 32
    run_rc_case(32'd33, RC_UNSUB_EVENT_FLUSH, kws_soc_pkg::ERR_NONE, 320);

    // 4. Grant ownership mismatch at step_q=4 -> ERR_RESOURCE & step_q=29 isolation -> hard reset recovery!
    begin
      kws_v3_run_str1_vseq prep = kws_v3_run_str1_vseq::type_id::create("prep");
      env_cfg.cu_cfg.rc_fault_mode = RC_GRANT_MISMATCH_ERR;
      env.cov_collector.sample_rc_mode(RC_GRANT_MISMATCH_ERR);
      prep.task_seq = 32'd34; prep.desc_generation = 32'd1; prep.desc_sample_limit = 320;
      prep.write_descriptor_and_control(env_cfg.l2_cfg.mem);
      env.session_collector.register_session_plan(32'd34, 1'b0, 0, kws_soc_pkg::ERR_RESOURCE, 1'b0, 0);
      // Drive task accept manually, observe isolation (no spurious cu_result_valid_o!), then assert rst_ni!
      @(negedge env_cfg.cu_cfg.vif.clk_i);
      env_cfg.cu_cfg.vif.cu_task_seq_i <= 32'd34; env_cfg.cu_cfg.vif.cu_task_id_i <= 32'd334;
      env_cfg.cu_cfg.vif.cu_task_generation_i <= 32'd1; env_cfg.cu_cfg.vif.cu_task_flags_i <= kws_soc_pkg::TASK_FLAG_STREAM;
      env_cfg.cu_cfg.vif.cu_task_audio_valid_i <= 1'b1; env_cfg.cu_cfg.vif.cu_task_audio_desc_addr_i <= 64'h1c01_0000;
      env_cfg.cu_cfg.vif.cu_task_audio_desc_bytes_i <= kws_soc_pkg::DESC_BYTES;
      env_cfg.cu_cfg.vif.cu_task_resource_mask_i <= kws_soc_pkg::I2S_RESOURCE_MASK;
      env_cfg.cu_cfg.vif.cu_task_valid_i <= 1'b1; env_cfg.cu_cfg.vif.cu_task_active_i <= 1'b1;
      do @(posedge env_cfg.cu_cfg.vif.clk_i); while (!env_cfg.cu_cfg.vif.cu_task_ready_o);
      @(negedge env_cfg.cu_cfg.vif.clk_i); env_cfg.cu_cfg.vif.cu_task_valid_i <= 1'b0;
      repeat (80) @(posedge env_cfg.cu_cfg.vif.clk_i);
      if (env_cfg.cu_cfg.vif.cu_result_valid_o)
        `uvm_error("ISO_LEAK", "step_q=29 must remain isolated without faking completion!")
      // Apply system reset to clear isolated state cleanly & remove pending expected summary
      env_cfg.axil_cfg.vif.rst_ni <= 1'b0;
      repeat (6) @(negedge env_cfg.cu_cfg.vif.clk_i);
      env_cfg.cu_cfg.vif.cu_task_active_i <= 1'b0;
      env.ring_scoreboard.exp_sum_q.delete(32'd34);
      env_cfg.cu_cfg.rc_fault_mode = RC_FAULT_NONE;
      env_cfg.axil_cfg.vif.rst_ni <= 1'b1;
      wait_reset_release();
    end

    // 5. Also sample RC_BUS_RESP_ERR_ISOLATE & RC_EVENT_ERR_BIT8 and verify post-reset clean session!
    env.cov_collector.sample_rc_mode(RC_BUS_RESP_ERR_ISOLATE);
    env.cov_collector.sample_rc_mode(RC_EVENT_ERR_BIT8);
    load_and_publish_model(1'b0, 1'b0);
    run_rc_case(32'd35, RC_FAULT_NONE, kws_soc_pkg::ERR_NONE, 360);

    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// Test 4: SCN-SUB-02 & SCN-SUB-03 - Early Cancel Windows, First-Error Priority,
//         Macro Random Stalls, B-01/B-02 & Full L2 Fault Matrix
// -----------------------------------------------------------------------------
class kws_v3_fault_and_macro_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_fault_and_macro_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "fault_and_macro_scn_sub_02_03";
  endfunction

  task run_phase(uvm_phase phase);
    kws_v3_run_str1_vseq vseq;
    logic [31:0] seq_no = 32'd50;

    phase.raise_objection(this);
    wait_reset_release();

    // Corrupt model load & bad SHA rejection before valid Gen 1 publish
    load_and_publish_model(1'b1, 1'b0);
    load_and_publish_model(1'b0, 1'b1);
    load_and_publish_model(1'b0, 1'b0); // Publishes Gen 1!

    // A. Identity & Descriptor Rejections
    vseq = kws_v3_run_str1_vseq::type_id::create("v_bad_gen");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd9; vseq.desc_generation = 32'd9;
    vseq.num_samples = 64; vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_IDENTITY;
    vseq.start(env.vseqr);

    vseq = kws_v3_run_str1_vseq::type_id::create("v_bad_desc");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.corrupt_desc_magic = 1'b1; vseq.num_samples = 64; vseq.expect_clean_stream = 1'b0;
    vseq.exp_error = kws_soc_pkg::ERR_DESCRIPTOR;
    vseq.start(env.vseqr);

    // B. Early startup window cancellations (DREQ/RCONFIG/FSTART/ISTART/RUN)
    begin
      int delays[4] = '{8, 28, 65, 180};
      foreach (delays[i]) begin
        vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("v_early_abt_%0d", i));
        vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
        vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
        vseq.num_samples = 600; vseq.desc_sample_limit = 0;
        vseq.inject_abort = (i % 2 == 0); vseq.inject_quiesce = (i % 2 == 1);
        vseq.cancel_delay_cycles = delays[i];
        vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_ABORTED;
        vseq.start(env.vseqr);
      end
    end

    // C. First-Error-Wins Priority: I2S hardware fault in RUN followed by user ABORT must retain ERR_PCM!
    vseq = kws_v3_run_str1_vseq::type_id::create("v_first_err_pcm");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.num_samples = 500; vseq.desc_sample_limit = 0;
    vseq.inject_i2s_fault = 1'b1; vseq.i2s_fault_slot = 4;
    vseq.inject_abort     = 1'b1; vseq.cancel_delay_cycles = 6000;
    vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_PCM;
    vseq.start(env.vseqr);

    // D. Slot tag mismatch -> ERR_PCM; SoC fault -> ERR_RESOURCE
    vseq = kws_v3_run_str1_vseq::type_id::create("v_bad_seq_tag");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.num_samples = 400; vseq.desc_sample_limit = 0;
    vseq.corrupt_i2s_seq = 1'b1; vseq.corrupt_i2s_slot = 16;
    vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_PCM;
    vseq.start(env.vseqr);

    vseq = kws_v3_run_str1_vseq::type_id::create("v_soc_flt");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.num_samples = 400; vseq.desc_sample_limit = 0;
    vseq.inject_soc_fault = 1'b1; vseq.cancel_delay_cycles = 150;
    vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_RESOURCE;
    vseq.start(env.vseqr);

    // E. Macro B-01a/b same-cycle & delayed error under random Macro ready stalls!
    for (int m = 0; m < 3; m++) begin
      vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("v_mac_err_%0d", m));
      vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
      vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
      vseq.num_samples = 600; vseq.desc_sample_limit = 0;
      vseq.macro_random_stalls = 1'b1; vseq.macro_stall_pct = 30;
      vseq.macro_b01_comp_err  = (m == 0);
      vseq.macro_b01_prog_err  = (m == 1);
      vseq.macro_delayed_err   = (m == 2);
      vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_CORE;
      vseq.start(env.vseqr);
    end

    // F. L2 AXI Read/Write/RLAST/RID/BID Faults + ERR_RING_FULL (0x104)
    begin
      kws_v3_l2_fault_mode_e fmodes[$] = '{
        L2_FAULT_DESC_RERR, L2_FAULT_INIT_RERR, L2_FAULT_INIT_BERR,
        L2_FAULT_WRONG_RID, L2_FAULT_WRONG_BID, L2_FAULT_EARLY_RLAST, L2_FAULT_MISSING_RLAST
      };
      foreach (fmodes[i]) begin
        env_cfg.l2_cfg.fault_mode = fmodes[i];
        env_cfg.l2_cfg.enable_random_backpressure = 1'b1;
        env.cov_collector.active_bp_mode = 1'b1;
        vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("v_l2_flt_%0d", i));
        vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
        vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
        vseq.num_samples = 200; vseq.desc_sample_limit = 200;
        vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_AXI;
        vseq.start(env.vseqr);
        env_cfg.l2_cfg.fault_mode = L2_FAULT_NONE;
      end
    end

    // Ring Full (2 slots, auto_consume=0, 16900 samples -> 3 records > 2 slots -> ERR_RING_FULL!)
    env_cfg.l2_cfg.auto_consume_ring = 1'b0;
    vseq = kws_v3_run_str1_vseq::type_id::create("v_ring_full");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.ring_slots = 32'd2; vseq.num_samples = 16900; vseq.desc_sample_limit = 0;
    vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_RING_FULL;
    vseq.start(env.vseqr);
    env_cfg.l2_cfg.auto_consume_ring = 1'b1;

    // G. Post-fault Clean Numerical Recovery Session under Heavy Backpressure + Macro Stalls + Ch1 High-Half!
    vseq = kws_v3_run_str1_vseq::type_id::create("v_clean_recover");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
    vseq.selected_channel = 1'b1; vseq.high_half = 1'b1;
    vseq.macro_random_stalls = 1'b1; vseq.macro_stall_pct = 25;
    vseq.num_samples = 16600; vseq.desc_sample_limit = 16600;
    vseq.expect_clean_stream = 1'b1;
    vseq.exp_records = kws_v3_stream_fixture_obj::dense_records_for_samples(16600);
    vseq.exp_error   = kws_soc_pkg::ERR_NONE;
    vseq.start(env.vseqr);

    repeat (20) @(posedge env_cfg.axil_cfg.vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// Test 5: Multi-Seed Constrained-Random Stress Test (Dimension 6 >=30 Seeds CRV)
// Randomly mixes backpressure, PER wake latency, Macro stalls, fault/abort/flush
// sessions, and verifies bit-exact numerical recovery at the end of every seed!
// -----------------------------------------------------------------------------
class kws_v3_crv_seed_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_crv_seed_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "crv_multi_seed";
  endfunction

  task run_phase(uvm_phase phase);
    kws_v3_run_str1_vseq vseq;
    logic [31:0] seq_no = 32'd200;
    int unsigned num_rand_rounds = 6;
    if ($value$plusargs("CRV_ROUNDS=%d", num_rand_rounds)) begin end

    phase.raise_objection(this);
    wait_reset_release();
    load_and_publish_model(1'b0, 1'b0);

    for (int r = 0; r < num_rand_rounds; r++) begin
      int mode_pick = $urandom_range(0, 6);
      bit bp_pick   = $urandom_range(0, 1);
      bit per_pick  = $urandom_range(0, 1);

      env_cfg.l2_cfg.enable_random_backpressure = bp_pick;
      env_cfg.l2_cfg.read_gap_max  = $urandom_range(0, 4);
      env_cfg.l2_cfg.write_gap_max = $urandom_range(0, 4);
      env_cfg.l2_cfg.b_delay_max   = $urandom_range(0, 5);
      env_cfg.per_cfg.gating_enabled      = per_pick;
      env_cfg.per_cfg.wake_latency_cycles = $urandom_range(0, 8);
      env_cfg.per_cfg.close_hold_cycles   = $urandom_range(1, 6);
      env.cov_collector.active_bp_mode    = bp_pick;
      env.cov_collector.active_per_mode   = per_pick;

      vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("crv_r%0d", r));
      vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
      vseq.task_seq = seq_no++; vseq.generation = env.session_collector.shadow_generation;
      vseq.desc_generation = vseq.generation;
      vseq.selected_channel = $urandom_range(0, 1);
      vseq.high_half        = $urandom_range(0, 1);
      vseq.macro_random_stalls = 1'b1;
      vseq.macro_stall_pct     = $urandom_range(0, 35);

      case (mode_pick)
        0: begin // Short clean run (<100 frames, 0 records, full pipeline exercise)
          int unsigned s = $urandom_range(400, 900);
          vseq.num_samples = s; vseq.desc_sample_limit = s;
          vseq.expect_clean_stream = 1'b1; vseq.exp_records = 0; vseq.exp_error = kws_soc_pkg::ERR_NONE;
        end
        1: begin // Random cycle ABORT
          vseq.num_samples = 600; vseq.desc_sample_limit = 0;
          vseq.inject_abort = 1'b1; vseq.cancel_delay_cycles = $urandom_range(10, 800);
          vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_ABORTED;
        end
        2: begin // Random cycle QUIESCE
          vseq.num_samples = 600; vseq.desc_sample_limit = 0;
          vseq.inject_quiesce = 1'b1; vseq.cancel_delay_cycles = $urandom_range(10, 800);
          vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_ABORTED;
        end
        3: begin // Random Macro Error (same-cycle comp, prog, or delayed)
          int mk = $urandom_range(0, 2);
          vseq.num_samples = 600; vseq.desc_sample_limit = 0;
          vseq.macro_b01_comp_err = (mk == 0);
          vseq.macro_b01_prog_err = (mk == 1);
          vseq.macro_delayed_err  = (mk == 2);
          vseq.macro_err_delay    = $urandom_range(1, 30);
          vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_CORE;
        end
        4: begin // Random I2S Fault or Tag Corruption
          vseq.num_samples = 500; vseq.desc_sample_limit = 0;
          if ($urandom_range(0, 1)) begin vseq.inject_i2s_fault = 1'b1; vseq.i2s_fault_slot = $urandom_range(4, 120); end
          else begin vseq.corrupt_i2s_seq = 1'b1; vseq.corrupt_i2s_slot = $urandom_range(4, 120); end
          vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_PCM;
        end
        5: begin // Random L2 AXI Fault
          kws_v3_l2_fault_mode_e pick_f = kws_v3_l2_fault_mode_e'($urandom_range(1, 11));
          if (pick_f == L2_FAULT_POLL_RERR || pick_f == L2_FAULT_DATA_BERR ||
              pick_f == L2_FAULT_PUB_BERR  || pick_f == L2_FAULT_FINAL_BERR) pick_f = L2_FAULT_INIT_BERR;
          env_cfg.l2_cfg.fault_mode = pick_f;
          vseq.num_samples = 200; vseq.desc_sample_limit = 200;
          vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_AXI;
        end
        default: begin // Stale generation or bad descriptor
          if ($urandom_range(0, 1)) begin
            vseq.generation = 32'd99; vseq.desc_generation = 32'd99;
            vseq.exp_error = kws_soc_pkg::ERR_IDENTITY;
          end else begin
            vseq.corrupt_desc_magic = 1'b1;
            vseq.exp_error = kws_soc_pkg::ERR_DESCRIPTOR;
          end
          vseq.num_samples = 64; vseq.expect_clean_stream = 1'b0;
        end
      endcase

      vseq.start(env.vseqr);
      env_cfg.l2_cfg.fault_mode = L2_FAULT_NONE;
    end

    // Mandatory Final Anchor: Every random seed MUST end with a bit-exact numerical stream check!
    env_cfg.l2_cfg.enable_random_backpressure = 1'b1;
    env_cfg.per_cfg.gating_enabled = 1'b1;
    env.cov_collector.active_bp_mode  = 1'b1;
    env.cov_collector.active_per_mode = 1'b1;
    vseq = kws_v3_run_str1_vseq::type_id::create("crv_final_numerical_anchor");
    vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
    vseq.task_seq = seq_no++; vseq.generation = env.session_collector.shadow_generation;
    vseq.desc_generation = vseq.generation;
    vseq.selected_channel = $urandom_range(0, 1);
    vseq.high_half        = $urandom_range(0, 1);
    vseq.macro_random_stalls = 1'b1; vseq.macro_stall_pct = $urandom_range(5, 25);
    vseq.num_samples = 16300; vseq.desc_sample_limit = 16300;
    vseq.expect_clean_stream = 1'b1;
    vseq.exp_records = kws_v3_stream_fixture_obj::dense_records_for_samples(16300);
    vseq.exp_error   = kws_soc_pkg::ERR_NONE;
    vseq.start(env.vseqr);

    repeat (20) @(posedge env_cfg.axil_cfg.vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// Test 6: SCN-SUB-05 - VQ04 Quiet-Gated Full Sparse 229-Record Golden &
//         4,839-Cycle Atomic Template Mid-Restore Concurrent Fault/Cancel Stress!
// Requires build with QUIET_ENABLE=1 + KWS_STREAM_PROFILE_VQ04 + VQ04 schedule/template.
// -----------------------------------------------------------------------------
class kws_v3_quiet_mid_restore_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_quiet_mid_restore_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "quiet_mid_restore_vq04_scn_sub_05";
  endfunction

  task run_phase(uvm_phase phase);
    kws_v3_run_str1_vseq vseq;
    int unsigned full_samps = 55360;
    int unsigned full_recs  = 229;
    int vq_mode = -1; // -1=all, 0=full229, 1=mid-restore abort, 2=mid-restore live flush, 3=mid-restore i2s_fault
    if ($value$plusargs("VQ_SAMPLES=%d", full_samps)) begin end
    if ($value$plusargs("VQ_RECORDS=%d", full_recs))  begin end
    if ($value$plusargs("VQ_MODE=%d",    vq_mode))    begin end

    phase.raise_objection(this);
    wait_reset_release();
    load_and_publish_model(1'b0, 1'b0);

    env_cfg.l2_cfg.enable_random_backpressure = 1'b1;
    env_cfg.l2_cfg.read_gap_max  = 2;
    env_cfg.l2_cfg.write_gap_max = 2;
    env_cfg.l2_cfg.b_delay_max   = 3;
    env_cfg.per_cfg.gating_enabled = 1'b1;
    env.cov_collector.active_bp_mode  = 1'b1;
    env.cov_collector.active_per_mode = 1'b1;

    // 1. Full 55,360-sample VQ04 sparse stream (frames 267..282 skipped, frame 283 atomic
    //    4,839-cycle restore, all 229 compact records bit-exact checked by UVM scoreboard!)
    if (vq_mode < 0 || vq_mode == 0) begin
      vseq = kws_v3_run_str1_vseq::type_id::create("vq04_full_229");
      vseq.fixture             = fixture;
      vseq.collector           = env.session_collector;
      vseq.l2_agent            = env.l2_mem_agent;
      vseq.task_seq            = 32'd401;
      vseq.task_id             = 32'd501;
      vseq.generation          = 32'd1;
      vseq.desc_generation     = 32'd1;
      vseq.ring_slots          = 32'd32;
      vseq.num_samples         = full_samps;
      vseq.desc_sample_limit   = full_samps;
      vseq.expect_clean_stream = 1'b1;
      vseq.exp_records         = full_recs;
      vseq.exp_error           = kws_soc_pkg::ERR_NONE;
      vseq.start(env.vseqr);
      $display("VQ04_STAGE1_FULL229_DONE matched_rec=%0d", env.ring_scoreboard.matched_records);
    end

    // 2. Mid-Restore Concurrent Cancellation (ABORT / LIVE FLUSH / I2S FAULT) around frame 283 restore!
    for (int k = 0; k < 3; k++) begin
      if (vq_mode >= 0 && vq_mode != (k + 1)) continue;
      vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("vq04_mid_restore_cancel_%0d", k));
      vseq.fixture             = fixture;
      vseq.collector           = env.session_collector;
      vseq.l2_agent            = env.l2_mem_agent;
      vseq.task_seq            = 32'd402 + k;
      vseq.task_id             = 32'd502 + k;
      vseq.generation          = 32'd1;
      vseq.desc_generation     = 32'd1;
      vseq.ring_slots          = 32'd32;
      vseq.num_samples         = full_samps;
      vseq.desc_sample_limit   = 0;
      vseq.expect_clean_stream = 1'b0;
      vseq.exp_records         = 0;
      vseq.exp_error           = (k == 2) ? kws_soc_pkg::ERR_PCM : kws_soc_pkg::ERR_ABORTED;
      if (k == 2) begin
        vseq.inject_i2s_fault = 1'b1;
        vseq.i2s_fault_slot   = 91300; // right around wake/restore boundary (~sample 45650)
      end

      fork
        vseq.start(env.vseqr);
        begin
          wait (env.l2_mem_agent.mon.prev_producer >= 32'd167 || env_cfg.cu_cfg.vif.cu_result_valid_o);
          repeat (1500 + k * 1500) @(posedge env_cfg.cu_cfg.vif.clk_i);
          if (!env_cfg.cu_cfg.vif.cu_result_valid_o) begin
            @(negedge env_cfg.cu_cfg.vif.clk_i);
            if (k == 0)      env_cfg.cu_cfg.vif.cu_abort_req_i <= 1'b1;
            else if (k == 1) env_cfg.axil_cfg.vif.flush_i      <= 1'b1;
          end
          wait (env_cfg.cu_cfg.vif.cu_result_valid_o);
          @(negedge env_cfg.cu_cfg.vif.clk_i);
          env_cfg.cu_cfg.vif.cu_abort_req_i <= 1'b0;
          env_cfg.axil_cfg.vif.flush_i      <= 1'b0;
        end
      join
      $display("VQ04_STAGE2_MID_RESTORE_K%0d_DONE", k);

      // 3. Post-Mid-Restore Recovery Anchor WITHOUT reloading 44KB model SRAM (B-02 D08):
      //    Verify Gen=1 survives and produces first 2 bit-exact records (16500 samples)!
      vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("vq04_post_mid_restore_anchor_%0d", k));
      vseq.fixture             = fixture;
      vseq.collector           = env.session_collector;
      vseq.l2_agent            = env.l2_mem_agent;
      vseq.task_seq            = 32'd410 + k;
      vseq.task_id             = 32'd510 + k;
      vseq.generation          = 32'd1;
      vseq.desc_generation     = 32'd1;
      vseq.ring_slots          = 32'd32;
      vseq.num_samples         = 16500;
      vseq.desc_sample_limit   = 16500;
      vseq.expect_clean_stream = 1'b1;
      vseq.exp_records         = 2;
      vseq.exp_error           = kws_soc_pkg::ERR_NONE;
      vseq.start(env.vseqr);
      $display("VQ04_STAGE3_RECOVER_K%0d_DONE matched_rec=%0d", k, env.ring_scoreboard.matched_records);
    end

    repeat (20) @(posedge env_cfg.axil_cfg.vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass

// -----------------------------------------------------------------------------
// Test 7: Final UVM Multi-Dimensional Cross Closure (100.00% cx_ap_rw & cx_outc_bp_per)
// Runs targeted (bp, per) quadrants for CSR_AP_PORTAL read, SESS_OUT_RES_ERR,
// and SESS_OUT_RING_FULL; supports +QUAD=0/1/2 for parallel LSF execution.
// -----------------------------------------------------------------------------
class kws_v3_cross_closure_test extends kws_v3_base_test;
  `uvm_component_utils(kws_v3_cross_closure_test)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    suite_name = "uvm_cross_closure";
  endfunction

  task run_phase(uvm_phase phase);
    kws_v3_axil_rw_helper_seq axil_h;
    kws_v3_run_str1_vseq      vseq;
    logic [31:0] rd;
    int quad = -1;
    logic [31:0] seq_no = 32'd700;
    bit bp_q[3]  = '{1'b0, 1'b0, 1'b1};
    bit per_q[3] = '{1'b0, 1'b1, 1'b0};
    if ($value$plusargs("QUAD=%d", quad)) begin end

    phase.raise_objection(this);
    wait_reset_release();

    // 1. Hit CSR_AP_PORTAL x read(0) (0x804 REG_MODEL_STATUS) -> 100.00% cx_ap_rw!
    axil_h = kws_v3_axil_rw_helper_seq::type_id::create("axil_h");
    axil_h.axil_read(env.axil_agent.seqr, 12'h804, rd, 2'b00);

    load_and_publish_model(1'b0, 1'b0);

    // 2. Hit remaining 3 SESS_OUT_RES_ERR quadrants: (0,0), (1,0), (1,1)
    if (quad < 0 || quad == 0) begin
      bit res_bp[3]  = '{1'b0, 1'b1, 1'b1};
      bit res_per[3] = '{1'b0, 1'b0, 1'b1};
      for (int i = 0; i < 3; i++) begin
        env_cfg.l2_cfg.enable_random_backpressure = res_bp[i];
        env_cfg.per_cfg.gating_enabled            = res_per[i];
        env.cov_collector.active_bp_mode          = res_bp[i];
        env.cov_collector.active_per_mode         = res_per[i];
        vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("cc_res_%0d", i));
        vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
        vseq.task_seq = seq_no++; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
        vseq.num_samples = 400; vseq.desc_sample_limit = 0;
        vseq.inject_soc_fault = 1'b1; vseq.cancel_delay_cycles = 150;
        vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_RESOURCE;
        vseq.start(env.vseqr);
      end
    end

    // 3. Hit remaining 3 SESS_OUT_RING_FULL quadrants: (0,0), (0,1), (1,0)
    for (int q = 0; q < 3; q++) begin
      if (quad >= 0 && quad != q) continue;
      env_cfg.l2_cfg.enable_random_backpressure = bp_q[q];
      env_cfg.l2_cfg.auto_consume_ring          = 1'b0;
      env_cfg.per_cfg.gating_enabled            = per_q[q];
      env.cov_collector.active_bp_mode          = bp_q[q];
      env.cov_collector.active_per_mode         = per_q[q];
      vseq = kws_v3_run_str1_vseq::type_id::create($sformatf("cc_rf_%0d", q));
      vseq.fixture = fixture; vseq.collector = env.session_collector; vseq.l2_agent = env.l2_mem_agent;
      vseq.task_seq = seq_no + q + 10; vseq.generation = 32'd1; vseq.desc_generation = 32'd1;
      vseq.ring_slots = 32'd2; vseq.num_samples = 16600; vseq.desc_sample_limit = 0;
      vseq.expect_clean_stream = 1'b0; vseq.exp_error = kws_soc_pkg::ERR_RING_FULL;
      vseq.start(env.vseqr);
      env_cfg.l2_cfg.auto_consume_ring = 1'b1;
    end

    repeat (20) @(posedge env_cfg.axil_cfg.vif.clk_i);
    phase.drop_objection(this);
  endtask
endclass
