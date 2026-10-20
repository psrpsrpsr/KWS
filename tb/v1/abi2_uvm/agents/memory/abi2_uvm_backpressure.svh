// Opt-in legal slave policy. Objects are not component-tree children.
class abi2_uvm_bp_draw extends uvm_object;
  `uvm_object_utils(abi2_uvm_bp_draw)
  rand int unsigned value;
  int unsigned lo,hi;
  constraint bounded { value >= lo; value <= hi; }
  function new(string name="bp_draw"); super.new(name); endfunction
endclass

class abi2_uvm_bp_cfg extends uvm_object;
  `uvm_object_utils(abi2_uvm_bp_cfg)
  string profile="mixed";
  int unsigned seed=1,mask=31;
  function new(string name="bp_cfg"); super.new(name); endfunction
  function void limits(int ch,output int unsigned lo,hi);
    lo=0; hi=0;
    if(!(mask & (1<<ch))) return;
    case(profile)
      "zero": begin lo=0; hi=0; end
      "short": begin lo=1; hi=3; end
      "medium": begin lo=4; hi=15; end
      "long": begin lo=16; hi=31; end
      "edge": begin lo=31; hi=31; end
      "mixed": begin lo=0; hi=31; end
      default: `uvm_fatal("BP_CFG","unknown profile")
    endcase
  endfunction
  function void arguments();
    int rc; int unsigned lo,hi;
    rc=$value$plusargs("BP_PROFILE=%s",profile);
    rc=$value$plusargs("BP_SEED=%d",seed);
    rc=$value$plusargs("BP_MASK=%d",mask);
    if(mask>31) `uvm_fatal("BP_CFG","mask must be 0..31")
    limits(0,lo,hi);
    $display("ABI2_BP_CONFIG profile=%s seed=%0d mask=%0d max=31",profile,seed,mask);
  endfunction
endclass

