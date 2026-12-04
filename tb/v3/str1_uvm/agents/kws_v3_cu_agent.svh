// =============================================================================
// UVM Components: KWS V3 CU Agent (Sequencer, Driver + Reactive RM/I2S Slave, Monitor)
// =============================================================================

class kws_v3_cu_sequencer extends uvm_sequencer #(kws_v3_cu_task_item);
  `uvm_component_utils(kws_v3_cu_sequencer)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass

class kws_v3_cu_driver extends uvm_driver #(kws_v3_cu_task_item);
  `uvm_component_utils(kws_v3_cu_driver)
  kws_v3_cu_cfg cfg;
  virtual kws_v3_cu_if vif;

  // Simulated Resource Manager & I2S Peripheral state
  logic [31:0] mgr_seq;
  logic [31:0] mgr_grant;
  logic [31:0] evt_idx;
  logic [3:0]  evt_sub_mask;
  logic [31:0] src_seq;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_cu_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("CU_DRV_CFG", "Missing kws_v3_cu_cfg or virtual interface")
    vif = cfg.vif;
  endfunction

  task reset_signals();
    vif.cu_task_active_i      <= 1'b0;
    vif.cu_task_valid_i       <= 1'b0;
    vif.cu_task_seq_i         <= '0;
    vif.cu_task_id_i          <= '0;
    vif.cu_task_input_addr_i  <= '0;
    vif.cu_task_output_addr_i <= '0;
    vif.cu_task_input_bytes_i <= '0;
    vif.cu_task_output_capacity_i <= '0;
    vif.cu_task_resource_mask_i   <= '0;
    vif.cu_task_flags_i       <= '0;
    vif.cu_task_generation_i  <= '0;
    vif.cu_task_audio_valid_i <= 1'b0;
    vif.cu_task_audio_desc_addr_i  <= '0;
    vif.cu_task_audio_desc_bytes_i <= '0;
    vif.cu_result_ready_i     <= 1'b0;
    vif.cu_evt_valid_i        <= 1'b0;
    vif.cu_evt_id_i           <= '0;
    vif.cu_quiesce_req_i      <= 1'b0;
    vif.cu_reclaim_req_i      <= 1'b0;
    vif.cu_abort_req_i        <= 1'b0;
    vif.cu_soc_fault_i        <= 1'b0;
    vif.cu_awready_i          <= 1'b1;
    vif.cu_wready_i           <= 1'b1;
    vif.cu_bvalid_i           <= 1'b0;
    vif.cu_bresp_i            <= 2'b00;
    vif.cu_arready_i          <= 1'b1;
    vif.cu_rvalid_i           <= 1'b0;
    vif.cu_rdata_i            <= '0;
    vif.cu_rresp_i            <= 2'b00;
    vif.sim_i2s_src_run       <= 1'b0;
    vif.sim_i2s_src_stop      <= 1'b0;
    mgr_seq      = cfg.initial_mgr_seq;
    mgr_grant    = '0;
    evt_idx      = '0;
    evt_sub_mask = '0;
    src_seq      = cfg.initial_src_seq;
    vif.sim_i2s_src_seq <= src_seq;
  endtask

  // Reactive 32-bit AXI-Lite slave servicing cu_aw*/w*/ar* (Resource Manager + I2S CSRs)
  task run_reactive_ctrl_slave();
    logic aw_seen = 0, w_seen = 0;
    logic [31:0] aw_lat = 0, w_lat = 0;
    forever begin
      @(posedge vif.clk_i);
      if (!vif.rst_ni) begin
        aw_seen = 0; w_seen = 0;
        vif.cu_bvalid_i <= 1'b0;
        vif.cu_rvalid_i <= 1'b0;
        mgr_grant = '0; evt_sub_mask = '0;
        vif.sim_i2s_src_run <= 1'b0;
        vif.sim_i2s_src_stop <= 1'b0;
      end else begin
        if (vif.cu_awvalid_o && vif.cu_awready_i) begin aw_seen = 1; aw_lat = vif.cu_awaddr_o; end
        if (vif.cu_wvalid_o  && vif.cu_wready_i)  begin w_seen  = 1; w_lat  = vif.cu_wdata_o;  end

        if (aw_seen && w_seen && !vif.cu_bvalid_i) begin
          aw_seen = 0; w_seen = 0;
          vif.cu_bvalid_i <= 1'b1;
          vif.cu_bresp_i  <= (cfg.rc_fault_mode == RC_BUS_RESP_ERR_ISOLATE && aw_lat == 32'h1a107080) ? 2'b10 : 2'b00;
          case (aw_lat)
            32'h1a107080: begin // CLAIM
              if (cfg.rc_fault_mode == RC_CLAIM_NOOP_RECLAIM_RACE) begin
                // Simulate real SoC Resource Manager CPU RECLAIM winning concurrently:
                // manager asserts both quiesce_req and reclaim_req and retires CLAIM as no-op!
                vif.cu_quiesce_req_i <= 1'b1;
                vif.cu_reclaim_req_i <= 1'b1;
              end else begin
                mgr_grant = (cfg.rc_fault_mode == RC_GRANT_MISMATCH_ERR) ? 32'd0 : w_lat;
                mgr_seq   = mgr_seq + 32'd1;
              end
            end
            32'h1a107084: begin // RELEASE
              mgr_grant = 32'd0;
              if (cfg.rc_fault_mode == RC_RELEASE_RECLAIM_RACE) begin
                vif.cu_reclaim_req_i <= 1'b1;
              end
            end
            32'h1a107200: evt_idx = w_lat;
            32'h1a107208: begin // EVENT SUBSCRIBE(1) / UNSUBSCRIBE(2) / FLUSH(4)
              if (evt_idx >= 12 && evt_idx < 16) begin
                if (w_lat == 32'd1)      evt_sub_mask[evt_idx - 12] = 1'b1;
                else if (w_lat == 32'd2) evt_sub_mask[evt_idx - 12] = 1'b0;
                else if (w_lat == 32'd4) evt_sub_mask[evt_idx - 12] = 1'b0;
              end
            end
            32'h1a102250: begin // I2S START
              vif.sim_i2s_src_run  <= 1'b1;
              vif.sim_i2s_src_stop <= 1'b0;
              src_seq = src_seq + 32'd1;
              vif.sim_i2s_src_seq  <= src_seq;
            end
            32'h1a102248: begin // I2S STOP
              vif.sim_i2s_src_stop <= 1'b1;
              vif.sim_i2s_src_run  <= 1'b0;
            end
            default: ;
          endcase
        end

        if (vif.cu_bvalid_i && vif.cu_bready_o) begin
          vif.cu_bvalid_i <= 1'b0;
          vif.cu_bresp_i  <= 2'b00;
        end

        if (vif.cu_arvalid_o && vif.cu_arready_i && !vif.cu_rvalid_i) begin
          logic [31:0] rval = '0;
          case (vif.cu_araddr_o)
            32'h1a107090: rval = mgr_seq;
            32'h1a107088: rval = mgr_grant;
            32'h1a10708c: rval = 32'd0;
            32'h1a107204: begin // EVENT STATUS: bit10=supported, bit9=subscribed, bit8=err, [7:0]=pending_cnt
              if (cfg.rc_fault_mode == RC_EVENT_ERR_BIT8 && !vif.sim_i2s_src_run && vif.sim_i2s_src_stop)
                rval = 32'h0000_0500; // bit10=1, bit8=1 -> triggers step_q=22 -> 29!
              else if (cfg.rc_fault_mode == RC_UNSUB_EVENT_FLUSH && vif.sim_i2s_src_stop && evt_idx == 32'd12 && !evt_sub_mask[0]) begin
                // Simulate unsubscribed event with non-zero pending count [7:0]=1 -> triggers step_q=22 -> 31 -> 32!
                rval = 32'h0000_0401;
                cfg.rc_fault_mode = RC_FAULT_NONE; // clear after triggering recovery once
              end else begin
                rval = 32'h0000_0400 | (evt_sub_mask[evt_idx - 12] ? 32'h0000_0200 : 32'h0);
              end
            end
            32'h1a10720c: rval = 32'd0;
            32'h1a102254: rval = {31'b0, (vif.sim_i2s_src_run && !vif.sim_i2s_src_drained)};
            32'h1a102258: rval = vif.sim_i2s_src_count[31:0];
            32'h1a102260: rval = vif.sim_i2s_src_count[63:32];
            32'h1a10225c: rval = src_seq;
            default:      rval = 32'd0;
          endcase
          vif.cu_rvalid_i <= 1'b1;
          vif.cu_rdata_i  <= rval;
          vif.cu_rresp_i  <= 2'b00;
        end

        if (vif.cu_rvalid_i && vif.cu_rready_o) begin
          vif.cu_rvalid_i <= 1'b0;
        end
      end
    end
  endtask

  task drive_task_item(kws_v3_cu_task_item req);
    @(negedge vif.clk_i);
    wait (vif.rst_ni === 1'b1);
    vif.cu_task_seq_i         <= req.task_seq;
    vif.cu_task_id_i          <= req.task_id;
    vif.cu_task_generation_i  <= req.generation;
    vif.cu_task_flags_i       <= req.flags;
    vif.cu_task_audio_valid_i <= req.audio_valid;
    vif.cu_task_audio_desc_addr_i  <= req.desc_addr;
    vif.cu_task_audio_desc_bytes_i <= req.desc_bytes;
    vif.cu_task_resource_mask_i    <= req.resource_mask;
    vif.cu_task_valid_i       <= 1'b1;
    vif.cu_task_active_i      <= 1'b1;

    do @(posedge vif.clk_i); while (!vif.cu_task_ready_o && vif.rst_ni);
    @(negedge vif.clk_i);
    vif.cu_task_valid_i <= 1'b0;

    if (!vif.rst_ni) return;

    if (req.inject_abort || req.inject_quiesce || req.inject_reclaim || req.inject_soc_fault) begin
      fork
        begin : cancel_injector
          repeat (req.cancel_delay_cycles) begin
            @(posedge vif.clk_i);
            if (vif.cu_result_valid_o || !vif.rst_ni) break;
          end
          if (!vif.cu_result_valid_o && vif.rst_ni) begin
            @(negedge vif.clk_i);
            if (req.inject_abort)     vif.cu_abort_req_i   <= 1'b1;
            if (req.inject_quiesce)   vif.cu_quiesce_req_i <= 1'b1;
            if (req.inject_reclaim)   vif.cu_reclaim_req_i <= 1'b1;
            if (req.inject_soc_fault) vif.cu_soc_fault_i   <= 1'b1;
          end
          wait (vif.cu_result_valid_o || !vif.rst_ni);
        end
        begin : wait_completion
          wait (vif.cu_result_valid_o || !vif.rst_ni);
        end
      join_any
      disable fork;
    end else begin
      wait (vif.cu_result_valid_o || !vif.rst_ni);
    end

    if (vif.rst_ni && vif.cu_result_valid_o) begin
      @(negedge vif.clk_i);
      req.result_error = vif.cu_result_error_o;
      req.result_seq   = vif.cu_result_seq_o;
      req.result_id    = vif.cu_result_id_o;
      req.result_bytes = vif.cu_result_bytes_o;
      vif.cu_result_ready_i <= 1'b1;
      @(negedge vif.clk_i);
      vif.cu_result_ready_i <= 1'b0;
      vif.cu_task_active_i  <= 1'b0;
      vif.cu_abort_req_i    <= 1'b0;
      vif.cu_quiesce_req_i  <= 1'b0;
      vif.cu_reclaim_req_i  <= 1'b0;
      vif.cu_soc_fault_i    <= 1'b0;
    end
  endtask

  task run_phase(uvm_phase phase);
    reset_signals();
    fork
      run_reactive_ctrl_slave();
      forever begin
        kws_v3_cu_task_item req;
        seq_item_port.get_next_item(req);
        drive_task_item(req);
        seq_item_port.item_done();
      end
    join
  endtask
endclass

class kws_v3_cu_monitor extends uvm_monitor;
  `uvm_component_utils(kws_v3_cu_monitor)
  kws_v3_cu_cfg cfg;
  virtual kws_v3_cu_if vif;
  uvm_analysis_port #(kws_v3_cu_obs_item) observed_ap;

  longint unsigned cycle = 0;
  int unsigned accepted_tasks = 0;
  int unsigned completed_results = 0;
  int unsigned per_wake_events = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    observed_ap = new("observed_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_cu_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("CU_MON_CFG", "Missing kws_v3_cu_cfg or virtual interface")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    bit prev_wake = 0, prev_abort = 0, prev_quiesce = 0, prev_reclaim = 0, prev_soc_fault = 0;
    bit in_reset = 1;
    logic [31:0] last_aw = 0;
    logic [31:0] last_ar = 0;
    forever begin
      @(vif.mon_cb);
      cycle++;
      if (vif.mon_cb.rst_ni !== 1'b1) begin
        if (!in_reset) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_rst_obs");
          obs.kind = CU_OBS_RESET; obs.cycle = cycle;
          observed_ap.write(obs);
        end
        in_reset = 1;
        prev_wake = 0; prev_abort = 0; prev_quiesce = 0; prev_reclaim = 0; prev_soc_fault = 0;
      end else begin
        in_reset = 0;
        if (vif.mon_cb.cu_awvalid_o && vif.mon_cb.cu_awready_i) last_aw = vif.mon_cb.cu_awaddr_o;
        if (vif.mon_cb.cu_arvalid_o && vif.mon_cb.cu_arready_i) last_ar = vif.mon_cb.cu_araddr_o;

        if (vif.mon_cb.cu_task_valid_i && vif.mon_cb.cu_task_ready_o) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_task_obs");
          obs.kind          = CU_OBS_TASK_ACCEPT;
          obs.task_seq      = vif.mon_cb.cu_task_seq_i;
          obs.task_id       = vif.mon_cb.cu_task_id_i;
          obs.generation    = vif.mon_cb.cu_task_generation_i;
          obs.flags         = vif.mon_cb.cu_task_flags_i;
          obs.audio_valid   = vif.mon_cb.cu_task_audio_valid_i;
          obs.desc_addr     = vif.mon_cb.cu_task_audio_desc_addr_i;
          obs.desc_bytes    = vif.mon_cb.cu_task_audio_desc_bytes_i;
          obs.resource_mask = vif.mon_cb.cu_task_resource_mask_i;
          obs.cycle         = cycle;
          accepted_tasks++;
          observed_ap.write(obs);
        end

        if (vif.mon_cb.cu_result_valid_o && vif.mon_cb.cu_result_ready_i) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_res_obs");
          obs.kind         = CU_OBS_RESULT;
          obs.task_seq     = vif.mon_cb.cu_result_seq_o;
          obs.task_id      = vif.mon_cb.cu_result_id_o;
          obs.result_error = vif.mon_cb.cu_result_error_o;
          obs.cycle        = cycle;
          completed_results++;
          observed_ap.write(obs);
        end

        if (vif.mon_cb.cu_bvalid_i && vif.mon_cb.cu_bready_o) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_cw_obs");
          obs.kind  = CU_OBS_CTRL_WRITE;
          obs.addr  = last_aw;
          obs.resp  = vif.mon_cb.cu_bresp_i;
          obs.cycle = cycle;
          observed_ap.write(obs);
        end

        if (vif.mon_cb.cu_rvalid_i && vif.mon_cb.cu_rready_o) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_cr_obs");
          obs.kind  = CU_OBS_CTRL_READ;
          obs.addr  = last_ar;
          obs.data  = vif.mon_cb.cu_rdata_i;
          obs.resp  = vif.mon_cb.cu_rresp_i;
          obs.cycle = cycle;
          observed_ap.write(obs);
        end

        if (vif.mon_cb.per_wake_req_o && !prev_wake) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_wake_obs");
          obs.kind = CU_OBS_PER_WAKE; obs.cycle = cycle;
          per_wake_events++;
          observed_ap.write(obs);
        end
        prev_wake = vif.mon_cb.per_wake_req_o;

        if (vif.mon_cb.cu_abort_req_i && !prev_abort) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_abt_obs");
          obs.kind = CU_OBS_ABORT_REQ; obs.cycle = cycle; observed_ap.write(obs);
        end
        prev_abort = vif.mon_cb.cu_abort_req_i;

        if (vif.mon_cb.cu_quiesce_req_i && !prev_quiesce) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_qui_obs");
          obs.kind = CU_OBS_QUIESCE_REQ; obs.cycle = cycle; observed_ap.write(obs);
        end
        prev_quiesce = vif.mon_cb.cu_quiesce_req_i;

        if (vif.mon_cb.cu_reclaim_req_i && !prev_reclaim) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_rec_obs");
          obs.kind = CU_OBS_RECLAIM_REQ; obs.cycle = cycle; observed_ap.write(obs);
        end
        prev_reclaim = vif.mon_cb.cu_reclaim_req_i;

        if (vif.mon_cb.cu_soc_fault_i && !prev_soc_fault) begin
          kws_v3_cu_obs_item obs = kws_v3_cu_obs_item::type_id::create("cu_flt_obs");
          obs.kind = CU_OBS_SOC_FAULT; obs.cycle = cycle; observed_ap.write(obs);
        end
        prev_soc_fault = vif.mon_cb.cu_soc_fault_i;
      end
    end
  endtask
endclass

class kws_v3_cu_agent extends uvm_agent;
  `uvm_component_utils(kws_v3_cu_agent)
  kws_v3_cu_cfg       cfg;
  kws_v3_cu_sequencer seqr;
  kws_v3_cu_driver    drv;
  kws_v3_cu_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_cu_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("CU_AGT_CFG", "Missing kws_v3_cu_cfg")
    is_active = cfg.is_active;
    uvm_config_db#(kws_v3_cu_cfg)::set(this, "*", "cfg", cfg);
    mon = kws_v3_cu_monitor::type_id::create("mon", this);
    if (is_active == UVM_ACTIVE) begin
      seqr = kws_v3_cu_sequencer::type_id::create("seqr", this);
      drv  = kws_v3_cu_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (is_active == UVM_ACTIVE)
      drv.seq_item_port.connect(seqr.seq_item_export);
  endfunction
endclass
