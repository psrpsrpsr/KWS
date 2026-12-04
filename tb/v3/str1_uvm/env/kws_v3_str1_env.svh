// =============================================================================
// UVM Components: Virtual Sequencer & Reusable KWS V3 STR1 Environment (uvm_env)
// Supports both UVM_ACTIVE (IP/subsystem CRV) and UVM_PASSIVE (Full-SoC vertical reuse).
// =============================================================================

class kws_v3_virtual_sequencer extends uvm_sequencer #(uvm_sequence_item);
  `uvm_component_utils(kws_v3_virtual_sequencer)
  abi2_uvm_axil_sequencer  axil_seqr;
  kws_v3_cu_sequencer      cu_seqr;
  kws_v3_i2s_sequencer     i2s_seqr;
  kws_v3_macro_sequencer   macro_seqr;
  kws_v3_csr_reg_block     reg_model; // Object handle (not a component child)
  kws_v3_env_cfg           env_cfg;   // Object handle (not a component child)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass

class kws_v3_str1_env extends uvm_env;
  `uvm_component_utils(kws_v3_str1_env)

  // Configuration & RAL Object Handles (uvm_object - NOT component tree nodes)
  kws_v3_env_cfg           cfg;
  kws_v3_csr_reg_block     reg_model;
  kws_v3_axil_reg_adapter  reg_adapter;

  // Instantiated uvm_component Hierarchy Children
  abi2_uvm_axil_agent                    axil_agent;
  kws_v3_l2_reactive_agent               l2_mem_agent;
  kws_v3_cu_agent                        cu_agent;
  kws_v3_per_gate_agent                  per_gate_agent;
  kws_v3_i2s_agent                       i2s_agent;
  kws_v3_macro_agent                     macro_agent;
  kws_v3_virtual_sequencer               vseqr;
  kws_v3_session_collector               session_collector;
  kws_v3_stream_ref_model                stream_ref_model;
  kws_v3_ring_scoreboard                 ring_scoreboard;
  kws_v3_protocol_checker                protocol_checker;
  kws_v3_coverage_collector              cov_collector;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_env_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("ENV_CFG", "Missing kws_v3_env_cfg in config_db")

    uvm_config_db#(abi2_uvm_axil_cfg)::set(this,   "axil_agent",     "cfg", cfg.axil_cfg);
    uvm_config_db#(kws_v3_l2_cfg)::set(this,       "l2_mem_agent",   "cfg", cfg.l2_cfg);
    uvm_config_db#(kws_v3_cu_cfg)::set(this,       "cu_agent",       "cfg", cfg.cu_cfg);
    uvm_config_db#(kws_v3_per_gate_cfg)::set(this, "per_gate_agent", "cfg", cfg.per_cfg);
    uvm_config_db#(kws_v3_i2s_cfg)::set(this,      "i2s_agent",      "cfg", cfg.i2s_cfg);
    uvm_config_db#(kws_v3_macro_cfg)::set(this,    "macro_agent",    "cfg", cfg.macro_cfg);

    axil_agent        = abi2_uvm_axil_agent::type_id::create("axil_agent", this);
    l2_mem_agent      = kws_v3_l2_reactive_agent::type_id::create("l2_mem_agent", this);
    cu_agent          = kws_v3_cu_agent::type_id::create("cu_agent", this);
    per_gate_agent    = kws_v3_per_gate_agent::type_id::create("per_gate_agent", this);
    i2s_agent         = kws_v3_i2s_agent::type_id::create("i2s_agent", this);
    macro_agent       = kws_v3_macro_agent::type_id::create("macro_agent", this);
    vseqr             = kws_v3_virtual_sequencer::type_id::create("vseqr", this);

    session_collector = kws_v3_session_collector::type_id::create("session_collector", this);
    stream_ref_model  = kws_v3_stream_ref_model::type_id::create("stream_ref_model", this);
    ring_scoreboard   = kws_v3_ring_scoreboard::type_id::create("ring_scoreboard", this);
    protocol_checker  = kws_v3_protocol_checker::type_id::create("protocol_checker", this);
    cov_collector     = kws_v3_coverage_collector::type_id::create("cov_collector", this);

    ring_scoreboard.sb_neg_test = cfg.sb_neg_test;

    if (cfg.enable_ral) begin
      reg_model = kws_v3_csr_reg_block::type_id::create("reg_model");
      reg_model.build();
      reg_model.reset();
      reg_adapter = kws_v3_axil_reg_adapter::type_id::create("reg_adapter");
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);

    // Populate virtual sequencer handles
    vseqr.env_cfg   = cfg;
    vseqr.reg_model = reg_model;
    if (cfg.axil_cfg.is_active == UVM_ACTIVE)  vseqr.axil_seqr  = axil_agent.seqr;
    if (cfg.cu_cfg.is_active == UVM_ACTIVE)    vseqr.cu_seqr    = cu_agent.seqr;
    if (cfg.i2s_cfg.is_active == UVM_ACTIVE)   vseqr.i2s_seqr   = i2s_agent.seqr;
    if (cfg.macro_cfg.is_active == UVM_ACTIVE) vseqr.macro_seqr = macro_agent.seqr;

    // Connect RAL frontdoor with auto-predict
    if (cfg.enable_ral) begin
      if (cfg.axil_cfg.is_active == UVM_ACTIVE)
        reg_model.axil_map.set_sequencer(axil_agent.seqr, reg_adapter);
      reg_model.axil_map.set_auto_predict(1);
    end

    // Connect reference subsystem & scoreboard via distinct typed TLM endpoints
    session_collector.frozen_desc_mem = cfg.l2_cfg.mem;
    stream_ref_model.collector_ref    = session_collector;
    ring_scoreboard.collector_ref     = session_collector;

    axil_agent.mon.observed_ap.connect(session_collector.axil_imp);
    axil_agent.mon.observed_ap.connect(protocol_checker.axil_imp);
    axil_agent.mon.observed_ap.connect(cov_collector.axil_imp);

    cu_agent.mon.observed_ap.connect(session_collector.cu_imp);
    cu_agent.mon.observed_ap.connect(protocol_checker.cu_imp);
    cu_agent.mon.observed_ap.connect(cov_collector.cu_imp);

    l2_mem_agent.mon.axi_ap.connect(session_collector.axi_imp);
    l2_mem_agent.mon.axi_ap.connect(protocol_checker.axi_imp);
    l2_mem_agent.mon.record_ap.connect(ring_scoreboard.act_rec_imp);

    session_collector.req_ap.connect(stream_ref_model.req_imp);
    session_collector.actual_sum_ap.connect(ring_scoreboard.act_sum_imp);

    stream_ref_model.expected_rec_ap.connect(ring_scoreboard.exp_rec_imp);
    stream_ref_model.expected_sum_ap.connect(ring_scoreboard.exp_sum_imp);
  endfunction
endclass
