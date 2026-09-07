`timescale 1ns/1ps

module abi2_job_sequencer_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  logic flush_i = 1'b0;
  always #5 clk_i = ~clk_i;

  logic start_valid;
  logic start_ready;
  abi2_job_id_t start_job;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] start_count;
  logic start_role;
  logic descriptor_req_valid;
  logic descriptor_req_ready;
  abi2_desc_index_t descriptor_req_index;
  logic descriptor_rsp_valid;
  logic descriptor_rsp_ready;
  logic [127:0] descriptor_rsp_raw;
  logic descriptor_rsp_error;
  logic command_valid;
  logic command_ready;
  abi2_op_command_t command;
  logic retire_valid;
  logic retire_ready;
  abi2_engine_completion_t retire;
  logic fabric_quiescent;
  logic result_valid;
  logic result_ready;
  logic result_success;
  abi2_runtime_error_t result_error;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] retired_count;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] cim_count;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] nfu_count;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] barrier_count;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] swap_count;
  logic current_role;
  logic busy;

  logic [127:0] descriptor_mem [0:2];
  logic [31:0] cycle_q;
  logic [2:0] retire_delay_q;
  abi2_op_command_t pending_command_q;
  logic pending_retire_q;
  logic inject_bad_identity;
  integer command_count;
  integer failures;

  abi2_job_sequencer dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .start_valid_i(start_valid), .start_ready_o(start_ready),
    .start_job_id_i(start_job), .start_descriptor_count_i(start_count),
    .start_src_role_is_b_i(start_role),
    .descriptor_req_valid_o(descriptor_req_valid),
    .descriptor_req_ready_i(descriptor_req_ready),
    .descriptor_req_index_o(descriptor_req_index),
    .descriptor_rsp_valid_i(descriptor_rsp_valid),
    .descriptor_rsp_ready_o(descriptor_rsp_ready),
    .descriptor_rsp_raw_i(descriptor_rsp_raw),
    .descriptor_rsp_error_i(descriptor_rsp_error),
    .command_valid_o(command_valid), .command_ready_i(command_ready),
    .command_o(command), .retire_valid_i(retire_valid),
    .retire_ready_o(retire_ready), .retire_i(retire),
    .fabric_quiescent_i(fabric_quiescent),
    .result_valid_o(result_valid), .result_ready_i(result_ready),
    .result_success_o(result_success), .result_error_o(result_error),
    .result_retired_descriptors_o(retired_count),
    .result_cim_descriptors_o(cim_count),
    .result_nfu_descriptors_o(nfu_count),
    .result_barriers_o(barrier_count), .result_swaps_o(swap_count),
    .src_role_is_b_o(current_role), .busy_o(busy)
  );

  assign descriptor_req_ready = !descriptor_rsp_valid && cycle_q[0];
  assign command_ready = cycle_q[1:0] != 2'b01;
  assign fabric_quiescent = cycle_q[2:0] == 3'b000;
  assign result_ready = cycle_q[1:0] != 2'b10;

  task automatic check(input logic condition, input string message);
    begin
      if (!condition) begin
        failures = failures + 1;
        $display("FAIL: %s @%0t", message, $time);
      end
    end
  endtask

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_models
    if (!rst_ni) begin
      cycle_q <= '0;
      descriptor_rsp_valid <= 1'b0;
      descriptor_rsp_raw <= '0;
      descriptor_rsp_error <= 1'b0;
      retire_valid <= 1'b0;
      retire <= '0;
      retire_delay_q <= '0;
      pending_command_q <= '0;
      pending_retire_q <= 1'b0;
    end else begin
      cycle_q <= cycle_q + 1'b1;
      if (descriptor_rsp_valid && descriptor_rsp_ready)
        descriptor_rsp_valid <= 1'b0;
      if (descriptor_req_valid && descriptor_req_ready) begin
        descriptor_rsp_valid <= 1'b1;
        descriptor_rsp_raw <= descriptor_mem[descriptor_req_index];
        descriptor_rsp_error <= 1'b0;
      end

      if (retire_valid && retire_ready) retire_valid <= 1'b0;
      if (command_valid && command_ready) begin
        pending_command_q <= command;
        pending_retire_q <= 1'b1;
        retire_delay_q <= 3'd2;
      end else if (pending_retire_q && (retire_delay_q != 0)) begin
        retire_delay_q <= retire_delay_q - 1'b1;
      end else if (pending_retire_q && !retire_valid) begin
        retire_valid <= 1'b1;
        retire.job_id <= pending_command_q.job_id;
        retire.op_tag <= pending_command_q.op_tag +
                         (inject_bad_identity ? 1'b1 : 1'b0);
        retire.descriptor_index <= pending_command_q.descriptor_index;
        retire.error_class <= ABI2_RUNTIME_ERROR_NONE;
        retire.error_detail <= '0;
        retire.produced_count <=
            pending_command_q.descriptor.expected_output_count;
        pending_retire_q <= 1'b0;
      end
    end
  end

  always @(posedge clk_i) begin : p_command_checks
    if (rst_ni && command_valid && command_ready) begin
      check(int'(command.descriptor_index) == command_count,
            "descriptor issue order");
      if (!inject_bad_identity && (command_count < 3)) begin
        if (command_count == 0)
          check(command.descriptor.engine == ABI2_ENGINE_CIM &&
                !command.src_role_is_b, "descriptor0 CIM role A");
        else if (command_count == 1)
          check(command.descriptor.engine == ABI2_ENGINE_CIM &&
                command.src_role_is_b, "descriptor1 CIM role B");
        else
          check(command.descriptor.engine == ABI2_ENGINE_NFU &&
                !command.src_role_is_b, "descriptor2 NFU role A");
      end
      command_count = command_count + 1;
    end
  end

  task automatic start_and_wait(
    input abi2_job_id_t job,
    input logic [ABI2_DESC_INDEX_WIDTH-1:0] count
  );
    integer guard;
    begin
      @(negedge clk_i);
      start_job = job;
      start_count = count;
      start_role = 1'b0;
      start_valid = 1'b1;
      do @(posedge clk_i); while (!start_ready);
      @(negedge clk_i);
      start_valid = 1'b0;
      guard = 0;
      while (!result_valid && guard < 1000) begin
        @(posedge clk_i);
        guard = guard + 1;
      end
      check(guard < 1000, "sequencer completion watchdog");
    end
  endtask

  initial begin : p_test
    failures = 0;
    command_count = 0;
    inject_bad_identity = 1'b0;
    start_valid = 1'b0;
    start_job = '0;
    start_count = '0;
    start_role = 1'b0;
    descriptor_mem[0] = 128'h00006000100000006552840102944b41;
    descriptor_mem[1] = 128'h0002e190100000006551421000004b42;
    // Real descriptor 2 with LAST bit added for this three-op unit program.
    descriptor_mem[2] = 128'h000462101000000065514208004421a3;
    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    start_and_wait(16'h3001, 7'd3);
    check(result_success, "three-op job success");
    check(int'(retired_count) == 3, "three descriptors retired");
    check(int'(cim_count) == 2 && int'(nfu_count) == 1,
          "2 CIM / 1 NFU counts");
    check(int'(barrier_count) == 3 && int'(swap_count) == 2,
          "barrier/swap counts");
    check(!current_role, "two swaps restore role A");
    check(command_count == 3, "three commands issued");
    while (result_valid) @(posedge clk_i);
    repeat (2) @(posedge clk_i);

    // A matching descriptor is re-used as a one-op program; corrupting the
    // retire tag must fail closed before any next descriptor can issue.
    descriptor_mem[0] = 128'h00006000100000006552840102944bc1;
    command_count = 0;
    inject_bad_identity = 1'b1;
    start_and_wait(16'h3002, 7'd1);
    check(!result_success, "bad retire identity fails job");
    check(result_error.error_class == ABI2_RUNTIME_ERROR_PROTOCOL &&
          result_error.detail == 8'h33,
          "bad retire identity diagnostic");
    check(command_count == 1, "identity error stops issue");

    if (failures == 0) begin
      $display("abi2_job_sequencer_tb PASS");
      $finish;
    end
    $fatal(1, "abi2_job_sequencer_tb FAIL: %0d", failures);
  end

  initial begin
    #200000;
    $fatal(1, "abi2_job_sequencer_tb timeout");
  end
endmodule
