`timescale 1ns/1ps
module abi2_uvm_config_flush_top;
 import uvm_pkg::*;
 import abi2_uvm_config_flush_pkg::*;
 abi2_uvm_w3_top harness();
 abi2_uvm_config_flush_if witness(harness.clk_i);
 assign witness.commit_request=harness.dut.desc_commit_valid && harness.dut.desc_commit_ready;
 assign witness.commit_response=harness.dut.desc_commit_rsp_valid;
 assign witness.commit_error=harness.dut.desc_commit_rsp_error;
 assign witness.metadata_request=harness.dut.cfg_req_valid && harness.dut.cfg_req_ready &&
     harness.dut.cfg_req_write && harness.dut.cfg_req_addr==12'h808;
 initial uvm_config_db#(virtual abi2_uvm_config_flush_if)::set(null,"uvm_test_top","witness",witness);
endmodule
