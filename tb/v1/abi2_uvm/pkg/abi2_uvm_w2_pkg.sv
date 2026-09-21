`timescale 1ns/1ps
package abi2_uvm_w2_pkg;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  `include "uvm_macros.svh"
  `include "../reference_models/abi2_uvm_job_types.svh"
  `include "../reference_models/abi2_uvm_config_collector.svh"
  `include "../scoreboards/abi2_uvm_job_scoreboard.svh"
  `include "../tests/w2/abi2_uvm_w2_selftest.svh"
endpackage
