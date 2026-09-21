// Focused reproducer: try ABORT adjacent to core completion using only public
// AXIL stimulus and the first observed output W handshake as timing anchor.
class abi2_uvm_abort_race_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_abort_race_test)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  virtual task after_start();
    wait(memory_agent.monitor.w_count==1);
    verify(status_vif.busy===1 && status_vif.core_done===0 && status_vif.irq===0,
           "abort race stimulus missed pre-completion window");
    access(1,'h004,2,0);
    $display("ABI2_ABORT_RACE_COMMAND expected_response=OKAY observed_by_csr_scoreboard=1");
  endtask
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    super.run_phase(phase);
    // The parent is deliberately a success observer for this reproducer.
    // If it reaches a matched successful result after an accepted ABORT,
    // do NOT turn that observation into a passing cancellation contract.
    if(scoreboard.matched==1 && actual_collector.result.success===1)
      `uvm_error("ABORT_ACCEPTED_SUCCESS","accepted ABORT produced a successful original job result")
    phase.drop_objection(this);
  endtask
endclass
