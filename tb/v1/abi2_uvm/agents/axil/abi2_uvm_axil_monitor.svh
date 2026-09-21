class abi2_uvm_axil_monitor extends uvm_monitor;
  `uvm_component_utils(abi2_uvm_axil_monitor)
  abi2_uvm_axil_cfg cfg;
  virtual abi2_uvm_axil_if vif;
  uvm_analysis_port #(abi2_uvm_axil_observation) observed_ap;
  abi2_uvm_axil_observation aw_q[$], w_q[$], writes_q[$], reads_q[$];
  longint unsigned cycle_count, next_uid;
  int unsigned epoch;
  int unsigned aw_count, w_count, ar_count, b_count, r_count;
  int unsigned request_count, visible_count, reset_count, checks;
  int unsigned aw_first_count, w_first_count, same_cycle_count;
  int unsigned aw_stall_cycles, w_stall_cycles, ar_stall_cycles;
  int unsigned b_stall_cycles, r_stall_cycles, cancelled_channels;
  bit was_reset, b_seen, r_seen;
  bit aw_stalled, w_stalled, ar_stalled, b_stalled, r_stalled;
  logic [14:0] held_aw, held_ar;
  logic [35:0] held_w;
  logic [1:0] held_b;
  logic [33:0] held_r;
  function new(string name, uvm_component parent);
    super.new(name,parent); observed_ap=new("observed_ap",this);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_axil_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("AXIL_CFG", "Missing monitor cfg")
    if (cfg.vif == null) `uvm_fatal("AXIL_CFG", "Missing monitor vif")
    vif=cfg.vif;
  endfunction
  function int unsigned pending_count();
    return aw_q.size()+w_q.size()+writes_q.size()+reads_q.size();
  endfunction
  function void publish(abi2_uvm_axil_observation source,
                        abi2_uvm_axil_event_kind kind);
    abi2_uvm_axil_observation snapshot;
    snapshot=abi2_uvm_axil_observation::type_id::create("snapshot");
    snapshot.copy(source); snapshot.event_kind=kind;
    // Each publication has a fresh handle and will never be mutated here.
    observed_ap.write(snapshot);
  endfunction
  function void stable_checks();
    if (aw_stalled) begin
      checks++;
      if (vif.monitor_cb.awvalid !== 1'b1 ||
          {vif.monitor_cb.awaddr,vif.monitor_cb.awprot} !== held_aw)
        `uvm_error("AXIL_AW_STABLE", "AW payload/VALID changed while stalled")
    end
    if (w_stalled) begin
      checks++;
      if (vif.monitor_cb.wvalid !== 1'b1 ||
          {vif.monitor_cb.wdata,vif.monitor_cb.wstrb} !== held_w)
        `uvm_error("AXIL_W_STABLE", "W payload/VALID changed while stalled")
    end
    if (ar_stalled) begin
      checks++;
      if (vif.monitor_cb.arvalid !== 1'b1 ||
          {vif.monitor_cb.araddr,vif.monitor_cb.arprot} !== held_ar)
        `uvm_error("AXIL_AR_STABLE", "AR payload/VALID changed while stalled")
    end
    if (b_stalled) begin
      checks++;
      if (vif.monitor_cb.bvalid !== 1'b1 || vif.monitor_cb.bresp !== held_b)
        `uvm_error("AXIL_B_STABLE", "B payload/VALID changed while stalled")
    end
    if (r_stalled) begin
      checks++;
      if (vif.monitor_cb.rvalid !== 1'b1 ||
          {vif.monitor_cb.rdata,vif.monitor_cb.rresp} !== held_r)
        `uvm_error("AXIL_R_STABLE", "R payload/VALID changed while stalled")
    end
    aw_stalled=vif.monitor_cb.awvalid && !vif.monitor_cb.awready;
    w_stalled=vif.monitor_cb.wvalid && !vif.monitor_cb.wready;
    ar_stalled=vif.monitor_cb.arvalid && !vif.monitor_cb.arready;
    b_stalled=vif.monitor_cb.bvalid && !vif.monitor_cb.bready;
    r_stalled=vif.monitor_cb.rvalid && !vif.monitor_cb.rready;
    held_aw={vif.monitor_cb.awaddr,vif.monitor_cb.awprot};
    held_w={vif.monitor_cb.wdata,vif.monitor_cb.wstrb};
    held_ar={vif.monitor_cb.araddr,vif.monitor_cb.arprot};
    held_b=vif.monitor_cb.bresp;
    held_r={vif.monitor_cb.rdata,vif.monitor_cb.rresp};
    if (aw_stalled) aw_stall_cycles++;
    if (w_stalled) w_stall_cycles++;
    if (ar_stalled) ar_stall_cycles++;
    if (b_stalled) b_stall_cycles++;
    if (r_stalled) r_stall_cycles++;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_observation obs, aw_part, w_part;
    forever begin
      @(vif.monitor_cb);
      cycle_count++;
      if (vif.monitor_cb.rst_ni !== 1'b1 || vif.monitor_cb.flush_i !== 1'b0) begin
        if (!was_reset) begin
          epoch++; reset_count++;
          obs=abi2_uvm_axil_observation::type_id::create("reset_event");
          obs.epoch=epoch; obs.cancelled_channels=pending_count();
          cancelled_channels+=obs.cancelled_channels;
          publish(obs,AXIL_RESET);
        end
        was_reset=1;
        aw_q.delete(); w_q.delete(); writes_q.delete(); reads_q.delete();
        b_seen=0; r_seen=0;
        aw_stalled=0; w_stalled=0; ar_stalled=0; b_stalled=0; r_stalled=0;
        continue;
      end
      was_reset=0;
      if ($isunknown({vif.monitor_cb.awvalid,vif.monitor_cb.awready,
          vif.monitor_cb.wvalid,vif.monitor_cb.wready,
          vif.monitor_cb.bvalid,vif.monitor_cb.bready,
          vif.monitor_cb.arvalid,vif.monitor_cb.arready,
          vif.monitor_cb.rvalid,vif.monitor_cb.rready}))
        `uvm_error("AXIL_CONTROL_X", "Unknown AXI-Lite control outside reset")
      stable_checks();
      if (vif.monitor_cb.awvalid && vif.monitor_cb.awready) begin
        aw_count++; checks++;
        if ($isunknown({vif.monitor_cb.awaddr,vif.monitor_cb.awprot}))
          `uvm_error("AXIL_AW_X", "Unknown accepted AW payload")
        obs=abi2_uvm_axil_observation::type_id::create("aw_capture");
        obs.addr=vif.monitor_cb.awaddr; obs.prot=vif.monitor_cb.awprot;
        obs.aw_cycle=cycle_count; aw_q.push_back(obs);
      end
      if (vif.monitor_cb.wvalid && vif.monitor_cb.wready) begin
        w_count++; checks++;
        if ($isunknown({vif.monitor_cb.wdata,vif.monitor_cb.wstrb}))
          `uvm_error("AXIL_W_X", "Unknown accepted W payload")
        obs=abi2_uvm_axil_observation::type_id::create("w_capture");
        obs.data=vif.monitor_cb.wdata; obs.strb=vif.monitor_cb.wstrb;
        obs.w_cycle=cycle_count; w_q.push_back(obs);
      end
      while (aw_q.size()!=0 && w_q.size()!=0) begin
        aw_part=aw_q.pop_front(); w_part=w_q.pop_front();
        obs=abi2_uvm_axil_observation::type_id::create("write_request");
        obs.copy(aw_part); obs.data=w_part.data; obs.strb=w_part.strb;
        obs.w_cycle=w_part.w_cycle; obs.epoch=epoch; obs.uid=next_uid++;
        obs.write=1; writes_q.push_back(obs); request_count++;
        if (obs.aw_cycle<obs.w_cycle) aw_first_count++;
        else if (obs.w_cycle<obs.aw_cycle) w_first_count++;
        else same_cycle_count++;
        publish(obs,AXIL_REQUEST);
      end
      if (vif.monitor_cb.arvalid && vif.monitor_cb.arready) begin
        ar_count++; checks++;
        if ($isunknown({vif.monitor_cb.araddr,vif.monitor_cb.arprot}))
          `uvm_error("AXIL_AR_X", "Unknown accepted AR payload")
        obs=abi2_uvm_axil_observation::type_id::create("read_request");
        obs.addr=vif.monitor_cb.araddr; obs.prot=vif.monitor_cb.arprot;
        obs.ar_cycle=cycle_count; obs.epoch=epoch; obs.uid=next_uid++;
        obs.write=0; reads_q.push_back(obs); request_count++;
        publish(obs,AXIL_REQUEST);
      end
      if (vif.monitor_cb.bvalid) begin
        if (writes_q.size()==0) `uvm_error("AXIL_UNEXPECTED_B", "B without paired AW/W")
        else begin
          obs=writes_q[0];
          if (!b_seen) begin
            checks++; visible_count++; b_seen=1;
            if ($isunknown(vif.monitor_cb.bresp)) `uvm_error("AXIL_B_X", "Unknown BRESP")
            obs.rsp=vif.monitor_cb.bresp; obs.visible_cycle=cycle_count;
            publish(obs,AXIL_RESPONSE_VISIBLE);
          end
          if (vif.monitor_cb.bready) begin
            b_count++; checks++; obs.handshake_cycle=cycle_count;
            obs.rsp=vif.monitor_cb.bresp;
            publish(obs,AXIL_RESPONSE_HANDSHAKE);
            obs=writes_q.pop_front(); b_seen=0;
          end
        end
      end
      if (vif.monitor_cb.rvalid) begin
        if (reads_q.size()==0) `uvm_error("AXIL_UNEXPECTED_R", "R without accepted AR")
        else begin
          obs=reads_q[0];
          if (!r_seen) begin
            checks++; visible_count++; r_seen=1;
            if ($isunknown({vif.monitor_cb.rdata,vif.monitor_cb.rresp}))
              `uvm_error("AXIL_R_X", "Unknown R payload")
            obs.rsp=vif.monitor_cb.rresp; obs.data_read=vif.monitor_cb.rdata;
            obs.visible_cycle=cycle_count; publish(obs,AXIL_RESPONSE_VISIBLE);
          end
          if (vif.monitor_cb.rready) begin
            r_count++; checks++; obs.handshake_cycle=cycle_count;
            obs.rsp=vif.monitor_cb.rresp; obs.data_read=vif.monitor_cb.rdata;
            publish(obs,AXIL_RESPONSE_HANDSHAKE);
            obs=reads_q.pop_front(); r_seen=0;
          end
        end
      end
    end
  endtask
endclass
