// Passive component. It owns counters/covergroups, never drives stimulus or
// supplies the numerical oracle. Only passing runs may contribute to closure.
`uvm_analysis_imp_decl(_fc_csr)
`uvm_analysis_imp_decl(_fc_axi)
`uvm_analysis_imp_decl(_fc_candidate)
`uvm_analysis_imp_decl(_fc_accepted)
`uvm_analysis_imp_decl(_fc_actual)
class abi2_uvm_functional_coverage extends uvm_component;
  `uvm_component_utils(abi2_uvm_functional_coverage)
  uvm_analysis_imp_fc_csr#(abi2_uvm_axil_observation,abi2_uvm_functional_coverage) csr_imp;
  uvm_analysis_imp_fc_axi#(abi2_uvm_axi_observation,abi2_uvm_functional_coverage) axi_imp;
  uvm_analysis_imp_fc_candidate#(abi2_uvm_job_request,abi2_uvm_functional_coverage) candidate_imp;
  uvm_analysis_imp_fc_accepted#(abi2_uvm_job_request,abi2_uvm_functional_coverage) accepted_imp;
  uvm_analysis_imp_fc_actual#(abi2_uvm_job_result,abi2_uvm_functional_coverage) actual_imp;
  abi2_uvm_axil_agent axil_agent;
  abi2_uvm_memory_agent memory_agent;
  abi2_uvm_config_collector collector;
  abi2_uvm_job_scoreboard scoreboard;
  virtual abi2_uvm_w3_status_if status_vif;
  virtual abi2_uvm_axil_if axil;
  virtual abi2_uvm_axi_if axi;
  int unsigned hits[129];
  int sampled_bin;
  covergroup checkpoints;
    option.per_instance=1;
    checkpoint: coverpoint sampled_bin { bins required[]={[0:128]}; }
  endgroup
  // Named native coverpoints describe the same 129 closure obligations.
  // Dimension coverpoints have zero group weight: the cross alone defines each
  // cross-based group's denominator. Their marginal coverage remains visible.
  // Do not add these bins to checkpoints: that would count requirements twice.
  int sampled_csr_category,sampled_csr_order,sampled_start;
  int sampled_outcome,sampled_overlap,sampled_direction,sampled_split,sampled_position;
  int sampled_response,sampled_beat,sampled_rlast,sampled_burst_place,sampled_bad_id;
  int sampled_abort_phase,sampled_reset_kind,sampled_reset_phase,sampled_reuse;
  int sampled_reload_context,sampled_generation_relation,sampled_recovery_action,sampled_channel;
  covergroup csr_write;
    option.per_instance=1;
    cp_category: coverpoint sampled_csr_category {
      option.weight=0;
      bins rw={0}; bins ro={1}; bins unmapped={2}; bins unaligned={3};
      bins zero_strobe={4}; bins sparse_strobe={5}; bins descriptor={6}; bins portal={7};
    }
    cp_order: coverpoint sampled_csr_order {
      option.weight=0;
      bins aw_first={0}; bins w_first={1}; bins same_cycle={2};
    }
    category_x_order: cross cp_category,cp_order;
  endgroup
  covergroup csr_read;
    option.per_instance=1;
    cp_category: coverpoint sampled_csr_category {
      bins rw={0}; bins ro={1}; bins unmapped={2}; bins unaligned={3};
    }
  endgroup
  covergroup start_decision;
    option.per_instance=1;
    cp_decision: coverpoint sampled_start {
      bins accepted_idle={0}; bins rejected_idle={1}; bins rejected_busy={2};
    }
  endgroup
  covergroup terminal_result;
    option.per_instance=1;
    cp_outcome: coverpoint sampled_outcome {
      option.weight=0; bins success={0}; bins error={1}; bins aborted={2};
    }
    cp_overlapping_start: coverpoint sampled_overlap {
      option.weight=0; bins absent={0}; bins present={1};
    }
    outcome_x_overlap: cross cp_outcome,cp_overlapping_start;
  endgroup
  covergroup dma_boundary;
    option.per_instance=1;
    cp_direction: coverpoint sampled_direction {
      option.weight=0; bins input_dma={0}; bins output_dma={1};
    }
    cp_tensor_4k_split: coverpoint sampled_split {
      option.weight=0; bins no_split={0}; bins split={1};
    }
    cp_position: coverpoint sampled_position {
      option.weight=0; bins first_burst={0}; bins last_burst={1};
    }
    direction_x_split_x_position: cross cp_direction,cp_tensor_4k_split,cp_position;
  endgroup
  covergroup read_response_error;
    option.per_instance=1;
    cp_rresp: coverpoint sampled_response {
      option.weight=0; bins slverr={2}; bins decerr={3};
    }
    cp_beat: coverpoint sampled_beat {
      option.weight=0; bins first={0}; bins middle={1}; bins last={2};
    }
    rresp_x_beat: cross cp_rresp,cp_beat;
  endgroup
  covergroup read_id_error;
    option.per_instance=1;
    cp_wrong_rid_beat: coverpoint sampled_beat {
      bins first={0}; bins middle={1}; bins last={2};
    }
  endgroup
  covergroup read_last_error;
    option.per_instance=1;
    cp_rlast_violation: coverpoint sampled_rlast {
      bins early_first={0}; bins early_middle={1}; bins missing_last={2};
    }
  endgroup
  covergroup write_response_error;
    option.per_instance=1;
    cp_bresp: coverpoint sampled_response {
      option.weight=0; bins slverr={2}; bins decerr={3};
    }
    cp_burst_place: coverpoint sampled_burst_place {
      option.weight=0; bins aligned={0}; bins first_split={1}; bins last_split={2};
    }
    bresp_x_burst_place: cross cp_bresp,cp_burst_place;
  endgroup
  covergroup write_id_error;
    option.per_instance=1;
    cp_wrong_bid: coverpoint sampled_bad_id { bins observed={1}; }
  endgroup
  covergroup abort_recovery;
    option.per_instance=1;
    cp_phase_then_success: coverpoint sampled_abort_phase {
      bins ar={0}; bins read_data={1}; bins compute={2}; bins aw={3};
      bins write_data={4}; bins b={5}; bins completion={6};
    }
  endgroup
  covergroup reset_recovery;
    option.per_instance=1;
    cp_kind: coverpoint sampled_reset_kind {
      option.weight=0; bins hard={0}; bins flush={1};
    }
    cp_phase: coverpoint sampled_reset_phase {
      option.weight=0;
      bins ar={0}; bins read_data={1}; bins compute={2}; bins aw={3};
      bins write_data={4}; bins b={5}; bins descriptor={6}; bins parameter_fetch={7}; bins configuration={8};
    }
    cp_epoch_job_id: coverpoint sampled_reuse {
      option.weight=0; bins fresh={0}; bins reused={1};
    }
    kind_x_phase_x_epoch_id: cross cp_kind,cp_phase,cp_epoch_job_id;
  endgroup
  covergroup reload_generations;
    option.per_instance=1;
    cp_context: coverpoint sampled_reload_context {
      option.weight=0; bins normal={0}; bins after_hard={1}; bins after_flush={2};
    }
    cp_generation_relation: coverpoint sampled_generation_relation {
      option.weight=0;
      bins unchanged={0}; bins program_changed={1}; bins model_changed={2}; bins both_changed={3};
    }
    context_x_generation_relation: cross cp_context,cp_generation_relation;
  endgroup
  covergroup backpressure_recovery;
    option.per_instance=1;
    cp_action: coverpoint sampled_recovery_action {
      option.weight=0; bins abort_job={0}; bins reset_job={1};
    }
    cp_channel_wait_2_to_31: coverpoint sampled_channel {
      option.weight=0; bins ar={0}; bins r={1}; bins aw={2}; bins w={3}; bins b={4};
    }
    action_x_channel: cross cp_action,cp_channel_wait_2_to_31;
  endgroup
  bit active,overlap_attempt,ever_started,was_reset=1,have_previous;
  bit pending_start_busy[longint unsigned];
  bit pending_configuration[longint unsigned];
  bit configuration_inflight_at_reset;
  logic [63:0] input_base,output_base;
  int read_beats,write_beats,write_in_burst,rlen,wlen;
  bit read_pending,write_pending;
  // Phase 9 is quiescent/other: it deliberately has no recovery obligation.
  // Phase 8 requires an observed outstanding configuration write, not idle.
  int phase_at_edge=9,preflight_phase=6,abort_phase=-1;
  int recovery_kind=-1,recovery_phase=-1,reload_context=0;
  bit recovery_reuse;
  bit recovery_job_bound;
  string recovery_job_key;
  int last_epoch,last_model,last_program;
  logic [15:0] last_id;
  int waits[5];
  bit [4:0] eligible_waits,recovery_waits,abort_waits;
  // Public controller phase observations are diagnostic, not native FSM coverage.
  int unsigned state_hits[12],transition_hits[12][12];
  int previous_state=-1;

  function new(string name,uvm_component parent);
    super.new(name,parent);
    csr_imp=new("csr_imp",this); axi_imp=new("axi_imp",this);
    candidate_imp=new("candidate_imp",this);accepted_imp=new("accepted_imp",this);
    actual_imp=new("actual_imp",this); checkpoints=new;
    csr_write=new;csr_read=new;start_decision=new;terminal_result=new;dma_boundary=new;
    read_response_error=new;read_id_error=new;read_last_error=new;
    write_response_error=new;write_id_error=new;abort_recovery=new;reset_recovery=new;
    reload_generations=new;backpressure_recovery=new;
  endfunction
  function void connect_phase(uvm_phase phase);
    if(axil_agent==null || memory_agent==null || collector==null || scoreboard==null || status_vif==null)
      `uvm_fatal("FC_CONFIG","missing observed coverage source")
    axil=axil_agent.cfg.vif; axi=memory_agent.cfg.vif;
    axil_agent.mon.observed_ap.connect(csr_imp);
    memory_agent.monitor.observed_ap.connect(axi_imp);
    collector.candidate_ap.connect(candidate_imp);
    collector.accepted_ap.connect(accepted_imp);
    scoreboard.observed_actual_ap.connect(actual_imp);
  endfunction
  function void hit(int id);
    if(id<0 || id>=129) `uvm_fatal("FC_RANGE","coverage ID out of range")
    hits[id]++;sampled_bin=id;checkpoints.sample();
  endfunction
  function int category(abi2_uvm_axil_observation t);
    if(t.addr[1:0]!=0) return 3;
    if(t.addr=='h078 || t.addr=='h02c || t.addr=='h030) return 2;
    if(t.addr=='h000 || t.addr=='h008) return 1;
    if(t.write && t.strb==0) return 4;
    if(t.write && t.strb!=15) return 5;
    if(t.addr>='h100 && t.addr<'h700) return 6;
    if(t.addr>='h700) return 7;
    return 0;
  endfunction
  function bit configuration_write(abi2_uvm_axil_observation t);
    if(!t.write || t.addr[1:0]!=0 || t.strb==0) return 0;
    return (t.addr>='h100 && t.addr<='h6fc) ||
           (t.addr>='h700 && t.addr<='h710) || t.addr=='h800 ||
           (t.addr>='h808 && t.addr<='h850);
  endfunction
  function void write_fc_csr(abi2_uvm_axil_observation t);
    int cat,ord,p;
    bit prior_busy;
    if(t.event_kind==AXIL_RESET) begin
      // run_phase and the monitor wake on the same clocking event. Preserve the
      // pre-reset owner before clearing it, independent of callback ordering.
      configuration_inflight_at_reset=(pending_configuration.num()!=0);
      pending_configuration.delete();
      pending_start_busy.delete();active=0;
      return;
    end
    if(t.event_kind==AXIL_REQUEST && configuration_write(t) && !active && !status_vif.cb.busy)
      pending_configuration[t.uid]=1;
    if(t.event_kind==AXIL_RESPONSE_HANDSHAKE) pending_configuration.delete(t.uid);
    if(t.event_kind==AXIL_REQUEST && t.write && t.addr=='h004 && t.strb[0]) begin
      if(t.data[0]) begin
        pending_start_busy[t.uid]=status_vif.cb.busy;
        if(active) overlap_attempt=1;
      end
    end
    if(t.event_kind!=AXIL_RESPONSE_VISIBLE) return;
    cat=category(t);
    sampled_csr_category=cat;
    if(t.write) begin
      ord=(t.aw_cycle<t.w_cycle)?0:(t.w_cycle<t.aw_cycle)?1:2;
      sampled_csr_order=ord;csr_write.sample();
      hit(cat*3+ord);
    end else if(cat<4) begin csr_read.sample();hit(24+cat);end
    if(t.write && t.addr=='h004 && t.strb[0]) begin
      if(t.data[0] && pending_start_busy.exists(t.uid)) begin
        prior_busy=pending_start_busy[t.uid];
        if(t.rsp===0) begin sampled_start=0;start_decision.sample();hit(28);end
        else if(t.rsp===2) begin
          sampled_start=prior_busy?2:1;start_decision.sample();hit(prior_busy?30:29);
        end
        pending_start_busy.delete(t.uid);
      end
    end
  endfunction
  function void write_fc_candidate(abi2_uvm_job_request t);
    if(active) return;
    input_base=t.input_addr;output_base=t.output_addr;
    read_beats=0;write_beats=0;write_in_burst=0;read_pending=0;write_pending=0;preflight_phase=6;
    overlap_attempt=0;
  endfunction
  function void write_fc_accepted(abi2_uvm_job_request t);
    int relation;
    active=1;ever_started=1;
    recovery_reuse=have_previous && t.job_id==last_id && t.epoch!=last_epoch;
    if(recovery_kind>=0 && !recovery_job_bound) begin
      recovery_job_bound=1;recovery_job_key=t.key();
    end
    // A generation relation requires two accepted snapshots. The first load,
    // including one after a pre-job reset, establishes only the comparison
    // baseline; it must not masquerade as a both-generations reload.
    if(have_previous) begin
      relation=((t.model_generation!=last_model)?2:0)+
               ((t.program_generation!=last_program)?1:0);
      sampled_reload_context=reload_context;sampled_generation_relation=relation;reload_generations.sample();
      hit(107+reload_context*4+relation);
    end
    last_id=t.job_id;last_epoch=t.epoch;last_model=t.model_generation;last_program=t.program_generation;
    have_previous=1;reload_context=0;
  endfunction
  function void clear_recovery();
    recovery_kind=-1;recovery_phase=-1;recovery_waits=0;
    recovery_job_bound=0;recovery_job_key="";
  endfunction
  function void begin_recovery(int kind,int observed_phase,bit [4:0] observed_waits);
    recovery_kind=kind;recovery_phase=observed_phase;recovery_waits=observed_waits;
    recovery_job_bound=0;recovery_job_key="";
  endfunction
  function void write_fc_actual(abi2_uvm_job_result t);
    int outcome;
    outcome=t.success?0:(t.error_code==8'h0e)?2:1;
    sampled_outcome=outcome;sampled_overlap=int'(overlap_attempt);terminal_result.sample();
    hit(31+outcome*2+int'(overlap_attempt));
    active=0;
    // A recovery obligation belongs to the first subsequent accepted job.
    // Its terminal consumes the obligation even on error; a later success
    // must never retrospectively turn reset -> error -> success into a hit.
    if(recovery_kind>=0 && recovery_job_bound && t.request!=null && t.key()==recovery_job_key) begin
      if(t.success) begin
        if(recovery_kind==2 && recovery_phase>=0 && recovery_phase<=6) begin
          sampled_abort_phase=recovery_phase;abort_recovery.sample();hit(64+recovery_phase);
        end else if(recovery_kind<2 && recovery_phase>=0 && recovery_phase<=8) begin
          sampled_reset_kind=recovery_kind;sampled_reset_phase=recovery_phase;sampled_reuse=int'(recovery_reuse);
          reset_recovery.sample();
          hit(71+recovery_kind*18+recovery_phase*2+int'(recovery_reuse));
        end
        for(int ch=0;ch<5;ch++) if(recovery_waits[ch]) begin
          sampled_recovery_action=recovery_kind==2?0:1;sampled_channel=ch;backpressure_recovery.sample();
          hit(119+(recovery_kind==2?0:5)+ch);
        end
      end
      clear_recovery();
    end
    // An abort of the recovery job first retires the preceding obligation,
    // then creates a new abort origin for the following accepted job.
    if(outcome==2 && abort_phase>=0) begin_recovery(2,abort_phase,abort_waits);
    abort_phase=-1;abort_waits=0;
  endfunction
  function void write_fc_axi(abi2_uvm_axi_observation t);
    int dir,split,pos,place;
    logic [63:0] base;
    if(t.kind==ABI2_MEM_RESET) begin read_pending=0;write_pending=0;return;end
    if(t.kind==ABI2_MEM_AR || t.kind==ABI2_MEM_AW) begin
      dir=(t.kind==ABI2_MEM_AW);base=dir?output_base:input_base;
      split=(int'(base[11:0])+(dir?16:4040)>4096);
      sampled_direction=dir;sampled_split=split;
      if(t.addr==base) begin sampled_position=0;dma_boundary.sample();hit(37+dir*4+split*2);end
      if(t.addr+(int'(t.len)+1)*8==base+(dir?16:4040)) begin
        sampled_position=1;dma_boundary.sample();hit(38+dir*4+split*2);
      end
      if(dir) begin wlen=t.len;write_pending=1;write_in_burst=0;end
      else begin rlen=t.len;read_pending=1;end
    end
    if(t.kind==ABI2_MEM_R) begin
      pos=(t.beat==0)?0:(t.beat==rlen)?2:1;
      // Extra late responses are not middle beats of the owned burst.
      if(t.beat<=rlen) begin
        sampled_beat=pos;
        if(t.resp==2 || t.resp==3) begin
          sampled_response=int'(t.resp);read_response_error.sample();hit(45+(int'(t.resp)-2)*3+pos);
        end
        if(t.id!=0) begin read_id_error.sample();hit(51+pos);end
      end
      if(t.last && t.beat<rlen) begin
        sampled_rlast=t.beat==0?0:1;read_last_error.sample();hit(54+(t.beat==0?0:1));
      end
      if(!t.last && t.beat==rlen) begin sampled_rlast=2;read_last_error.sample();hit(56);end
      read_beats++;
      if(t.last && t.id==0) read_pending=0;
    end
    if(t.kind==ABI2_MEM_W) begin write_beats++;write_in_burst++;end
    if(t.kind==ABI2_MEM_B) begin
      split=(int'(output_base[11:0])+16>4096);
      place=!split?0:(write_beats<=1)?1:2;
      if(t.resp==2 || t.resp==3) begin
        sampled_response=int'(t.resp);sampled_burst_place=place;write_response_error.sample();
        hit(57+(int'(t.resp)-2)*3+place);
      end
      if(t.id!=0) begin sampled_bad_id=1;write_id_error.sample();hit(63);end
      if(t.id==0) write_pending=0;
    end
  endfunction
  task run_phase(uvm_phase phase);
    bit reset_now;
    int st;
    forever begin
      @(axil.monitor_cb);
      reset_now=(axil.monitor_cb.rst_ni!==1 || axil.monitor_cb.flush_i!==0);
      if(reset_now && !was_reset) begin
        begin_recovery(axil.monitor_cb.rst_ni!==1?0:1,
          (pending_configuration.num()!=0 || configuration_inflight_at_reset)?8:
          (phase_at_edge==8)?9:phase_at_edge,eligible_waits);
        abort_phase=-1;abort_waits=0;
        reload_context=recovery_kind+1;
        previous_state=-1;
      end
      was_reset=reset_now;
      if(reset_now) begin foreach(waits[i]) waits[i]=0;eligible_waits=0;continue;end
      configuration_inflight_at_reset=0;
      // The DUT's accepted-abort pulse is a read-only timing witness, not the
      // sequence's intention or a delayed AXI-Lite response timestamp.
      if(status_vif.cb.abort_pulse && active) begin
        if(status_vif.cb.core_done) abort_phase=6;
        else if(phase_at_edge<=5) abort_phase=phase_at_edge;
        abort_waits=eligible_waits;
      end
      st=int'(status_vif.cb.phase);
      if(st>=0 && st<12) begin
        state_hits[st]++;
        if(previous_state>=0 && previous_state!=st) transition_hits[previous_state][st]++;
        previous_state=st;
      end
      if(status_vif.cb.descriptor_pending) preflight_phase=6;
      if(status_vif.cb.parameter_pending) preflight_phase=7;
      if(axi.mon_cb.arvalid && !axi.mon_cb.arready) phase_at_edge=0;
      else if(axi.mon_cb.awvalid && !axi.mon_cb.awready) phase_at_edge=3;
      else if(axi.mon_cb.wvalid && !axi.mon_cb.wready) phase_at_edge=4;
      else if(write_pending && write_in_burst==wlen+1) phase_at_edge=5;
      else if(st==1 || st==2) phase_at_edge=preflight_phase;
      else if(st==3 || st==4 || read_pending) phase_at_edge=1;
      else if(st>=5 && st<=8) phase_at_edge=2;
      else if(pending_configuration.num()!=0) phase_at_edge=8;
      else phase_at_edge=9;
      waits[0]=(axi.mon_cb.arvalid && !axi.mon_cb.arready)?waits[0]+1:0;
      waits[1]=(read_pending && !axi.mon_cb.rvalid)?waits[1]+1:0;
      waits[2]=(axi.mon_cb.awvalid && !axi.mon_cb.awready)?waits[2]+1:0;
      waits[3]=(axi.mon_cb.wvalid && !axi.mon_cb.wready)?waits[3]+1:0;
      waits[4]=(write_pending && write_in_burst==wlen+1 && !axi.mon_cb.bvalid)?waits[4]+1:0;
      for(int ch=0;ch<5;ch++) eligible_waits[ch]=(waits[ch]>=2 && waits[ch]<=31);
    end
  endtask
  function void report_named_group(string name,int first_id,int last_id,real native_percent);
    int hit_count=0;
    real counter_percent,delta;
    for(int i=first_id;i<=last_id;i++) if(hits[i]) hit_count++;
    counter_percent=100.0*hit_count/(last_id-first_id+1);
    delta=native_percent-counter_percent;
    $display("ABI2_FC_GROUP name=%s bins=%0d hit=%0d native=%0.6f",name,last_id-first_id+1,hit_count,native_percent);
    if(delta>0.00001 || delta< -0.00001)
      `uvm_error("FC_NATIVE_MISMATCH",$sformatf("%s native=%0.6f counters=%0.6f",name,native_percent,counter_percent))
  endfunction
  function void report_phase(uvm_phase phase);
    int hit_count=0;
    foreach(hits[i]) if(hits[i]>0) begin hit_count++;$display("ABI2_FC_HIT id=%0d count=%0d",i,hits[i]);end
    $display("ABI2_FC_SUMMARY bins=129 hit=%0d native=%0.6f",hit_count,checkpoints.get_inst_coverage());
    report_named_group("csr_write",0,23,csr_write.get_inst_coverage());
    report_named_group("csr_read",24,27,csr_read.get_inst_coverage());
    report_named_group("start_decision",28,30,start_decision.get_inst_coverage());
    report_named_group("terminal_result",31,36,terminal_result.get_inst_coverage());
    report_named_group("dma_boundary",37,44,dma_boundary.get_inst_coverage());
    report_named_group("read_response_error",45,50,read_response_error.get_inst_coverage());
    report_named_group("read_id_error",51,53,read_id_error.get_inst_coverage());
    report_named_group("read_last_error",54,56,read_last_error.get_inst_coverage());
    report_named_group("write_response_error",57,62,write_response_error.get_inst_coverage());
    report_named_group("write_id_error",63,63,write_id_error.get_inst_coverage());
    report_named_group("abort_recovery",64,70,abort_recovery.get_inst_coverage());
    report_named_group("reset_recovery",71,106,reset_recovery.get_inst_coverage());
    report_named_group("reload_generations",107,118,reload_generations.get_inst_coverage());
    report_named_group("backpressure_recovery",119,128,backpressure_recovery.get_inst_coverage());
    foreach(state_hits[i]) if(state_hits[i]) $display("ABI2_CONTROLLER_STATE state=%0d count=%0d",i,state_hits[i]);
    foreach(transition_hits[i,j]) if(transition_hits[i][j])
      $display("ABI2_CONTROLLER_TRANSITION from=%0d to=%0d count=%0d",i,j,transition_hits[i][j]);
  endfunction
endclass
