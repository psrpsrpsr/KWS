// Quiescent configuration-boundary recovery. This bridge accepts reset only
// after an independently checked completed job and with no bus/config owner.
// It does not convert reset cancellation into a successful result.
`uvm_analysis_imp_decl(_coverage_reload_axi)
class abi2_uvm_coverage_reload_bridge extends uvm_component;
  `uvm_component_utils(abi2_uvm_coverage_reload_bridge)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_coverage_reload_bridge) observed_imp;
  uvm_analysis_imp_coverage_reload_axi#(abi2_uvm_axi_observation,abi2_uvm_coverage_reload_bridge) axi_imp;
  abi2_uvm_resetmatrix_config shadow;
  abi2_uvm_job_scoreboard jobs;
  abi2_uvm_w3_actual_collector actual;
  virtual abi2_uvm_axil_if vif;
  int por,recoveries,bus_resets;
  function new(string name,uvm_component parent);
    super.new(name,parent);observed_imp=new("observed_imp",this);axi_imp=new("axi_imp",this);
  endfunction
  function void write(abi2_uvm_axil_observation item);
    if(item.event_kind!=AXIL_RESET) begin shadow.write(item);return;end
    if(por==0) begin
      if(item.epoch!=1 || vif.monitor_cb.rst_ni!==0 || jobs.pending_count()!=0)
        `uvm_fatal("COVERAGE_RELOAD_POR","invalid initial reset")
      por++;shadow.reset_state(item.epoch);return;
    end
    if(shadow.pending_count()!=0 || jobs.pending_count()!=0 || actual.pending_count()!=0 ||
       jobs.matched!=1 || recoveries!=0)
      `uvm_fatal("COVERAGE_RELOAD_SCOPE","reset requires exactly one matched completed job and no owner")
    if(vif.monitor_cb.rst_ni===0) shadow.reset_state(item.epoch);
    else if(vif.monitor_cb.flush_i===1) shadow.preserve_flush(item.epoch);
    else `uvm_fatal("COVERAGE_RELOAD_KIND","reset event without public reset or flush")
    jobs.common_reset(item.epoch);recoveries++;
  endfunction
  function void write_coverage_reload_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      if(actual.pending_count()!=0 || jobs.pending_count()!=0)
        `uvm_fatal("COVERAGE_RELOAD_OWNER","bus reset while a job remained outstanding")
      actual.previous_irq=0;bus_resets++;
    end else actual.write_w3_axi(item);
  endfunction
endclass

