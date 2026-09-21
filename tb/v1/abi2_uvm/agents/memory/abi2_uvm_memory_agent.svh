// Reactive slave component: no sequencer is needed for this W1 memory policy.
// Error injection / missing-RLAST quarantine tests belong to W4 and are NOT
// implemented or claimed by this legal-traffic foundation.
class abi2_uvm_memory_driver extends uvm_component;
  `uvm_component_utils(abi2_uvm_memory_driver)
  abi2_uvm_memory_cfg cfg;
  virtual abi2_uvm_axi_if vif;
  typedef enum {IDLE, READ_DATA, WRITE_DATA, WRITE_RESP} state_e;
  state_e state=IDLE;
  longint unsigned address;
  int unsigned count, index, delay_left;
  logic [63:0] held_read;
  bit read_valid;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_memory_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("MEM_CFG","Missing memory cfg")
    if (cfg.vif==null || cfg.mem==null) `uvm_fatal("MEM_CFG","Missing vif or memory")
    vif=cfg.vif;
  endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(negedge vif.clk);
      if (vif.rst_n!==1'b1) begin
        state=IDLE; read_valid=0; delay_left=0;
        vif.arready<=0; vif.awready<=0; vif.rvalid<=0; vif.wready<=0; vif.bvalid<=0;
        vif.rid<=0; vif.rdata<=0; vif.rresp<=0; vif.rlast<=0; vif.bid<=0; vif.bresp<=0;
      end else begin
        vif.arready<=(state==IDLE); vif.awready<=(state==IDLE);
        vif.rid<=0; vif.rresp<=0; vif.bid<=0; vif.bresp<=0;
        if (state==READ_DATA && !read_valid && delay_left==0) begin
          held_read=cfg.mem.read_beat(address+index*8); read_valid=1;
        end
        vif.rvalid<=(state==READ_DATA && read_valid);
        vif.rdata<=held_read; vif.rlast<=(state==READ_DATA && index==count-1);
        vif.wready<=(state==WRITE_DATA && delay_left==0);
        vif.bvalid<=(state==WRITE_RESP && delay_left==0);
      end
      @(vif.mon_cb);
      if (vif.mon_cb.rst_n!==1'b1) begin
        state=IDLE; read_valid=0; delay_left=0;
      end else begin
        if (delay_left!=0) delay_left--;
        case (state)
          IDLE: begin
            if (vif.mon_cb.arvalid && vif.mon_cb.arready &&
                vif.mon_cb.awvalid && vif.mon_cb.awready)
              `uvm_fatal("MEM_OUTSTANDING","Profile permits one outstanding transaction")
            if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
              address=vif.mon_cb.araddr; count=int'(vif.mon_cb.arlen)+1;
              index=0; delay_left=cfg.read_gap_cycles; read_valid=0; state=READ_DATA;
            end else if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
              address=vif.mon_cb.awaddr; count=int'(vif.mon_cb.awlen)+1;
              index=0; delay_left=cfg.write_gap_cycles; state=WRITE_DATA;
            end
          end
          READ_DATA: if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
            read_valid=0;
            if (index==count-1) state=IDLE;
            else begin index++; delay_left=cfg.read_gap_cycles; end
          end
          WRITE_DATA: if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
            if (!cfg.mem.write_beat(address+index*8,vif.mon_cb.wdata,vif.mon_cb.wstrb))
              `uvm_fatal("MEM_WRITE","Live slave memory rejected write")
            if (index==count-1) begin state=WRITE_RESP; delay_left=cfg.b_delay_cycles; end
            else begin index++; delay_left=cfg.write_gap_cycles; end
          end
          WRITE_RESP: if (vif.mon_cb.bvalid && vif.mon_cb.bready) state=IDLE;
        endcase
      end
    end
  endtask
endclass

// Passive observer + profile checks. Publishes only sampled handshakes.
class abi2_uvm_memory_monitor extends uvm_monitor;
  `uvm_component_utils(abi2_uvm_memory_monitor)
  abi2_uvm_memory_cfg cfg;
  virtual abi2_uvm_axi_if vif;
  uvm_analysis_port#(abi2_uvm_axi_observation) observed_ap;
  int unsigned epoch, ar_count, r_count, aw_count, w_count, b_count;
  int unsigned cancelled_reads, cancelled_writes, reset_count, checks;
  int unsigned stall_cycles[5];
  bit read_pending, write_pending, in_reset=1;
  int unsigned read_beats, write_beats, read_index, write_index;
  longint unsigned cycle;
  logic [63:0] read_address, write_address;
  bit was_stalled[5];
  logic [127:0] saved_payload[5];
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_ap=new("observed_ap",this);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_memory_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("MEM_CFG","Missing monitor cfg")
    if (cfg.vif==null) `uvm_fatal("MEM_CFG","Missing monitor vif")
    vif=cfg.vif;
  endfunction
  function void verify(bit ok,string message);
    checks++;
    if (!ok) `uvm_error("MEM_PROTOCOL",message)
  endfunction
  function void stable(int ch,logic valid,logic ready,logic [127:0] payload);
    verify(!$isunknown({valid,ready}),$sformatf("Unknown handshake channel %0d",ch));
    if (was_stalled[ch])
      verify(valid===1'b1 && payload===saved_payload[ch],
            $sformatf("Stalled VALID/payload changed channel %0d",ch));
    was_stalled[ch]=(valid===1'b1 && ready===1'b0);
    if (was_stalled[ch]) begin saved_payload[ch]=payload; stall_cycles[ch]++; end
  endfunction
  function abi2_uvm_axi_observation item(abi2_uvm_axi_kind_e kind);
    abi2_uvm_axi_observation obs;
    obs=abi2_uvm_axi_observation::type_id::create("observed");
    obs.kind=kind; obs.epoch=epoch; obs.cycle=cycle;
    return obs;
  endfunction
  function void address_check(abi2_uvm_axi_observation obs);
    verify(!$isunknown({obs.id,obs.addr,obs.len,obs.size,obs.burst,
                      obs.lock,obs.cache,obs.prot,obs.qos}),"Unknown address payload");
    verify(obs.id===0 && obs.size===3 && obs.burst===1 && obs.len<=15,
          "Address violates ABI2 ID0/SIZE3/INCR/1..16-beat profile");
    verify(obs.addr[2:0]===0,"Unaligned address");
    verify(int'(obs.addr[11:0])+(int'(obs.len)+1)*8<=4096,"Burst crosses 4 KiB");
    verify(obs.addr<=64'hffff_ffff_ffff_ffff-(longint'(obs.len)*8+7),"Address wraps");
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axi_observation obs;
    forever begin
      @(vif.mon_cb); cycle++;
      if (vif.mon_cb.rst_n!==1'b1) begin
        if (!in_reset) begin
          if (read_pending) cancelled_reads++;
          if (write_pending) cancelled_writes++;
          epoch++; reset_count++; obs=item(ABI2_MEM_RESET); observed_ap.write(obs);
        end
        read_pending=0; write_pending=0; in_reset=1;
        foreach (was_stalled[i]) was_stalled[i]=0;
      end else begin
        in_reset=0;
        stable(0,vif.mon_cb.arvalid,vif.mon_cb.arready,{vif.mon_cb.arid,vif.mon_cb.araddr,
          vif.mon_cb.arlen,vif.mon_cb.arsize,vif.mon_cb.arburst,vif.mon_cb.arlock,
          vif.mon_cb.arcache,vif.mon_cb.arprot,vif.mon_cb.arqos});
        stable(1,vif.mon_cb.rvalid,vif.mon_cb.rready,{vif.mon_cb.rid,vif.mon_cb.rdata,
          vif.mon_cb.rresp,vif.mon_cb.rlast});
        stable(2,vif.mon_cb.awvalid,vif.mon_cb.awready,{vif.mon_cb.awid,vif.mon_cb.awaddr,
          vif.mon_cb.awlen,vif.mon_cb.awsize,vif.mon_cb.awburst,vif.mon_cb.awlock,
          vif.mon_cb.awcache,vif.mon_cb.awprot,vif.mon_cb.awqos});
        stable(3,vif.mon_cb.wvalid,vif.mon_cb.wready,{vif.mon_cb.wdata,vif.mon_cb.wstrb,vif.mon_cb.wlast});
        stable(4,vif.mon_cb.bvalid,vif.mon_cb.bready,{vif.mon_cb.bid,vif.mon_cb.bresp});
        // VALID already promises an owned, known response even when READY is
        // low. Checking only handshakes would miss a spurious response held
        // under backpressure and then erased by reset.
        if (vif.mon_cb.rvalid) begin
          verify(read_pending,"R without accepted AR");
          verify(!$isunknown({vif.mon_cb.rid,vif.mon_cb.rdata,vif.mon_cb.rresp,vif.mon_cb.rlast}),"Unknown R payload");
          verify(vif.mon_cb.rid===0 && vif.mon_cb.rresp===0,"Unexpected RID/RRESP (legal W1 policy)");
          verify(vif.mon_cb.rlast===(read_index==read_beats-1),"RLAST inconsistent with ARLEN");
        end
        if (vif.mon_cb.bvalid) begin
          verify(write_pending && write_index==write_beats,"B before complete accepted write burst");
          verify(vif.mon_cb.bid===0 && vif.mon_cb.bresp===0,"Unexpected BID/BRESP");
        end
        if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
          obs=item(ABI2_MEM_R); obs.id=vif.mon_cb.rid; obs.addr=read_address+read_index*8;
          obs.beat=read_index; obs.data=vif.mon_cb.rdata; obs.last=vif.mon_cb.rlast;
          obs.resp=vif.mon_cb.rresp; observed_ap.write(obs); r_count++; read_index++;
          if (vif.mon_cb.rlast) read_pending=0;
        end
        if (vif.mon_cb.bvalid && vif.mon_cb.bready) begin
          obs=item(ABI2_MEM_B); obs.id=vif.mon_cb.bid; obs.resp=vif.mon_cb.bresp;
          observed_ap.write(obs); b_count++; write_pending=0;
        end
        if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
          verify(!read_pending && !write_pending,"AR violates one-outstanding policy");
          obs=item(ABI2_MEM_AR); obs.id=vif.mon_cb.arid; obs.addr=vif.mon_cb.araddr;
          obs.len=vif.mon_cb.arlen; obs.size=vif.mon_cb.arsize; obs.burst=vif.mon_cb.arburst;
          obs.lock=vif.mon_cb.arlock; obs.cache=vif.mon_cb.arcache; obs.prot=vif.mon_cb.arprot; obs.qos=vif.mon_cb.arqos;
          address_check(obs); observed_ap.write(obs); ar_count++;
          read_pending=1; read_address=obs.addr; read_beats=int'(obs.len)+1; read_index=0;
        end
        if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
          verify(!read_pending && !write_pending,"AW violates one-outstanding policy");
          obs=item(ABI2_MEM_AW); obs.id=vif.mon_cb.awid; obs.addr=vif.mon_cb.awaddr;
          obs.len=vif.mon_cb.awlen; obs.size=vif.mon_cb.awsize; obs.burst=vif.mon_cb.awburst;
          obs.lock=vif.mon_cb.awlock; obs.cache=vif.mon_cb.awcache; obs.prot=vif.mon_cb.awprot; obs.qos=vif.mon_cb.awqos;
          address_check(obs); observed_ap.write(obs); aw_count++;
          write_pending=1; write_address=obs.addr; write_beats=int'(obs.len)+1; write_index=0;
        end
        if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
          verify(write_pending && write_index<write_beats,"W without outstanding AW / extra beat");
          verify(!$isunknown({vif.mon_cb.wdata,vif.mon_cb.wstrb,vif.mon_cb.wlast}),"Unknown W payload");
          verify(vif.mon_cb.wlast===(write_index==write_beats-1),"WLAST inconsistent with AWLEN");
          obs=item(ABI2_MEM_W); obs.addr=write_address+write_index*8; obs.beat=write_index;
          obs.data=vif.mon_cb.wdata; obs.strb=vif.mon_cb.wstrb; obs.last=vif.mon_cb.wlast;
          observed_ap.write(obs); w_count++; write_index++;
        end
      end
    end
  endtask
endclass

class abi2_uvm_memory_agent extends uvm_agent;
  `uvm_component_utils(abi2_uvm_memory_agent)
  abi2_uvm_memory_cfg cfg;
  abi2_uvm_memory_driver driver;
  abi2_uvm_memory_monitor monitor;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_memory_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("MEM_CFG","Missing agent cfg")
    is_active=cfg.is_active;
    uvm_config_db#(abi2_uvm_memory_cfg)::set(this,"*","cfg",cfg);
    monitor=abi2_uvm_memory_monitor::type_id::create("monitor",this);
    if (is_active==UVM_ACTIVE) driver=abi2_uvm_memory_driver::type_id::create("driver",this);
  endfunction
endclass
