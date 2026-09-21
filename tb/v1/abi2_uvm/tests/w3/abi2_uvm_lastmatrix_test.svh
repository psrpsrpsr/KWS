class abi2_uvm_lastmatrix_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_lastmatrix_test)
  abi2_uvm_lastmatrix_collector lifecycle;
  string abort_phase="read";
  abi2_uvm_lastmatrix_cfg fault;
  abi2_uvm_lastmatrix_monitor fault_mon;
  bit read_burst_mode;
  int first_beats,limit_beats,burst_start,burst_index,reservation;
  bit early;
  string kind="early",position="first";
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    abi2_uvm_memory_driver::type_id::set_inst_override(abi2_uvm_lastmatrix_driver::get_type(),"uvm_test_top.memory_agent.driver");
    abi2_uvm_memory_monitor::type_id::set_inst_override(abi2_uvm_lastmatrix_monitor::get_type(),"uvm_test_top.memory_agent.monitor");
    fault=abi2_uvm_lastmatrix_cfg::type_id::create("fault");
    uvm_config_db#(abi2_uvm_lastmatrix_cfg)::set(this,"memory_agent.*","fault_policy",fault);
    super.build_phase(phase);
    rc=$value$plusargs("LAST_KIND=%s",kind); rc=$value$plusargs("LAST_POSITION=%s",position);
    if(kind!="early" && kind!="missing") `uvm_fatal("LAST_CFG","bad kind")
    if(position!="first" && position!="middle" && position!="last") `uvm_fatal("LAST_CFG","bad position")
    early=(kind=="early"); burst_index=(position=="first")?0:((position=="middle")?16:31);
    burst_start=burst_index*16; reservation=(position=="first")?16:((position=="middle")?272:505);
    limit_beats=early?burst_start+8:reservation; first_beats=limit_beats+(early?0:1);
    read_burst_mode=1; fault.early=early; fault.target=64'h1234567800001000+burst_start*8;
    lifecycle=abi2_uvm_lastmatrix_collector::type_id::create("lifecycle",this);
    lifecycle.read_burst_mode=read_burst_mode;
    lifecycle.early=early; lifecycle.limit_beats=limit_beats; lifecycle.reservation=reservation; lifecycle.burst_start=burst_start;
    lifecycle.success_collector=actual_collector;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(lifecycle.csr_imp);
    collector.candidate_ap.connect(lifecycle.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(lifecycle.accepted_imp);
    reference_model.expected_ap.connect(lifecycle.expected_imp);
    lifecycle.expected_ap.connect(scoreboard.expected_imp);
    lifecycle.actual_ap.connect(scoreboard.actual_imp);
    memory_agent.monitor.observed_ap.connect(lifecycle.axi_imp);
    status_monitor.observed_ap.connect(lifecycle.status_imp);
    actual_collector.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base,compute_before_success;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    if(!$cast(fault_mon,memory_agent.monitor)) `uvm_fatal("FAULT_CFG","monitor override missing")
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr);
    access(1,'h010,1);
    for(int n=0;n<2;n++) begin
      memory_cfg.read_gap_cycles=(read_burst_mode && n==0)?64:2;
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
      access(1,'h028,'hbee0);
      compute_before_success=status_vif.compute_valid_cycles;
      access(1,'h004,1,0,0,0,(n==0)?0:8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accept/reference accounting");
      if(n==0) begin
        while(memory_agent.monitor.r_count<limit_beats) @(negedge axil_cfg.vif.clk_i);
        verify(fault_mon.missing_count==1 && memory_agent.monitor.read_pending==!early &&
          memory_agent.monitor.ar_count==burst_index+1 && memory_agent.monitor.aw_count==0,"RLAST not injected at target burst");
        for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
        if(status_vif.irq!==1) `uvm_fatal("LAST_TIMEOUT","RLAST did not report one fault")
        access(0,'h008); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        access(0,'h05c,0,0,input_base[31:0]+(limit_beats-1)*8,1); access(0,'h060,0,0,input_base[63:32],1);
        verify(scoreboard.matched==1 && lifecycle.completed==1 && lifecycle.pending_count()==!early &&
          status_vif.busy===!early && memory_agent.monitor.read_pending==!early,"RLAST ownership");
        if(!early) begin
          access(1,'h004,1,2); repeat(64) @(negedge axil_cfg.vif.clk_i);
          verify(collector.accepted==1 && lifecycle.irq_rises==1 && memory_agent.monitor.r_count==limit_beats &&
            memory_agent.monitor.read_pending && status_vif.busy===1,"missing-LAST ownership hold");
          fault.release_late=1;
          for(int budget=0;budget<10000 && status_vif.busy!==0;budget++) @(negedge axil_cfg.vif.clk_i);
          verify(status_vif.busy===0 && !memory_agent.monitor.read_pending && lifecycle.late_seen==1 &&
            fault_mon.late_count==1 && lifecycle.pending_count()==0,"late LAST did not release");
        end
        verify(memory_agent.monitor.r_count==first_beats && memory_agent.monitor.aw_count==0 &&
          status_vif.compute_valid_cycles==0,"unexpected DMA/compute after fault");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===8'ha5,"failed job wrote output");
        $display("ABI2_LAST_MATRIX_RELEASE kind=%s position=%s R=%0d busy=0 terminal=1",kind,position,first_beats);
      end else begin
        wait(actual_collector.write_bytes==16);
        access(0,'h008,0,0,'h191,1);
        wait(status_vif.irq===1);
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==2 && actual_collector.completed==1,"recovery result not matched");
        verify(status_vif.compute_valid_cycles-compute_before_success==16667,"recovery compute count");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"recovery output differs");
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard");
      end
      access(1,'h004,4); access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      verify(status_vif.busy===0 && status_vif.irq===0,"idle after clear/ack");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(collector.accepted==2 && lifecycle.accepted==2 && lifecycle.predicted==2 &&
           collector.commits==1 && collector.publishes==1 && lifecycle.completed==1 &&
           actual_collector.completed==1 && scoreboard.matched==2,"lifecycle/publication conservation");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
           csr_checker.responses==csr_checker.completed && csr_checker.intent_q.size()==0 && csr_checker.pending==null,
           "CSR conservation");
    verify(collector.requests==collector.handshakes && memory_agent.monitor.r_count==first_beats+505 &&
           memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA/config conservation");
    $display("ABI2_LAST_MATRIX_RECOVERY kind=%s position=%s accepted=2 failed=1 successful=1 matched=2 input_beats=%0d output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",kind,position,first_beats+505);
    $display("ABI2_UVM_RESULT suite=lastmatrix checks=%0d observed=%0d pending=%0d",
      checks+lifecycle.checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+lifecycle.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
