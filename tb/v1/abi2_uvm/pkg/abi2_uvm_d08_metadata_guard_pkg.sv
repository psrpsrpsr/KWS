package abi2_uvm_d08_metadata_guard_pkg;
 import uvm_pkg::*; import abi2_uvm_w3_pkg::*; import abi2_uvm_config_flush_pkg::*;
 `include "uvm_macros.svh"
 // Sequence objects specialize stimulus/readback, not DUT numerical results.
 class abi2_uvm_d08_guard_control extends abi2_uvm_w3_control_seq;
   `uvm_object_utils(abi2_uvm_d08_guard_control)
   function new(string name="guard_control"); super.new(name); endfunction
   task body();
     if(!load_all && wr && address=='h800 && data==2) begin
       access(0,'h008,0,0,'h100,1);
       $display("ABI2_D08_METADATA_INVALID STATUS=100 legal_addresses=1");
     end
     super.body();
     if(load_all) begin
       access(1,'h018,'h1000); access(1,'h01c,'h12345678);
       access(1,'h020,'h2000); access(1,'h024,'h23456789);
       access(0,'h008,0,0,'h190,1);
     end
     if(!load_all && wr && address=='h800 && data==2) begin
       access(0,'h008,0,0,'h190,1);
       $display("ABI2_D08_METADATA_REPUBLISHED STATUS=190");
     end
   endtask
 endclass
 class abi2_uvm_d08_metadata_guard_test extends abi2_uvm_config_flush_test;
   `uvm_component_utils(abi2_uvm_d08_metadata_guard_test)
   function new(string name,uvm_component parent); super.new(name,parent); endfunction
   function void build_phase(uvm_phase phase);
     abi2_uvm_w3_control_seq::type_id::set_type_override(abi2_uvm_d08_guard_control::get_type());
     super.build_phase(phase);
     if(mode!="metadata") `uvm_fatal("D08_GUARD_CFG","metadata case only")
   endfunction
 endclass
endpackage
