// =============================================================================
// UVM Components: KWS V3 64-bit AXI4 L2 Reactive Agent + STR1 Ring Consumer
// - Services descriptor reads, control reads/writes, and 16B compact ring writes.
// - Supports random AXI backpressure and all-beat protocol fault injection.
// - Monitor passively extracts every published 16B STR1 record on confirmed
//   producer B=OKAY retirement and broadcasts kws_v3_ring_record_txn!
// =============================================================================

class kws_v3_l2_reactive_driver extends uvm_component;
  `uvm_component_utils(kws_v3_l2_reactive_driver)
  kws_v3_l2_cfg cfg;
  virtual abi2_uvm_axi_if vif;

  typedef enum {IDLE, READ_DATA, WRITE_DATA, WRITE_RESP} axi_state_e;
  axi_state_e state = IDLE;

  // Consumer tracking for active session
  logic [31:0] current_task_seq = 0;
  logic [31:0] last_seen_prod   = 0;
  int unsigned consume_timer    = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_l2_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null || cfg.mem == null)
      `uvm_fatal("L2_DRV_CFG", "Missing kws_v3_l2_cfg or memory")
    vif = cfg.vif;
  endfunction

  function logic [31:0] mem_read_u32(longint unsigned addr);
    logic [31:0] v;
    for (int b = 0; b < 4; b++) v[b*8+:8] = cfg.mem.read_byte(addr + b);
    return v;
  endfunction

  function void mem_write_u32(longint unsigned addr, logic [31:0] v);
    for (int b = 0; b < 4; b++) void'(cfg.mem.write_byte(addr + b, v[b*8+:8]));
  endfunction

  function void arm_new_session(logic [31:0] seq_v);
    current_task_seq = seq_v;
    last_seen_prod   = 0;
    consume_timer    = 0;
  endfunction

  task run_phase(uvm_phase phase);
    longint unsigned address = 0;
    int unsigned count = 0, index = 0, delay_left = 0, extra_drain = 0;
    logic [63:0] held_read = 0;
    bit read_valid = 0;
    int write_kind = 0; // 1=INIT_OR_FINAL_CTRL, 2=PUBLISH_PROD, 3=RING_DATA
    int read_kind  = 0; // 1=DESC, 2=INIT_CTRL, 3=POLL_CTRL

    forever begin
      @(negedge vif.clk);
      if (vif.rst_n !== 1'b1) begin
        state = IDLE; read_valid = 0; delay_left = 0; extra_drain = 0;
        vif.arready <= 0; vif.awready <= 0; vif.rvalid <= 0; vif.wready <= 0; vif.bvalid <= 0;
        vif.rid <= 0; vif.rdata <= 0; vif.rresp <= 0; vif.rlast <= 0; vif.bid <= 0; vif.bresp <= 0;
      end else begin
        bit stall_ar = cfg.enable_random_backpressure && ($urandom_range(0, 3) == 0);
        bit stall_aw = cfg.enable_random_backpressure && ($urandom_range(0, 3) == 0);
        vif.arready <= (state == IDLE) && !stall_ar;
        vif.awready <= (state == IDLE) && !stall_aw;

        if (state == READ_DATA && !read_valid && delay_left == 0) begin
          held_read = cfg.mem.read_beat(address + index * 8);
          read_valid = 1;
        end

        vif.rvalid <= (state == READ_DATA && read_valid);
        vif.rdata  <= held_read;
        vif.rid    <= (state == READ_DATA && read_valid && cfg.fault_mode == L2_FAULT_WRONG_RID) ? 1'b1 : 1'b0;

        if (state == READ_DATA && read_valid) begin
          if ((cfg.fault_mode == L2_FAULT_DESC_RERR && read_kind == 1) ||
              (cfg.fault_mode == L2_FAULT_INIT_RERR && read_kind == 2) ||
              (cfg.fault_mode == L2_FAULT_POLL_RERR && read_kind == 3))
            vif.rresp <= 2'b10;
          else
            vif.rresp <= 2'b00;

          if (cfg.fault_mode == L2_FAULT_EARLY_RLAST && count > 1 && index == 0)
            vif.rlast <= 1'b1;
          else if (cfg.fault_mode == L2_FAULT_MISSING_RLAST && index == count - 1 && extra_drain == 0) begin
            vif.rlast <= 1'b0;
          end else if (extra_drain > 0) begin
            vif.rlast <= (extra_drain == 1);
          end else begin
            vif.rlast <= (index == count - 1);
          end
        end else begin
          vif.rresp <= 2'b00;
          vif.rlast <= 1'b0;
        end

        vif.wready <= (state == WRITE_DATA && delay_left == 0);
        vif.bvalid <= (state == WRITE_RESP && delay_left == 0);
        if (state == WRITE_RESP && delay_left == 0) begin
          vif.bid <= (cfg.fault_mode == L2_FAULT_WRONG_BID) ? 1'b1 : 1'b0;
          if ((cfg.fault_mode == L2_FAULT_INIT_BERR  && write_kind == 1 && last_seen_prod == 0) ||
              (cfg.fault_mode == L2_FAULT_FINAL_BERR && write_kind == 1 && last_seen_prod > 0)  ||
              (cfg.fault_mode == L2_FAULT_PUB_BERR   && write_kind == 2) ||
              (cfg.fault_mode == L2_FAULT_DATA_BERR  && write_kind == 3))
            vif.bresp <= 2'b10;
          else
            vif.bresp <= 2'b00;
        end else begin
          vif.bid   <= 1'b0;
          vif.bresp <= 2'b00;
        end

        // Automatic host ring consumer simulation (advances CTRL_CONSUMER at +CTRL_CONSUMER)
        if (cfg.auto_consume_ring && state == IDLE) begin
          logic [31:0] prod = mem_read_u32(cfg.active_ctrl_addr + kws_soc_pkg::CTRL_PRODUCER);
          logic [31:0] cons = mem_read_u32(cfg.active_ctrl_addr + kws_soc_pkg::CTRL_CONSUMER);
          if (prod > cons) begin
            if (consume_timer > 0) consume_timer--;
            else begin
              mem_write_u32(cfg.active_ctrl_addr + kws_soc_pkg::CTRL_CONSUMER, cons + 32'd1);
              consume_timer = cfg.consume_delay_cycles;
            end
          end
        end
      end

      @(vif.mon_cb);
      if (vif.mon_cb.rst_n !== 1'b1) begin
        state = IDLE; read_valid = 0; delay_left = 0; extra_drain = 0;
      end else begin
        if (delay_left != 0) delay_left--;
        case (state)
          IDLE: begin
            if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
              address = vif.mon_cb.araddr;
              count   = int'(vif.mon_cb.arlen) + 1;
              index   = 0;
              delay_left = cfg.enable_random_backpressure ? $urandom_range(0, cfg.read_gap_max) : 0;
              read_valid = 0;
              if (address == cfg.active_ctrl_addr) read_kind = 2;
              else if (address == cfg.active_ctrl_addr + 8) read_kind = 3;
              else read_kind = 1;
              state = READ_DATA;
            end else if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
              address = vif.mon_cb.awaddr;
              count   = int'(vif.mon_cb.awlen) + 1;
              index   = 0;
              delay_left = cfg.enable_random_backpressure ? $urandom_range(0, cfg.write_gap_max) : 0;
              if (address == cfg.active_ctrl_addr + 16)
                write_kind = (count == 1) ? 2 : 1;
              else
                write_kind = 3;
              state = WRITE_DATA;
            end
          end
          READ_DATA: if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
            read_valid = 0;
            if (vif.mon_cb.rlast) begin
              state = IDLE;
              extra_drain = 0;
            end else if (cfg.fault_mode == L2_FAULT_MISSING_RLAST && index == count - 1 && extra_drain == 0) begin
              extra_drain = 2;
              delay_left = 1;
            end else if (extra_drain > 0) begin
              extra_drain--;
            end else begin
              index++;
              delay_left = cfg.enable_random_backpressure ? $urandom_range(0, cfg.read_gap_max) : 0;
            end
          end
          WRITE_DATA: if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
            void'(cfg.mem.write_beat(address + index * 8, vif.mon_cb.wdata, vif.mon_cb.wstrb));
            if (index == count - 1) begin
              state = WRITE_RESP;
              delay_left = cfg.enable_random_backpressure ? $urandom_range(0, cfg.b_delay_max) : 0;
            end else begin
              index++;
              delay_left = cfg.enable_random_backpressure ? $urandom_range(0, cfg.write_gap_max) : 0;
            end
          end
          WRITE_RESP: if (vif.mon_cb.bvalid && vif.mon_cb.bready) begin
            if (write_kind == 2 && vif.mon_cb.bresp == 2'b00 && vif.mon_cb.bid == 1'b0) begin
              last_seen_prod = mem_read_u32(cfg.active_ctrl_addr + kws_soc_pkg::CTRL_PRODUCER);
            end
            state = IDLE;
          end
        endcase
      end
    end
  endtask
endclass

class kws_v3_l2_monitor extends uvm_monitor;
  `uvm_component_utils(kws_v3_l2_monitor)
  kws_v3_l2_cfg cfg;
  virtual abi2_uvm_axi_if vif;
  uvm_analysis_port #(abi2_uvm_axi_observation) axi_ap;
  uvm_analysis_port #(kws_v3_ring_record_txn)   record_ap;

  // Shadow byte array updated strictly from observed accepted AXI W beats!
  logic [7:0] observed_l2 [longint unsigned];
  logic [31:0] observed_seq  = 0;
  logic [31:0] prev_producer = 0;
  int unsigned published_records_seen = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    axi_ap    = new("axi_ap", this);
    record_ap = new("record_ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_l2_cfg)::get(this, "", "cfg", cfg) || cfg.vif == null)
      `uvm_fatal("L2_MON_CFG", "Missing kws_v3_l2_cfg")
    vif = cfg.vif;
  endfunction

  function void notify_new_session(logic [31:0] seq_v);
    observed_seq  = seq_v;
    prev_producer = 0;
  endfunction

  function logic [31:0] shadow_u32(longint unsigned addr);
    logic [31:0] v;
    for (int b = 0; b < 4; b++)
      v[b*8+:8] = observed_l2.exists(addr + b) ? observed_l2[addr + b] : cfg.mem.read_byte(addr + b);
    return v;
  endfunction

  task run_phase(uvm_phase phase);
    longint unsigned w_addr = 0, r_addr = 0;
    int unsigned w_idx = 0, r_idx = 0;
    int unsigned last_aw_len = 0;
    longint unsigned last_aw_addr = 0;
    longint unsigned cyc = 0;

    forever begin
      @(vif.mon_cb);
      cyc++;
      if (vif.mon_cb.rst_n === 1'b1) begin
        if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
          abi2_uvm_axi_observation obs = abi2_uvm_axi_observation::type_id::create("l2_ar");
          obs.kind = ABI2_MEM_AR; obs.addr = vif.mon_cb.araddr; obs.len = vif.mon_cb.arlen; obs.cycle = cyc;
          r_addr = vif.mon_cb.araddr; r_idx = 0;
          axi_ap.write(obs);
        end
        if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
          abi2_uvm_axi_observation obs = abi2_uvm_axi_observation::type_id::create("l2_r");
          obs.kind = ABI2_MEM_R; obs.addr = r_addr + r_idx * 8; obs.beat = r_idx;
          obs.data = vif.mon_cb.rdata; obs.resp = vif.mon_cb.rresp; obs.last = vif.mon_cb.rlast; obs.cycle = cyc;
          r_idx++;
          axi_ap.write(obs);
        end
        if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
          abi2_uvm_axi_observation obs = abi2_uvm_axi_observation::type_id::create("l2_aw");
          obs.kind = ABI2_MEM_AW; obs.addr = vif.mon_cb.awaddr; obs.len = vif.mon_cb.awlen; obs.cycle = cyc;
          w_addr = vif.mon_cb.awaddr; last_aw_addr = w_addr; last_aw_len = vif.mon_cb.awlen; w_idx = 0;
          axi_ap.write(obs);
        end
        if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
          abi2_uvm_axi_observation obs = abi2_uvm_axi_observation::type_id::create("l2_w");
          obs.kind = ABI2_MEM_W; obs.addr = w_addr + w_idx * 8; obs.beat = w_idx;
          obs.data = vif.mon_cb.wdata; obs.strb = vif.mon_cb.wstrb; obs.last = vif.mon_cb.wlast; obs.cycle = cyc;
          for (int b = 0; b < 8; b++)
            if (vif.mon_cb.wstrb[b]) observed_l2[w_addr + w_idx * 8 + b] = vif.mon_cb.wdata[b*8+:8];
          w_idx++;
          axi_ap.write(obs);
        end
        if (vif.mon_cb.bvalid && vif.mon_cb.bready) begin
          abi2_uvm_axi_observation obs = abi2_uvm_axi_observation::type_id::create("l2_b");
          obs.kind = ABI2_MEM_B; obs.addr = last_aw_addr; obs.resp = vif.mon_cb.bresp; obs.id = vif.mon_cb.bid; obs.cycle = cyc;
          axi_ap.write(obs);

          // Detect confirmed single-beat producer publication (CTRL_PRODUCER at +16)
          if (last_aw_addr == cfg.active_ctrl_addr + kws_soc_pkg::CTRL_PRODUCER && last_aw_len == 0 &&
              vif.mon_cb.bresp == 2'b00 && vif.mon_cb.bid == 1'b0) begin
            logic [31:0] new_prod = shadow_u32(cfg.active_ctrl_addr + kws_soc_pkg::CTRL_PRODUCER);
            while (prev_producer < new_prod) begin
              longint unsigned slot_base = cfg.active_ring_addr +
                (prev_producer & (cfg.active_ring_slots - 1)) * kws_soc_pkg::RECORD_BYTES;
              kws_v3_ring_record_txn rec = kws_v3_ring_record_txn::type_id::create("obs_ring_rec");
              logic [31:0] meta = shadow_u32(slot_base + 12);
              rec.task_seq     = observed_seq;
              rec.producer_idx = prev_producer;
              rec.startup      = meta[31];
              rec.window_end   = meta[30:0];
              for (int k = 0; k < 12; k++)
                rec.logits[k] = observed_l2.exists(slot_base + k) ? signed'(observed_l2[slot_base + k]) : 8'sd0;
              published_records_seen++;
              record_ap.write(rec);
              prev_producer++;
            end
          end
        end
      end
    end
  endtask
endclass

class kws_v3_l2_reactive_agent extends uvm_agent;
  `uvm_component_utils(kws_v3_l2_reactive_agent)
  kws_v3_l2_cfg             cfg;
  kws_v3_l2_reactive_driver drv;
  kws_v3_l2_monitor         mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(kws_v3_l2_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("L2_AGT_CFG", "Missing kws_v3_l2_cfg")
    is_active = cfg.is_active;
    uvm_config_db#(kws_v3_l2_cfg)::set(this, "*", "cfg", cfg);
    mon = kws_v3_l2_monitor::type_id::create("mon", this);
    if (is_active == UVM_ACTIVE)
      drv = kws_v3_l2_reactive_driver::type_id::create("drv", this);
  endfunction
endclass
