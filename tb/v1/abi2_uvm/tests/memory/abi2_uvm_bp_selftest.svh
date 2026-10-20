class abi2_uvm_bp_selftest extends abi2_uvm_memory_selftest;
  `uvm_component_utils(abi2_uvm_bp_selftest)
  abi2_uvm_bp_cfg bp;
  abi2_uvm_bp_monitor timing;
  abi2_uvm_bp_coverage coverage;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_memory_driver::type_id::set_type_override(abi2_uvm_bp_driver::get_type());
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.arguments();
    uvm_config_db#(abi2_uvm_bp_cfg)::set(this,"agent.driver","bp",bp);
    super.build_phase(phase);
    timing=abi2_uvm_bp_monitor::type_id::create("timing",this); timing.vif=cfg.vif; timing.policy=bp;
    coverage=abi2_uvm_bp_coverage::type_id::create("coverage",this); coverage.policy=bp;
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase); timing.observed_ap.connect(coverage.analysis_export);
  endfunction
  task run_phase(uvm_phase phase);
    string negative; int rc;
    phase.raise_objection(this);
    cfg.vif.selftest_start=1;
    for(int budget=0;budget<10000 && !cfg.vif.selftest_done;budget++) @(negedge cfg.vif.clk);
    if(!cfg.vif.selftest_done) `uvm_fatal("BP_TIMEOUT","bounded memory test did not finish")
    @(negedge cfg.vif.clk);
    scoreboard.verify(scoreboard.observations==67 && cfg.vif.selftest_checks==37,"observed conservation");
    scoreboard.verify(agent.monitor.ar_count==8 && agent.monitor.r_count==37 && agent.monitor.aw_count==2 &&
      agent.monitor.w_count==17 && agent.monitor.b_count==2,"bus counts");
    scoreboard.verify(agent.monitor.reset_count==1 && agent.monitor.cancelled_reads==1 &&
      !agent.monitor.read_pending && !agent.monitor.write_pending,"reset ownership");
    scoreboard.verify(coverage.events[0]==8 && coverage.events[1]==38 && coverage.events[2]==2 &&
      coverage.events[3]==17 && coverage.events[4]==2,"timing counts: offered cancelled R is counted once");
    scoreboard.verify(timing.master_r_stall>0 && timing.master_b_stall>0,"master-side stalls missing");
    for(int c=0;c<5;c++) begin
      if(bp.profile=="zero") scoreboard.verify(coverage.maximum[c]==0,"zero delay must observe zero");
      if(bp.profile=="edge") scoreboard.verify(coverage.maximum[c]==31,"max delay must observe exactly 31");
    end
    scoreboard.verify(cfg.mem.read_beat(64'h300003000)===64'h8070605040302010 &&
      cfg.mem.read_beat(64'h300003008)===64'h0000000040302011 &&
      cfg.mem.read_beat(64'h300003010)===0,"independent write anchors");
    rc=$value$plusargs("BP_NEGATIVE=%s",negative);
    if(negative=="stability") begin
      // Synthetic checker selftest, not DUT stimulus or a waived DUT failure.
      agent.monitor.stable(0,1,0,128'ha);
      agent.monitor.stable(0,1,1,128'hb);
    end
    $display("ABI2_BP_SELF counts=8,38,2,17,2 master_r=%0d master_b=%0d",timing.master_r_stall,timing.master_b_stall);
    $display("ABI2_UVM_RESULT suite=bpself checks=%0d observed=%0d pending=0",
      scoreboard.checks+agent.monitor.checks+coverage.checks,scoreboard.observations);
    phase.drop_objection(this);
  endtask
  // Do not inherit the original suite's report marker; this is a separate test.
  function void report_phase(uvm_phase phase); endfunction
endclass

class abi2_uvm_bp_checker_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_bp_checker_selftest)
  abi2_uvm_bp_coverage coverage;
  abi2_uvm_bp_cfg bp;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    bp=abi2_uvm_bp_cfg::type_id::create("bp"); bp.profile="edge";
    coverage=abi2_uvm_bp_coverage::type_id::create("coverage",this); coverage.policy=bp;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_bp_observation obs; string kind="positive"; int rc;
    phase.raise_objection(this); rc=$value$plusargs("BP_NEGATIVE=%s",kind);
    for(int c=0;c<5;c++) begin
      obs=abi2_uvm_bp_observation::type_id::create("legal");
      obs.channel=c; obs.delay_cycles=31; coverage.write(obs);
    end
    obs=abi2_uvm_bp_observation::type_id::create("injected");
    if(kind=="bound") begin obs.delay_cycles=32; coverage.write(obs); end
    else if(kind=="lower") begin obs.delay_cycles=30; coverage.write(obs); end
    else if(kind=="event") begin obs.channel=5; coverage.write(obs); end
    else if(kind=="cancel_bound") begin obs.cancelled=1; obs.delay_cycles=32; coverage.write(obs); end
    else if(kind!="positive") `uvm_fatal("BP_CFG","unknown negative")
    if(coverage.events[1]!=1 || coverage.maximum[1]!=31) `uvm_error("BP_SELF","counter mismatch")
    $display("ABI2_UVM_RESULT suite=bpcheck checks=%0d observed=5 pending=0",coverage.checks);
    phase.drop_objection(this);
  endtask
endclass
