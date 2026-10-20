// Random recovery intersections reuse the reviewed independent lifecycle collectors.
// Original directed test bodies remain unchanged; these opt-in tasks remove only
// fixed B-gap CSR probes and replace artificial holds with observed random waits.
class abi2_uvm_bp_flush_test extends abi2_uvm_resetmatrix_test;
  `uvm_component_utils(abi2_uvm_bp_flush_test)
  abi2_uvm_bp_cfg bp;
  abi2_uvm_bp_monitor timing;
  abi2_uvm_bp_coverage coverage;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_resetmatrix_driver::type_id::set_type_override(abi2_uvm_bp_driver::get_type());
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.arguments();
    if(bp.profile!="long" || bp.mask!=31) `uvm_fatal("BP_CFG","recovery intersection requires long profile / all five channels")
    uvm_config_db#(abi2_uvm_bp_cfg)::set(this,"memory_agent.driver","bp",bp);
    super.build_phase(phase);
    timing=abi2_uvm_bp_monitor::type_id::create("timing",this); timing.vif=memory_cfg.vif; timing.policy=bp;
    coverage=abi2_uvm_bp_coverage::type_id::create("coverage",this); coverage.policy=bp;
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase); timing.observed_ap.connect(coverage.analysis_export);
  endfunction

  function bit reached_phase();
    case(reset_phase)
      "read": return memory_agent.monitor.r_count>0 && memory_agent.monitor.r_count<16 &&
                     timing.waiting[1] && timing.delays[1]>=2 && memory_cfg.vif.rvalid===0;
      "w": return memory_agent.monitor.w_count==0 && timing.waiting[3] && timing.delays[3]>=2 &&
                  memory_cfg.vif.wvalid===1 && memory_cfg.vif.wready===0;
      "b": return memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==0 &&
                  timing.waiting[4] && timing.delays[4]>=2 && memory_cfg.vif.bvalid===0;
      default: begin `uvm_fatal("BP_CFG","unsupported flush phase") return 0; end
    endcase
  endfunction
  task run_phase(uvm_phase phase);
    longint unsigned input_base,output_base;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_configuration();
    for(int n=0;n<2;n++) begin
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
      compute_before=status_vif.compute_valid_cycles;
      access(1,'h004,1,0,0,0,(n==0)?0:8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted/reference conservation");
      if(n==0) begin
        while(!reached_phase()) begin
          @(negedge axil_cfg.vif.clk_i);
          if(status_vif.irq===1) `uvm_fatal("RESET_PHASE","completion before intended reset phase")
        end
        @(negedge axil_cfg.vif.clk_i);
        prior_r=memory_agent.monitor.r_count; prior_w=memory_agent.monitor.w_count;
        prior_ar=memory_agent.monitor.ar_count; prior_aw=memory_agent.monitor.aw_count;
        verify(status_vif.busy===1 && status_vif.irq===0 && scoreboard.pending_count()==1 &&
          csr_checker.pending==null && collector.pending_count()==0,"common reset scope");
        $display("ABI2_BP_TRIGGER action=flush phase=%s delay=%0d",reset_phase,
          timing.delays[(reset_phase=="read")?1:(reset_phase=="w")?3:4]);
        if(reset_kind=="hard") axil_cfg.vif.rst_ni=0; else axil_cfg.vif.flush_i=1;
        repeat(4) @(negedge axil_cfg.vif.clk_i);
        axil_cfg.vif.rst_ni=1; axil_cfg.vif.flush_i=0;
        repeat(12) @(negedge axil_cfg.vif.clk_i);
        verify(status_vif.busy===0 && status_vif.irq===0 && memory_cfg.vif.arvalid===0 &&
          memory_cfg.vif.awvalid===0 && memory_cfg.vif.wvalid===0,"public outputs after reset");
        verify(recovery_actual.cancelled==1 && recovery_actual.cancelled_r==prior_r &&
          recovery_actual.cancelled_w==prior_w && recovery_bridge.recoveries==1 &&
          scoreboard.cancelled_expected==1 && scoreboard.cancelled_actual==0 &&
          scoreboard.pending_count()==0 && scoreboard.matched==0,"explicit cancellation accounting");
        verify(memory_agent.monitor.reset_count==1 &&
          memory_agent.monitor.cancelled_reads==((reset_phase=="read")?1:0) &&
          memory_agent.monitor.cancelled_writes==((reset_phase=="w" || reset_phase=="b")?1:0) &&
          !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"bus owner cancellation");
        for(int i=0;i<16;i++)
          verify(memory_cfg.mem.read_byte(output_base+i)===((reset_phase=="b")?fixture.expected_bytes.get(i):8'ha5),
            "common reset rolled back accepted W or wrote untouched memory");
        if(reset_kind=="hard") begin
          verify(!collector.model_is_valid() && collector.active_generation()==0,"hard reset retained publication");
          load_configuration();
        end else begin
          verify(collector.model_is_valid() && collector.active_generation()==1,"flush lost publication");
          access(0,'h008,0,0,'h190,1);
        end
        $display("ABI2_RESET_MATRIX_CANCEL kind=%s phase=%s cancelled=1 R=%0d W=%0d AR=%0d AW=%0d B=0 pending=0",
          reset_kind,reset_phase,prior_r,prior_w,prior_ar,prior_aw);
      end else begin
        wait(recovery_actual.write_bytes==16); // No fixed-length B-delay CSR probe.
        wait(status_vif.irq===1);
        // ERROR_INFO also carries the completed controller phase; the actual
        // collector/scoreboard independently require error_code[7:0] == 0.
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(status_vif.compute_valid_cycles-compute_before==16667,"recovery numerical compute count");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"recovery output bytes");
        access(1,'h004,4); access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input changed");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard");
      end
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(scoreboard.expected_count==2 && scoreboard.actual_count==1 && scoreboard.matched==1 &&
      recovery_actual.completed==1 && recovery_actual.irq_rises==1,"completion/cancellation distinction");
    verify(memory_agent.monitor.r_count==prior_r+505 && memory_agent.monitor.w_count==prior_w+2 &&
      memory_agent.monitor.b_count==2 && memory_agent.monitor.ar_count==prior_ar+33 &&
      memory_agent.monitor.aw_count==prior_aw+2 && !memory_agent.monitor.read_pending &&
      !memory_agent.monitor.write_pending,"DMA conservation");
    verify(collector.commits==((reset_kind=="hard")?2:1) && collector.publishes==collector.commits &&
      collector.accepted==2 && collector.requests==collector.handshakes && collector.pending_count()==0,"publication/config conservation");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
      csr_checker.responses==csr_checker.completed && csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR conservation");
    $display("ABI2_RESET_MATRIX_RECOVERY kind=%s phase=%s accepted=2 cancelled=1 successful=1 matched=1 publishes=%0d commits=%0d R=%0d W=%0d B=2 pending=0",
      reset_kind,reset_phase,collector.publishes,collector.commits,memory_agent.monitor.r_count,memory_agent.monitor.w_count);
    $display("ABI2_UVM_RESULT suite=resetmatrix checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+recovery_actual.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+recovery_actual.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass

class abi2_uvm_bp_read_abort_test extends abi2_uvm_compute_abort_test;
  `uvm_component_utils(abi2_uvm_bp_read_abort_test)
  abi2_uvm_bp_cfg bp;
  abi2_uvm_bp_monitor timing;
  abi2_uvm_bp_coverage coverage;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_memory_driver::type_id::set_type_override(abi2_uvm_bp_driver::get_type());
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.arguments();
    if(bp.profile!="long" || bp.mask!=31) `uvm_fatal("BP_CFG","recovery intersection requires long profile / all five channels")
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
    longint unsigned input_base,output_base,compute_before_success;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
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
        if(read_burst_mode) begin
          while(!(memory_agent.monitor.r_count>0 && timing.waiting[1] && timing.delays[1]>=2 && memory_cfg.vif.rvalid===0)) @(negedge axil_cfg.vif.clk_i);
          $display("ABI2_BP_TRIGGER action=abort phase=read delay=%0d",timing.delays[1]);
          verify(memory_agent.monitor.ar_count==1 && memory_agent.monitor.r_count<16 &&
                 memory_agent.monitor.read_pending && status_vif.busy===1 && status_vif.irq===0 &&
                 memory_agent.monitor.aw_count==0 && status_vif.compute_valid_cycles==0,
                 "read-burst abort missed outstanding first burst");
          access(1,'h004,2);
          verify(memory_agent.monitor.read_pending && memory_agent.monitor.r_count<16 && status_vif.irq===0,
                 "read burst retired before accepted abort witness");
          access(0,'h008,0,0,'h1b1,1);
          access(1,'h004,1,2);
          verify(collector.accepted==1 && memory_agent.monitor.ar_count==1 &&
                 memory_agent.monitor.aw_count==0 && memory_agent.monitor.read_pending,
                 "busy rejected START replaced old burst/job");
          $display("ABI2_READ_ABORT_PHASE ar=1 partial_r=1 old_owner=1 START=SLVERR compute=0");
        end else begin
        // XSim 2021.1 does not wake this mixed class/virtual-interface wait
        // when only the interface counter changes (see wait_vif_probe).
        // Explicit clock sampling preserves the predicate and phase checks.
        while(!(memory_agent.monitor.r_count==505 && status_vif.compute_valid_cycles>0)) begin
          @(negedge axil_cfg.vif.clk_i);
          if(status_vif.irq===1 || memory_agent.monitor.aw_count!=0)
            `uvm_fatal("ABORT_PHASE","job reached output before compute abort predicate")
        end
        @(negedge axil_cfg.vif.clk_i);
        verify(status_vif.busy===1 && status_vif.irq===0 && memory_agent.monitor.aw_count==0 &&
               !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,
               "compute abort missed required no-outstanding pre-output phase");
        $display("ABI2_ABORT_PHASE input_beats=505 output_aw=0 busy=1 compute_nonzero=1");
        access(1,'h004,2);
        end
        // Legal slave has a bounded 31-cycle gap, at most one 16-beat burst.
        // This is a TB budget, not a DUT watchdog or missing-RLAST policy.
        for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
        if(status_vif.irq!==1) `uvm_fatal("ABORT_TIMEOUT","accepted abort did not complete within legal-slave budget")
        access(0,'h008,0,0,'h1d4,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==1 && lifecycle.completed==1 && lifecycle.irq_rises==1,
               "aborted outcome not matched exactly once");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===8'ha5,"aborted job wrote output");
        repeat(64) @(negedge axil_cfg.vif.clk_i);
        verify(memory_agent.monitor.aw_count==0 && memory_agent.monitor.r_count==first_beats &&
               status_vif.busy===0 && status_vif.irq===1,"late DMA/IRQ loss after abort");
      end else begin
        wait(actual_collector.write_bytes==16);
        // Completion ordering is checked passively; no fixed B-gap CSR probe.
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
    $display("ABI2_ABORT_RECOVERY accepted=2 aborted=1 successful=1 matched=2 input_beats=%0d output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",first_beats+505);
    $display("ABI2_UVM_RESULT suite=computeabort checks=%0d observed=%0d pending=%0d",
      checks+lifecycle.checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+lifecycle.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass

class abi2_uvm_bp_write_abort_test extends abi2_uvm_write_abort_test;
  `uvm_component_utils(abi2_uvm_bp_write_abort_test)
  abi2_uvm_bp_cfg bp;
  abi2_uvm_bp_monitor timing;
  abi2_uvm_bp_coverage coverage;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_write_abort_driver::type_id::set_type_override(abi2_uvm_bp_driver::get_type());
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.arguments();
    if(bp.profile!="long" || bp.mask!=31) `uvm_fatal("BP_CFG","recovery intersection requires long profile / all five channels")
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
    load_seq.start(axil_agent.seqr);
    verify(collector.commits==1 && collector.publishes==1,"real COMMIT/publish accounting");
    access(1,'h010,1); // Enable IRQ before accepted START.
    for(int n=0;n<jobs;n++) begin
      prepare_job(n);
      // All READY delays are finite random draws; no scenario hold.
      input_base=(n==0)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n==0)?((mode=="split")?64'h2345678900002ff8:64'h2345678900002000):64'h2345678900004ff8;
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
      if(n==0) begin
        // Sample the public bus; never force a DUT phase or numerical value.
        if(mode=="aw") begin
          while(!(memory_cfg.vif.awvalid===1 && memory_cfg.vif.awready===0))
            @(negedge axil_cfg.vif.clk_i);
        end else begin
          while(!(memory_cfg.vif.wvalid===1 && memory_cfg.vif.wready===0 && timing.waiting[3] && timing.delays[3]>=2))
            @(negedge axil_cfg.vif.clk_i);
        end
        verify(status_vif.busy===1 && status_vif.core_done===0 && status_vif.irq===0 &&
               memory_agent.monitor.w_count==0,"missed first held AW/W abort window");
        $display("ABI2_BP_TRIGGER action=abort phase=w delay=%0d",timing.delays[3]);
        access(1,'h004,2,0);
        verify(collector.accepted==1,"abort must not create a new accepted job");
      end
      wait(write_actual.write_bytes==((n==0)?first_writes*8:16));
      // Real R/B transactions must expose no successful completion while final
      // output B is delayed. The monitor independently checks status ordering.
      // No fixed B-response delay assumption; the passive collector checks final B.
      for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
      if(status_vif.irq!==1) `uvm_fatal("WRITE_TIMEOUT","legal slave write cancellation did not complete")
      access(0,'h008,0,0,(n==0)?32'h1d4:32'h1d2,1);
      access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
      verify(scoreboard.matched==n+1,"actual output/CSR/IRQ summary not paired");
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input memory modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c &&
               memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard modified");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 &&
               memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard modified");
        verify(memory_cfg.mem.read_byte(output_base+i)===((n==0 && (mode=="aw" || i>=8))?8'ha5:fixture.expected_bytes.get(i)),"external output memory mismatch");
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
    verify(policy.predicted==2 && scoreboard.matched==2 && write_actual.irq_rises==2,
           "completion abort and recovery accounting");
    verify(collector.publishes==1 && collector.commits==1,"one publication/commit");
    verify(memory_agent.monitor.stall_cycles[(mode=="aw")?2:3]>=16,"no real bus stall");
    $display("ABI2_WRITE_ABORT_RECOVERY mode=%s accepted=2 aborted=1 successful=1 matched=2 R=1010 W=%0d B=3 publishes=1 commits=1",mode,first_writes+2);
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed &&
           csr_checker.requests==csr_checker.responses && csr_checker.responses==csr_checker.completed &&
           csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR intent conservation");
    verify(collector.requests==collector.handshakes && collector.pending_count()==0 &&
           collector.accepted==jobs,"configuration collector conservation");
    verify(write_actual.completed==jobs && write_actual.core_before_b>=1 &&
           write_actual.start_stall_reads>0,"required ordering witnesses absent");
    verify(memory_agent.monitor.r_count==jobs*505 && memory_agent.monitor.w_count==first_writes+2 && memory_agent.monitor.b_count==3 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA monitor conservation");
    verify(status_vif.compute_valid_cycles==jobs*16667,"Macro compute count differs from frozen full69");
    `uvm_info("W3_COUNTS",$sformatf("jobs=%0d accepted=%0d expected=%0d actual=%0d matched=%0d input_beats=%0d output_beats=%0d b=%0d core_before_b=%0d early_status_checks=%0d start_stall_reads=%0d macro_compute=%0d csr=%0d",
      jobs,collector.accepted,reference_model.emitted,write_actual.completed,scoreboard.matched,
      memory_agent.monitor.r_count,memory_agent.monitor.w_count,memory_agent.monitor.b_count,
      write_actual.core_before_b,write_actual.no_early_status,write_actual.start_stall_reads,
      status_vif.compute_valid_cycles,csr_checker.completed),UVM_LOW)
    $display("ABI2_UVM_RESULT suite=writeabort checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      write_actual.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+write_actual.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
