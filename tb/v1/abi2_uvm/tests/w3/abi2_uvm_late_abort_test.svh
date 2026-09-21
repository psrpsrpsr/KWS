// Characterize current CSR contract, NOT approval of the late-abort policy.
class abi2_uvm_late_abort_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_late_abort_test)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  virtual task after_start();
    while(actual_collector.write_bytes!=16) @(negedge axil_cfg.vif.clk_i);
    verify(status_vif.busy===1 && status_vif.core_done===1 && status_vif.irq===0 &&
           memory_agent.monitor.write_pending && memory_agent.monitor.b_count==0,
           "late ABORT missed core-complete/B-outstanding window");
    access(0,'h008,0,0,'h191,1);
    access(1,'h004,2,2);
    verify(status_vif.busy===1 && status_vif.core_done===1 && status_vif.irq===0 &&
           memory_agent.monitor.write_pending && memory_agent.monitor.b_count==0 && collector.accepted==1,
           "rejected ABORT changed job or escaped B-outstanding window");
    $display("ABI2_LATE_ABORT_CHARACTERIZATION busy=1 core_done=1 b_outstanding=1 ABORT=SLVERR accepted_jobs=1");
  endtask
endclass
