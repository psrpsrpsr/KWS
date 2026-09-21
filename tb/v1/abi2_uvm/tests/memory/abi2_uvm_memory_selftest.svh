// Independent observed-data checker for the memory-agent selftest only.
// This reference state is distinct from the active slave memory object.
class abi2_uvm_memory_selfcheck extends uvm_scoreboard;
  `uvm_component_utils(abi2_uvm_memory_selfcheck)
  uvm_analysis_imp#(abi2_uvm_axi_observation,abi2_uvm_memory_selfcheck) observed_imp;
  abi2_uvm_byte_memory expected;
  int unsigned checks, observations, full_strobes, partial_strobes, zero_strobes;
  int unsigned high_addresses, boundary_end, boundary_start, resets;
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_imp=new("observed_imp",this);
  endfunction
  function void verify(bit ok,string message);
    checks++;
    if (!ok) `uvm_error("MEM_SELFCHECK",message)
  endfunction
  function void write(abi2_uvm_axi_observation obs);
    observations++;
    case(obs.kind)
      ABI2_MEM_AR, ABI2_MEM_AW: begin
        if (obs.addr[63:32]!=0) high_addresses++;
        if (obs.addr[11:0]==12'hff8) boundary_end++;
        if (obs.addr==64'h0000_0002_0000_1000) boundary_start++;
      end
      ABI2_MEM_R:
        verify(obs.data===expected.read_beat(obs.addr),
          $sformatf("Read mismatch addr=%016h expected=%016h actual=%016h",obs.addr,
                    expected.read_beat(obs.addr),obs.data));
      ABI2_MEM_W: begin
        verify(expected.write_beat(obs.addr,obs.data,obs.strb),"Reference state write rejected");
        if (obs.strb==8'hff) full_strobes++;
        else if (obs.strb==0) zero_strobes++;
        else partial_strobes++;
      end
      ABI2_MEM_RESET: resets++;
      default: begin end
    endcase
  endfunction
endclass

class abi2_uvm_memory_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_memory_selftest)
  abi2_uvm_memory_cfg cfg;
  abi2_uvm_memory_agent agent;
  abi2_uvm_memory_selfcheck scoreboard;
  int unsigned object_checks;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void preload(abi2_uvm_byte_memory mem);
    for (int i=0;i<256;i++) begin
      if (!mem.write_byte(64'h0000_0001_0000_2000+i,8'h80+i))
        `uvm_fatal("MEM_PRELOAD","Failed to preload high address")
      if (!mem.write_byte(64'h0000_0000_0000_2000+i,8'h22))
        `uvm_fatal("MEM_PRELOAD","Failed to preload low address")
    end
    for (int i=0;i<16;i++)
      if (!mem.write_byte(64'h0000_0002_0000_0ff8+i,8'h40+i))
        `uvm_fatal("MEM_PRELOAD","Failed to preload boundary")
  endfunction
  function void build_phase(uvm_phase phase);
    virtual abi2_uvm_axi_if vif;
    super.build_phase(phase);
    if (!uvm_config_db#(virtual abi2_uvm_axi_if)::get(this,"","vif",vif))
      `uvm_fatal("MEM_CFG","Missing selftest vif")
    cfg=abi2_uvm_memory_cfg::type_id::create("cfg"); cfg.vif=vif;
    cfg.mem=abi2_uvm_byte_memory::type_id::create("live_memory");
    // W pauses deliberately exceed the master inter-beat gap.
    cfg.write_gap_cycles=3;
    preload(cfg.mem);
    uvm_config_db#(abi2_uvm_memory_cfg)::set(this,"agent","cfg",cfg);
    agent=abi2_uvm_memory_agent::type_id::create("agent",this);
    scoreboard=abi2_uvm_memory_selfcheck::type_id::create("scoreboard",this);
    scoreboard.expected=abi2_uvm_byte_memory::type_id::create("independent_expected");
    preload(scoreboard.expected);
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    agent.monitor.observed_ap.connect(scoreboard.observed_imp);
  endfunction
  function void object_check(bit ok,string message);
    object_checks++;
    if (!ok) `uvm_error("MEM_SNAPSHOT",message)
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_byte_memory snapshot, copy_of_frozen;
    uvm_object raw;
    int unsigned waited;
    phase.raise_objection(this);
    object_check(agent.get_is_active()==cfg.is_active,"Agent active/passive metadata differs from cfg");
    raw=cfg.mem.clone();
    if (!$cast(snapshot,raw)) `uvm_fatal("MEM_SNAPSHOT","clone returned wrong class")
    snapshot.freeze();
    object_check(snapshot.is_frozen(),"Snapshot not frozen");
    object_check(!snapshot.write_byte(64'h100002000,8'hff),"Frozen snapshot accepted mutation");
    object_check(cfg.mem.write_byte(64'h900000000,8'h5a),"Live object write failed");
    object_check(snapshot.read_byte(64'h900000000)===0,"Snapshot aliases live memory");
    object_check(cfg.mem.read_byte(64'h900000000)===8'h5a,"64-bit memory index lost");
    object_check(snapshot.read_beat(64'h100002000)===64'h8786858483828180,"Snapshot data changed");
    raw=snapshot.clone();
    if (!$cast(copy_of_frozen,raw)) `uvm_fatal("MEM_SNAPSHOT","Frozen clone wrong class")
    object_check(copy_of_frozen.is_frozen(),"Clone lost freeze flag");
    object_check(!copy_of_frozen.write_beat(64'h100002000,0,8'hff),"Frozen beat write accepted");
    cfg.vif.selftest_start=1;
    waited=0;
    while (!cfg.vif.selftest_done && waited<5000) begin @(posedge cfg.vif.clk); waited++; end
    if (!cfg.vif.selftest_done) `uvm_fatal("MEM_TIMEOUT","Bounded W1 selftest did not finish")
    // Let all analysis calls from the last handshake settle before accounting.
    @(negedge cfg.vif.clk);
    scoreboard.verify(agent.monitor.ar_count==8,"Expected exactly 8 accepted AR bursts");
    scoreboard.verify(agent.monitor.r_count==37,"Expected exactly 37 accepted R beats");
    scoreboard.verify(agent.monitor.aw_count==2,"Expected exactly 2 accepted AW bursts");
    scoreboard.verify(agent.monitor.w_count==17,"Expected exactly 17 accepted W beats");
    scoreboard.verify(agent.monitor.b_count==2,"Expected exactly 2 accepted B responses");
    scoreboard.verify(!agent.monitor.read_pending && !agent.monitor.write_pending,"Pending bus ownership");
    scoreboard.verify(agent.monitor.cancelled_reads==1 && agent.monitor.cancelled_writes==0,
                  "Reset cancellation accounting mismatch");
    scoreboard.verify(agent.monitor.reset_count==1 && scoreboard.resets==1,"Expected one observed reset epoch transition");
    scoreboard.verify(scoreboard.observations==67,"Expected 67 observed channel/reset transactions");
    scoreboard.verify(scoreboard.full_strobes==15 && scoreboard.partial_strobes==1 && scoreboard.zero_strobes==1,
                  "Full/partial/zero strobe coverage counts differ");
    scoreboard.verify(scoreboard.high_addresses==7,"Expected seven high-address requests");
    scoreboard.verify(scoreboard.boundary_end==1 && scoreboard.boundary_start==1,"4 KiB split witnesses missing");
    scoreboard.verify(agent.monitor.stall_cycles[1]>0 && agent.monitor.stall_cycles[3]>0 &&
                  agent.monitor.stall_cycles[4]>0,"R/W/B stalled-payload antecedent missing");
    scoreboard.verify(cfg.vif.selftest_checks==37,"HDL master accepted-read checks missing");
    // Fixed independent anchors defeat a shared read/write helper bug in the
    // observed-W -> expected-memory -> observed-R loop above. These constants
    // are derived from the HDL master's literal data and byte enables, not
    // another invocation of the same write_beat implementation.
    object_check(cfg.mem.read_beat(64'h0000_0003_0000_3000)===64'h8070605040302010,
                 "Full-strobe fixed-value anchor differs");
    object_check(cfg.mem.read_beat(64'h0000_0003_0000_3008)===64'h0000000040302011,
                 "Partial-strobe fixed-value anchor differs");
    object_check(cfg.mem.read_beat(64'h0000_0003_0000_3010)===64'h0000000000000000,
                 "Zero-strobe fixed-value anchor differs");
    object_check(cfg.mem.read_byte(64'h0000_0003_0000_3000)===8'h10 &&
                 cfg.mem.read_byte(64'h0000_0003_0000_3007)===8'h80,
                 "Full-strobe byte-lane ordering differs");
    object_check(cfg.mem.read_byte(64'h0000_0003_0000_3008)===8'h11 &&
                 cfg.mem.read_byte(64'h0000_0003_0000_300b)===8'h40 &&
                 cfg.mem.read_byte(64'h0000_0003_0000_300c)===8'h00 &&
                 cfg.mem.read_byte(64'h0000_0003_0000_300f)===8'h00,
                 "Partial-strobe enabled/disabled byte lanes differ");
    object_check(cfg.mem.read_beat(64'h0000_0003_0000_3078)===64'h807060504030201f,
                 "Final burst beat fixed-value anchor differs");
    object_check(cfg.mem.read_beat(64'h0000_0003_0000_3080)===0,
                 "Write changed bytes beyond the burst");
    `uvm_info("MEM_COUNTS",$sformatf("selftest_only AR=%0d R=%0d AW=%0d W=%0d B=%0d reset=%0d cancelled_read=%0d R_stall=%0d W_stall=%0d B_stall=%0d",
      agent.monitor.ar_count,agent.monitor.r_count,agent.monitor.aw_count,agent.monitor.w_count,
      agent.monitor.b_count,agent.monitor.reset_count,agent.monitor.cancelled_reads,
      agent.monitor.stall_cycles[1],agent.monitor.stall_cycles[3],agent.monitor.stall_cycles[4]),UVM_LOW)
    phase.drop_objection(this);
  endtask
  function void report_phase(uvm_phase phase);
    uvm_report_server server;
    super.report_phase(phase);
    server=uvm_report_server::get_server();
    if (server.get_severity_count(UVM_ERROR)==0 && server.get_severity_count(UVM_FATAL)==0)
      $display("ABI2_UVM_RESULT suite=memory checks=%0d observed=%0d pending=0",
               scoreboard.checks+agent.monitor.checks+object_checks,scoreboard.observations);
  endfunction
endclass