// Five independent random streams: AR, R offer, AW, W, B offer.
// Draw once per eligible transfer; never reroll a countdown. VALID is sticky.
class abi2_uvm_bp_driver extends abi2_uvm_memory_driver;
  `uvm_component_utils(abi2_uvm_bp_driver)
  abi2_uvm_bp_cfg policy;
  abi2_uvm_bp_draw draws[5];
  int unsigned ar_left,aw_left,w_left;
  bit ar_armed,aw_armed,w_armed;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_bp_cfg)::get(this,"","bp",policy))
      `uvm_fatal("BP_CFG","missing bounded policy")
    for(int ch=0;ch<5;ch++) begin
      draws[ch]=abi2_uvm_bp_draw::type_id::create($sformatf("draw_%0d",ch));
      draws[ch].srandom(policy.seed ^ (32'h9e3779b9*(ch+1)));
    end
  endfunction
  function int unsigned delay_for(int ch);
    policy.limits(ch,draws[ch].lo,draws[ch].hi);
    if(!draws[ch].randomize()) `uvm_fatal("BP_RANDOM","randomize failed")
    return draws[ch].value;
  endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(negedge vif.clk);
      if(vif.rst_n!==1) begin
        state=IDLE; read_valid=0; delay_left=0;
        ar_armed=0; aw_armed=0; w_armed=0;
        vif.arready<=0; vif.awready<=0; vif.wready<=0; vif.rvalid<=0; vif.bvalid<=0;
        vif.rid<=0; vif.rdata<=0; vif.rresp<=0; vif.rlast<=0; vif.bid<=0; vif.bresp<=0;
      end else begin
        if(state==IDLE && vif.arvalid===1 && !ar_armed) begin ar_armed=1; ar_left=delay_for(0); end
        if(state==IDLE && vif.awvalid===1 && !aw_armed) begin aw_armed=1; aw_left=delay_for(2); end
        if(state==WRITE_DATA && vif.wvalid===1 && !w_armed) begin w_armed=1; w_left=delay_for(3); end
        vif.arready<=(state==IDLE && ar_armed && ar_left==0);
        vif.awready<=(state==IDLE && aw_armed && aw_left==0);
        vif.wready<=(state==WRITE_DATA && w_armed && w_left==0);
        if(state==READ_DATA && !read_valid && delay_left==0) begin
          held_read=cfg.mem.read_beat(address+index*8); read_valid=1;
        end
        vif.rvalid<=(state==READ_DATA && read_valid);
        vif.rdata<=held_read; vif.rlast<=(state==READ_DATA && index==count-1);
        vif.rid<=0; vif.rresp<=0; vif.bid<=0; vif.bresp<=0;
        vif.bvalid<=(state==WRITE_RESP && delay_left==0);
      end
      @(vif.mon_cb);
      if(vif.mon_cb.rst_n!==1) begin
        state=IDLE; read_valid=0; delay_left=0; ar_armed=0; aw_armed=0; w_armed=0;
      end else begin
        if(ar_armed && ar_left!=0) ar_left--;
        if(aw_armed && aw_left!=0) aw_left--;
        if(w_armed && w_left!=0) w_left--;
        if(delay_left!=0) delay_left--;
        case(state)
          IDLE: begin
            if(vif.mon_cb.arvalid && vif.mon_cb.arready && vif.mon_cb.awvalid && vif.mon_cb.awready)
              `uvm_fatal("MEM_OUTSTANDING","single-owner profile")
            if(vif.mon_cb.arvalid && vif.mon_cb.arready) begin
              address=vif.mon_cb.araddr; count=int'(vif.mon_cb.arlen)+1;
              index=0; read_valid=0; ar_armed=0; delay_left=delay_for(1); state=READ_DATA;
            end else if(vif.mon_cb.awvalid && vif.mon_cb.awready) begin
              address=vif.mon_cb.awaddr; count=int'(vif.mon_cb.awlen)+1;
              index=0; aw_armed=0; w_armed=0; state=WRITE_DATA;
            end
          end
          READ_DATA: if(vif.mon_cb.rvalid && vif.mon_cb.rready) begin
            read_valid=0;
            if(index==count-1) state=IDLE;
            else begin index++; delay_left=delay_for(1); end
          end
          WRITE_DATA: if(vif.mon_cb.wvalid && vif.mon_cb.wready) begin
            if(!cfg.mem.write_beat(address+index*8,vif.mon_cb.wdata,vif.mon_cb.wstrb))
              `uvm_fatal("MEM_WRITE","live memory rejected write")
            w_armed=0;
            if(index==count-1) begin state=WRITE_RESP; delay_left=delay_for(4); end
            else index++;
          end
          WRITE_RESP: if(vif.mon_cb.bvalid && vif.mon_cb.bready) state=IDLE;
        endcase
      end
    end
  endtask
endclass

class abi2_uvm_bp_observation extends uvm_sequence_item;
  `uvm_object_utils(abi2_uvm_bp_observation)
  int unsigned channel,delay_cycles,position,boundary,epoch;
  bit cancelled;
  function new(string name="bp_observation"); super.new(name); endfunction
endclass

// Passive timing monitor: no knowledge of random draws or driver state.
// Delay = sampled wait cycles, excluding the final offer/handshake edge.
class abi2_uvm_bp_monitor extends uvm_monitor;
  `uvm_component_utils(abi2_uvm_bp_monitor)
  virtual abi2_uvm_axi_if vif;
  abi2_uvm_bp_cfg policy;
  uvm_analysis_port#(abi2_uvm_bp_observation) observed_ap;
  int unsigned delays[5], epoch, r_index,w_index,r_beats,w_beats;
  int unsigned master_r_stall,master_b_stall;
  bit waiting[5],r_offer,b_offer,in_reset=1;
  logic [63:0] r_addr,w_addr;
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_ap=new("observed_ap",this);
  endfunction
  function int position(int index,int beats);
    if(beats==1) return 0;
    if(index==0) return 1;
    if(index==beats-1) return 3;
    return 2;
  endfunction
  function int boundary(logic [63:0] addr,int beats);
    if(addr[11:0]==0) return 1;
    if(int'(addr[11:0])+beats*8==4096) return 2;
    return 0;
  endfunction
  function void emit_event(int ch,int pos,int edge_kind,bit cancel=0);
    abi2_uvm_bp_observation obs;
    obs=abi2_uvm_bp_observation::type_id::create("timing");
    obs.channel=ch; obs.delay_cycles=delays[ch]; obs.position=pos;
    obs.boundary=edge_kind; obs.epoch=epoch; obs.cancelled=cancel;
    observed_ap.write(obs); delays[ch]=0; waiting[ch]=0;
  endfunction
  task run_phase(uvm_phase phase);
    int unsigned lo,hi;
    if(vif==null || policy==null) `uvm_fatal("BP_CFG","missing passive timing interface/policy")
    forever begin
      @(vif.mon_cb);
      if(vif.mon_cb.rst_n!==1) begin
        if(!in_reset) begin
          foreach(waiting[ch]) if(waiting[ch]) emit_event(ch,0,0,1);
          epoch++;
        end
        in_reset=1; r_offer=0; b_offer=0;
        foreach(delays[ch]) begin delays[ch]=0; waiting[ch]=0; end
      end else begin
        in_reset=0;
        if(vif.mon_cb.rvalid && !vif.mon_cb.rready) master_r_stall++;
        if(vif.mon_cb.bvalid && !vif.mon_cb.bready) master_b_stall++;
        if(vif.mon_cb.arvalid) begin
          waiting[0]=1;
          if(vif.mon_cb.arready) emit_event(0,0,boundary(vif.mon_cb.araddr,int'(vif.mon_cb.arlen)+1));
          else delays[0]++;
        end
        if(vif.mon_cb.awvalid) begin
          waiting[2]=1;
          if(vif.mon_cb.awready) emit_event(2,0,boundary(vif.mon_cb.awaddr,int'(vif.mon_cb.awlen)+1));
          else delays[2]++;
        end
        if(vif.mon_cb.wvalid) begin
          waiting[3]=1;
          if(vif.mon_cb.wready) emit_event(3,position(w_index,w_beats),boundary(w_addr,w_beats));
          else delays[3]++;
        end
        if(r_offer) begin
          if(vif.mon_cb.rvalid) begin emit_event(1,position(r_index,r_beats),boundary(r_addr,r_beats)); r_offer=0; end
          else delays[1]++;
        end
        if(b_offer) begin
          if(vif.mon_cb.bvalid) begin emit_event(4,0,boundary(w_addr,w_beats)); b_offer=0; end
          else delays[4]++;
        end
        if(vif.mon_cb.rvalid && vif.mon_cb.rready) begin
          r_index++;
          if(!vif.mon_cb.rlast) begin r_offer=1; waiting[1]=1; end
        end
        if(vif.mon_cb.wvalid && vif.mon_cb.wready) begin
          w_index++;
          if(vif.mon_cb.wlast) begin b_offer=1; waiting[4]=1; end
        end
        if(vif.mon_cb.arvalid && vif.mon_cb.arready) begin
          r_addr=vif.mon_cb.araddr; r_beats=int'(vif.mon_cb.arlen)+1; r_index=0;
          r_offer=1; waiting[1]=1;
        end
        if(vif.mon_cb.awvalid && vif.mon_cb.awready) begin
          w_addr=vif.mon_cb.awaddr; w_beats=int'(vif.mon_cb.awlen)+1; w_index=0;
        end
        if(waiting[0] || waiting[1] || waiting[2] || waiting[3] || waiting[4])
          foreach(waiting[ch]) if(waiting[ch]) begin
            policy.limits(ch,lo,hi);
            if(delays[ch]>hi) `uvm_fatal("BP_LIVENESS","slave exceeded finite offer/READY budget while still waiting")
          end
      end
    end
  endtask
  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    foreach(waiting[ch]) if(waiting[ch]) `uvm_error("BP_PENDING","unfinished timing obligation")
  endfunction
  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    $display("ABI2_BP_MASTER r_stall=%0d b_stall=%0d",master_r_stall,master_b_stall);
  endfunction
endclass

class abi2_uvm_bp_coverage extends uvm_subscriber#(abi2_uvm_bp_observation);
  `uvm_component_utils(abi2_uvm_bp_coverage)
  abi2_uvm_bp_cfg policy;
  int unsigned hits[5][4][4][3]; // channel x delay bin x beat position x page boundary
  int unsigned events[5],maximum[5],cancelled[5],checks;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void write(abi2_uvm_bp_observation t);
    int bin_id; int unsigned lo,hi;
    checks++;
    if(t.channel>4 || t.position>3 || t.boundary>2) begin
      `uvm_error("BP_EVENT","invalid timing observation") return;
    end
    policy.limits(t.channel,lo,hi);
    // Cancelled partial waits still must not exceed the legal policy bound.
    if(t.delay_cycles>hi) `uvm_error("BP_BOUND","observed slave delay exceeds configured bound")
    if(t.cancelled) begin cancelled[t.channel]++; return; end
    if(t.delay_cycles<lo) `uvm_error("BP_BOUND","completed observed delay below configured minimum")
    bin_id=(t.delay_cycles==0)?0:(t.delay_cycles<=3)?1:(t.delay_cycles<=15)?2:3;
    hits[t.channel][bin_id][t.position][t.boundary]++;
    events[t.channel]++;
    if(t.delay_cycles>maximum[t.channel]) maximum[t.channel]=t.delay_cycles;
  endfunction
  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    for(int c=0;c<5;c++) begin
      $display("ABI2_BP_CHANNEL ch=%0d events=%0d max=%0d cancelled=%0d",c,events[c],maximum[c],cancelled[c]);
      for(int d=0;d<4;d++) for(int p=0;p<4;p++) for(int b=0;b<3;b++)
        if(hits[c][d][p][b]) $display("ABI2_BP_HIT ch=%0d delay=%0d pos=%0d boundary=%0d count=%0d",c,d,p,b,hits[c][d][p][b]);
    end
  endfunction
endclass
