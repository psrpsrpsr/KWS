// =============================================================================
// UVM Components: KWS V3 N32/M4 CIM Macro Agent (Backpressure & Fault Injector)
// =============================================================================

class kws_v3_macro_sequencer extends uvm_sequencer #(kws_v3_macro_item);
  `uvm_component_utils(kws_v3_macro_sequencer)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass

class kws_v3_macro_driver extends uvm_driver #(kws_v3_macro_item);
  `uvm_component_utils(kws_v3_macro_driver)
  kws_v3_macro_cfg cfg;
  virtual kws_v3_macro_if vif;

  bit          stalls_en  = 1'b0;
  int unsigned stall_pct  = 0;
  bit          arm_comp   = 1'b0;
  bit          arm_prog   = 1'b0;
  bit          arm_delay  = 1'b0;
  int unsigned delay_left = 0;
  logic [3:0]  inj_code   = 4'h5;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_macro_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("MAC_DRV_CFG", "Missing kws_v3_macro_cfg")
    vif = cfg.vif;
  endfunction

  function void clear_overrides();
    stalls_en = 0; stall_pct = 0;
    arm_comp = 0; arm_prog = 0; arm_delay = 0;
    vif.drv_stall_compute <= 1'b0;
    vif.drv_stall_global  <= 1'b0;
    vif.drv_suppress_rsp  <= 1'b0;
    vif.drv_inject_err    <= 1'b0;
    vif.drv_inject_code   <= 4'h0;
  endfunction

  task run_reactive_loop();
    forever begin
      @(negedge vif.clk_i);
      if (!vif.rst_ni) begin
        clear_overrides();
      end else begin
        if (stalls_en && stall_pct > 0) begin
          vif.drv_stall_compute <= ($urandom_range(0, 99) < stall_pct);
          vif.drv_stall_global  <= ($urandom_range(0, 99) < stall_pct);
        end else begin
          vif.drv_stall_compute <= 1'b0;
          vif.drv_stall_global  <= 1'b0;
        end

        // Same-cycle B-01a/b or delayed error injection
        vif.drv_inject_err <= 1'b0;
        if (arm_comp && vif.cim_en_o && vif.model_compute_ready) begin
          vif.drv_inject_err   <= 1'b1;
          vif.drv_inject_code  <= inj_code;
          vif.drv_suppress_rsp <= 1'b1;
          arm_comp = 0;
        end else if (arm_prog && vif.global_rw_en_o && vif.model_global_ready) begin
          vif.drv_inject_err   <= 1'b1;
          vif.drv_inject_code  <= inj_code;
          vif.drv_suppress_rsp <= 1'b1;
          arm_prog = 0;
        end else if (arm_delay && vif.cim_en_o && vif.compute_ready_i) begin
          if (delay_left == 0) begin
            vif.drv_inject_err   <= 1'b1;
            vif.drv_inject_code  <= inj_code;
            vif.drv_suppress_rsp <= 1'b1;
            arm_delay = 0;
          end else delay_left--;
        end
      end
    end
  endtask

  task run_phase(uvm_phase phase);
    clear_overrides();
    fork
      run_reactive_loop();
      forever begin
        kws_v3_macro_item req;
        seq_item_port.get_next_item(req);
        @(negedge vif.clk_i);
        vif.drv_suppress_rsp <= 1'b0;
        stalls_en  = req.enable_random_stalls;
        stall_pct  = req.stall_prob_pct;
        arm_comp   = req.arm_same_cycle_comp_err;
        arm_prog   = req.arm_same_cycle_prog_err;
        arm_delay  = req.arm_delayed_err;
        delay_left = req.err_after_computes;
        inj_code   = req.err_code;
        seq_item_port.item_done();
      end
    join
  endtask
endclass

class kws_v3_macro_monitor extends uvm_monitor;
  `uvm_component_utils(kws_v3_macro_monitor)
  kws_v3_macro_cfg cfg;
  virtual kws_v3_macro_if vif;
  uvm_analysis_port #(kws_v3_macro_obs_item) observed_ap;

  int unsigned program_count = 0;
  int unsigned compute_count = 0;
  int unsigned error_count   = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    observed_ap = new("observed_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_macro_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("MAC_MON_CFG", "Missing kws_v3_macro_cfg")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      if (vif.mon_cb.rst_ni === 1'b1) begin
        if (vif.mon_cb.global_rw_en_o && vif.mon_cb.global_ready_i && !vif.mon_cb.err_valid_i) begin
          kws_v3_macro_obs_item obs = kws_v3_macro_obs_item::type_id::create("mac_prog_obs");
          obs.is_program = 1'b1;
          program_count++;
          observed_ap.write(obs);
        end
        if (vif.mon_cb.cim_en_o && vif.mon_cb.compute_ready_i && !vif.mon_cb.err_valid_i) begin
          kws_v3_macro_obs_item obs = kws_v3_macro_obs_item::type_id::create("mac_comp_obs");
          obs.is_compute = 1'b1;
          compute_count++;
          observed_ap.write(obs);
        end
        if (vif.mon_cb.err_valid_i) begin
          kws_v3_macro_obs_item obs = kws_v3_macro_obs_item::type_id::create("mac_err_obs");
          obs.is_error = 1'b1;
          obs.err_code = vif.mon_cb.err_code_i;
          error_count++;
          observed_ap.write(obs);
        end
      end
    end
  endtask
endclass

class kws_v3_macro_agent extends uvm_agent;
  `uvm_component_utils(kws_v3_macro_agent)
  kws_v3_macro_cfg       cfg;
  kws_v3_macro_sequencer seqr;
  kws_v3_macro_driver    drv;
  kws_v3_macro_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_macro_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("MAC_AGT_CFG", "Missing kws_v3_macro_cfg")
    is_active = cfg.is_active;
    uvm_config_db#(kws_v3_macro_cfg)::set(this, "*", "cfg", cfg);
    mon = kws_v3_macro_monitor::type_id::create("mon", this);
    if (is_active == UVM_ACTIVE) begin
      seqr = kws_v3_macro_sequencer::type_id::create("seqr", this);
      drv  = kws_v3_macro_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (is_active == UVM_ACTIVE)
      drv.seq_item_port.connect(seqr.seq_item_export);
  endfunction
endclass
