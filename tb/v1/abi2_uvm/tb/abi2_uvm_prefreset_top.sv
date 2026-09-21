`timescale 1ns/1ps
module abi2_uvm_prefreset_top;
 import uvm_pkg::*;
 import abi2_uvm_prefreset_pkg::*;
 abi2_uvm_w3_top harness();
 abi2_uvm_prefreset_if witness(harness.clk_i);
 assign witness.descriptor_pending=harness.dut.u_core.preflight_desc_rsp_valid && harness.dut.u_core.preflight_desc_rsp_ready;
 assign witness.parameter_pending=harness.dut.u_core.preflight_param_rsp_valid && harness.dut.u_core.preflight_param_rsp_ready;
 initial uvm_config_db#(virtual abi2_uvm_prefreset_if)::set(null,"uvm_test_top","prefreset_witness",witness);
endmodule
