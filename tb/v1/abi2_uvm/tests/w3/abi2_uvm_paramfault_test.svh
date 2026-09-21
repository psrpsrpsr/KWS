class abi2_uvm_paramfault_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_paramfault_test)
  abi2_uvm_paramfault_collector lifecycle;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_fixture_reference::type_id::set_inst_override(abi2_uvm_paramfault_reference::get_type(),"uvm_test_top.reference_model");
    super.build_phase(phase);
    lifecycle=abi2_uvm_paramfault_collector::type_id::create("lifecycle",this);
    lifecycle.success_collector=actual_collector;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(lifecycle.csr_imp);
    collector.candidate_ap.connect(lifecycle.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(lifecycle.accepted_imp);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
    lifecycle.actual_ap.connect(scoreboard.actual_imp);
    actual_collector.actual_ap.connect(scoreboard.actual_imp);
    memory_agent.monitor.observed_ap.connect(lifecycle.axi_imp);
    status_monitor.observed_ap.connect(lifecycle.status_imp);
  endfunction
  task parameter_record(int scenario,bit corrupt);
    abi2_uvm_w3_control_seq helper;
    int record_index;
    logic [31:0] value;
    record_index=((scenario%3==0)?3:((scenario%3==1)?695:1687))+((scenario/3)%2);
    helper=abi2_uvm_w3_control_seq::type_id::create("parameter_words");
    access(1,'h830,record_index);
    for(int i=0;i<4;i++) begin
      value=helper.word_value(fixture.parameters,record_index*16+i*4);
      if(corrupt && i==3) begin
        if(scenario<6) value^=32'h01000000;
        else value=(value&32'h0fffffff)|32'hf0000000;
      end
      access(1,'h834+i*4,value);
    end
    access(1,'h844,1);
  endtask
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base;
    int bad_index;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr); access(1,'h010,1);
    for(int n=0;n<13;n++) begin
      if(n>0) parameter_record(n-1,0);
      if(n<12) parameter_record(n,1);
      access(1,'h800,2);
      access(0,'h718,0,0,1,1); access(0,'h724,0,0,0,1);
      verify(collector.commits==1 && collector.publishes==n+2,"publication generation mismatch");
      input_base=(n<12)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n<12)?64'h2345678900002000:64'h2345678900004ff8;
      collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
      for(int i=0;i<4072;i++) void'(memory_cfg.mem.write_byte(input_base-16+i,8'h3c));
      for(int i=0;i<48;i++) void'(memory_cfg.mem.write_byte(output_base-16+i,8'ha5));
      for(int i=0;i<4040;i++) begin
        void'(memory_cfg.mem.write_byte(input_base+i,fixture.input_bytes.get(i)));
        void'(collector.reference_input.put(input_base+i,fixture.input_bytes.get(i)));
      end
      access(1,'h018,input_base[31:0]); access(1,'h01c,input_base[63:32]);
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]); access(1,'h028,'hbee0);
      access(1,'h004,1,0,0,0,(n==12)?8000:0);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted START/reference missing");
      if(n<12) begin
        for(int budget=0;budget<100000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
        if(status_vif.irq!==1) `uvm_fatal("PREF_TIMEOUT","paramfault failed to terminate")
        access(0,'h008,0,0,'h1d4,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==n+1 && lifecycle.completed==n+1 && lifecycle.irq_rises==n+1 &&
               status_vif.busy===0 && status_vif.compute_valid_cycles==0 &&
               memory_agent.monitor.ar_count==0 && memory_agent.monitor.aw_count==0,
               "paramfault failure performed work or missed result");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===8'ha5,"failed paramfault wrote output");
      end else begin
        wait(actual_collector.write_bytes==16); access(0,'h008,0,0,'h191,1);
        wait(status_vif.irq===1);
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==13 && actual_collector.completed==1 &&
               status_vif.compute_valid_cycles==16667,"repaired program did not complete numerically");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"recovery output mismatch");
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard");
      end
      access(1,'h004,4); access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      verify(status_vif.busy===0 && status_vif.irq===0,"idle after failure/success");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i); scoreboard.finish_checks();
    verify(collector.accepted==13 && reference_model.received==13 && reference_model.emitted==13 &&
           reference_model.rejected==0 && lifecycle.accepted==13 && lifecycle.completed==12 &&
           collector.commits==1 && collector.publishes==14 && scoreboard.matched==13,"final task conservation");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
           csr_checker.responses==csr_checker.completed && csr_checker.intent_q.size()==0 && csr_checker.pending==null,
           "CSR conservation");
    verify(collector.requests==collector.handshakes && memory_agent.monitor.r_count==505 &&
           memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA conservation");
    $display("ABI2_PARAM_RECOVERY accepted=13 failed=12 successful=1 matched=13 R=505 W=2 B=2 publishes=14 commits=1 same_job_id=1");
    $display("ABI2_UVM_RESULT suite=paramfault checks=%0d observed=%0d pending=%0d",
      checks+lifecycle.checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+lifecycle.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
