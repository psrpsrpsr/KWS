class abi2_uvm_w3_test extends uvm_test;
  `uvm_component_utils(abi2_uvm_w3_test)
  abi2_uvm_axil_agent axil_agent;
  abi2_uvm_memory_agent memory_agent;
  abi2_uvm_axil_cfg axil_cfg;
  abi2_uvm_memory_cfg memory_cfg;
  abi2_uvm_csr_scoreboard csr_checker;
  abi2_uvm_config_collector collector;
  abi2_uvm_w2_csr_bridge bridge;
  abi2_uvm_fixture_reference reference_model;
  abi2_uvm_job_scoreboard scoreboard;
  abi2_uvm_w3_actual_collector actual_collector;
  abi2_uvm_w3_status_monitor status_monitor;
  abi2_uvm_functional_coverage functional_coverage;
  abi2_uvm_sample0_fixture fixture;
  virtual abi2_uvm_w3_status_if status_vif;
  int unsigned checks,jobs=1;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1'b1) `uvm_error("W3_TEST",message)
  endfunction
  function void build_phase(uvm_phase phase);
    string directory; int rc;
    super.build_phase(phase);
    rc=$value$plusargs("ABI2_W3_JOBS=%d",jobs);
    if(jobs<1 || jobs>2) `uvm_fatal("W3_CFG","supported jobs=1 or 2")
    if(!$value$plusargs("ABI2_FIXTURE_DIR=%s",directory)) `uvm_fatal("W3_CFG","missing authenticated fixture")
    fixture=abi2_uvm_sample0_fixture::type_id::create("scenario_fixture"); fixture.load(directory);
    axil_cfg=abi2_uvm_axil_cfg::type_id::create("axil_cfg");
    memory_cfg=abi2_uvm_memory_cfg::type_id::create("memory_cfg");
    memory_cfg.mem=abi2_uvm_byte_memory::type_id::create("external_memory");
    memory_cfg.read_gap_cycles=2; memory_cfg.write_gap_cycles=3; memory_cfg.b_delay_cycles=512;
    if(!uvm_config_db#(virtual abi2_uvm_axil_if)::get(this,"","axil_vif",axil_cfg.vif) ||
       !uvm_config_db#(virtual abi2_uvm_axi_if)::get(this,"","axi_vif",memory_cfg.vif) ||
       !uvm_config_db#(virtual abi2_uvm_w3_status_if)::get(this,"","status_vif",status_vif))
      `uvm_fatal("W3_CFG","missing HDL interfaces")
    uvm_config_db#(abi2_uvm_axil_cfg)::set(this,"axil_agent","cfg",axil_cfg);
    uvm_config_db#(abi2_uvm_memory_cfg)::set(this,"memory_agent","cfg",memory_cfg);
    uvm_config_db#(string)::set(this,"reference_model","fixture_directory",directory);
    axil_agent=abi2_uvm_axil_agent::type_id::create("axil_agent",this);
    memory_agent=abi2_uvm_memory_agent::type_id::create("memory_agent",this);
    csr_checker=abi2_uvm_csr_scoreboard::type_id::create("csr_checker",this);
    collector=abi2_uvm_config_collector::type_id::create("collector",this);
    bridge=abi2_uvm_w2_csr_bridge::type_id::create("bridge",this);
    bridge.collector=collector; bridge.vif=axil_cfg.vif;
    reference_model=abi2_uvm_fixture_reference::type_id::create("reference_model",this);
    scoreboard=abi2_uvm_job_scoreboard::type_id::create("scoreboard",this);
    scoreboard.common_reset(1);
    actual_collector=abi2_uvm_w3_actual_collector::type_id::create("actual_collector",this);
    status_monitor=abi2_uvm_w3_status_monitor::type_id::create("status_monitor",this);
    status_monitor.vif=status_vif;
    if($test$plusargs("ABI2_FUNCTIONAL_COVERAGE")) begin
      functional_coverage=abi2_uvm_functional_coverage::type_id::create("functional_coverage",this);
      functional_coverage.axil_agent=axil_agent;functional_coverage.memory_agent=memory_agent;
      functional_coverage.collector=collector;functional_coverage.scoreboard=scoreboard;
      functional_coverage.status_vif=status_vif;
    end
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(actual_collector.csr_imp);
    collector.candidate_ap.connect(actual_collector.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(actual_collector.accepted_imp);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
    memory_agent.monitor.observed_ap.connect(actual_collector.axi_imp);
    status_monitor.observed_ap.connect(actual_collector.status_imp);
    actual_collector.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task access(bit wr,logic [11:0] address,logic [31:0] data=0,
              logic [1:0] rsp=0,logic [31:0] read_data=0,bit compare=0,int delay_ready=0);
    abi2_uvm_w3_control_seq seq;
    seq=abi2_uvm_w3_control_seq::type_id::create("control"); seq.intent_checker=csr_checker;
    seq.wr=wr; seq.address=address; seq.data=data; seq.expected_rsp=rsp;
    seq.expected_read=read_data; seq.compare_read=compare; seq.response_delay=delay_ready;
    seq.start(axil_agent.seqr);
  endtask
  virtual task before_start();
  endtask
  virtual task prepare_job(int index);
  endtask
  virtual task after_start();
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
    verify(csr_checker.submitted>27900 && csr_checker.submitted==csr_checker.completed &&
           csr_checker.requests==csr_checker.responses && csr_checker.responses==csr_checker.completed &&
           csr_checker.pending==null && csr_checker.intent_q.size()==0,"CSR intent conservation");
    verify(collector.requests==collector.handshakes && collector.pending_count()==0 &&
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
    $display("ABI2_UVM_RESULT suite=w3 checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
