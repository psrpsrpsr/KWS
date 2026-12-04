// =============================================================================
// UVM Components: KWS V3 Asynchronous I2S Stream Agent (Sequencer, Driver, Monitor)
// Obeys stalled-payload rules across i2s_clk_i; coordinates active/fault in sys_clk_i.
// =============================================================================

class kws_v3_i2s_sequencer extends uvm_sequencer #(kws_v3_i2s_item);
  `uvm_component_utils(kws_v3_i2s_sequencer)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass

class kws_v3_i2s_driver extends uvm_driver #(kws_v3_i2s_item);
  `uvm_component_utils(kws_v3_i2s_driver)
  kws_v3_i2s_cfg cfg;
  virtual kws_v3_i2s_if vif;
  virtual kws_v3_cu_if  cu_vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_i2s_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null || cfg.cu_vif == null)
      `uvm_fatal("I2S_DRV_CFG", "Missing kws_v3_i2s_cfg or interfaces")
    vif    = cfg.vif;
    cu_vif = cfg.cu_vif;
  endfunction

  task drive_stream(kws_v3_i2s_item req);
    longint unsigned retired_slots = 0;
    cu_vif.sim_i2s_src_count   <= 64'd0;
    cu_vif.sim_i2s_src_drained <= 1'b0;
    vif.i2s_valid_i            <= 1'b0;
    vif.i2s_fault_i            <= 1'b0;
    vif.tb_gate_i2s_clk        <= 1'b0;

    // Wait until CU starts I2S or aborts before start
    wait ((cu_vif.sim_i2s_src_run || cu_vif.cu_result_valid_o || !vif.rst_ni));
    if (!vif.rst_ni || cu_vif.cu_result_valid_o) begin
      cu_vif.sim_i2s_src_drained <= 1'b1;
      return;
    end

    vif.i2s_active_i <= 1'b1;

    for (int n = 0; n < req.num_samples * 2; n++) begin
      logic [15:0] samp;
      logic        ch;
      logic [31:0] slot_word;
      logic [31:0] use_seq;

      if (cu_vif.sim_i2s_src_stop || cu_vif.cu_result_valid_o || !vif.rst_ni) break;

      if (req.inject_i2s_fault && n == req.fault_at_slot) begin
        @(negedge vif.sys_clk_i);
        vif.i2s_fault_i <= 1'b1;
        repeat (3) @(posedge vif.sys_clk_i);
        @(negedge vif.sys_clk_i);
        vif.i2s_fault_i <= 1'b0;
        break;
      end

      if (req.inject_clk_loss && n == req.clk_loss_at_slot) begin
        vif.tb_gate_i2s_clk <= 1'b1;
        @(negedge vif.sys_clk_i);
        vif.i2s_fault_i <= 1'b1;
        repeat (4) @(posedge vif.sys_clk_i);
        @(negedge vif.sys_clk_i);
        vif.i2s_fault_i     <= 1'b0;
        vif.tb_gate_i2s_clk <= 1'b0;
        break;
      end

      if (req.inter_slot_idle_max > 0) begin
        int unsigned gap = $urandom_range(0, req.inter_slot_idle_max);
        repeat (gap) @(negedge vif.i2s_clk_i);
      end

      ch   = n[0];
      samp = ((n >> 1) < req.pcm_payload.size()) ? req.pcm_payload[n >> 1] : 16'd0;
      if (ch == req.selected_channel)
        slot_word = req.high_half ? {samp, 16'h0000} : {16'h0000, samp};
      else
        slot_word = 32'hcafe_1234;

      use_seq = (req.corrupt_seq_tag && n == req.corrupt_at_slot) ? (cu_vif.sim_i2s_src_seq + 32'd7) : cu_vif.sim_i2s_src_seq;

      @(negedge vif.i2s_clk_i);
      if (cu_vif.sim_i2s_src_stop || !vif.rst_ni) break;
      vif.i2s_seq_i     <= use_seq;
      vif.i2s_channel_i <= ch;
      vif.i2s_data_i    <= slot_word;
      vif.i2s_valid_i   <= 1'b1;

      do @(posedge vif.i2s_clk_i); while (!vif.i2s_ready_o && !cu_vif.sim_i2s_src_stop && vif.rst_ni);
      if (vif.i2s_valid_i && vif.i2s_ready_o) begin
        retired_slots++;
        cu_vif.sim_i2s_src_count <= retired_slots;
      end
      @(negedge vif.i2s_clk_i);
      vif.i2s_valid_i <= 1'b0;
    end

    repeat (4) @(negedge vif.i2s_clk_i);
    cu_vif.sim_i2s_src_drained <= 1'b1;
    wait (cu_vif.sim_i2s_src_stop || !vif.rst_ni || cu_vif.cu_result_valid_o);
    @(negedge vif.sys_clk_i);
    vif.i2s_active_i <= 1'b0;
  endtask

  task run_phase(uvm_phase phase);
    vif.i2s_data_i       <= '0;
    vif.i2s_seq_i        <= '0;
    vif.i2s_channel_i    <= 1'b0;
    vif.i2s_valid_i      <= 1'b0;
    vif.i2s_active_i     <= 1'b0;
    vif.i2s_fault_i      <= 1'b0;
    vif.tb_gate_i2s_clk  <= 1'b0;
    cu_vif.sim_i2s_src_count   <= '0;
    cu_vif.sim_i2s_src_drained <= 1'b1;
    forever begin
      kws_v3_i2s_item req;
      seq_item_port.get_next_item(req);
      drive_stream(req);
      seq_item_port.item_done();
    end
  endtask
endclass

class kws_v3_i2s_monitor extends uvm_monitor;
  `uvm_component_utils(kws_v3_i2s_monitor)
  kws_v3_i2s_cfg cfg;
  virtual kws_v3_i2s_if vif;
  uvm_analysis_port #(kws_v3_i2s_obs_item) observed_ap;
  int unsigned accepted_slots = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    observed_ap = new("observed_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_i2s_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("I2S_MON_CFG", "Missing kws_v3_i2s_cfg")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    fork
      forever begin
        @(vif.src_mon_cb);
        if (vif.src_mon_cb.rst_ni === 1'b1 && vif.src_mon_cb.i2s_valid_i && vif.src_mon_cb.i2s_ready_o) begin
          kws_v3_i2s_obs_item obs = kws_v3_i2s_obs_item::type_id::create("i2s_slot_obs");
          obs.seq16          = vif.src_mon_cb.i2s_seq_i[15:0];
          obs.channel        = vif.src_mon_cb.i2s_channel_i;
          obs.raw_slot       = vif.src_mon_cb.i2s_data_i;
          obs.is_fault_event = 1'b0;
          accepted_slots++;
          observed_ap.write(obs);
        end
      end
      forever begin
        bit prev_flt = 0;
        @(vif.sys_mon_cb);
        if (vif.sys_mon_cb.rst_ni === 1'b1 && vif.sys_mon_cb.i2s_fault_i && !prev_flt) begin
          kws_v3_i2s_obs_item obs = kws_v3_i2s_obs_item::type_id::create("i2s_flt_obs");
          obs.is_fault_event = 1'b1;
          observed_ap.write(obs);
        end
        prev_flt = (vif.sys_mon_cb.rst_ni === 1'b1) && vif.sys_mon_cb.i2s_fault_i;
      end
    join
  endtask
endclass

class kws_v3_i2s_agent extends uvm_agent;
  `uvm_component_utils(kws_v3_i2s_agent)
  kws_v3_i2s_cfg       cfg;
  kws_v3_i2s_sequencer seqr;
  kws_v3_i2s_driver    drv;
  kws_v3_i2s_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_i2s_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("I2S_AGT_CFG", "Missing kws_v3_i2s_cfg")
    is_active = cfg.is_active;
    uvm_config_db#(kws_v3_i2s_cfg)::set(this, "*", "cfg", cfg);
    mon = kws_v3_i2s_monitor::type_id::create("mon", this);
    if (is_active == UVM_ACTIVE) begin
      seqr = kws_v3_i2s_sequencer::type_id::create("seqr", this);
      drv  = kws_v3_i2s_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (is_active == UVM_ACTIVE)
      drv.seq_item_port.connect(seqr.seq_item_export);
  endfunction
endclass
