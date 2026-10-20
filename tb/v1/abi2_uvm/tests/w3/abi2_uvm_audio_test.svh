class abi2_uvm_audio_test extends abi2_uvm_bp_test;
  `uvm_component_utils(abi2_uvm_audio_test)
  abi2_uvm_audio_vectors vectors;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    string directory;
    abi2_uvm_fixture_reference::type_id::set_type_override(abi2_uvm_audio_reference::get_type());
    super.build_phase(phase);
    void'($value$plusargs("ABI2_FIXTURE_DIR=%s",directory));
    vectors=abi2_uvm_audio_vectors::type_id::create("stimulus_vectors"); vectors.load(directory);
    jobs=vectors.count;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base,start_cycle;
    int unsigned split_jobs; string actual_hex;
    phase.raise_objection(this); split_jobs=0;
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr); access(1,'h010,1);
    for(int n=0;n<jobs;n++) begin
      bit split;
      split=((vectors.first+n)%2)!=0; split_jobs+=int'(split);
      input_base=split?64'h1234567800003ff8:64'h1234567800001000;
      output_base=split?64'h2345678900004ff8:64'h2345678900002000;
      collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
      for(int i=0;i<4072;i++) void'(memory_cfg.mem.write_byte(input_base-16+i,8'h3c));
      for(int i=0;i<48;i++) void'(memory_cfg.mem.write_byte(output_base-16+i,8'ha5));
      for(int i=0;i<4040;i++) begin
        void'(memory_cfg.mem.write_byte(input_base+i,vectors.inputs[n].get(i)));
        void'(collector.reference_input.put(input_base+i,vectors.inputs[n].get(i)));
      end
      access(1,'h018,input_base[31:0]); access(1,'h01c,input_base[63:32]);
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]); access(1,'h028,'hbee0);
      start_cycle=status_vif.active_cycles;
      access(1,'h004,1,0,0,0,8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted/reference count");
      for(int budget=0;budget<4000000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
      if(status_vif.irq!==1) `uvm_fatal("AUDIO_TIMEOUT","job exceeded finite TB budget")
      // ERROR_STATUS[23:16] is controller-state telemetry, not an error bit.
      // The passive collector and numerical scoreboard require error_code[7:0]=0.
      access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
      verify(scoreboard.matched==n+1,"independent numerical scoreboard did not match");
      actual_hex="";
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(output_base+i)===vectors.outputs[n].get(i),"offline logits/padding mismatch");
        actual_hex={actual_hex,$sformatf("%02x",memory_cfg.mem.read_byte(output_base+i))};
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c &&
               memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guards");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 &&
               memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guards");
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===vectors.inputs[n].get(i),"input modified");
      $display("ABI2_AUDIO_SAMPLE index=%0d split=%0d bytes=%s start_to_checked_cycles=%0d matched=%0d",
        vectors.first+n,split,actual_hex,status_vif.active_cycles-start_cycle,scoreboard.matched);
      access(1,'h010,0); verify(status_vif.irq===0,"IRQ masking"); access(0,'h014,0,0,1,1);
      access(1,'h010,1); verify(status_vif.irq===1,"IRQ retention");
      access(1,'h004,4); verify(status_vif.irq===1,"status clear must not acknowledge IRQ");
      access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      verify(status_vif.irq===0 && status_vif.busy===0,"idle after acknowledge");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i); scoreboard.finish_checks();
    verify(collector.commits==1 && collector.publishes==1 && collector.accepted==jobs &&
      collector.requests==collector.handshakes && collector.pending_count()==0,"configuration conservation/no reload");
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed &&
      csr_checker.requests==csr_checker.responses && csr_checker.responses==csr_checker.completed &&
      csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR conservation");
    verify(actual_collector.completed==jobs && actual_collector.irq_rises==jobs &&
      actual_collector.start_stall_reads>0,"completion and start overlap witnesses");
    verify(memory_agent.monitor.r_count==jobs*505 && memory_agent.monitor.w_count==jobs*2 &&
      memory_agent.monitor.ar_count==jobs*32+split_jobs && memory_agent.monitor.aw_count==jobs+split_jobs &&
      memory_agent.monitor.b_count==jobs+split_jobs && !memory_agent.monitor.read_pending &&
      !memory_agent.monitor.write_pending,"DMA conservation");
    verify(status_vif.compute_valid_cycles==jobs*16667,"Macro count");
    verify(coverage.events[0]==memory_agent.monitor.ar_count && coverage.events[1]==jobs*505 &&
      coverage.events[2]==memory_agent.monitor.aw_count && coverage.events[3]==jobs*2 &&
      coverage.events[4]==memory_agent.monitor.b_count,"timing event conservation");
    $display("ABI2_AUDIO_BATCH first=%0d jobs=%0d accepted=%0d expected=%0d actual=%0d matched=%0d R=%0d W=%0d B=%0d AR=%0d AW=%0d commits=%0d publishes=%0d macro=%0d pending=%0d",
      vectors.first,jobs,collector.accepted,reference_model.emitted,actual_collector.completed,scoreboard.matched,
      memory_agent.monitor.r_count,memory_agent.monitor.w_count,memory_agent.monitor.b_count,
      memory_agent.monitor.ar_count,memory_agent.monitor.aw_count,collector.commits,collector.publishes,
      status_vif.compute_valid_cycles,scoreboard.pending_count());
    $display("ABI2_UVM_RESULT suite=audio checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+actual_collector.checks+
      memory_agent.monitor.checks+axil_agent.mon.checks+coverage.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
