`timescale 1ns/1ps
// Additional root top: reads the existing single DUT, instantiates no stimulus.
// Explicit hierarchical observation is used instead of unsupported SV bind.
`define KWS_EXEC_CORE $root.abi2_uvm_exception_top.harness.dut.u_core
module abi2_kws_execution_coverage_top;
  abi2_kws_execution_observer observer(
    .clk_i(`KWS_EXEC_CORE.clk_i), .rst_ni(`KWS_EXEC_CORE.rst_ni),
    .abort_i(`KWS_EXEC_CORE.child_flush),
    .start_valid_i(`KWS_EXEC_CORE.sequencer_start_valid_to_sequencer),
    .start_ready_i(`KWS_EXEC_CORE.sequencer_start_ready),
    .start_job_id_i(`KWS_EXEC_CORE.sequencer_job_id),
    .start_count_i(`KWS_EXEC_CORE.sequencer_descriptor_count),
    .model_id_i(`KWS_EXEC_CORE.job_model_id_unused),
    .program_id_i(`KWS_EXEC_CORE.job_program_id_unused),
    .program_generation_i(`KWS_EXEC_CORE.job_generation_unused),
    .profile_i(`KWS_EXEC_CORE.job_profile_unused),
    .command_valid_i(`KWS_EXEC_CORE.sequencer_command_valid),
    .command_ready_i(`KWS_EXEC_CORE.sequencer_command_ready),
    .command_i(`KWS_EXEC_CORE.sequencer_command),
    .retire_valid_i(`KWS_EXEC_CORE.fabric_retire_valid),
    .retire_ready_i(`KWS_EXEC_CORE.fabric_retire_ready),
    .retire_i(`KWS_EXEC_CORE.fabric_retire),
    .result_valid_i(`KWS_EXEC_CORE.sequencer_result_valid),
    .result_ready_i(`KWS_EXEC_CORE.sequencer_result_ready),
    .result_success_i(`KWS_EXEC_CORE.sequencer_result_success),
    .result_error_i(`KWS_EXEC_CORE.sequencer_result_error),
    .result_retired_i(`KWS_EXEC_CORE.sequencer_retired),
    .result_cim_i(`KWS_EXEC_CORE.sequencer_cim),
    .result_nfu_i(`KWS_EXEC_CORE.sequencer_nfu),
    .result_barriers_i(`KWS_EXEC_CORE.sequencer_barriers),
    .result_swaps_i(`KWS_EXEC_CORE.sequencer_swaps)
  );
endmodule
`undef KWS_EXEC_CORE
