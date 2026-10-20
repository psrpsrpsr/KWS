`timescale 1ns/1ps
// Synthetic unit stimulus for the passive observer ONLY. No DUT is instantiated
// and no result from this top may be merged into DUT functional coverage.
module abi2_kws_execution_probe;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  logic clk_i=0, rst_ni=0, abort_i=0;
  logic start_valid_i=0, start_ready_i=1;
  abi2_job_id_t start_job_id_i=16'h0042;
  abi2_desc_index_t start_count_i=69;
  logic [31:0] model_id_i=32'h4b575369, program_id_i=32'h4b571069, program_generation_i=1;
  logic [7:0] profile_i=2;
  logic command_valid_i=0, command_ready_i=0;
  abi2_op_command_t command_i='0;
  logic retire_valid_i=0, retire_ready_i=0;
  abi2_engine_completion_t retire_i='0;
  logic result_valid_i=0, result_ready_i=1, result_success_i=1;
  abi2_runtime_error_t result_error_i='0;
  abi2_desc_index_t result_retired_i=69, result_cim_i=19, result_nfu_i=50;
  abi2_desc_index_t result_barriers_i=44, result_swaps_i=20;
  logic [63:0] stimulus_map[0:68];
  string map_file;
  int mode=0;
  abi2_kws_execution_observer observed(.*);
  always #5 clk_i=~clk_i;

  task automatic start_job();
    start_valid_i=1;
    @(negedge clk_i); start_valid_i=0;
  endtask

  task automatic accept_command(input int index);
    logic [63:0] word;
    word=stimulus_map[index];
    command_i='0;
    command_i.job_id=start_job_id_i;
    command_i.op_tag=abi2_desc_index_t'(index);
    command_i.descriptor_index=abi2_desc_index_t'(index);
    command_i.descriptor.opcode=abi2_opcode_e'(word[4:0]);
    command_i.descriptor.engine=abi2_engine_e'(word[6:5]);
    command_i.descriptor.last=word[7];
    command_i.descriptor.phase_barrier=word[8];
    command_i.descriptor.swap_on_done=word[9];
    command_i.descriptor.has_shortcut=word[10];
    command_i.descriptor.fuse_bias=word[11];
    command_i.descriptor.fuse_bn=word[12];
    command_i.descriptor.fuse_ssn=word[13];
    command_i.descriptor.fuse_relu=word[14];
    command_i.descriptor.fuse_silu=word[15];
    command_i.descriptor.expected_output_count=abi2_output_count_t'(word[47:16]);
    if(mode==4 && index==0) command_i.descriptor.opcode=ABI2_OPCODE_PWCONV;
    command_valid_i=1; command_ready_i=0;
    repeat(3) @(negedge clk_i); // A held valid must not count without ready.
    command_ready_i=1;
    @(negedge clk_i); command_valid_i=0; command_ready_i=0;
  endtask

  task automatic retire_command(input int index);
    retire_i='0;
    retire_i.job_id=start_job_id_i;
    retire_i.op_tag=abi2_desc_index_t'(index);
    retire_i.descriptor_index=abi2_desc_index_t'(index);
    retire_i.produced_count=abi2_output_count_t'(stimulus_map[index][47:16]);
    if(mode==3) retire_i.job_id=start_job_id_i+1;
    if(mode==5) retire_i.error_class=ABI2_RUNTIME_ERROR_CIM;
    if(mode==7) retire_i.produced_count--;
    retire_valid_i=1; retire_ready_i=0;
    repeat(2) @(negedge clk_i);
    retire_ready_i=1;
    @(negedge clk_i); retire_valid_i=0; retire_ready_i=0;
  endtask

  initial begin
    if(!$value$plusargs("ABI2_KWS_EXEC_MAP=%s",map_file)) $fatal(1,"PROBE missing map");
    if($value$plusargs("PROBE_MODE=%d",mode)) begin end
    $readmemh(map_file,stimulus_map);
    repeat(3) @(negedge clk_i);
    rst_ni=1;
    @(negedge clk_i);
    start_job();
    if(mode==6) retire_command(0); // Orphan retirement must fail immediately.
    if(mode==1 || mode==2) begin
      accept_command(0);
      if(mode==1) rst_ni=0; else abort_i=1;
      repeat(3) @(negedge clk_i);
      rst_ni=1; abort_i=0;
      @(negedge clk_i);
      start_job(); // Reused numerical job ID, but a new epoch/submission.
    end
    for(int i=0;i<69;i++) begin
      accept_command(i);
      retire_command(i);
    end
    result_valid_i=1;
    @(negedge clk_i); result_valid_i=0;
    @(negedge clk_i);
    if(mode>=3) $fatal(1,"PROBE negative mode was not rejected");
    $display("ABI2_EXEC_OBSERVER_PROBE_PASS mode=%0d synthetic_only=1",mode);
    $finish;
  end
  initial begin
    #100000;
    $fatal(1,"PROBE watchdog");
  end
endmodule
