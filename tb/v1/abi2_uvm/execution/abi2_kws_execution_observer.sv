`timescale 1ns/1ps
// Read-only HDL observer. A distinct coverage scope from the UVM 129-bin model.
// Sampling is pre-NBA on the same positive edge as DUT handshakes. The expected
// map only checks actual accepted data; only handshakes call sample().
module abi2_kws_execution_observer (
  input logic clk_i, rst_ni, abort_i,
  input logic start_valid_i, start_ready_i,
  input abi2_runtime_pkg::abi2_job_id_t start_job_id_i,
  input abi2_runtime_pkg::abi2_desc_index_t start_count_i,
  input logic [31:0] model_id_i, program_id_i, program_generation_i,
  input logic [7:0] profile_i,
  input logic command_valid_i, command_ready_i,
  input abi2_runtime_pkg::abi2_op_command_t command_i,
  input logic retire_valid_i, retire_ready_i,
  input abi2_runtime_pkg::abi2_engine_completion_t retire_i,
  input logic result_valid_i, result_ready_i, result_success_i,
  input abi2_runtime_pkg::abi2_runtime_error_t result_error_i,
  input abi2_runtime_pkg::abi2_desc_index_t result_retired_i, result_cim_i,
  input abi2_runtime_pkg::abi2_desc_index_t result_nfu_i, result_barriers_i, result_swaps_i
);
  import abi2_runtime_pkg::*;
  localparam int DESCRIPTORS=69, TOTAL=138;
  logic [63:0] expected_map[0:DESCRIPTORS-1];
  string map_file;
  bit initialized=0, active=0, pending=0, recovery_active=0;
  int unsigned epoch=0, submission=0, event_sequence=0;
  int unsigned starts=0, successes=0, cancelled=0, failures=0;
  int unsigned accepted=0, retired=0, cim=0, nfu=0, barriers=0, swaps=0;
  int unsigned hits[0:TOTAL-1];
  abi2_job_id_t job_id;
  abi2_op_command_t saved_command;

  covergroup instruction_execution with function sample(int descriptor_index, int event_kind);
    option.per_instance=1;
    cp_descriptor: coverpoint descriptor_index {
      option.weight=0;
      bins descriptor[]={[0:68]};
    }
    cp_event: coverpoint event_kind {
      option.weight=0;
      bins accept={0}; bins successful_retire={1};
    }
    descriptor_event: cross cp_descriptor, cp_event;
  endgroup
  instruction_execution execution_cg=new();

  task automatic fail(input string reason);
    failures++;
    $fatal(1,"ABI2_KWS_EXEC_FAIL %s",reason);
  endtask

  function automatic logic [8:0] observed_flags(input abi2_op_command_t cmd);
    return {cmd.descriptor.fuse_silu,cmd.descriptor.fuse_relu,cmd.descriptor.fuse_ssn,
            cmd.descriptor.fuse_bn,cmd.descriptor.fuse_bias,cmd.descriptor.has_shortcut,
            cmd.descriptor.swap_on_done,cmd.descriptor.phase_barrier,cmd.descriptor.last};
  endfunction

  initial begin
    foreach(hits[i]) hits[i]=0;
    foreach(expected_map[i]) expected_map[i]='x;
    if(!$value$plusargs("ABI2_KWS_EXEC_MAP=%s",map_file)) fail("missing authenticated check map");
    $readmemh(map_file,expected_map);
    foreach(expected_map[i]) if($isunknown(expected_map[i])) fail("incomplete check map");
    $display("ABI2_KWS_EXEC_MAP count=69 total=138");
    initialized=1;
  end

  always @(posedge clk_i or negedge rst_ni) begin : observe
    int index;
    logic [8:0] flags;
    logic [63:0] observed_word;
    if(initialized) begin
      if(!rst_ni || abort_i) begin
        if(!recovery_active) begin
          if(active) begin
            event_sequence++;
            $display("ABI2_KWS_EXEC_CANCEL seq=%0d epoch=%0d submission=%0d job=%0d pending=%0d",event_sequence,epoch,submission,job_id,pending);
            cancelled++;
          end
          epoch++;
        end
        recovery_active=1; active=0; pending=0;
      end else begin
        recovery_active=0;
        if(start_valid_i && start_ready_i) begin
          if(active || pending || $isunknown({start_job_id_i,start_count_i,model_id_i,program_id_i,profile_i,program_generation_i})) fail("invalid/overlapping execution start");
          if(start_count_i!=69 || model_id_i!=32'h4b575369 || program_id_i!=32'h4b571069 || profile_i!=2) fail("unexpected fixed program metadata");
          active=1; job_id=start_job_id_i; submission++; starts++;
          accepted=0; retired=0; cim=0; nfu=0; barriers=0; swaps=0;
          event_sequence++;
          $display("ABI2_KWS_EXEC_START seq=%0d epoch=%0d submission=%0d job=%0d count=%0d model=%0d program=%0d profile=%0d generation=%0d",event_sequence,epoch,submission,job_id,start_count_i,model_id_i,program_id_i,profile_i,program_generation_i);
        end
        if(command_valid_i && command_ready_i) begin
          if(!active || pending || $isunknown(command_i)) fail("unexpected/unknown accepted command");
          index=int'(command_i.descriptor_index);
          if(index>=69 || index!=accepted || command_i.op_tag!=command_i.descriptor_index || command_i.job_id!=job_id) fail("accepted command identity/order mismatch");
          flags=observed_flags(command_i);
          observed_word='0;
          observed_word[4:0]=command_i.descriptor.opcode;
          observed_word[6:5]=command_i.descriptor.engine;
          observed_word[15:7]=flags;
          observed_word[47:16]=32'(command_i.descriptor.expected_output_count);
          if(observed_word!==expected_map[index]) fail("observed opcode/engine/flags/output count mismatches authenticated map");
          saved_command=command_i; pending=1; accepted++;
          if(command_i.descriptor.engine==2) cim++; else nfu++;
          barriers+=int'(command_i.descriptor.phase_barrier);
          swaps+=int'(command_i.descriptor.swap_on_done);
          hits[2*index]++; execution_cg.sample(index,0); event_sequence++;
          $display("ABI2_KWS_EXEC_ACCEPT seq=%0d epoch=%0d submission=%0d job=%0d descriptor=%0d tag=%0d opcode=%0d engine=%0d flags=%0d output_count=%0d",event_sequence,epoch,submission,command_i.job_id,index,command_i.op_tag,command_i.descriptor.opcode,command_i.descriptor.engine,flags,command_i.descriptor.expected_output_count);
        end
        if(retire_valid_i && retire_ready_i) begin
          if(!active || !pending || $isunknown(retire_i)) fail("retirement without a live accepted command");
          if(retire_i.job_id!=saved_command.job_id || retire_i.op_tag!=saved_command.op_tag || retire_i.descriptor_index!=saved_command.descriptor_index) fail("retirement identity mismatch");
          if(retire_i.error_class!=ABI2_RUNTIME_ERROR_NONE || retire_i.produced_count!=saved_command.descriptor.expected_output_count) fail("failed/wrong-count retirement");
          index=int'(retire_i.descriptor_index);
          hits[2*index+1]++; execution_cg.sample(index,1); retired++; event_sequence++;
          $display("ABI2_KWS_EXEC_RETIRE seq=%0d epoch=%0d submission=%0d job=%0d descriptor=%0d tag=%0d error=%0d produced=%0d",event_sequence,epoch,submission,retire_i.job_id,index,retire_i.op_tag,retire_i.error_class,retire_i.produced_count);
          pending=0;
        end
        if(result_valid_i && result_ready_i) begin
          if(!active || pending || $isunknown({result_success_i,result_error_i,result_retired_i,result_cim_i,result_nfu_i,result_barriers_i,result_swaps_i})) fail("unexpected/unknown execution result");
          if(!result_success_i || result_error_i.error_class!=ABI2_RUNTIME_ERROR_NONE || accepted!=69 || retired!=69 || result_retired_i!=retired || result_cim_i!=cim || result_nfu_i!=nfu || result_barriers_i!=barriers || result_swaps_i!=swaps) fail("incomplete/inconsistent execution result");
          if(cim!=19 || nfu!=50 || barriers!=44 || swaps!=20) fail("fixed69 histogram mismatch");
          successes++; event_sequence++;
          $display("ABI2_KWS_EXEC_RESULT seq=%0d epoch=%0d submission=%0d job=%0d success=%0d error=%0d retired=%0d cim=%0d nfu=%0d barriers=%0d swaps=%0d",event_sequence,epoch,submission,job_id,result_success_i,result_error_i.error_class,result_retired_i,result_cim_i,result_nfu_i,result_barriers_i,result_swaps_i);
          active=0;
        end
      end
    end
  end

  final begin : report
    int covered, events;
    covered=0; events=0;
    foreach(hits[i]) if(hits[i]!=0) begin
      covered++; events+=hits[i];
      $display("ABI2_KWS_EXEC_HIT id=%0d count=%0d",i,hits[i]);
    end
    $display("ABI2_KWS_EXEC_SUMMARY total=138 hit=%0d events=%0d native=%0.4f starts=%0d successes=%0d cancelled=%0d active=%0d pending=%0d failures=%0d",covered,events,execution_cg.get_inst_coverage(),starts,successes,cancelled,active,pending,failures);
  end
endmodule
