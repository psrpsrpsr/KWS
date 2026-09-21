`timescale 1ns/1ps
interface abi2_uvm_probe_if(input logic clk);
  logic valid = 0;
  logic [15:0] data = 0;
  clocking drive_cb @(negedge clk);
    default input #1step output #0;
    output valid, data;
  endclocking
  clocking monitor_cb @(posedge clk);
    default input #1step output #0;
    input valid, data;
  endclocking
endinterface

package abi2_uvm_probe_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  // Objects are data; the producer/monitor/sink below are components.
  class abi2_probe_item extends uvm_sequence_item;
    rand int unsigned gap;
    logic [15:0] data;
    constraint c_gap { gap inside {[1:3]}; }
    `uvm_object_utils(abi2_probe_item)
    function new(string name="abi2_probe_item"); super.new(name); endfunction
  endclass
  class abi2_probe_override_item extends abi2_probe_item;
    `uvm_object_utils(abi2_probe_override_item)
    function new(string name="abi2_probe_override_item"); super.new(name); endfunction
  endclass

  class abi2_probe_monitor extends uvm_monitor;
    `uvm_component_utils(abi2_probe_monitor)
    virtual abi2_uvm_probe_if vif;
    uvm_analysis_port #(abi2_probe_item) observed_ap;
    function new(string name, uvm_component parent);
      super.new(name,parent); observed_ap=new("observed_ap",this);
    endfunction
    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db #(virtual abi2_uvm_probe_if)::get(this,"","vif",vif))
        `uvm_fatal("CHK_PROBE_CONFIG", "Missing virtual interface")
    endfunction
    task run_phase(uvm_phase phase);
      abi2_probe_item item;
      forever begin
        @(vif.monitor_cb);
        if (vif.monitor_cb.valid === 1'b1) begin
          item=abi2_probe_item::type_id::create("observed");
          item.data=vif.monitor_cb.data;
          observed_ap.write(item);
        end
      end
    endtask
  endclass

  class abi2_probe_sink extends uvm_scoreboard;
    `uvm_component_utils(abi2_probe_sink)
    uvm_analysis_imp #(abi2_probe_item, abi2_probe_sink) observed_imp;
    int unsigned checks=0;
    int unsigned observed=0;
    function new(string name,uvm_component parent);
      super.new(name,parent); observed_imp=new("observed_imp",this);
    endfunction
    function void write(abi2_probe_item item);
      checks++;
      if (item.data !== (16'ha500 | observed))
        `uvm_error("CHK_PROBE_DATA", $sformatf("index=%0d got=%04h expected=%04h",observed,item.data,16'ha500 | observed))
      observed++;
    endfunction
  endclass

  class abi2_probe_test extends uvm_test;
    `uvm_component_utils(abi2_probe_test)
    virtual abi2_uvm_probe_if vif;
    abi2_probe_monitor monitor;
    abi2_probe_sink sink;
    int unsigned randomizations=0;
    function new(string name,uvm_component parent); super.new(name,parent); endfunction
    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      abi2_probe_item::type_id::set_type_override(abi2_probe_override_item::get_type());
      if (!uvm_config_db #(virtual abi2_uvm_probe_if)::get(this,"","vif",vif))
        `uvm_fatal("CHK_PROBE_CONFIG", "Missing test virtual interface")
      monitor=abi2_probe_monitor::type_id::create("monitor",this);
      sink=abi2_probe_sink::type_id::create("sink",this);
    endfunction
    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase); monitor.observed_ap.connect(sink.observed_imp);
    endfunction
    task run_phase(uvm_phase phase);
      abi2_probe_item item;
      abi2_probe_override_item derived;
      phase.raise_objection(this);
      for (int unsigned index=0; index<12; index++) begin
        item=abi2_probe_item::type_id::create("stimulus");
        if (!$cast(derived,item)) `uvm_fatal("CHK_PROBE_FACTORY","Factory override did not apply")
        if (!item.randomize()) `uvm_fatal("CHK_PROBE_RANDOMIZE","Constrained randomize failed")
        if (!(item.gap inside {[1:3]})) `uvm_fatal("CHK_PROBE_RANDOMIZE","Constraint violated")
        randomizations++;
        repeat(item.gap) @(vif.drive_cb);
        vif.drive_cb.valid <= 1;
        vif.drive_cb.data <= (($test$plusargs("ABI2_INJECT_BAD") && index==5) ? 16'hdead : (16'ha500 | index));
        @(vif.drive_cb);
        vif.drive_cb.valid <= 0;
      end
      wait(sink.observed==12);
      repeat(2) @(vif.drive_cb);
      if (sink.checks!=12 || randomizations!=12)
        `uvm_fatal("CHK_PROBE_COUNTS","Non-vacuity counts mismatch")
      $display("ABI2_UVM_RESULT suite=probe checks=%0d observed=%0d pending=0 randomizations=%0d",sink.checks,sink.observed,randomizations);
      phase.drop_objection(this);
    endtask
  endclass
endpackage

module abi2_uvm_probe_tb;
  import uvm_pkg::*;
  import abi2_uvm_probe_pkg::*;
  logic clk=0;
  always #5 clk=~clk;
  abi2_uvm_probe_if bus(clk);
  initial begin
    $display("ABI2_UVM_LIBRARY %s",uvm_revision_string());
    uvm_config_db #(virtual abi2_uvm_probe_if)::set(null,"uvm_test_top*","vif",bus);
    run_test("abi2_probe_test");
  end
  // Verification-only timeout; this adds no watchdog hardware to the DUT.
  initial begin #100000; $fatal(1,"CHK_PROBE_TIMEOUT: probe did not finish"); end
endmodule
