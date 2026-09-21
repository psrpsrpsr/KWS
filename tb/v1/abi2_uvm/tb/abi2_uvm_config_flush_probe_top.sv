`timescale 1ns/1ps
module abi2_uvm_config_flush_probe_top;
  import uvm_pkg::*; import abi2_uvm_config_flush_pkg::*;
  abi2_uvm_config_flush_top base();
  abi2_uvm_config_flush_test test_handle;
  int cycles;
  initial begin
    #1000;
    if(!$cast(test_handle,uvm_root::get().find("uvm_test_top"))) $fatal(1,"probe cast");
    forever begin
      repeat(100000) @(negedge base.harness.clk_i);
      cycles+=100000;
      $display("D08_PROBE cycles=%0d busy=%b irq=%b phase=%h csr_state=%0d dma_state=%0d accepted=%0d matched=%0d R=%0d W=%0d B=%0d actual_W_bytes=%0d compute=%0d",
        cycles,base.harness.status_vif.busy,base.harness.status_vif.irq,base.harness.status_vif.phase,
        base.harness.dut.u_csr.state_q,base.harness.dut.u_dma.state_q,
        test_handle.collector.accepted,test_handle.scoreboard.matched,
        test_handle.memory_agent.monitor.r_count,test_handle.memory_agent.monitor.w_count,
        test_handle.memory_agent.monitor.b_count,test_handle.actual_collector.write_bytes,
        base.harness.status_vif.compute_valid_cycles);
    end
  end
  initial begin #45000000; $fatal(1,"D08_PROBE diagnostic bound reached"); end
endmodule
