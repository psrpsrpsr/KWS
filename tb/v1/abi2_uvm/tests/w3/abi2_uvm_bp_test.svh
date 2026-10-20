// Full DUT sample0, two address layouts, same job ID, no reset/reload.
// The existing passive actual collector checks IRQ/final-B ordering; unlike
// fixed-delay W3, this test does not assume a CSR read fits inside the B gap.
class abi2_uvm_bp_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_bp_test)
  abi2_uvm_bp_cfg bp;
  abi2_uvm_bp_monitor timing;
  abi2_uvm_bp_coverage coverage;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_memory_driver::type_id::set_type_override(abi2_uvm_bp_driver::get_type());
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.arguments();
    uvm_config_db#(abi2_uvm_bp_cfg)::set(this,"memory_agent.driver","bp",bp);
    super.build_phase(phase);
    timing=abi2_uvm_bp_monitor::type_id::create("timing",this); timing.vif=memory_cfg.vif; timing.policy=bp;
    coverage=abi2_uvm_bp_coverage::type_id::create("coverage",this); coverage.policy=bp;
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase); timing.observed_ap.connect(coverage.analysis_export);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr); access(1,'h010,1);
    for(int n=0;n<jobs;n++) begin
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
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]); access(1,'h028,'hbee0);
      access(1,'h004,1,0,0,0,8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted/reference count");
      for(int budget=0;budget<4000000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
      if(status_vif.irq!==1) `uvm_fatal("BP_JOB_TIMEOUT","legal random job exceeded TB cycle budget")
      access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
      verify(scoreboard.matched==n+1,"independent golden result not matched");
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input changed");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guards");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guards");
        verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"external output golden");
      end
      access(1,'h010,0); verify(status_vif.irq===0,"IRQ masking"); access(0,'h014,0,0,1,1);
      access(1,'h010,1); verify(status_vif.irq===1,"IRQ retention");
      access(1,'h004,4); verify(status_vif.irq===1,"status clear must not acknowledge IRQ");
      access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      verify(status_vif.irq===0 && status_vif.busy===0,"idle after acknowledge");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(collector.commits==1 && collector.publishes==1 && collector.accepted==jobs &&
      collector.requests==collector.handshakes && collector.pending_count()==0,"configuration conservation/no reload");
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed &&
      csr_checker.requests==csr_checker.responses && csr_checker.responses==csr_checker.completed &&
      csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR conservation");
    verify(actual_collector.completed==jobs && actual_collector.irq_rises==jobs &&
      actual_collector.start_stall_reads>0,"completion and start overlap witnesses");
    verify(memory_agent.monitor.r_count==jobs*505 && memory_agent.monitor.w_count==jobs*2 &&
      memory_agent.monitor.ar_count==((jobs==1)?32:65) && memory_agent.monitor.aw_count==((jobs==1)?1:3) &&
      memory_agent.monitor.b_count==((jobs==1)?1:3) && !memory_agent.monitor.read_pending &&
      !memory_agent.monitor.write_pending,"DMA conservation");
    verify(status_vif.compute_valid_cycles==jobs*16667,"Macro count");
    verify(coverage.events[0]==memory_agent.monitor.ar_count && coverage.events[1]==jobs*505 &&
      coverage.events[2]==memory_agent.monitor.aw_count && coverage.events[3]==jobs*2 &&
      coverage.events[4]==memory_agent.monitor.b_count,"independent timing event conservation");
    $display("ABI2_BP_JOBS jobs=%0d accepted=%0d expected=%0d actual=%0d matched=%0d R=%0d W=%0d B=%0d commits=%0d macro=%0d pending=%0d",
      jobs,collector.accepted,reference_model.emitted,actual_collector.completed,scoreboard.matched,
      memory_agent.monitor.r_count,memory_agent.monitor.w_count,memory_agent.monitor.b_count,collector.commits,
      status_vif.compute_valid_cycles,scoreboard.pending_count());
    $display("ABI2_UVM_RESULT suite=bp checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+actual_collector.checks+
      memory_agent.monitor.checks+axil_agent.mon.checks+coverage.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
