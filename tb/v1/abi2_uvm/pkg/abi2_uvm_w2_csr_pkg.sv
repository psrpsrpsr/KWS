`timescale 1ns/1ps
package abi2_uvm_w2_csr_pkg;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  import abi2_uvm_csr_pkg::*;
  import abi2_uvm_w2_pkg::*;
  `include "uvm_macros.svh"

  // Component bridge: W1 reset event lacks a reason; sample its same clocking
  // interface to distinguish hard reset. Flush reconciliation is W4, fail closed.
  class abi2_uvm_w2_csr_bridge extends uvm_component;
    `uvm_component_utils(abi2_uvm_w2_csr_bridge)
    uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_w2_csr_bridge) observed_imp;
    abi2_uvm_config_collector collector;
    virtual abi2_uvm_axil_if vif;
    int unsigned hard_resets;
    function new(string name,uvm_component parent);
      super.new(name,parent); observed_imp=new("observed_imp",this);
    endfunction
    function void write(abi2_uvm_axil_observation item);
      if(collector==null || vif==null) `uvm_fatal("W2_BRIDGE_CFG","missing collector/interface")
      if(item.event_kind==AXIL_RESET) begin
        if(vif.monitor_cb.rst_ni===1'b0) begin collector.reset_state(item.epoch); hard_resets++; end
        else `uvm_error("W2_RECOVERY_KIND","flush needs persistent-shadow reconciliation, not reset_state")
      end else collector.write(item);
    endfunction
  endclass

  class abi2_uvm_w2_csr_test extends abi2_uvm_csr_test;
    `uvm_component_utils(abi2_uvm_w2_csr_test)
    abi2_uvm_config_collector collector;
    abi2_uvm_w2_csr_bridge bridge;
    function new(string name,uvm_component parent); super.new(name,parent); endfunction
    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      collector=abi2_uvm_config_collector::type_id::create("collector",this);
      bridge=abi2_uvm_w2_csr_bridge::type_id::create("bridge",this);
      bridge.collector=collector; bridge.vif=cfg.vif;
    endfunction
    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase); agent.mon.observed_ap.connect(bridge.observed_imp);
    endfunction
    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      super.run_phase(phase);
      scoreboard.verify(bridge.hard_resets==1,"W2_DUT_RESET","expected one observed POR");
      scoreboard.verify(collector.requests==36 && collector.responses==36 && collector.handshakes==36 &&
                        collector.accepted==0 && collector.pending_count()==0,"W2_DUT_COUNTS","collector lost/accepted a CSR transaction");
      // Fixed stimulus intent anchor; never use CSR RDATA to repair shadow.
      scoreboard.verify(collector.reg_value('h018)==32'h11bb33dd && collector.reg_value('h01c)==32'h12345678 &&
                        collector.reg_value('h024)==32'habcd0000 && collector.reg_value('h028)==32'h5678,
                        "W2_DUT_SHADOW","tensor/job shadow differs from independent intent");
      scoreboard.verify(collector.reg_value('h708)==32'h76543210 && collector.reg_value('h808)==32'h89abcdef &&
                        collector.staged_byte(0)==4 && collector.staged_byte(3)==1,
                        "W2_DUT_SHADOW","program/model/descriptor shadow differs from intent");
      scoreboard.verify(!collector.model_is_valid() && collector.active_generation()==0,
                        "W2_DUT_SHADOW","unconfigured test published a model/program");
      `uvm_info("W2_DUT_COUNTS",$sformatf("requests=%0d visible=%0d completed=%0d accepted=%0d rejected=%0d hard_resets=%0d",
        collector.requests,collector.responses,collector.handshakes,collector.accepted,collector.rejected,bridge.hard_resets),UVM_LOW)
      $display("ABI2_UVM_RESULT suite=w2csr checks=%0d observed=%0d pending=%0d",
        scoreboard.checks+collector.checks,collector.handshakes,collector.pending_count()+agent.mon.pending_count());
      phase.drop_objection(this);
    endtask
  endclass
endpackage
