`timescale 1ns/1ps

module abi2_program_preflight_tb;

  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [127:0] DESC0_LAST_CIM =
      128'h00006000100000006552840102944bc1;
  localparam logic [127:0] DESC0_LAST_NFU =
      128'h00006000100000006552840102944ba1;

  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic hard_flush_i;
  logic start_valid_i;
  logic start_ready_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] start_descriptor_count_i;
  logic [11:0] start_parameter_used_records_i;
  logic [12:0] start_lut_used_bytes_i;
  logic result_valid_o;
  logic result_ready_i;
  logic result_approved_o;
  logic [7:0] result_error_class_o;
  logic [7:0] result_error_detail_o;
  logic [7:0] result_record_error_detail_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_first_descriptor_o;
  logic [10:0] result_first_record_o;
  logic [7:0] result_first_body_ordinal_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_validated_descriptors_o;
  logic [15:0] result_parameter_records_read_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_cim_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_nfu_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_barrier_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_swap_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_last_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_last_descriptor_index_o;
  logic busy_o;

  logic descriptor_req_valid_o;
  logic descriptor_req_ready_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_req_index_o;
  logic descriptor_rsp_valid_i;
  logic descriptor_rsp_ready_o;
  logic [127:0] descriptor_rsp_raw_i;
  logic descriptor_rsp_error_i;
  logic param_req_valid_o;
  logic param_req_ready_i;
  logic [10:0] param_req_index_o;
  logic param_rsp_valid_i;
  logic param_rsp_ready_o;
  abi2_parameter_record_raw_t param_rsp_record_i;
  logic param_rsp_error_i;

  logic [127:0] descriptor_mem [0:DESCRIPTOR_COUNT_MAX-1];
  abi2_parameter_record_raw_t parameter_mem [0:PARAMETER_RECORD_COUNT-1];

  logic descriptor_pending_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_pending_index_q;
  integer descriptor_delay_q;
  integer descriptor_delay_cfg;
  logic force_descriptor_stall;
  logic inject_descriptor_error;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_error_index;
  logic parameter_pending_q;
  logic [10:0] parameter_pending_index_q;
  integer parameter_delay_q;
  integer parameter_delay_cfg;
  logic force_parameter_stall;
  logic inject_parameter_error;
  logic [10:0] parameter_error_index;
  integer descriptor_request_count;
  integer parameter_request_count;
  integer checks;

  logic descriptor_hold_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_hold_index_q;
  logic parameter_hold_q;
  logic [10:0] parameter_hold_index_q;

  abi2_program_preflight u_dut (
    .clk_i                              (clk_i),
    .rst_ni                             (rst_ni),
    .flush_i                            (flush_i),
    .hard_flush_i                       (hard_flush_i),
    .start_valid_i                      (start_valid_i),
    .start_ready_o                      (start_ready_o),
    .start_descriptor_count_i           (start_descriptor_count_i),
    .start_parameter_used_records_i     (start_parameter_used_records_i),
    .start_lut_used_bytes_i             (start_lut_used_bytes_i),
    .result_valid_o                     (result_valid_o),
    .result_ready_i                     (result_ready_i),
    .result_approved_o                  (result_approved_o),
    .result_error_class_o               (result_error_class_o),
    .result_error_detail_o              (result_error_detail_o),
    .result_record_error_detail_o       (result_record_error_detail_o),
    .result_first_descriptor_o          (result_first_descriptor_o),
    .result_first_record_o              (result_first_record_o),
    .result_first_body_ordinal_o        (result_first_body_ordinal_o),
    .result_validated_descriptors_o     (result_validated_descriptors_o),
    .result_parameter_records_read_o    (result_parameter_records_read_o),
    .result_cim_descriptors_o           (result_cim_descriptors_o),
    .result_nfu_descriptors_o           (result_nfu_descriptors_o),
    .result_barrier_descriptors_o       (result_barrier_descriptors_o),
    .result_swap_descriptors_o          (result_swap_descriptors_o),
    .result_last_descriptors_o          (result_last_descriptors_o),
    .result_last_descriptor_index_o     (result_last_descriptor_index_o),
    .busy_o                             (busy_o),
    .descriptor_req_valid_o             (descriptor_req_valid_o),
    .descriptor_req_ready_i             (descriptor_req_ready_i),
    .descriptor_req_index_o             (descriptor_req_index_o),
    .descriptor_rsp_valid_i             (descriptor_rsp_valid_i),
    .descriptor_rsp_ready_o             (descriptor_rsp_ready_o),
    .descriptor_rsp_raw_i               (descriptor_rsp_raw_i),
    .descriptor_rsp_error_i             (descriptor_rsp_error_i),
    .param_req_valid_o                  (param_req_valid_o),
    .param_req_ready_i                  (param_req_ready_i),
    .param_req_index_o                  (param_req_index_o),
    .param_rsp_valid_i                  (param_rsp_valid_i),
    .param_rsp_ready_o                  (param_rsp_ready_o),
    .param_rsp_record_i                 (param_rsp_record_i),
    .param_rsp_error_i                  (param_rsp_error_i)
  );

  always #5 clk_i = ~clk_i;

  assign descriptor_req_ready_i = rst_ni && !force_descriptor_stall &&
      !descriptor_pending_q && !descriptor_rsp_valid_i;
  assign param_req_ready_i = rst_ni && !force_parameter_stall &&
      !parameter_pending_q && !param_rsp_valid_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      descriptor_pending_q       <= 1'b0;
      descriptor_pending_index_q <= '0;
      descriptor_delay_q         <= 0;
      descriptor_rsp_valid_i     <= 1'b0;
      descriptor_rsp_raw_i       <= '0;
      descriptor_rsp_error_i     <= 1'b0;
      descriptor_request_count   <= 0;
    end else if (hard_flush_i) begin
      // Common hard recovery cancels the memory response as well as its owner.
      descriptor_pending_q <= 1'b0;
      descriptor_rsp_valid_i <= 1'b0;
    end else begin
      if (descriptor_rsp_valid_i && descriptor_rsp_ready_o) begin
        descriptor_rsp_valid_i <= 1'b0;
        descriptor_rsp_error_i <= 1'b0;
      end
      if (descriptor_req_valid_o && descriptor_req_ready_i) begin
        if (descriptor_pending_q || descriptor_rsp_valid_i)
          $fatal(1, "more than one descriptor request outstanding");
        descriptor_pending_q       <= 1'b1;
        descriptor_pending_index_q <= descriptor_req_index_o;
        descriptor_delay_q         <= descriptor_delay_cfg;
        descriptor_request_count   <= descriptor_request_count + 1;
      end
      if (descriptor_pending_q) begin
        if (descriptor_delay_q > 0) begin
          descriptor_delay_q <= descriptor_delay_q - 1;
        end else if (!descriptor_rsp_valid_i) begin
          descriptor_rsp_valid_i <= 1'b1;
          descriptor_rsp_raw_i <= descriptor_mem[descriptor_pending_index_q];
          descriptor_rsp_error_i <= inject_descriptor_error &&
              (descriptor_pending_index_q == descriptor_error_index);
          descriptor_pending_q <= 1'b0;
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      parameter_pending_q       <= 1'b0;
      parameter_pending_index_q <= '0;
      parameter_delay_q         <= 0;
      param_rsp_valid_i         <= 1'b0;
      param_rsp_record_i        <= '0;
      param_rsp_error_i         <= 1'b0;
      parameter_request_count   <= 0;
    end else if (hard_flush_i) begin
      parameter_pending_q <= 1'b0;
      param_rsp_valid_i <= 1'b0;
    end else begin
      if (param_rsp_valid_i && param_rsp_ready_o) begin
        param_rsp_valid_i <= 1'b0;
        param_rsp_error_i <= 1'b0;
      end
      if (param_req_valid_o && param_req_ready_i) begin
        if (parameter_pending_q || param_rsp_valid_i)
          $fatal(1, "more than one parameter request outstanding");
        parameter_pending_q       <= 1'b1;
        parameter_pending_index_q <= param_req_index_o;
        parameter_delay_q         <= parameter_delay_cfg;
        parameter_request_count   <= parameter_request_count + 1;
      end
      if (parameter_pending_q) begin
        if (parameter_delay_q > 0) begin
          parameter_delay_q <= parameter_delay_q - 1;
        end else if (!param_rsp_valid_i) begin
          param_rsp_valid_i <= 1'b1;
          param_rsp_record_i <= parameter_mem[parameter_pending_index_q];
          param_rsp_error_i <= inject_parameter_error &&
              (parameter_pending_index_q == parameter_error_index);
          parameter_pending_q <= 1'b0;
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      descriptor_hold_q <= 1'b0;
      descriptor_hold_index_q <= '0;
      parameter_hold_q <= 1'b0;
      parameter_hold_index_q <= '0;
    end else begin
      if (descriptor_req_valid_o && !descriptor_req_ready_i) begin
        if (descriptor_hold_q &&
            descriptor_req_index_o != descriptor_hold_index_q)
          $fatal(1, "descriptor request changed under backpressure");
        descriptor_hold_q <= 1'b1;
        descriptor_hold_index_q <= descriptor_req_index_o;
      end else begin
        descriptor_hold_q <= 1'b0;
      end
      if (param_req_valid_o && !param_req_ready_i) begin
        if (parameter_hold_q && param_req_index_o != parameter_hold_index_q)
          $fatal(1, "parameter request changed under backpressure");
        parameter_hold_q <= 1'b1;
        parameter_hold_index_q <= param_req_index_o;
      end else begin
        parameter_hold_q <= 1'b0;
      end
    end
  end

  function automatic abi2_parameter_record_raw_t make_header (
    input logic [7:0] body_count,
    input logic [15:0] output_channels
  );
    abi2_parameter_record_raw_t value;
    begin
      value = '0;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_OP_HEADER;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_OP_HEADER_OP_PROFILE_LSB +:
            PARAM_OP_HEADER_OP_PROFILE_WIDTH] =
          PARAM_OP_HEADER_OP_PROFILE_REQUIRED_VALUE;
      value[PARAM_OP_HEADER_BODY_COUNT_LSB +:
            PARAM_OP_HEADER_BODY_COUNT_WIDTH] = body_count;
      value[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
            PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] = output_channels;
      return value;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t make_affine;
    abi2_parameter_record_raw_t value;
    begin
      value = '0;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_AFFINE_OC;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
            PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = 32'sd1;
      value[PARAM_AFFINE_OC_FLAGS_LSB +: PARAM_AFFINE_OC_FLAGS_WIDTH] =
          PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
      return value;
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (!condition)
        $fatal(1, "CHECK FAILED: %s", message);
      checks = checks + 1;
    end
  endtask

  task automatic wait_idle;
    integer timeout;
    begin
      timeout = 0;
      while (!start_ready_o) begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 200)
          $fatal(1, "timeout waiting for idle");
      end
    end
  endtask

  task automatic start_job(
    input logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_count,
    input logic [11:0] parameter_used,
    input logic [12:0] lut_used
  );
    begin
      wait_idle();
      @(negedge clk_i);
      start_descriptor_count_i = descriptor_count;
      start_parameter_used_records_i = parameter_used;
      start_lut_used_bytes_i = lut_used;
      start_valid_i = 1'b1;
      do @(posedge clk_i); while (!start_ready_o);
      @(negedge clk_i);
      start_valid_i = 1'b0;
    end
  endtask

  task automatic wait_result;
    integer timeout;
    begin
      timeout = 0;
      while (!result_valid_o) begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 2000)
          $fatal(1, "timeout waiting for preflight result");
      end
    end
  endtask

  task automatic accept_result;
    begin
      @(negedge clk_i);
      result_ready_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      result_ready_i = 1'b0;
      wait_idle();
    end
  endtask

  task automatic pulse_flush;
    begin
      @(negedge clk_i);
      flush_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      flush_i = 1'b0;
    end
  endtask

  task automatic restore_valid_program;
    integer i;
    begin
      descriptor_mem[0] = DESC0_LAST_CIM;
      parameter_mem[3] = make_header(8'd16, 16'd16);
      for (i = 4; i < 20; i = i + 1)
        parameter_mem[i] = make_affine();
    end
  endtask

  initial begin
    integer i;
    integer desc_before;
    integer param_before;
    logic approved_hold;
    logic [7:0] class_hold;
    logic [7:0] detail_hold;
    logic [15:0] reads_hold;

    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    hard_flush_i = 1'b0;
    start_valid_i = 1'b0;
    start_descriptor_count_i = '0;
    start_parameter_used_records_i = '0;
    start_lut_used_bytes_i = '0;
    result_ready_i = 1'b0;
    descriptor_delay_cfg = 1;
    parameter_delay_cfg = 1;
    force_descriptor_stall = 1'b0;
    force_parameter_stall = 1'b0;
    inject_descriptor_error = 1'b0;
    descriptor_error_index = '0;
    inject_parameter_error = 1'b0;
    parameter_error_index = '0;
    checks = 0;
    for (i = 0; i < DESCRIPTOR_COUNT_MAX; i = i + 1)
      descriptor_mem[i] = '0;
    for (i = 0; i < PARAMETER_RECORD_COUNT; i = i + 1)
      parameter_mem[i] = '0;
    restore_valid_program();

    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    // Complete success, request backpressure, frozen start metadata, and
    // result stability under response backpressure.
    force_descriptor_stall = 1'b1;
    fork
      begin
        repeat (3) @(posedge clk_i);
        force_descriptor_stall = 1'b0;
      end
    join_none
    desc_before = descriptor_request_count;
    param_before = parameter_request_count;
    start_job(7'd1, 12'd20, 13'd0);
    @(negedge clk_i);
    start_descriptor_count_i = 7'd0;
    start_parameter_used_records_i = 12'd0;
    start_lut_used_bytes_i = 13'd1;
    wait_result();
    check(result_approved_o, "valid one-descriptor program approved");
    check(result_error_class_o == ABI2_RUNTIME_ERROR_NONE,
          "approved result has no error");
    check(result_validated_descriptors_o == 1,
          "one descriptor fully validated");
    check(result_parameter_records_read_o == 17,
          "header plus sixteen affine records read");
    check(result_cim_descriptors_o == 1 && result_nfu_descriptors_o == 0,
          "dense descriptor counted as CIM");
    check(result_barrier_descriptors_o == 1 &&
          result_swap_descriptors_o == 1 &&
          result_last_descriptors_o == 1,
          "descriptor scheduling flags counted");
    check(descriptor_request_count - desc_before == 1,
          "one descriptor request issued");
    check(parameter_request_count - param_before == 17,
          "seventeen physical parameter requests issued");
    approved_hold = result_approved_o;
    class_hold = result_error_class_o;
    detail_hold = result_error_detail_o;
    reads_hold = result_parameter_records_read_o;
    repeat (4) begin
      @(posedge clk_i);
      check(result_valid_o && result_approved_o == approved_hold &&
            result_error_class_o == class_hold &&
            result_error_detail_o == detail_hold &&
            result_parameter_records_read_o == reads_hold,
            "result remains stable while backpressured");
    end
    accept_result();

    restore_valid_program();
    descriptor_mem[0][26] = 1'b1;
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(result_approved_o && result_parameter_records_read_o == 17,
          "causal head approved with unchanged affine program");
    accept_result();

    restore_valid_program();
    descriptor_mem[0][26] = 1'b1;
    descriptor_mem[0][25:24] = ABI2_KERNEL_CODE_K1;
    param_before = parameter_request_count;
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(!result_approved_o &&
          result_error_class_o == ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR &&
          result_error_detail_o == 8'h04 &&
          parameter_request_count == param_before,
          "illegal causal K1 rejected before parameter side effects");
    accept_result();
    $display("ABI2_CAUSAL_PREFLIGHT_PASS accepted=1 invalid_rejected=1");

    // Generic ABI compatibility routing is intentionally rejected here.
    restore_valid_program();
    descriptor_mem[0] = DESC0_LAST_NFU;
    param_before = parameter_request_count;
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(!result_approved_o &&
          result_error_class_o == ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR &&
          result_error_detail_o == 8'h0c,
          "dense-to-NFU descriptor rejected by strict policy");
    check(result_first_descriptor_o == 0,
          "policy failure identifies descriptor zero");
    check(parameter_request_count == param_before,
          "bad descriptor causes no parameter access");
    accept_result();

    // Parameter record failure preserves descriptor, record, body and scalar
    // decoder diagnostics.
    restore_valid_program();
    parameter_mem[4] = '0;
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(!result_approved_o &&
          result_error_class_o == ABI2_RUNTIME_ERROR_BAD_PARAMETER,
          "bad body record reported as parameter error");
    check(result_error_detail_o == 8'h05 &&
          result_first_descriptor_o == 0 &&
          result_first_record_o == 4 &&
          result_first_body_ordinal_o == 0,
          "parameter failure location is exact");
    check(result_record_error_detail_o != 0,
          "scalar parameter detail is preserved");
    accept_result();

    // Job metadata fails before either memory can observe a side effect.
    restore_valid_program();
    desc_before = descriptor_request_count;
    param_before = parameter_request_count;
    start_job(7'd0, 12'd20, 13'd0);
    wait_result();
    check(!result_approved_o &&
          result_error_class_o == ABI2_RUNTIME_ERROR_BAD_JOB &&
          result_error_detail_o == 8'h01,
          "zero descriptor count rejected");
    check(descriptor_request_count == desc_before &&
          parameter_request_count == param_before,
          "metadata rejection has no memory side effect");
    accept_result();

    // Descriptor memory failures are distinct from decode failures.
    inject_descriptor_error = 1'b1;
    descriptor_error_index = 0;
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(!result_approved_o &&
          result_error_class_o == ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR &&
          result_error_detail_o == 8'h80,
          "descriptor fetch error reported");
    accept_result();
    inject_descriptor_error = 1'b0;

    // Flush after an accepted descriptor request drains its stale response.
    descriptor_delay_cfg = 5;
    start_job(7'd1, 12'd20, 13'd0);
    while (!descriptor_pending_q) @(posedge clk_i);
    pulse_flush();
    wait_idle();
    check(!descriptor_rsp_valid_i && !descriptor_pending_q,
          "stale descriptor response drained after flush");
    descriptor_delay_cfg = 1;

    // Flush during the parameter walk delegates stale response draining to
    // abi2_param_program_reader; a following job must see only fresh data.
    restore_valid_program();
    parameter_delay_cfg = 5;
    start_job(7'd1, 12'd20, 13'd0);
    while (!parameter_pending_q) @(posedge clk_i);
    pulse_flush();
    wait_idle();
    check(!param_rsp_valid_i && !parameter_pending_q,
          "stale parameter response drained after flush");
    parameter_delay_cfg = 1;

    restore_valid_program();
    start_job(7'd1, 12'd20, 13'd0);
    wait_result();
    check(result_approved_o && result_parameter_records_read_o == 17,
          "fresh job succeeds after both abort-drain paths");
    accept_result();

    // Hard cancellation must not wait for responses that the common memory
    // reset has cancelled. Exercise descriptor/header/body, an existing soft
    // drain, and a held result. Every cancellation is followed by a fresh job.
    for (i = 0; i < 5; i = i + 1) begin
      restore_valid_program();
      descriptor_delay_cfg = (i == 0) ? 50 : 1;
      parameter_delay_cfg = (i == 1 || i == 2 || i == 3) ? 50 : 1;
      start_job(7'd1, 12'd20, 13'd0);
      if (i == 0) begin
        while (!descriptor_pending_q) @(negedge clk_i);
      end else if (i < 4) begin
        while (!(parameter_pending_q &&
                 (parameter_pending_index_q == ((i == 2) ? 4 : 3))))
          @(negedge clk_i);
        if (i == 3) pulse_flush();
      end else begin
        wait_result();
      end
      @(negedge clk_i);
      hard_flush_i = 1'b1;
      // Also cover simultaneous soft/hard requests: hard cancellation wins.
      flush_i = (i == 3);
      #1;
      check(!descriptor_req_valid_o && !descriptor_rsp_ready_o &&
            !param_req_valid_o && !param_rsp_ready_o && !result_valid_o &&
            !start_ready_o, "hard flush gates every preflight handshake");
      @(negedge clk_i);
      hard_flush_i = 1'b0;
      flush_i = 1'b0;
      #1;
      check(!busy_o && start_ready_o && !result_valid_o,
            "hard cancellation reaches idle without a stale response");
      repeat (3) begin
        @(negedge clk_i);
        check(!result_valid_o && !descriptor_req_valid_o && !param_req_valid_o,
              "cancelled preflight emits no ghost result or request");
      end
      descriptor_delay_cfg = 1;
      parameter_delay_cfg = 1;
      start_job(7'd1, 12'd20, 13'd0);
      wait_result();
      check(result_approved_o && result_parameter_records_read_o == 17,
            "fresh full preflight succeeds after hard cancellation");
      accept_result();
    end
    $display("ABI2_PREFLIGHT_HARD_CANCEL_PASS cases=5");
    $display("abi2_program_preflight_tb PASS (%0d checks)", checks);
    $finish;
  end

endmodule
