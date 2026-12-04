`timescale 1ns/1ps

package kws_v3_str1_uvm_pkg;
  import uvm_pkg::*;
  import kws_npu_abi2_pkg::*;
  import kws_soc_pkg::*;
  import kws_macro_profile_pkg::*;
  import abi2_uvm_axil_pkg::*;
  import abi2_uvm_memory_pkg::*;
  import kws_v3_uvm_ral_pkg::*;
  `include "uvm_macros.svh"

  `include "../objects/kws_v3_uvm_types.svh"
  `include "../objects/kws_v3_stream_fixture_obj.svh"

  `include "../agents/kws_v3_cu_agent.svh"
  `include "../agents/kws_v3_per_gate_agent.svh"
  `include "../agents/kws_v3_i2s_agent.svh"
  `include "../agents/kws_v3_macro_agent.svh"
  `include "../agents/kws_v3_l2_reactive_agent.svh"

  `include "../env/kws_v3_session_collector.svh"
  `include "../env/kws_v3_stream_ref_model.svh"
  `include "../env/kws_v3_ring_scoreboard.svh"
  `include "../env/kws_v3_protocol_checker.svh"
  `include "../env/kws_v3_coverage_collector.svh"
  `include "../env/kws_v3_str1_env.svh"

  `include "../sequences/kws_v3_sequences.svh"
  `include "../tests/kws_v3_tests.svh"
endpackage