class abi2_uvm_coverage_reload_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_coverage_reload_test)
  abi2_uvm_coverage_reload_bridge recovery;
  string reset_kind="none";
  int relation=0,reuse_job_id=1;
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    abi2_uvm_config_collector::type_id::set_inst_override(abi2_uvm_resetmatrix_config::get_type(),"uvm_test_top.collector");
    super.build_phase(phase);
    rc=$value$plusargs("RESET_KIND=%s",reset_kind);
    rc=$value$plusargs("COVERAGE_RELATION=%d",relation);
    rc=$value$plusargs("COVERAGE_REUSE_ID=%d",reuse_job_id);
    if(reset_kind!="none" && reset_kind!="hard" && reset_kind!="flush") `uvm_fatal("COVERAGE_RELOAD_CFG","bad reset kind")
    if(relation<0 || relation>3 || (reuse_job_id!=0 && reuse_job_id!=1)) `uvm_fatal("COVERAGE_RELOAD_CFG","invalid relation/reuse")
    recovery=abi2_uvm_coverage_reload_bridge::type_id::create("recovery",this);
    if(!$cast(recovery.shadow,collector)) `uvm_fatal("COVERAGE_RELOAD_CFG","shadow override missing")
    recovery.jobs=scoreboard;recovery.actual=actual_collector;recovery.vif=axil_cfg.vif;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(recovery.observed_imp);
    axil_agent.mon.observed_ap.connect(actual_collector.csr_imp);
    collector.candidate_ap.connect(actual_collector.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(actual_collector.accepted_imp);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
    memory_agent.monitor.observed_ap.connect(recovery.axi_imp);
    status_monitor.observed_ap.connect(actual_collector.status_imp);
    actual_collector.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task load_configuration();
    abi2_uvm_w3_control_seq seq;
    seq=abi2_uvm_w3_control_seq::type_id::create("authenticated_reload");
    seq.intent_checker=csr_checker;seq.fixture=fixture;seq.load_all=1;seq.start(axil_agent.seqr);
  endtask
  task republish_configuration();
    logic [31:0] value;
    // The payload remains the authenticated image. A new publication generation
    // is caused only by architecturally accepted publish/COMMIT commands.
    if(relation[1]) access(1,'h800,2);
    if(relation[0]) begin
      access(1,'h700,1);
      for(int i=0;i<276;i++) begin
        for(int b=0;b<4;b++) value[b*8+:8]=fixture.descriptors.get(i*4+b);
        access(1,'h100+i*4,value);
      end
      access(1,'h704,69);access(1,'h708,fixture.metadata[1]);
      access(1,'h70c,fixture.metadata[0]);access(1,'h710,2);access(1,'h700,2);
    end
    access(0,'h718,0,0,relation[0]?2:1,1);
    verify(collector.model_is_valid(),"publication must remain valid before START");
  endtask
  task run_phase(uvm_phase phase);
    longint unsigned input_base,output_base,compute_before;
    logic [15:0] current_job_id;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1);repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_configuration();
    for(int n=0;n<2;n++) begin
      if(n==1) begin
        if(reset_kind!="none") begin
          // Configuration is quiescent and the completed IRQ has been cleared.
          // This is the observer's phase-8 configuration/idle boundary, not an
          // in-flight configuration cancellation scenario.
          access(0,'h718,0,0,1,1);
          repeat(4) @(negedge axil_cfg.vif.clk_i);
          verify(status_vif.busy===0 && status_vif.irq===0 &&
                 !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,
                 "reset boundary must be quiescent");
          if(reset_kind=="hard") axil_cfg.vif.rst_ni=0;else axil_cfg.vif.flush_i=1;
          repeat(4) @(negedge axil_cfg.vif.clk_i);
          axil_cfg.vif.rst_ni=1;axil_cfg.vif.flush_i=0;
          repeat(12) @(negedge axil_cfg.vif.clk_i);
          if(reset_kind=="hard") begin
            verify(!collector.model_is_valid() && collector.active_generation()==0,"hard reset invalidates publication");
            load_configuration();
          end else verify(collector.model_is_valid() && collector.active_generation()==1,"flush preserves publication");
        end
        republish_configuration();
      end
      access(1,'h010,1);
      input_base=(n==0)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n==0)?64'h2345678900002000:64'h2345678900004ff8;
      current_job_id=(n==0 || reuse_job_id)?16'hbee0:16'hbee1;
      collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
      for(int i=0;i<4072;i++) void'(memory_cfg.mem.write_byte(input_base-16+i,8'h3c));
      for(int i=0;i<48;i++) void'(memory_cfg.mem.write_byte(output_base-16+i,8'ha5));
      for(int i=0;i<4040;i++) begin
        void'(memory_cfg.mem.write_byte(input_base+i,fixture.input_bytes.get(i)));
        void'(collector.reference_input.put(input_base+i,fixture.input_bytes.get(i)));
      end
      access(1,'h018,input_base[31:0]);access(1,'h01c,input_base[63:32]);
      access(1,'h020,output_base[31:0]);access(1,'h024,output_base[63:32]);access(1,'h028,current_job_id);
      compute_before=status_vif.compute_valid_cycles;
      access(1,'h004,1,0,0,0,8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted/reference conservation");
      wait(actual_collector.write_bytes==16);access(0,'h008,0,0,'h191,1);
      wait(status_vif.irq===1);
      access(0,'h008,0,0,'h1d2,1);access(0,'h00c);access(0,'h028,0,0,current_job_id,1);
      verify(scoreboard.matched==n+1 && actual_collector.completed==n+1,"every job independently matched");
      verify(status_vif.compute_valid_cycles-compute_before==16667,"full69 compute count");
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input unchanged");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"numerical output mismatch");
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard");
      end
      access(1,'h004,4);access(1,'h014,1);access(0,'h008,0,0,'h190,1);
      verify(status_vif.irq===0 && status_vif.busy===0,"idle/IRQ after clear");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(scoreboard.expected_count==2 && scoreboard.actual_count==2 && scoreboard.matched==2 &&
           scoreboard.cancelled_expected==0 && scoreboard.cancelled_actual==0,"no completed job may be cancelled");
    verify(recovery.recoveries==((reset_kind=="none")?0:1) && recovery.bus_resets==recovery.recoveries,"reset accounting");
    verify(collector.commits==1+int'(reset_kind=="hard")+int'(relation[0]) &&
           collector.publishes==1+int'(reset_kind=="hard")+int'(relation[1]),"publish/COMMIT count");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
           csr_checker.responses==csr_checker.completed && csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR conservation");
    verify(collector.accepted==2 && collector.requests==collector.handshakes && collector.pending_count()==0,"config conservation");
    verify(memory_agent.monitor.r_count==1010 && memory_agent.monitor.w_count==4 && memory_agent.monitor.b_count==3 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA conservation");
    $display("ABI2_COVERAGE_RELOAD kind=%s relation=%0d reuse=%0d accepted=2 matched=2 resets=%0d cancelled=0 pending=0",reset_kind,relation,reuse_job_id,recovery.recoveries);
    $display("ABI2_UVM_RESULT suite=coveragereload checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
