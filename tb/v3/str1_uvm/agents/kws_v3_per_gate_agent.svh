// =============================================================================
// UVM Components: KWS V3 PER Root Clock-Gate Agent (4-Phase Responder & Monitor)
// Models CLOSED -> OPENING -> OPEN -> CLOSING root clock transitions.
// =============================================================================

class kws_v3_per_gate_driver extends uvm_component;
  `uvm_component_utils(kws_v3_per_gate_driver)
  kws_v3_per_gate_cfg cfg;
  virtual kws_v3_cu_if vif;
  kws_v3_per_phase_e phase_state = PER_PH_CLOSED;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_per_gate_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("PER_DRV_CFG", "Missing kws_v3_per_gate_cfg")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    int unsigned cnt = 0;
    forever begin
      @(posedge vif.clk_i);
      if (!vif.rst_ni) begin
        phase_state = cfg.gating_enabled ? PER_PH_CLOSED : PER_PH_OPEN;
        vif.per_clk_ready_i <= !cfg.gating_enabled;
        cnt = 0;
      end else if (!cfg.gating_enabled) begin
        phase_state = PER_PH_OPEN;
        vif.per_clk_ready_i <= 1'b1;
      end else begin
        case (phase_state)
          PER_PH_CLOSED: begin
            vif.per_clk_ready_i <= 1'b0;
            if (vif.per_wake_req_o || !vif.per_sleep_ok_o) begin
              if (cfg.wake_latency_cycles == 0) begin
                phase_state = PER_PH_OPEN;
                vif.per_clk_ready_i <= 1'b1;
              end else begin
                phase_state = PER_PH_OPENING;
                cnt = cfg.wake_latency_cycles - 1;
              end
            end
          end
          PER_PH_OPENING: begin
            if (cnt == 0) begin
              phase_state = PER_PH_OPEN;
              vif.per_clk_ready_i <= 1'b1;
            end else cnt--;
          end
          PER_PH_OPEN: begin
            vif.per_clk_ready_i <= 1'b1;
            if (!vif.per_wake_req_o && vif.per_sleep_ok_o) begin
              phase_state = PER_PH_CLOSING;
              cnt = cfg.close_hold_cycles;
            end
          end
          PER_PH_CLOSING: begin
            // New wake request during CLOSING must wait for clean close -> reopen!
            if (cnt == 0) begin
              phase_state = PER_PH_CLOSED;
              vif.per_clk_ready_i <= 1'b0;
            end else begin
              cnt--;
              if (cnt == 1) vif.per_clk_ready_i <= 1'b0;
            end
          end
        endcase
      end
    end
  endtask
endclass

class kws_v3_per_gate_monitor extends uvm_monitor;
  `uvm_component_utils(kws_v3_per_gate_monitor)
  kws_v3_per_gate_cfg cfg;
  virtual kws_v3_cu_if vif;
  uvm_analysis_port #(kws_v3_cu_obs_item) observed_ap;
  kws_v3_per_phase_e observed_phase = PER_PH_CLOSED;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    observed_ap = new("observed_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_per_gate_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("PER_MON_CFG", "Missing kws_v3_per_gate_cfg")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    bit prev_rdy = 0;
    forever begin
      @(vif.mon_cb);
      if (vif.mon_cb.rst_ni === 1'b1) begin
        if (vif.mon_cb.per_clk_ready_i)
          observed_phase = (vif.mon_cb.per_sleep_ok_o && !vif.mon_cb.per_wake_req_o) ? PER_PH_CLOSING : PER_PH_OPEN;
        else
          observed_phase = vif.mon_cb.per_wake_req_o ? PER_PH_OPENING : PER_PH_CLOSED;

        if (vif.mon_cb.per_wake_req_o && !prev_rdy && !vif.mon_cb.per_clk_ready_i) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("per_phase_obs");
          obs.kind = CU_OBS_PER_WAKE;
          obs.per_phase = observed_phase;
          observed_ap.write(obs);
        end
        prev_rdy = vif.mon_cb.per_clk_ready_i;
      end
    end
  endtask
endclass

class kws_v3_per_gate_agent extends uvm_agent;
  `uvm_component_utils(kws_v3_per_gate_agent)
  kws_v3_per_gate_cfg     cfg;
  kws_v3_per_gate_driver  drv;
  kws_v3_per_gate_monitor mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_per_gate_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("PER_AGT_CFG", "Missing kws_v3_per_gate_cfg")
    is_active = cfg.is_active;
    uvm_config_db#(kws_v3_per_gate_cfg)::set(this, "*", "cfg", cfg);
    mon = kws_v3_per_gate_monitor::type_id::create("mon", this);
    if (is_active == UVM_ACTIVE)
      drv = kws_v3_per_gate_driver::type_id::create("drv", this);
  endfunction
endclass
