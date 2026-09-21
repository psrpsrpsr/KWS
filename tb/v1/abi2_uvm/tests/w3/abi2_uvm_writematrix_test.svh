// Independent oracle: first job reports BRESP error, with both accepted W beats
// retained in slave memory; second job is full inference with the same job ID.
class abi2_uvm_writematrix_policy extends uvm_subscriber#(abi2_uvm_job_result);
  `uvm_component_utils(abi2_uvm_writematrix_policy)
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap;
  int predicted;
  string mode="w";
  function new(string name,uvm_component parent); super.new(name,parent); expected_ap=new("expected_ap",this); endfunction
  function void write(abi2_uvm_job_result item);
    abi2_uvm_job_result copy_result;
    copy_result=abi2_uvm_job_result::type_id::create("policy_expected"); copy_result.copy(item);
    predicted++;
    if(predicted==1) begin
      copy_result.success=0; copy_result.error_code=8'h04;
      copy_result.output_beats=(mode=="split")?1:2;
      if(mode=="split") for(int i=8;i<16;i++) copy_result.output_bytes[i]=8'ha5;

    end
    expected_ap.write(copy_result);
  endfunction
endclass

class abi2_uvm_writematrix_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_writematrix_test)
  abi2_uvm_writematrix_policy policy;
  abi2_uvm_writematrix_cfg flow;
  abi2_uvm_writematrix_actual write_actual;
  string mode="w";
  int first_writes,first_b;
  string placement="aligned";
  int response=2;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    abi2_uvm_memory_driver::type_id::set_inst_override(abi2_uvm_writematrix_driver::get_type(),"uvm_test_top.memory_agent.driver");
    flow=abi2_uvm_writematrix_cfg::type_id::create("flow");
    uvm_config_db#(abi2_uvm_writematrix_cfg)::set(this,"memory_agent.*","fault_policy",flow);
    abi2_uvm_memory_monitor::type_id::set_inst_override(abi2_uvm_writematrix_monitor::get_type(),"uvm_test_top.memory_agent.monitor");
    super.build_phase(phase);
    rc=$value$plusargs("WRITE_PLACEMENT=%s",placement);
    rc=$value$plusargs("WRITE_RESPONSE=%d",response);
    if(placement!="aligned" && placement!="first" && placement!="last") `uvm_fatal("WRITE_CFG","bad placement")
    if(response!=2 && response!=3) `uvm_fatal("WRITE_CFG","bad response")
    mode=(placement=="first")?"split":"w";
    first_b=(placement=="last")?2:1;
    flow.response=response;
    flow.target=(placement=="aligned")?64'h2345678900002000:((placement=="first")?64'h2345678900002ff8:64'h2345678900003000);
    if(mode!="aw" && mode!="w" && mode!="split") `uvm_fatal("WRITE_CFG","unknown scenario")
    first_writes=(mode=="split")?1:2;
    write_actual=abi2_uvm_writematrix_actual::type_id::create("write_actual",this);

    if(jobs!=2) `uvm_fatal("D07_CFG","two jobs required")
    policy=abi2_uvm_writematrix_policy::type_id::create("policy",this);
    write_actual.allow_full_output_error=1;
    policy.mode=mode; write_actual.mode=mode;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(write_actual.csr_imp);
    collector.candidate_ap.connect(write_actual.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(write_actual.accepted_imp);
    reference_model.expected_ap.connect(policy.analysis_export);
    policy.expected_ap.connect(scoreboard.expected_imp);
    memory_agent.monitor.observed_ap.connect(write_actual.axi_imp);
    status_monitor.observed_ap.connect(write_actual.status_imp);
    write_actual.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base;
    abi2_uvm_writematrix_monitor fault_mon;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr);
    verify(collector.commits==1 && collector.publishes==1,"real COMMIT/publish accounting");
    access(1,'h010,1); // Enable IRQ before accepted START.
    for(int n=0;n<jobs;n++) begin
      prepare_job(n);

      input_base=(n==0)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n==0)?((placement!="aligned")?64'h2345678900002ff8:64'h2345678900002000):64'h2345678900004ff8;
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
      wait(write_actual.write_bytes==((n==0)?first_writes*8:16));
      // Real R/B transactions must expose no successful completion while final
      // output B is delayed. The monitor independently checks status ordering.
      access(0,'h008,0,0,32'h191,1);
      for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
      if(status_vif.irq!==1) `uvm_fatal("WRITE_TIMEOUT","legal slave write cancellation did not complete")
      access(0,'h008,0,0,(n==0)?32'h1d4:32'h1d2,1);
      access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
      verify(scoreboard.matched==n+1,"actual output/CSR/IRQ summary not paired");
      if(n==0) begin
        access(0,'h05c,0,0,flow.target[31:0],1); access(0,'h060,0,0,flow.target[63:32],1);
        $display("ABI2_WRITE_MATRIX_FAULT placement=%s resp=%0d R=505 W=%0d B=%0d error=04",placement,response,first_writes,first_b);
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input memory modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c &&
               memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard modified");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 &&
               memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard modified");
        verify(memory_cfg.mem.read_byte(output_base+i)===((n==0 && placement=="first" && i>=8)?8'ha5:fixture.expected_bytes.get(i)),"external output memory mismatch");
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
    if(!$cast(fault_mon,memory_agent.monitor)) `uvm_fatal("FAULT_CFG","monitor override missing")
    verify(fault_mon.missing_count==1,"exactly one BRESP SLVERR must be observed");
    verify(policy.predicted==2 && scoreboard.matched==2 && write_actual.irq_rises==2,
           "completion abort and recovery accounting");
    verify(collector.publishes==1 && collector.commits==1,"one publication/commit");

    $display("ABI2_WRITE_MATRIX_RECOVERY placement=%s resp=%0d accepted=2 failed=1 successful=1 matched=2 R=1010 W=%0d B=%0d publishes=1 commits=1",placement,response,first_writes+2,first_b+2);
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed &&
           csr_checker.requests==csr_checker.responses && csr_checker.responses==csr_checker.completed &&
           csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR intent conservation");
    verify(collector.requests==collector.handshakes && collector.pending_count()==0 &&
           collector.accepted==jobs,"configuration collector conservation");
    verify(write_actual.completed==jobs && write_actual.core_before_b>=1 &&
           write_actual.no_early_status>=jobs && write_actual.start_stall_reads>0,"required ordering witnesses absent");
    verify(memory_agent.monitor.r_count==jobs*505 && memory_agent.monitor.w_count==first_writes+2 && memory_agent.monitor.b_count==first_b+2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA monitor conservation");
    verify(status_vif.compute_valid_cycles==jobs*16667,"Macro compute count differs from frozen full69");
    `uvm_info("W3_COUNTS",$sformatf("jobs=%0d accepted=%0d expected=%0d actual=%0d matched=%0d input_beats=%0d output_beats=%0d b=%0d core_before_b=%0d early_status_checks=%0d start_stall_reads=%0d macro_compute=%0d csr=%0d",
      jobs,collector.accepted,reference_model.emitted,write_actual.completed,scoreboard.matched,
      memory_agent.monitor.r_count,memory_agent.monitor.w_count,memory_agent.monitor.b_count,
      write_actual.core_before_b,write_actual.no_early_status,write_actual.start_stall_reads,
      status_vif.compute_valid_cycles,csr_checker.completed),UVM_LOW)
    $display("ABI2_UVM_RESULT suite=writematrix checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      write_actual.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+write_actual.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
