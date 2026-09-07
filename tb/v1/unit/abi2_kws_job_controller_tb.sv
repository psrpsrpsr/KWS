`timescale 1ns/1ps

module abi2_kws_job_controller_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  logic flush_i;
  logic soft_abort_i;

  logic start_valid_i;
  logic start_ready_o;
  abi2_job_id_t start_job_id_i;
  logic start_active_program_valid_i;
  logic start_descriptor_bank_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] start_descriptor_count_i;
  logic [31:0] start_program_generation_i;
  logic [31:0] start_program_id_i;
  logic [31:0] start_model_id_i;
  logic [7:0] start_numeric_profile_i;
  logic start_model_image_valid_i;
  logic [11:0] start_parameter_used_records_i;
  logic [12:0] start_lut_used_bytes_i;

  logic busy_o;
  logic [3:0] phase_o;
  logic descriptor_commit_allow_o;
  logic active_switch_allow_o;
  logic model_load_locked_o;
  logic child_flush_o;

  abi2_job_id_t job_id_o;
  logic job_descriptor_bank_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] job_descriptor_count_o;
  logic [31:0] job_program_generation_o;
  logic [31:0] job_program_id_o;
  logic [31:0] job_model_id_o;
  logic [7:0] job_numeric_profile_o;
  logic [11:0] job_parameter_used_records_o;
  logic [12:0] job_lut_used_bytes_o;

  logic preflight_start_valid_o;
  logic preflight_start_ready_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] preflight_descriptor_count_o;
  logic [11:0] preflight_parameter_used_records_o;
  logic [12:0] preflight_lut_used_bytes_o;
  logic preflight_result_valid_i;
  logic preflight_result_ready_o;
  logic preflight_result_approved_i;
  abi2_runtime_error_t preflight_result_error_i;

  logic input_start_valid_o;
  logic input_start_ready_i;
  abi2_job_id_t input_job_id_o;
  abi2_desc_index_t input_op_tag_o;
  abi2_desc_index_t input_descriptor_index_o;
  logic input_src_role_is_b_o;
  abi2_buffer_e input_target_sel_o;
  abi2_spad_addr_t input_base_o;
  abi2_width_t input_width_o;
  abi2_height_t input_height_o;
  abi2_channel_t input_channels_o;
  logic input_done_valid_i;
  logic input_done_ready_o;
  abi2_engine_completion_t input_done_i;

  logic sequencer_start_valid_o;
  logic sequencer_start_ready_i;
  abi2_job_id_t sequencer_job_id_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_descriptor_count_o;
  logic sequencer_initial_src_role_is_b_o;
  logic sequencer_result_valid_i;
  logic sequencer_result_ready_o;
  logic sequencer_result_success_i;
  abi2_runtime_error_t sequencer_result_error_i;
  logic sequencer_final_src_role_is_b_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_retired_descriptors_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_cim_descriptors_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_nfu_descriptors_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_barriers_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] sequencer_swaps_i;

  logic output_start_valid_o;
  logic output_start_ready_i;
  abi2_job_id_t output_job_id_o;
  abi2_desc_index_t output_op_tag_o;
  abi2_desc_index_t output_descriptor_index_o;
  logic output_src_role_is_b_o;
  abi2_buffer_e output_source_sel_o;
  abi2_spad_addr_t output_base_o;
  logic output_done_valid_i;
  logic output_done_ready_o;
  abi2_engine_completion_t output_done_i;

  logic completion_valid_o;
  logic completion_ready_i;
  logic completion_success_o;
  abi2_job_id_t completion_job_id_o;
  abi2_runtime_error_t completion_error_o;
  logic completion_final_src_role_is_b_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] completion_retired_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] completion_cim_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] completion_nfu_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] completion_barriers_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] completion_swaps_o;
  logic irq_o;

  int failures;
  int preflight_launches;
  int input_launches;
  int sequencer_launches;
  int output_launches;
  int child_flush_cycles;

  localparam logic [3:0] PHASE_IDLE = 4'd0;
  localparam logic [3:0] PHASE_ABORT_DRAIN = 4'd10;

  always #5 clk_i = ~clk_i;

  abi2_kws_job_controller dut (.*);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      if (preflight_start_valid_o && preflight_start_ready_i)
        preflight_launches <= preflight_launches + 1;
      if (input_start_valid_o && input_start_ready_i)
        input_launches <= input_launches + 1;
      if (sequencer_start_valid_o && sequencer_start_ready_i)
        sequencer_launches <= sequencer_launches + 1;
      if (output_start_valid_o && output_start_ready_i)
        output_launches <= output_launches + 1;
      if (child_flush_o)
        child_flush_cycles <= child_flush_cycles + 1;
    end
  end

  task automatic check(input logic condition, input string message);
    begin
      if (!condition) begin
        failures = failures + 1;
        $error("CHECK FAILED: %s", message);
      end
    end
  endtask

  task automatic set_default_start(input logic [15:0] job);
    begin
      start_job_id_i = abi2_job_id_t'(job);
      start_active_program_valid_i = 1'b1;
      start_descriptor_bank_i = 1'b1;
      start_descriptor_count_i = abi2_desc_index_t'(69);
      start_program_generation_i = 32'h1020_3040;
      start_program_id_i = 32'h0002_0069;
      start_model_id_i = 32'hbc01_0001;
      start_numeric_profile_i = NUMERIC_PROFILE_W8A8_SYM_RNE;
      start_model_image_valid_i = 1'b1;
      start_parameter_used_records_i = 12'd1700;
      start_lut_used_bytes_i = 13'd3072;
    end
  endtask

  task automatic wait_preflight_start;
    int guard;
    begin
      guard = 0;
      while (!preflight_start_valid_o && (guard < 100)) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      check(preflight_start_valid_o, "preflight command timeout");
    end
  endtask

  task automatic wait_input_start;
    int guard;
    begin
      guard = 0;
      while (!input_start_valid_o && (guard < 100)) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      check(input_start_valid_o, "input command timeout");
    end
  endtask

  task automatic wait_sequencer_start;
    int guard;
    begin
      guard = 0;
      while (!sequencer_start_valid_o && (guard < 100)) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      check(sequencer_start_valid_o, "sequencer command timeout");
    end
  endtask

  task automatic wait_output_start;
    int guard;
    begin
      guard = 0;
      while (!output_start_valid_o && (guard < 100)) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      check(output_start_valid_o, "output command timeout");
    end
  endtask

  task automatic launch_job(input logic [15:0] job);
    begin
      set_default_start(job);
      preflight_start_ready_i = 1'b1;
      input_start_ready_i = 1'b1;
      sequencer_start_ready_i = 1'b1;
      output_start_ready_i = 1'b1;
      @(negedge clk_i);
      check(start_ready_o, "legal START not ready");
      check(descriptor_commit_allow_o && active_switch_allow_o &&
            !model_load_locked_o, "idle configuration permission mismatch");
      start_valid_i = 1'b1;
      #1;
      check(!descriptor_commit_allow_o && !active_switch_allow_o &&
            model_load_locked_o,
            "accepted START cycle did not atomically lock configuration");
      @(posedge clk_i);
      #1;
      start_valid_i = 1'b0;
      preflight_start_ready_i = 1'b0;
      check(busy_o && model_load_locked_o &&
            !descriptor_commit_allow_o,
            "running job did not lock descriptor/model publication");
      check((job_id_o == job) && job_descriptor_bank_o &&
            (job_descriptor_count_o == 69) &&
            (job_program_generation_o == 32'h1020_3040) &&
            (job_program_id_o == 32'h0002_0069) &&
            (job_model_id_o == 32'hbc01_0001) &&
            (job_numeric_profile_o == NUMERIC_PROFILE_W8A8_SYM_RNE) &&
            (job_parameter_used_records_o == 1700) &&
            (job_lut_used_bytes_o == 3072),
            "START metadata snapshot mismatch");
    end
  endtask

  task automatic accept_preflight(input int stall_cycles);
    logic [ABI2_DESC_INDEX_WIDTH-1:0] held_count;
    logic [11:0] held_parameter;
    logic [12:0] held_lut;
    begin
      wait_preflight_start();
      held_count = preflight_descriptor_count_o;
      held_parameter = preflight_parameter_used_records_o;
      held_lut = preflight_lut_used_bytes_o;
      repeat (stall_cycles) begin
        @(posedge clk_i);
        #1;
        check(preflight_start_valid_o &&
              (preflight_descriptor_count_o == held_count) &&
              (preflight_parameter_used_records_o == held_parameter) &&
              (preflight_lut_used_bytes_o == held_lut),
              "preflight command changed under backpressure");
      end
      @(negedge clk_i);
      preflight_start_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      preflight_start_ready_i = 1'b0;
    end
  endtask

  task automatic send_preflight_result(
    input logic approved,
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail,
    input abi2_desc_index_t descriptor
  );
    begin
      @(negedge clk_i);
      check(preflight_result_ready_o, "preflight result not ready");
      preflight_result_approved_i = approved;
      preflight_result_error_i.error_class = error_class;
      preflight_result_error_i.detail = detail;
      preflight_result_error_i.descriptor_index = descriptor;
      preflight_result_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      preflight_result_valid_i = 1'b0;
      preflight_result_approved_i = 1'b0;
      preflight_result_error_i = '0;
      preflight_start_ready_i = 1'b1;
      if (approved && (error_class == ABI2_RUNTIME_ERROR_NONE))
        input_start_ready_i = 1'b0;
    end
  endtask

  task automatic accept_input(input int stall_cycles);
    begin
      wait_input_start();
      repeat (stall_cycles) begin
        @(posedge clk_i);
        #1;
        check(input_start_valid_o, "input command dropped under backpressure");
        check((input_job_id_o == job_id_o) &&
              (input_op_tag_o == 0) &&
              (input_descriptor_index_o == 0) &&
              !input_src_role_is_b_o &&
              (input_target_sel_o == ABI2_BUFFER_ACT_SRC) &&
              (input_base_o == 0) && (input_width_o == 101) &&
              (input_height_o == 40) && (input_channels_o == 1),
              "fixed input-loader command mismatch");
      end
      @(negedge clk_i);
      input_start_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      input_start_ready_i = 1'b0;
    end
  endtask

  task automatic send_input_result(
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail,
    input int produced_count,
    input logic corrupt_identity
  );
    begin
      @(negedge clk_i);
      check(input_done_ready_o, "input completion not ready");
      input_done_i = '0;
      input_done_i.job_id = corrupt_identity ?
          (job_id_o + 1'b1) : job_id_o;
      input_done_i.op_tag = '0;
      input_done_i.descriptor_index = '0;
      input_done_i.error_class = error_class;
      input_done_i.error_detail = detail;
      input_done_i.produced_count = abi2_output_count_t'(produced_count);
      input_done_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      input_done_valid_i = 1'b0;
      input_done_i = '0;
      input_start_ready_i = 1'b1;
      if (!corrupt_identity &&
          (error_class == ABI2_RUNTIME_ERROR_NONE) &&
          (produced_count == INPUT_ELEMENTS))
        sequencer_start_ready_i = 1'b0;
    end
  endtask

  task automatic accept_sequencer(input int stall_cycles);
    begin
      wait_sequencer_start();
      repeat (stall_cycles) begin
        @(posedge clk_i);
        #1;
        check(sequencer_start_valid_o &&
              (sequencer_job_id_o == job_id_o) &&
              (sequencer_descriptor_count_o == 69) &&
              !sequencer_initial_src_role_is_b_o,
              "sequencer command changed under backpressure");
      end
      @(negedge clk_i);
      sequencer_start_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      sequencer_start_ready_i = 1'b0;
    end
  endtask

  task automatic send_sequencer_result(
    input logic success,
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail,
    input logic final_role,
    input int retired,
    input int cim_count,
    input int nfu_count
  );
    begin
      @(negedge clk_i);
      check(sequencer_result_ready_o, "sequencer result not ready");
      sequencer_result_success_i = success;
      sequencer_result_error_i = '0;
      sequencer_result_error_i.error_class = error_class;
      sequencer_result_error_i.detail = detail;
      sequencer_result_error_i.descriptor_index = abi2_desc_index_t'(17);
      sequencer_final_src_role_is_b_i = final_role;
      sequencer_retired_descriptors_i = abi2_desc_index_t'(retired);
      sequencer_cim_descriptors_i = abi2_desc_index_t'(cim_count);
      sequencer_nfu_descriptors_i = abi2_desc_index_t'(nfu_count);
      sequencer_barriers_i = abi2_desc_index_t'(44);
      sequencer_swaps_i = abi2_desc_index_t'(20);
      sequencer_result_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      sequencer_result_valid_i = 1'b0;
      sequencer_result_success_i = 1'b0;
      sequencer_result_error_i = '0;
      sequencer_start_ready_i = 1'b1;
      if (success && (error_class == ABI2_RUNTIME_ERROR_NONE) &&
          (retired == 69) && (cim_count == 19) && (nfu_count == 50))
        output_start_ready_i = 1'b0;
    end
  endtask

  task automatic accept_output(input int stall_cycles, input logic expected_role);
    begin
      wait_output_start();
      repeat (stall_cycles) begin
        @(posedge clk_i);
        #1;
        check(output_start_valid_o, "output command dropped under backpressure");
        check((output_job_id_o == job_id_o) &&
              (output_op_tag_o == 68) &&
              (output_descriptor_index_o == 68) &&
              (output_src_role_is_b_o == expected_role) &&
              (output_source_sel_o == ABI2_BUFFER_ACT_SRC) &&
              (output_base_o == 0),
              "fixed output-writer command mismatch");
      end
      @(negedge clk_i);
      output_start_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      output_start_ready_i = 1'b0;
    end
  endtask

  task automatic send_output_result(
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail,
    input int produced_count,
    input logic corrupt_identity
  );
    begin
      @(negedge clk_i);
      check(output_done_ready_o, "output completion not ready");
      output_done_i = '0;
      output_done_i.job_id = corrupt_identity ?
          (job_id_o + 1'b1) : job_id_o;
      output_done_i.op_tag = abi2_desc_index_t'(68);
      output_done_i.descriptor_index = abi2_desc_index_t'(68);
      output_done_i.error_class = error_class;
      output_done_i.error_detail = detail;
      output_done_i.produced_count = abi2_output_count_t'(produced_count);
      output_done_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      output_done_valid_i = 1'b0;
      output_done_i = '0;
      output_start_ready_i = 1'b1;
    end
  endtask

  task automatic expect_completion(
    input logic success,
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail,
    input logic [15:0] job
  );
    int guard;
    begin
      guard = 0;
      while (!completion_valid_o && (guard < 100)) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      check(completion_valid_o, "architectural completion timeout");
      check(completion_success_o == success, "completion success mismatch");
      check(completion_job_id_o == job, "completion job ID mismatch");
      check(completion_error_o.error_class == error_class,
            "completion error class mismatch");
      if (error_class != ABI2_RUNTIME_ERROR_NONE)
        check(completion_error_o.detail == detail,
              "completion error detail mismatch");
      check(irq_o && busy_o && model_load_locked_o &&
            !descriptor_commit_allow_o,
            "held completion did not keep sticky IRQ/configuration lock");
    end
  endtask

  task automatic ack_completion;
    begin
      @(negedge clk_i);
      completion_ready_i = 1'b1;
      @(posedge clk_i);
      #1;
      completion_ready_i = 1'b0;
      check(!completion_valid_o && !irq_o,
            "completion ACK did not clear completion/IRQ");
      check(!busy_o && (phase_o == PHASE_IDLE) &&
            descriptor_commit_allow_o && active_switch_allow_o &&
            !model_load_locked_o,
            "completion ACK did not restore fully idle configuration state");
    end
  endtask

  task automatic pass_to_input(input logic [15:0] job);
    begin
      launch_job(job);
      accept_preflight(0);
      send_preflight_result(1'b1, ABI2_RUNTIME_ERROR_NONE, '0, '0);
    end
  endtask

  task automatic pass_to_sequencer(input logic [15:0] job);
    begin
      pass_to_input(job);
      accept_input(0);
      send_input_result(ABI2_RUNTIME_ERROR_NONE, '0, INPUT_ELEMENTS, 1'b0);
    end
  endtask

  task automatic pass_to_output(input logic [15:0] job, input logic role);
    begin
      pass_to_sequencer(job);
      accept_sequencer(0);
      send_sequencer_result(1'b1, ABI2_RUNTIME_ERROR_NONE, '0,
                            role, 69, 19, 50);
    end
  endtask

  initial begin
    failures = 0;
    preflight_launches = 0;
    input_launches = 0;
    sequencer_launches = 0;
    output_launches = 0;
    child_flush_cycles = 0;

    flush_i = 1'b0;
    soft_abort_i = 1'b0;
    start_valid_i = 1'b0;
    set_default_start(16'h1000);
    preflight_start_ready_i = 1'b1;
    preflight_result_valid_i = 1'b0;
    preflight_result_approved_i = 1'b0;
    preflight_result_error_i = '0;
    input_start_ready_i = 1'b1;
    input_done_valid_i = 1'b0;
    input_done_i = '0;
    sequencer_start_ready_i = 1'b1;
    sequencer_result_valid_i = 1'b0;
    sequencer_result_success_i = 1'b0;
    sequencer_result_error_i = '0;
    sequencer_final_src_role_is_b_i = 1'b0;
    sequencer_retired_descriptors_i = '0;
    sequencer_cim_descriptors_i = '0;
    sequencer_nfu_descriptors_i = '0;
    sequencer_barriers_i = '0;
    sequencer_swaps_i = '0;
    output_start_ready_i = 1'b1;
    output_done_valid_i = 1'b0;
    output_done_i = '0;
    completion_ready_i = 1'b0;

    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    @(negedge clk_i);
    check(start_ready_o && !busy_o && descriptor_commit_allow_o,
          "reset release did not expose idle controller");

    // Successful full ordering with command and completion backpressure.
    launch_job(16'h6101);
    // A second START while busy is rejected and cannot disturb the snapshot.
    @(negedge clk_i);
    start_job_id_i = 16'hdead;
    start_program_id_i = 32'hdead_beef;
    start_valid_i = 1'b1;
    repeat (2) begin
      @(posedge clk_i);
      #1;
      check(!start_ready_o && (job_id_o == 16'h6101) &&
            (job_program_id_o == 32'h0002_0069),
            "busy START was not rejected side-effect-free");
    end
    start_valid_i = 1'b0;
    set_default_start(16'h6101);
    accept_preflight(3);
    check((preflight_descriptor_count_o == 69) &&
          (preflight_parameter_used_records_o == 1700) &&
          (preflight_lut_used_bytes_o == 3072),
          "preflight did not receive frozen production metadata");
    send_preflight_result(1'b1, ABI2_RUNTIME_ERROR_NONE, '0, '0);
    accept_input(2);
    send_input_result(ABI2_RUNTIME_ERROR_NONE, '0, INPUT_ELEMENTS, 1'b0);
    accept_sequencer(2);
    send_sequencer_result(1'b1, ABI2_RUNTIME_ERROR_NONE, '0,
                          1'b1, 69, 19, 50);
    accept_output(2, 1'b1);
    send_output_result(ABI2_RUNTIME_ERROR_NONE, '0, OUTPUT_ELEMENTS, 1'b0);
    expect_completion(1'b1, ABI2_RUNTIME_ERROR_NONE, '0, 16'h6101);
    check(completion_final_src_role_is_b_o &&
          (completion_retired_descriptors_o == 69) &&
          (completion_cim_descriptors_o == 19) &&
          (completion_nfu_descriptors_o == 50) &&
          (completion_barriers_o == 44) &&
          (completion_swaps_o == 20),
          "successful completion audit counters mismatch");
    begin
      abi2_runtime_error_t held_error;
      held_error = completion_error_o;
      repeat (3) begin
        @(posedge clk_i);
        #1;
        check(completion_valid_o && irq_o && completion_success_o &&
              (completion_error_o === held_error) &&
              (completion_job_id_o == 16'h6101),
              "completion payload/IRQ changed under ACK backpressure");
      end
    end
    ack_completion();
    check((preflight_launches == 1) && (input_launches == 1) &&
          (sequencer_launches == 1) && (output_launches == 1),
          "successful stage launch order/count mismatch");

    // Preflight failure stops before input side effects.
    begin
      int input_before;
      input_before = input_launches;
      launch_job(16'h6201);
      accept_preflight(0);
      send_preflight_result(1'b0, ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR,
                            8'ha1, abi2_desc_index_t'(9));
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR,
                        8'ha1, 16'h6201);
      check(input_launches == input_before,
            "preflight error leaked input-loader START");
      ack_completion();
    end

    // Input-loader failure stops before execution.
    begin
      int sequencer_before;
      sequencer_before = sequencer_launches;
      pass_to_input(16'h6202);
      accept_input(0);
      send_input_result(ABI2_RUNTIME_ERROR_PROTOCOL, 8'ha2, 80, 1'b0);
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_PROTOCOL,
                        8'ha2, 16'h6202);
      check(sequencer_launches == sequencer_before,
            "input error leaked sequencer START");
      ack_completion();
    end

    // Execute/sequencer failure stops before output DMA.
    begin
      int output_before;
      output_before = output_launches;
      pass_to_sequencer(16'h6203);
      accept_sequencer(0);
      send_sequencer_result(1'b0, ABI2_RUNTIME_ERROR_NFU, 8'ha3,
                            1'b0, 18, 3, 15);
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_NFU,
                        8'ha3, 16'h6203);
      check(output_launches == output_before,
            "sequencer error leaked output-writer START");
      ack_completion();
    end

    // Output-writer failure is the final architectural error.
    pass_to_output(16'h6204, 1'b0);
    accept_output(0, 1'b0);
    send_output_result(ABI2_RUNTIME_ERROR_SPAD_BOUNDS, 8'ha4, 0, 1'b0);
    expect_completion(1'b0, ABI2_RUNTIME_ERROR_SPAD_BOUNDS,
                      8'ha4, 16'h6204);
    ack_completion();

    // OUTPUT soft abort is deliberately deferred: the writer may already
    // have emitted its first beat, so no child flush may truncate the frame.
    begin
      int flush_before;
      flush_before = child_flush_cycles;
      pass_to_output(16'h6205, 1'b0);
      accept_output(0, 1'b0);
      @(negedge clk_i);
      soft_abort_i = 1'b1;
      @(posedge clk_i);
      #1;
      check((child_flush_cycles == flush_before) && !child_flush_o &&
            !completion_valid_o && output_done_ready_o,
            "OUTPUT soft abort truncated the framed writer transaction");
      repeat (2) begin
        @(posedge clk_i);
        #1;
        check(!completion_valid_o && output_done_ready_o,
              "deferred OUTPUT abort completed before writer retirement");
      end
      send_output_result(ABI2_RUNTIME_ERROR_NONE, '0,
                         OUTPUT_ELEMENTS, 1'b0);
      soft_abort_i = 1'b0;
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_ABORTED,
                        8'h59, 16'h6205);
      ack_completion();
    end

    // Corrupt production metadata is rejected before preflight.
    begin
      int preflight_before;
      preflight_before = preflight_launches;
      set_default_start(16'h6301);
      start_parameter_used_records_i = 12'd1699;
      @(negedge clk_i);
      start_valid_i = 1'b1;
      @(posedge clk_i);
      #1;
      start_valid_i = 1'b0;
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_BAD_JOB,
                        8'h44, 16'h6301);
      check(preflight_launches == preflight_before,
            "bad metadata leaked preflight START");
      ack_completion();
    end

    // Soft abort flushes the active child, waits through its drain, then
    // reports ABORTED and keeps configuration locked until ACK.
    begin
      int flush_before;
      flush_before = child_flush_cycles;
      pass_to_input(16'h6401);
      accept_input(0);
      @(negedge clk_i);
      soft_abort_i = 1'b1;
      @(posedge clk_i);
      #1;
      soft_abort_i = 1'b0;
      @(posedge clk_i);
      #1;
      check(child_flush_cycles == (flush_before + 1),
            "soft abort did not emit exactly one child flush pulse");
      check(!completion_valid_o && model_load_locked_o,
            "soft abort reported/unlocked before child drain");
      repeat (3) begin
        @(posedge clk_i);
        #1;
        check((phase_o == PHASE_ABORT_DRAIN) && !completion_valid_o &&
              busy_o && model_load_locked_o,
              "soft-abort drain contract violated under child stall");
      end
      @(negedge clk_i);
      input_start_ready_i = 1'b1;
      expect_completion(1'b0, ABI2_RUNTIME_ERROR_ABORTED,
                        8'h58, 16'h6401);
      ack_completion();
    end

    // Hard flush is non-reporting.  A stale child that still advertises busy
    // keeps START/configuration publication locked until it becomes idle.
    pass_to_sequencer(16'h6402);
    accept_sequencer(0);
    @(negedge clk_i);
    flush_i = 1'b1;
    #1;
    check(child_flush_o, "hard flush not forwarded to child stages");
    @(posedge clk_i);
    #1;
    flush_i = 1'b0;
    check(!completion_valid_o && !irq_o && busy_o && model_load_locked_o &&
          !start_ready_o,
          "hard flush did not suppress completion or retain drain lock");
    repeat (2) @(posedge clk_i);
    @(negedge clk_i);
    sequencer_start_ready_i = 1'b1;
    #1;
    check(!busy_o && start_ready_o && descriptor_commit_allow_o &&
          !model_load_locked_o,
          "hard-flush drain did not return to clean idle");

    if (failures == 0) begin
      $display("abi2_kws_job_controller_tb PASS");
      $finish;
    end
    $fatal(1, "abi2_kws_job_controller_tb FAIL: %0d", failures);
  end

  initial begin
    #100000;
    $fatal(1, "abi2_kws_job_controller_tb timeout");
  end
endmodule
