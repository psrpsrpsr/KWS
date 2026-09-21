// Independent memory oracle for the HDL selftest slave only; it is not an NPU
// CSR predictor. It uses accepted requests, not driver results or slave memory.
class abi2_uvm_axil_selftest_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(abi2_uvm_axil_selftest_scoreboard)
  uvm_analysis_imp #(abi2_uvm_axil_observation,abi2_uvm_axil_selftest_scoreboard) observed_imp;
  logic [31:0] expected_words[1024];
  abi2_uvm_axil_observation pending[$];
  bit visible_pending[$];
  int unsigned checks, completed, cancelled, requests, first_visible;
  int unsigned full_strobe_count, partial_strobe_count, zero_strobe_count;
  int unsigned high_100_count, high_700_count, high_800_count, error_count;
  bit negative_mode, negative_injected;
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_imp=new("observed_imp",this);
    foreach(expected_words[i]) expected_words[i]=0;
    negative_mode=$test$plusargs("ABI2_AXIL_NEGATIVE");
  endfunction
  function void write(abi2_uvm_axil_observation event_item);
    abi2_uvm_axil_observation expected, saved;
    bit was_visible;
    int unsigned index;
    logic [31:0] comparison_data;
    if (event_item.event_kind==AXIL_RESET) begin
      cancelled+=pending.size(); pending.delete(); visible_pending.delete();
      foreach(expected_words[i]) expected_words[i]=0;
      return;
    end
    if (event_item.event_kind==AXIL_REQUEST) begin
      requests++;
      expected=abi2_uvm_axil_observation::type_id::create("expected");
      expected.copy(event_item);
      expected.rsp=(event_item.addr[1:0]==0) ? 2'b00 : 2'b10;
      index=event_item.addr>>2;
      if(event_item.addr==12'h100) high_100_count++;
      if(event_item.addr==12'h700) high_700_count++;
      if(event_item.addr==12'h800) high_800_count++;
      if(event_item.write) begin
        if(event_item.strb==4'hf) full_strobe_count++;
        else if(event_item.strb==0) zero_strobe_count++;
        else partial_strobe_count++;
        if(expected.rsp==0)
          for(int lane=0;lane<4;lane++)
            if(event_item.strb[lane]) expected_words[index][lane*8+:8]=event_item.data[lane*8+:8];
      end else begin
        expected.data_read=(expected.rsp==0) ? expected_words[index] : 32'b0;
      end
      pending.push_back(expected); visible_pending.push_back(0);
      return;
    end
    if(pending.size()==0) begin
      `uvm_error("AXIL_SB_UNEXPECTED", "Response has no pending independent expectation")
      return;
    end
    expected=pending[0]; checks++;
    if(event_item.epoch!=expected.epoch || event_item.uid!=expected.uid ||
       event_item.write!=expected.write || event_item.addr!==expected.addr ||
       event_item.prot!==expected.prot)
      `uvm_error("AXIL_SB_ID", "Response identity/request payload mismatch")
    if(event_item.rsp!==expected.rsp)
      `uvm_error("AXIL_RESPONSE", $sformatf("addr=%03h response=%h expected=%h",event_item.addr,event_item.rsp,expected.rsp))
    comparison_data=expected.data_read;
    // Corrupt exactly one independent expected comparison, exercising the
    // real data checker once; the later handshake check remains unmodified.
    if(negative_mode && !negative_injected && !event_item.write &&
       event_item.event_kind==AXIL_RESPONSE_VISIBLE && event_item.addr==12'h100) begin
      comparison_data^=32'h1; negative_injected=1;
    end
    if(!event_item.write && event_item.data_read!==comparison_data)
      `uvm_error("AXIL_READ_DATA", $sformatf("addr=%03h read=%08h expected=%08h",event_item.addr,event_item.data_read,comparison_data))
    if(event_item.event_kind==AXIL_RESPONSE_VISIBLE) begin
      if(visible_pending[0]) `uvm_error("AXIL_SB_DUP_VISIBLE", "Duplicate first-visible response")
      visible_pending[0]=1; first_visible++;
    end else if(event_item.event_kind==AXIL_RESPONSE_HANDSHAKE) begin
      if(!visible_pending[0]) `uvm_error("AXIL_SB_NO_VISIBLE", "Handshake precedes first-visible event")
      if(event_item.handshake_cycle<event_item.visible_cycle)
        `uvm_error("AXIL_SB_TIME", "Handshake timestamp precedes visibility")
      completed++;
      if(event_item.rsp!=0) error_count++;
      saved=pending.pop_front(); was_visible=visible_pending.pop_front();
    end else `uvm_error("AXIL_SB_EVENT", "Unexpected observation kind")
  endfunction
endclass

class abi2_uvm_axil_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_axil_selftest)
  abi2_uvm_axil_agent agent, passive_agent;
  abi2_uvm_axil_selftest_scoreboard sb;
  virtual abi2_uvm_axil_if vif;
  int unsigned local_checks;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_axil_cfg active_cfg, passive_cfg;
    super.build_phase(phase);
    if(!uvm_config_db#(virtual abi2_uvm_axil_if)::get(this,"","vif",vif))
      `uvm_fatal("AXIL_TEST_CFG", "Missing selftest vif")
    active_cfg=abi2_uvm_axil_cfg::type_id::create("active_cfg");
    active_cfg.vif=vif; active_cfg.is_active=UVM_ACTIVE;
    passive_cfg=abi2_uvm_axil_cfg::type_id::create("passive_cfg");
    passive_cfg.vif=vif; passive_cfg.is_active=UVM_PASSIVE;
    uvm_config_db#(abi2_uvm_axil_cfg)::set(this,"agent","cfg",active_cfg);
    uvm_config_db#(abi2_uvm_axil_cfg)::set(this,"passive_agent","cfg",passive_cfg);
    agent=abi2_uvm_axil_agent::type_id::create("agent",this);
    passive_agent=abi2_uvm_axil_agent::type_id::create("passive_agent",this);
    sb=abi2_uvm_axil_selftest_scoreboard::type_id::create("sb",this);
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase); agent.mon.observed_ap.connect(sb.observed_imp);
  endfunction
  task transfer(bit wr,logic [11:0] address,logic [31:0] value,logic [3:0] strobe,
                int unsigned aw_wait,int unsigned w_wait,int unsigned rsp_wait,
                output bit aborted);
    abi2_uvm_axil_single_seq seq;
    seq=abi2_uvm_axil_single_seq::type_id::create("transfer_seq");
    seq.op=abi2_uvm_axil_item::type_id::create("transfer_op");
    seq.op.write=wr; seq.op.addr=address; seq.op.data=value; seq.op.strb=strobe;
    seq.op.prot=3'b101; seq.op.aw_delay=aw_wait; seq.op.w_delay=w_wait;
    seq.op.response_delay=rsp_wait;
    seq.start(agent.seqr); aborted=seq.op.aborted;
  endtask
  task must_transfer(bit wr,logic [11:0] address,logic [31:0] value,logic [3:0] strobe,
                     int unsigned aw_wait=0,int unsigned w_wait=0,int unsigned rsp_wait=3);
    bit aborted;
    transfer(wr,address,value,strobe,aw_wait,w_wait,rsp_wait,aborted);
    local_checks++;
    if(aborted) `uvm_error("AXIL_UNEXPECTED_ABORT", "Ordinary transfer was reset-cancelled")
  endtask
  task run_phase(uvm_phase phase);
    int unsigned before_aw,before_visible;
    bit reset_aborted,flush_aborted;
    phase.raise_objection(this);
    wait(vif.rst_ni===1'b1);
    must_transfer(1,12'h100,32'h11223344,4'hf,0,8);
    must_transfer(0,12'h100,0,0);
    must_transfer(1,12'h700,32'h56789abc,4'hf,8,0);
    must_transfer(0,12'h700,0,0);
    must_transfer(1,12'h800,32'hdeadbeef,4'hf,0,0);
    must_transfer(0,12'h800,0,0);
    must_transfer(1,12'h100,32'haabbccdd,4'b0101);
    must_transfer(0,12'h100,0,0);
    must_transfer(1,12'h100,32'hffffffff,4'h0);
    must_transfer(0,12'h100,0,0);
    must_transfer(1,12'h701,32'hbad0bad0,4'hf);
    must_transfer(0,12'h701,0,0);

    // Reset with an accepted AW but no W; no paired request or B may survive.
    before_aw=agent.mon.aw_count;
    fork
      begin transfer(1,12'h700,32'hdead0001,4'hf,0,30,0,reset_aborted); end
      begin
        wait(agent.mon.aw_count>before_aw);
        @(negedge vif.clk_i); vif.rst_ni=0;
        repeat(3) @(negedge vif.clk_i);
        vif.rst_ni=1;
      end
    join
    local_checks++;
    if(!reset_aborted) `uvm_error("AXIL_RESET_CANCEL", "Pending AW was not cancelled")
    must_transfer(0,12'h700,0,0);

    // Common flush while a read response is visible but not accepted. The
    // independent slave, driver, monitor and expected queue share this epoch.
    before_visible=agent.mon.visible_count;
    fork
      begin transfer(0,12'h800,0,0,0,0,30,flush_aborted); end
      begin
        wait(agent.mon.visible_count>before_visible);
        @(negedge vif.clk_i); vif.flush_i=1;
        repeat(3) @(negedge vif.clk_i);
        vif.flush_i=0;
      end
    join
    local_checks++;
    if(!flush_aborted) `uvm_error("AXIL_FLUSH_CANCEL", "Pending R response was not cancelled")
    must_transfer(0,12'h800,0,0);
    repeat(2) @(vif.monitor_cb);
    local_checks++;
    if(agent.mon.pending_count()!=0 || passive_agent.mon.pending_count()!=0 || sb.pending.size()!=0)
      `uvm_error("AXIL_PENDING", "Pending transaction at end of test")
    if(agent.mon.aw_count!=7 || agent.mon.w_count!=6 || agent.mon.b_count!=6 ||
       agent.mon.ar_count!=9 || agent.mon.r_count!=8 || agent.mon.request_count!=15 ||
       agent.mon.visible_count!=15 || sb.completed!=14 || sb.cancelled!=1)
      `uvm_error("AXIL_EXACT_COUNTS", $sformatf("AW/W/B/AR/R=%0d/%0d/%0d/%0d/%0d requests/visible/complete/cancel=%0d/%0d/%0d/%0d",
        agent.mon.aw_count,agent.mon.w_count,agent.mon.b_count,agent.mon.ar_count,agent.mon.r_count,
        agent.mon.request_count,agent.mon.visible_count,sb.completed,sb.cancelled))
    if(agent.mon.aw_first_count==0 || agent.mon.w_first_count==0 || agent.mon.same_cycle_count==0 ||
       agent.mon.aw_stall_cycles==0 || agent.mon.w_stall_cycles==0 || agent.mon.ar_stall_cycles==0 ||
       agent.mon.b_stall_cycles==0 || agent.mon.r_stall_cycles==0 || agent.mon.cancelled_channels!=2 ||
       sb.full_strobe_count!=4 || sb.partial_strobe_count!=1 || sb.zero_strobe_count!=1 ||
       sb.high_100_count==0 || sb.high_700_count==0 || sb.high_800_count==0 || sb.error_count!=2)
      `uvm_error("AXIL_COVERAGE", "A required directed observed bin was not reached")
    if(passive_agent.drv!=null || passive_agent.seqr!=null ||
       passive_agent.mon.request_count!=agent.mon.request_count ||
       passive_agent.mon.visible_count!=agent.mon.visible_count ||
       passive_agent.mon.b_count!=agent.mon.b_count || passive_agent.mon.r_count!=agent.mon.r_count)
      `uvm_error("AXIL_PASSIVE", "Passive mode instantiated an active component or missed observations")
    if(sb.checks==0 || agent.mon.checks==0) `uvm_error("AXIL_VACUOUS", "Zero checks")
    `uvm_info("AXIL_COVERAGE_COUNTS", $sformatf("AWfirst=%0d Wfirst=%0d same=%0d stallsAW/W/AR/B/R=%0d/%0d/%0d/%0d/%0d strobeFull/Partial/Zero=%0d/%0d/%0d resetCancelledChannels=%0d responseCancelled=%0d",
      agent.mon.aw_first_count,agent.mon.w_first_count,agent.mon.same_cycle_count,
      agent.mon.aw_stall_cycles,agent.mon.w_stall_cycles,agent.mon.ar_stall_cycles,
      agent.mon.b_stall_cycles,agent.mon.r_stall_cycles,sb.full_strobe_count,
      sb.partial_strobe_count,sb.zero_strobe_count,agent.mon.cancelled_channels,sb.cancelled),UVM_LOW)
    phase.drop_objection(this);
  endtask
  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    // This is a measured-count record, not a standalone PASS declaration.
    // The runner separately requires zero errors/fatals for a positive run,
    // or exactly the named single mismatch for the deliberate negative run.
    if(sb.completed==14 && sb.checks!=0 && sb.pending.size()==0 && agent.mon.pending_count()==0)
      `uvm_info("AXIL_RESULT",$sformatf("ABI2_UVM_RESULT suite=axil checks=%0d observed=%0d pending=0",
        local_checks+sb.checks+agent.mon.checks,agent.mon.request_count),UVM_NONE)
  endfunction
endclass
