class abi2_uvm_configreset_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_configreset_test)
  abi2_uvm_configreset_shadow shadow;
  abi2_uvm_d08_csr recover_csr;
  abi2_uvm_configreset_bridge recovery;
  virtual abi2_uvm_config_flush_if witness;
  string mode;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    abi2_uvm_config_collector::type_id::set_inst_override(abi2_uvm_configreset_shadow::get_type(),"uvm_test_top.collector");
    abi2_uvm_csr_scoreboard::type_id::set_inst_override(abi2_uvm_d08_csr::get_type(),"uvm_test_top.csr_checker");
    super.build_phase(phase);
    if(!$cast(shadow,collector) || !$cast(recover_csr,csr_checker)) `uvm_fatal("D08_CFG","factory override missing")
    if(!uvm_config_db#(virtual abi2_uvm_config_flush_if)::get(this,"","witness",witness)) `uvm_fatal("D08_CFG","witness missing")
    rc=$value$plusargs("CONFIG_RESET_CASE=%s",mode);
    if(mode!="pre" && mode!="post" && mode!="visible" && mode!="metadata") `uvm_fatal("D08_CFG","invalid case")
    if(jobs!=1) `uvm_fatal("D08_CFG","one recovery job required")
    recovery=abi2_uvm_configreset_bridge::type_id::create("recovery",this);
    recovery.shadow=shadow; recovery.jobs=scoreboard; recovery.actual=actual_collector; recovery.vif=axil_cfg.vif;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(recover_csr.recovery_imp);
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
  task config_reset_scenario();
    abi2_uvm_axil_single_seq seq;
    logic [31:0] value;
    int generation;
    if(mode!="metadata") begin
      access(1,'h700,1);
      for(int i=0;i<276;i++) begin
        for(int b=0;b<4;b++) value[b*8+:8]=fixture.descriptors.get(i*4+b);
        access(1,'h100+i*4,value);
      end
      access(1,'h704,69); access(1,'h708,fixture.metadata[1]);
      access(1,'h70c,fixture.metadata[0]); access(1,'h710,2);
    end
    seq=abi2_uvm_axil_single_seq::type_id::create("cancelled_config");
    seq.op=abi2_uvm_axil_item::type_id::create("config_op");
    seq.op.write=1; seq.op.addr=(mode=="metadata")?'h808:'h700;
    seq.op.data=(mode=="metadata")?fixture.metadata[0]:2;
    seq.op.strb=15; seq.op.response_delay=5000;
    recover_csr.add_intent(1,seq.op.addr,seq.op.data,15,0,0,0);
    shadow.target=seq.op.addr; shadow.effect_expected=(mode!="pre"); shadow.armed=1; recover_csr.armed=1;
    fork
      seq.start(axil_agent.seqr);
      begin
        if(mode=="pre") begin
          while(witness.commit_request!==1) @(negedge axil_cfg.vif.clk_i);
          @(negedge axil_cfg.vif.clk_i);
          verify(witness.commit_response===0 && axil_cfg.vif.bvalid===0,"missed pre-publication window");
        end else if(mode=="post") begin
          while(witness.commit_response!==1) @(negedge axil_cfg.vif.clk_i);
          verify(witness.commit_error===0 && axil_cfg.vif.bvalid===0,"missed published/no-B window");
        end else if(mode=="visible") begin
          while(axil_cfg.vif.bvalid!==1) @(negedge axil_cfg.vif.clk_i);
          // Let the passive monitor record the visible-but-unaccepted response.
          @(negedge axil_cfg.vif.clk_i);
          verify(axil_cfg.vif.bready===0 && axil_cfg.vif.bresp===0,"B not held");
        end else begin
          while(witness.metadata_request!==1) @(negedge axil_cfg.vif.clk_i);
          @(negedge axil_cfg.vif.clk_i);
          verify(axil_cfg.vif.bvalid===0,"metadata response already visible");
        end
        $display("ABI2_CONFIG_RESET_ASSERT case=%s BVALID=%0b BREADY=%0b",mode,axil_cfg.vif.bvalid,axil_cfg.vif.bready);
        axil_cfg.vif.rst_ni=0;
        repeat(4) @(negedge axil_cfg.vif.clk_i);
        axil_cfg.vif.rst_ni=1;
      end
    join
    verify(seq.op.aborted && recover_csr.cancelled==1 && shadow.hard_resets==1,"command not reset-cancelled");
    repeat(4) @(negedge axil_cfg.vif.clk_i);
    verify(shadow.active_generation()==0 && !shadow.model_is_valid() &&
           collector.accepted==0 && scoreboard.pending_count()==0,
           "hard reset must invalidate both publications, without a job");
    access(0,'h008,0,0,0,1);
    access(0,'h718,0,0,0,1); access(0,'h71c,0,0,0,1);
    access(0,'h704,0,0,0,1); access(0,'h808,0,0,0,1);
    access(1,'h004,1,2); // Cleared publications cannot START.
    verify(memory_agent.monitor.ar_count==0 && memory_agent.monitor.aw_count==0 &&
           status_vif.busy===0 && status_vif.irq===0,"config reset caused job/DMA");
    $display("ABI2_CONFIG_RESET_EMPTY case=%s generation=0 model_valid=0 cancelled=1 accepted=0 pending=0",mode);
    begin
      abi2_uvm_w3_control_seq reload;
      reload=abi2_uvm_w3_control_seq::type_id::create("reload_after_hard_reset");
      reload.intent_checker=csr_checker; reload.fixture=fixture; reload.load_all=1;
      reload.start(axil_agent.seqr);
    end
    verify(shadow.active_generation()==1 && shadow.model_is_valid() &&
           collector.publishes==2 && collector.commits==((mode=="visible")?3:2),
           "fresh full reloading and observed publication conservation");
    $display("ABI2_CONFIG_RESET_RELOAD case=%s generation=1 publishes=2 commits=%0d pending=0",mode,collector.commits);
  endtask
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr);
    verify(collector.commits==1 && collector.publishes==1,"real COMMIT/publish accounting");
    config_reset_scenario();
    access(1,'h010,1); // Enable IRQ before accepted START.
    for(int n=0;n<jobs;n++) begin
      prepare_job(n);
      input_base=(n==0)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n==0)?64'h2345678900002000:64'h2345678900004ff8;
      collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
      for(int i=0;i<4072;i++) void'(memory_cfg.mem.write_byte(input_base-16+i,8'h3c));
      for(int i=0;i<48;i++) void'(memory_cfg.mem.write_byte(output_base-16+i,8'ha5));
      for(int i=0;i<4040;i++) begin
        void'(memory_cfg.mem.write_byte(input_base+i,fixture.input_bytes.get(i)));
        void'(collector.reference_input.put(input_base+i,fixture.input_bytes.get(i)));
      end
      access(1,'h018,input_base[31:0]); access(1,'h01c,input_base[63:32]);
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]);
      access(1,'h028,'hbee0); // Deliberate software job-ID reuse.
      before_start();
      access(1,'h004,1,0,0,0,8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted job/reference missing");
      after_start();
      wait(actual_collector.write_bytes==16);
      // Real R/B transactions must expose no successful completion while final
      // output B is delayed. The monitor independently checks status ordering.
      access(0,'h008,0,0,32'h191,1);
      wait(status_vif.irq===1);
      access(0,'h008,0,0,32'h1d2,1);
      access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
      verify(scoreboard.matched==n+1,"actual output/CSR/IRQ summary not paired");
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input memory modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c &&
               memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard modified");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 &&
               memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard modified");
        verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"external output memory mismatch");
      end
      // Masking IRQ must not clear pending. STATUS_CLEAR must not acknowledge IRQ.
      access(1,'h010,0); verify(status_vif.irq===0,"IRQ disable failed");
      access(0,'h014,0,0,1,1); access(1,'h010,1);
      verify(status_vif.irq===1,"pending IRQ did not reassert after enable");
      access(1,'h004,4); access(0,'h008,0,0,32'h1d0,1);
      verify(status_vif.irq===1,"STATUS_CLEAR acknowledged IRQ");
      access(1,'h014,1); access(1,'h014,1); access(0,'h014,0,0,0,1);
      access(0,'h008,0,0,32'h190,1); verify(status_vif.irq===0 && status_vif.busy===0,"final idle/IRQ");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed+recover_csr.cancelled &&
           csr_checker.requests==csr_checker.responses+recover_csr.cancelled-recover_csr.cancelled_visible && csr_checker.responses==csr_checker.completed+recover_csr.cancelled_visible &&
           csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR intent conservation");
    verify(collector.requests==collector.handshakes+collector.cancelled_requests && collector.pending_count()==0 &&
           collector.accepted==jobs,"configuration collector conservation");
    verify(actual_collector.completed==jobs && actual_collector.core_before_b>=jobs &&
           actual_collector.no_early_status>=jobs && actual_collector.start_stall_reads>0,"required ordering witnesses absent");
    verify(memory_agent.monitor.r_count==jobs*505 && memory_agent.monitor.w_count==jobs*2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA monitor conservation");
    verify(status_vif.compute_valid_cycles==jobs*16667,"Macro compute count differs from frozen full69");
    `uvm_info("W3_COUNTS",$sformatf("jobs=%0d accepted=%0d expected=%0d actual=%0d matched=%0d input_beats=%0d output_beats=%0d b=%0d core_before_b=%0d early_status_checks=%0d start_stall_reads=%0d macro_compute=%0d csr=%0d",
      jobs,collector.accepted,reference_model.emitted,actual_collector.completed,scoreboard.matched,
      memory_agent.monitor.r_count,memory_agent.monitor.w_count,memory_agent.monitor.b_count,
      actual_collector.core_before_b,actual_collector.no_early_status,actual_collector.start_stall_reads,
      status_vif.compute_valid_cycles,csr_checker.completed),UVM_LOW)
    $display("ABI2_UVM_RESULT suite=configreset checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    verify(shadow.hard_resets==1 && recover_csr.cancelled==1 && recovery.bus_resets==1,"exact flush counts");
    $display("ABI2_CONFIG_RESET_RECOVERY case=%s cancelled=1 resets=1 accepted=1 matched=1 R=505 W=2 B=1",mode);
    phase.drop_objection(this);
  endtask
endclass
