class abi2_uvm_readmatrix_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_readmatrix_test)
  abi2_uvm_readmatrix_collector lifecycle;
  string abort_phase="read";
  abi2_uvm_readmatrix_cfg fault;
  abi2_uvm_readmatrix_monitor fault_mon;
  bit read_burst_mode;
  int first_beats,total_reads,burst_index,position,target_beat;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_memory_driver::type_id::set_inst_override(abi2_uvm_readmatrix_driver::get_type(),"uvm_test_top.memory_agent.driver");
    abi2_uvm_memory_monitor::type_id::set_inst_override(abi2_uvm_readmatrix_monitor::get_type(),"uvm_test_top.memory_agent.monitor");
    fault=abi2_uvm_readmatrix_cfg::type_id::create("fault");
    uvm_config_db#(abi2_uvm_readmatrix_cfg)::set(this,"memory_agent.*","fault_policy",fault);
    super.build_phase(phase);
    read_burst_mode=1; first_beats=16;
    lifecycle=abi2_uvm_readmatrix_collector::type_id::create("lifecycle",this);
    lifecycle.read_burst_mode=read_burst_mode;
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
    for(int n=0;n<19;n++) begin
      memory_cfg.read_gap_cycles=2;
      if(n<18) begin
        burst_index=(n/6==0)?0:((n/6==1)?16:31);
        first_beats=(n/6==0)?16:((n/6==1)?272:505);
        position=(n/2)%3;
        target_beat=(position==0)?0:((position==1)?7:first_beats-burst_index*16-1);
        fault.target=64'h1234567800001000+burst_index*128;
        fault.target_beat=target_beat; fault.response=2+(n%2);
      end else first_beats=505;
      input_base=(n<18)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n<18)?64'h2345678900002000:64'h2345678900004ff8;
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
      access(1,'h004,1,0,0,0,(n<18)?0:8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accept/reference accounting");
      if(n<18) begin
        while(memory_agent.monitor.r_count<total_reads+first_beats) @(negedge axil_cfg.vif.clk_i);
        verify(fault_mon.missing_count==n+1 && !memory_agent.monitor.read_pending &&
               memory_agent.monitor.aw_count==0,"RRESP fault/drain count");
        for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
        if(status_vif.irq!==1) `uvm_fatal("READ_TIMEOUT","RRESP fault did not complete")
        access(0,'h008,0,0,'h1d4,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==n+1 && lifecycle.completed==n+1 && lifecycle.pending_count()==0 &&
               status_vif.busy===0 && !memory_agent.monitor.read_pending,"RRESP fault did not release owner");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===8'ha5,"failed job wrote output");
        access(0,'h05c,0,0,input_base[31:0]+burst_index*128+target_beat*8,1);
        access(0,'h060,0,0,input_base[63:32],1);
        $display("ABI2_READ_MATRIX_DRAIN case=%0d R=%0d busy=0 faults=1 terminal=1",n,first_beats);
      end else begin
        wait(actual_collector.write_bytes==16);
        access(0,'h008,0,0,'h191,1);
        wait(status_vif.irq===1);
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==19 && actual_collector.completed==1,"recovery result not matched");
        verify(status_vif.compute_valid_cycles-compute_before_success==16667,"recovery compute count");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"recovery output differs");
      end
      total_reads+=first_beats;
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
    verify(collector.accepted==19 && lifecycle.accepted==19 && lifecycle.predicted==19 &&
           collector.commits==1 && collector.publishes==1 && lifecycle.completed==18 &&
           actual_collector.completed==1 && scoreboard.matched==19,"lifecycle/publication conservation");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
           csr_checker.responses==csr_checker.completed && csr_checker.intent_q.size()==0 && csr_checker.pending==null,
           "CSR conservation");
    verify(collector.requests==collector.handshakes && memory_agent.monitor.r_count==5263 &&
           memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA/config conservation");
    $display("ABI2_READ_MATRIX_RECOVERY accepted=19 failed=18 successful=1 matched=19 input_beats=%0d output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",total_reads);
    $display("ABI2_UVM_RESULT suite=readmatrix checks=%0d observed=%0d pending=%0d",
      checks+lifecycle.checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+lifecycle.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
