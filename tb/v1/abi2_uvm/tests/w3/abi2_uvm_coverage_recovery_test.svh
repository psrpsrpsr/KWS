// Directed recovery expansion; base reset scenarios and historical evidence remain unchanged.
// Independent reference, reset cancellation accounting, numerical and guard checks are retained.
class abi2_uvm_coverage_reset_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_coverage_reset_test)
  abi2_uvm_resetmatrix_cfg flow;
  abi2_uvm_resetmatrix_bridge recovery_bridge;
  abi2_uvm_resetmatrix_actual recovery_actual;
  string reset_kind="flush",reset_phase="read";
  int prior_r,prior_w,prior_ar,prior_aw;
  int reuse_job_id=1;
  logic [15:0] current_job_id;
  longint unsigned compute_before;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    abi2_uvm_memory_driver::type_id::set_inst_override(abi2_uvm_resetmatrix_driver::get_type(),"uvm_test_top.memory_agent.driver");
    abi2_uvm_config_collector::type_id::set_inst_override(abi2_uvm_resetmatrix_config::get_type(),"uvm_test_top.collector");
    flow=abi2_uvm_resetmatrix_cfg::type_id::create("flow");
    uvm_config_db#(abi2_uvm_resetmatrix_cfg)::set(this,"memory_agent.*","write_policy",flow);
    super.build_phase(phase);
    rc=$value$plusargs("RESET_KIND=%s",reset_kind); rc=$value$plusargs("RESET_PHASE=%s",reset_phase);
    rc=$value$plusargs("COVERAGE_REUSE_ID=%d",reuse_job_id);
    if(reuse_job_id!=0 && reuse_job_id!=1) `uvm_fatal("RESET_CFG","reuse must be 0 or 1")
    if(reset_kind!="hard" && reset_kind!="flush") `uvm_fatal("RESET_CFG","bad reset kind")
    if(reset_phase!="ar" && reset_phase!="read" && reset_phase!="compute" &&
       reset_phase!="aw" && reset_phase!="w" && reset_phase!="b" &&
       reset_phase!="descriptor" && reset_phase!="parameter") `uvm_fatal("RESET_CFG","bad phase")
    recovery_actual=abi2_uvm_resetmatrix_actual::type_id::create("recovery_actual",this);
    recovery_bridge=abi2_uvm_resetmatrix_bridge::type_id::create("recovery_bridge",this);
    if(!$cast(recovery_bridge.config_shadow,collector)) `uvm_fatal("RESET_CFG","config override missing")
    recovery_bridge.jobs=scoreboard; recovery_bridge.vif=axil_cfg.vif;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(recovery_bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(recovery_actual.csr_imp);
    collector.candidate_ap.connect(recovery_actual.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(recovery_actual.accepted_imp);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
    memory_agent.monitor.observed_ap.connect(recovery_actual.axi_imp);
    status_monitor.observed_ap.connect(recovery_actual.status_imp);
    recovery_actual.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task load_configuration();
    abi2_uvm_w3_control_seq seq;
    seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    seq.intent_checker=csr_checker; seq.fixture=fixture; seq.load_all=1; seq.start(axil_agent.seqr);
    access(1,'h010,1);
  endtask
  function bit reached_phase();
    case(reset_phase)
      "descriptor": return status_vif.descriptor_pending===1;
      "parameter": return status_vif.parameter_pending===1;
      "ar": return memory_cfg.vif.arvalid===1 && memory_cfg.vif.arready===0;
      "read": return memory_agent.monitor.r_count>0 && memory_agent.monitor.r_count<16;
      "compute": return memory_agent.monitor.r_count==505 && status_vif.compute_valid_cycles>0;
      "aw": return memory_cfg.vif.awvalid===1 && memory_cfg.vif.awready===0;
      "w": return memory_cfg.vif.wvalid===1 && memory_cfg.vif.wready===0;
      "b": return memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==0;
      default: return 0;
    endcase
  endfunction
  task run_phase(uvm_phase phase);
    longint unsigned input_base,output_base;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_configuration();
    for(int n=0;n<2;n++) begin
      flow.hold_ar=(n==0 && reset_phase=="ar"); flow.hold_aw=(n==0 && reset_phase=="aw");
      flow.hold_w=(n==0 && reset_phase=="w"); flow.hold_b=(n==0 && reset_phase=="b");
      memory_cfg.read_gap_cycles=(n==0 && reset_phase=="read")?64:2;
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
      current_job_id=(n==0 || reuse_job_id)?16'hbee0:16'hbee1;
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]); access(1,'h028,current_job_id);
      compute_before=status_vif.compute_valid_cycles;
      access(1,'h004,1,0,0,0,(n==0)?0:8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accepted/reference conservation");
      if(n==0) begin
        while(!reached_phase()) begin
          @(negedge axil_cfg.vif.clk_i);
          if(status_vif.irq===1) `uvm_fatal("RESET_PHASE","completion before intended reset phase")
        end
        // The pending response is visible at negedge, but the passive monitor
        // samples its accepted handshake at posedge. Let that real edge occur
        // before reset; otherwise a parameter case still observes descriptor.
        if(reset_phase=="descriptor" || reset_phase=="parameter") begin
          @(posedge axil_cfg.vif.clk_i);
          verify((reset_phase=="descriptor")?status_vif.descriptor_pending===1:
                 status_vif.parameter_pending===1,"preflight response missing at sampled reset boundary");
          $display("ABI2_COVERAGE_PREFLIGHT_EDGE phase=%s descriptor=%0b parameter=%0b",
                   reset_phase,status_vif.descriptor_pending,status_vif.parameter_pending);
          #1ps;
        end
        else repeat(3) @(negedge axil_cfg.vif.clk_i);
        prior_r=memory_agent.monitor.r_count; prior_w=memory_agent.monitor.w_count;
        prior_ar=memory_agent.monitor.ar_count; prior_aw=memory_agent.monitor.aw_count;
        verify(status_vif.busy===1 && status_vif.irq===0 && scoreboard.pending_count()==1 &&
          csr_checker.pending==null && collector.pending_count()==0,"common reset scope");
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
        wait(recovery_actual.write_bytes==16); access(0,'h008,0,0,'h191,1);
        wait(status_vif.irq===1);
        // ERROR_INFO also carries the completed controller phase; the actual
        // collector/scoreboard independently require error_code[7:0] == 0.
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,current_job_id,1);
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
    $display("ABI2_COVERAGE_RESET kind=%s phase=%s reuse=%0d accepted=2 cancelled=1 matched=1 pending=0",reset_kind,reset_phase,reuse_job_id);
    phase.drop_objection(this);
  endtask
endclass
