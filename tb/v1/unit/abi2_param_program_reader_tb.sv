`timescale 1ns/1ps

module abi2_param_program_reader_tb;

  import kws_npu_abi2_pkg::*;

  localparam logic [7:0] ERR_NONE            = 8'h00;
  localparam logic [7:0] ERR_COMMAND         = 8'h01;
  localparam logic [7:0] ERR_HEADER_ADDRESS  = 8'h02;
  localparam logic [7:0] ERR_USED_RANGE      = 8'h03;
  localparam logic [7:0] ERR_MEMORY          = 8'h04;
  localparam logic [7:0] ERR_RECORD          = 8'h05;
  localparam logic [7:0] ERR_HEADER_TYPE     = 8'h06;
  localparam logic [7:0] ERR_HEADER_CONTRACT = 8'h07;
  localparam logic [7:0] ERR_BODY_COUNT      = 8'h08;
  localparam logic [7:0] ERR_BODY_TYPE       = 8'h09;
  localparam logic [7:0] ERR_SCALE_CONTRACT  = 8'h0a;
  localparam logic [7:0] ERR_LUT_CONTRACT    = 8'h0b;

  localparam logic [2:0] PROFILE_NONE       = 3'd0;
  localparam logic [2:0] PROFILE_AFFINE     = 3'd1;
  localparam logic [2:0] PROFILE_AFFINE_LUT = 3'd2;
  localparam logic [2:0] PROFILE_SSN        = 3'd3;
  localparam logic [2:0] PROFILE_POOL       = 3'd4;
  localparam logic [2:0] PROFILE_RESADD2    = 3'd5;
  localparam logic [2:0] PROFILE_RESADD3    = 3'd6;

  logic clk_i;
  logic rst_ni;
  logic flush_i;

  logic           cmd_valid_i;
  logic           cmd_ready_o;
  logic           cmd_descriptor_valid_i;
  logic [6:0]     cmd_descriptor_index_i;
  abi2_opcode_e   cmd_opcode_i;
  logic           cmd_fuse_ssn_i;
  logic           cmd_fuse_silu_i;
  logic           cmd_has_shortcut_i;
  logic [5:0]     cmd_cout_i;
  logic [5:0]     cmd_hin_i;
  logic [6:0]     cmd_width_i;
  logic [10:0]    cmd_param_base_i;
  logic [11:0]    cmd_parameter_used_records_i;
  logic [12:0]    cmd_lut_used_bytes_i;

  logic           result_valid_o;
  logic           result_ready_i;
  logic           result_ok_o;
  logic [6:0]     result_descriptor_index_o;
  logic [2:0]     result_profile_o;
  logic [10:0]    result_param_base_o;
  logic [7:0]     result_body_count_o;
  logic [11:0]    result_end_exclusive_o;
  logic [7:0]     result_error_class_o;
  logic [10:0]    result_error_record_index_o;
  logic [7:0]     result_error_body_ordinal_o;
  logic [7:0]     result_record_error_detail_o;
  logic           busy_o;

  logic           param_req_valid_o;
  logic           param_req_ready_i;
  logic [10:0]    param_req_index_o;
  logic           param_rsp_valid_i;
  logic           param_rsp_ready_o;
  abi2_parameter_record_raw_t param_rsp_record_i;
  logic           param_rsp_error_i;

  abi2_parameter_record_raw_t records [0:PARAMETER_RECORD_COUNT-1];
  logic [10:0] request_log [0:4095];
  integer request_count;
  integer request_stall_count;
  integer command_request_start;
  integer checks;

  logic        memory_pending_q;
  logic [10:0] memory_pending_index_q;
  integer      memory_delay_q;
  integer      response_delay_cfg;
  logic        random_req_backpressure;
  logic        force_req_stall;
  logic [15:0] lfsr_q;
  logic        inject_memory_error;
  logic [10:0] memory_error_index;
  logic        request_hold_q;
  logic [10:0] request_hold_index_q;

  abi2_param_program_reader u_dut (
    .clk_i                           (clk_i),
    .rst_ni                         (rst_ni),
    .flush_i                        (flush_i),
    .hard_flush_i                   (1'b0),
    .cmd_valid_i                    (cmd_valid_i),
    .cmd_ready_o                    (cmd_ready_o),
    .cmd_descriptor_valid_i         (cmd_descriptor_valid_i),
    .cmd_descriptor_index_i         (cmd_descriptor_index_i),
    .cmd_opcode_i                   (cmd_opcode_i),
    .cmd_fuse_ssn_i                 (cmd_fuse_ssn_i),
    .cmd_fuse_silu_i                (cmd_fuse_silu_i),
    .cmd_has_shortcut_i             (cmd_has_shortcut_i),
    .cmd_cout_i                     (cmd_cout_i),
    .cmd_hin_i                      (cmd_hin_i),
    .cmd_width_i                    (cmd_width_i),
    .cmd_param_base_i               (cmd_param_base_i),
    .cmd_parameter_used_records_i   (cmd_parameter_used_records_i),
    .cmd_lut_used_bytes_i           (cmd_lut_used_bytes_i),
    .result_valid_o                 (result_valid_o),
    .result_ready_i                 (result_ready_i),
    .result_ok_o                    (result_ok_o),
    .result_descriptor_index_o      (result_descriptor_index_o),
    .result_profile_o               (result_profile_o),
    .result_param_base_o            (result_param_base_o),
    .result_body_count_o            (result_body_count_o),
    .result_end_exclusive_o         (result_end_exclusive_o),
    .result_error_class_o           (result_error_class_o),
    .result_error_record_index_o    (result_error_record_index_o),
    .result_error_body_ordinal_o    (result_error_body_ordinal_o),
    .result_record_error_detail_o   (result_record_error_detail_o),
    .busy_o                         (busy_o),
    .param_req_valid_o              (param_req_valid_o),
    .param_req_ready_i              (param_req_ready_i),
    .param_req_index_o              (param_req_index_o),
    .param_rsp_valid_i              (param_rsp_valid_i),
    .param_rsp_ready_o              (param_rsp_ready_o),
    .param_rsp_record_i             (param_rsp_record_i),
    .param_rsp_error_i              (param_rsp_error_i)
  );

  always #5 clk_i = ~clk_i;

  assign param_req_ready_i = rst_ni && !force_req_stall &&
      !memory_pending_q && !param_rsp_valid_i &&
      (!random_req_backpressure || lfsr_q[0]);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      memory_pending_q       <= 1'b0;
      memory_pending_index_q <= '0;
      memory_delay_q         <= 0;
      param_rsp_valid_i      <= 1'b0;
      param_rsp_record_i     <= '0;
      param_rsp_error_i      <= 1'b0;
      request_count          <= 0;
      request_stall_count    <= 0;
      lfsr_q                 <= 16'h1ace;
    end else begin
      lfsr_q <= {lfsr_q[14:0], lfsr_q[15] ^ lfsr_q[13] ^
                                  lfsr_q[12] ^ lfsr_q[10]};

      if (param_req_valid_o && !param_req_ready_i)
        request_stall_count <= request_stall_count + 1;

      if (param_rsp_valid_i && param_rsp_ready_o) begin
        param_rsp_valid_i <= 1'b0;
        param_rsp_error_i <= 1'b0;
      end

      if (param_req_valid_o && param_req_ready_i) begin
        if (memory_pending_q || param_rsp_valid_i)
          $fatal(1, "memory model observed more than one outstanding request");
        memory_pending_q       <= 1'b1;
        memory_pending_index_q <= param_req_index_o;
        memory_delay_q         <= (response_delay_cfg >= 0) ?
                                  response_delay_cfg : {1'b0, lfsr_q[2:1]};
        request_log[request_count] <= param_req_index_o;
        request_count <= request_count + 1;
      end

      if (memory_pending_q) begin
        if (memory_delay_q > 0) begin
          memory_delay_q <= memory_delay_q - 1;
        end else if (!param_rsp_valid_i) begin
          param_rsp_valid_i  <= 1'b1;
          param_rsp_record_i <= records[memory_pending_index_q];
          param_rsp_error_i  <= inject_memory_error &&
                                (memory_pending_index_q == memory_error_index);
          memory_pending_q   <= 1'b0;
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      request_hold_q       <= 1'b0;
      request_hold_index_q <= '0;
    end else if (param_req_valid_o && !param_req_ready_i) begin
      if (request_hold_q && (param_req_index_o != request_hold_index_q))
        $fatal(1, "parameter request index changed while backpressured");
      request_hold_q       <= 1'b1;
      request_hold_index_q <= param_req_index_o;
    end else if (param_req_valid_o && param_req_ready_i) begin
      if (request_hold_q && (param_req_index_o != request_hold_index_q))
        $fatal(1, "parameter request index changed before acceptance");
      request_hold_q <= 1'b0;
    end else begin
      request_hold_q <= 1'b0;
    end
  end

  function automatic abi2_parameter_record_raw_t make_header (
    input logic [7:0] body_count,
    input logic [3:0] lut_id,
    input logic [1:0] branch_count_m1,
    input logic [15:0] output_channels,
    input logic [15:0] group_count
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
      value[PARAM_OP_HEADER_LUT_ID_LSB +:
            PARAM_OP_HEADER_LUT_ID_WIDTH] = lut_id;
      value[PARAM_OP_HEADER_BRANCH_COUNT_M1_LSB +:
            PARAM_OP_HEADER_BRANCH_COUNT_M1_WIDTH] = branch_count_m1;
      value[PARAM_OP_HEADER_OUTPUT_CHANNELS_LSB +:
            PARAM_OP_HEADER_OUTPUT_CHANNELS_WIDTH] = output_channels;
      value[PARAM_OP_HEADER_GROUP_COUNT_LSB +:
            PARAM_OP_HEADER_GROUP_COUNT_WIDTH] = group_count;
      return value;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t make_affine (
    input logic signed [31:0] bias,
    input logic signed [31:0] multiplier,
    input logic [5:0] shift
  );
    abi2_parameter_record_raw_t value;
    begin
      value = '0;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_AFFINE_OC;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_AFFINE_OC_BIAS_LSB +: PARAM_AFFINE_OC_BIAS_WIDTH] = bias;
      value[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
            PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = multiplier;
      value[PARAM_AFFINE_OC_SHIFT_LSB +: PARAM_AFFINE_OC_SHIFT_WIDTH] = shift;
      value[PARAM_AFFINE_OC_FLAGS_LSB +: PARAM_AFFINE_OC_FLAGS_WIDTH] =
          PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
      return value;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t make_ssn (
    input logic signed [31:0] multiplier,
    input logic signed [63:0] offset,
    input logic [5:0] shift
  );
    abi2_parameter_record_raw_t value;
    begin
      value = '0;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_SSN_CG;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_SSN_CG_MULTIPLIER_LSB +:
            PARAM_SSN_CG_MULTIPLIER_WIDTH] = multiplier;
      value[PARAM_SSN_CG_OFFSET_LSB +: PARAM_SSN_CG_OFFSET_WIDTH] = offset;
      value[PARAM_SSN_CG_SHIFT_LSB +: PARAM_SSN_CG_SHIFT_WIDTH] = shift;
      value[PARAM_SSN_CG_FLAGS_LSB +: PARAM_SSN_CG_FLAGS_WIDTH] =
          PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
      return value;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t make_scale (
    input logic signed [31:0] multiplier,
    input logic [5:0] shift,
    input logic [7:0] divisor,
    input logic [1:0] branch_id
  );
    abi2_parameter_record_raw_t value;
    begin
      value = '0;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_SCALE;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH] =
          multiplier;
      value[PARAM_SCALE_SHIFT_LSB +: PARAM_SCALE_SHIFT_WIDTH] = shift;
      value[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH] = divisor;
      value[PARAM_SCALE_BRANCH_ID_LSB +: PARAM_SCALE_BRANCH_ID_WIDTH] = branch_id;
      value[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH] =
          PARAM_SCALE_FLAGS_REQUIRED_VALUE;
      return value;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t make_lut (
    input logic [3:0] lut_id
  );
    abi2_parameter_record_raw_t value;
    logic [11:0] base;
    begin
      value = '0;
      base = lut_id * LUT_ENTRY_COUNT;
      value[PARAMETER_TYPE_LSB +: 4] = ABI2_PARAMETER_TYPE_LUT_META;
      value[PARAMETER_VERSION_LSB +: 4] = PARAMETER_RECORD_VERSION;
      value[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
            PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] = base;
      value[PARAM_LUT_META_LUT_ID_LSB +: PARAM_LUT_META_LUT_ID_WIDTH] = lut_id;
      value[PARAM_LUT_META_LUT_BYTES_LSB +: PARAM_LUT_META_LUT_BYTES_WIDTH] =
          PARAM_LUT_META_LUT_BYTES_REQUIRED_VALUE;
      value[PARAM_LUT_META_LUT_HASH32_LSB +: PARAM_LUT_META_LUT_HASH32_WIDTH] =
          32'h89abcdef;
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

  task automatic set_command_defaults;
    begin
      cmd_descriptor_valid_i       = 1'b1;
      cmd_descriptor_index_i       = 7'd0;
      cmd_opcode_i                 = ABI2_OPCODE_CONV2D;
      cmd_fuse_ssn_i               = 1'b0;
      cmd_fuse_silu_i              = 1'b0;
      cmd_has_shortcut_i           = 1'b0;
      cmd_cout_i                   = 6'd1;
      cmd_hin_i                    = 6'd1;
      cmd_width_i                  = 7'd1;
      cmd_param_base_i             = 11'd3;
      cmd_parameter_used_records_i = 12'd2048;
      cmd_lut_used_bytes_i         = 13'd0;
    end
  endtask

  task automatic start_command;
    integer timeout;
    begin
      timeout = 0;
      while (!cmd_ready_o && timeout < 20000) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(cmd_ready_o, "command ready timeout");
      command_request_start = request_count;
      cmd_valid_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      cmd_valid_i = 1'b0;
      check(!cmd_ready_o, "reader must become busy after command acceptance");
    end
  endtask

  task automatic expect_result (
    input logic expected_ok,
    input logic [7:0] expected_error_class,
    input logic [2:0] expected_profile,
    input integer expected_body_count,
    input integer expected_end,
    input integer expected_reads,
    input logic [10:0] expected_error_index,
    input logic [7:0] expected_error_ordinal,
    input logic [7:0] expected_record_detail
  );
    integer timeout;
    integer index;
    logic held_ok;
    logic [6:0] held_tag;
    logic [2:0] held_profile;
    logic [10:0] held_base;
    logic [7:0] held_body_count;
    logic [11:0] held_end;
    logic [7:0] held_error_class;
    logic [10:0] held_error_index;
    logic [7:0] held_error_ordinal;
    logic [7:0] held_record_detail;
    begin
      timeout = 0;
      while (!result_valid_o && timeout < 40000) begin
        @(negedge clk_i);
        timeout = timeout + 1;
      end
      check(result_valid_o, "result timeout");
      check(result_ok_o == expected_ok, "result ok mismatch");
      check(result_error_class_o == expected_error_class,
            "result error class mismatch");
      check(result_profile_o == expected_profile, "result profile mismatch");
      check(result_descriptor_index_o == cmd_descriptor_index_i,
            "descriptor tag mismatch");
      check(result_param_base_o == cmd_param_base_i, "result param_base mismatch");
      if (expected_ok) begin
        check(result_body_count_o == expected_body_count,
              "successful body count mismatch");
        check(result_end_exclusive_o == expected_end,
              "successful end index mismatch");
      end else begin
        check(result_error_record_index_o == expected_error_index,
              "error record index mismatch");
        check(result_error_body_ordinal_o == expected_error_ordinal,
              "error body ordinal mismatch");
        check(result_record_error_detail_o == expected_record_detail,
              "record error detail mismatch");
      end
      check(request_count - command_request_start == expected_reads,
            "parameter request count mismatch");
      for (index = 0; index < expected_reads; index = index + 1) begin
        check(request_log[command_request_start + index] ==
              cmd_param_base_i + index,
              "parameter requests must be contiguous header/body indices");
      end

      held_ok            = result_ok_o;
      held_tag           = result_descriptor_index_o;
      held_profile       = result_profile_o;
      held_base          = result_param_base_o;
      held_body_count    = result_body_count_o;
      held_end           = result_end_exclusive_o;
      held_error_class   = result_error_class_o;
      held_error_index   = result_error_record_index_o;
      held_error_ordinal = result_error_body_ordinal_o;
      held_record_detail = result_record_error_detail_o;

      // Completion backpressure: all externally meaningful result fields must
      // remain stable until result_ready_i accepts the token.
      repeat (3) begin
        @(negedge clk_i);
        check(result_valid_o, "result_valid dropped under backpressure");
        check(result_ok_o == expected_ok, "result_ok changed under backpressure");
        check(result_error_class_o == expected_error_class,
              "result error changed under backpressure");
        check(result_descriptor_index_o == cmd_descriptor_index_i,
              "result tag changed under backpressure");
        check(result_ok_o == held_ok &&
              result_descriptor_index_o == held_tag &&
              result_profile_o == held_profile &&
              result_param_base_o == held_base &&
              result_body_count_o == held_body_count &&
              result_end_exclusive_o == held_end &&
              result_error_class_o == held_error_class &&
              result_error_record_index_o == held_error_index &&
              result_error_body_ordinal_o == held_error_ordinal &&
              result_record_error_detail_o == held_record_detail,
              "result payload changed under backpressure");
      end
      result_ready_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      result_ready_i = 1'b0;
      check(cmd_ready_o, "reader did not return idle after result handshake");
    end
  endtask

  task automatic run_affine_opcode(
    input abi2_opcode_e opcode,
    input logic [10:0] base,
    input logic [6:0] tag
  );
    begin
      records[base] = make_header(8'd2, 4'd0, 2'd0, 16'd2, 16'd0);
      records[base + 1] = make_affine(-32'sd3, 32'sd7, 6'd2);
      records[base + 2] = make_affine(32'sd5, 32'sd9, 6'd3);
      set_command_defaults();
      cmd_descriptor_index_i = tag;
      cmd_opcode_i = opcode;
      cmd_cout_i = 6'd2;
      cmd_param_base_i = base;
      start_command();
      expect_result(1'b1, ERR_NONE, PROFILE_AFFINE, 2, base + 3, 3,
                    '0, 8'hff, 8'h00);
    end
  endtask

  integer i;
  integer before_flush_requests;
  integer before_random_stalls;
  integer timeout;

  initial begin
    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    cmd_valid_i = 1'b0;
    result_ready_i = 1'b0;
    random_req_backpressure = 1'b0;
    force_req_stall = 1'b0;
    response_delay_cfg = 0;
    inject_memory_error = 1'b0;
    memory_error_index = '0;
    checks = 0;
    set_command_defaults();
    for (i = 0; i < PARAMETER_RECORD_COUNT; i = i + 1)
      records[i] = '0;

    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    @(negedge clk_i);

    // Zero-body CTRL/NFU profiles still require one valid OP_HEADER.
    records[3] = make_header(8'd0, 4'd0, 2'd0, 16'd1, 16'd0);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_NOP;
    cmd_param_base_i = 11'd3;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_NONE, 0, 4, 1,
                  '0, 8'hff, 8'h00);

    records[7] = make_header(8'd0, 4'd0, 2'd0, 16'd5, 16'd0);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd1;
    cmd_opcode_i = ABI2_OPCODE_COPY;
    cmd_cout_i = 6'd5;
    cmd_param_base_i = 11'd7;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_NONE, 0, 8, 1,
                  '0, 8'hff, 8'h00);

    // Every ordinary weighted opcode shares the same channel-ascending body.
    run_affine_opcode(ABI2_OPCODE_CONV2D, 11'd11, 7'd2);
    run_affine_opcode(ABI2_OPCODE_PWCONV, 11'd15, 7'd3);
    run_affine_opcode(ABI2_OPCODE_DWCONV, 11'd19, 7'd4);
    run_affine_opcode(ABI2_OPCODE_FC, 11'd23, 7'd5);

    // SiLU appends exactly one LUT_META after the Cout AFFINE records.
    records[27] = make_header(8'd3, 4'd2, 2'd0, 16'd2, 16'd0);
    records[28] = make_affine(32'sd1, 32'sd2, 6'd3);
    records[29] = make_affine(32'sd4, 32'sd5, 6'd6);
    records[30] = make_lut(4'd2);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd6;
    cmd_opcode_i = ABI2_OPCODE_DWCONV;
    cmd_fuse_silu_i = 1'b1;
    cmd_cout_i = 6'd2;
    cmd_param_base_i = 11'd27;
    cmd_lut_used_bytes_i = 13'd768;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_AFFINE_LUT, 3, 31, 4,
                  '0, 8'hff, 8'h00);

    // SSN body ordinal is interpreted as group-major [g][c].
    records[31] = make_header(8'd10, 4'd0, 2'd0, 16'd2,
                              SSN_GROUP_COUNT);
    for (i = 0; i < 10; i = i + 1)
      records[32 + i] = make_ssn(i - 5, 64'sd100 + i, i[5:0]);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd7;
    cmd_opcode_i = ABI2_OPCODE_DWCONV;
    cmd_fuse_ssn_i = 1'b1;
    cmd_cout_i = 6'd2;
    cmd_param_base_i = 11'd31;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_SSN, 10, 42, 11,
                  '0, 8'hff, 8'h00);

    // Pool SCALE divisor is audit metadata tied to descriptor geometry.
    records[43] = make_header(8'd1, 4'd0, 2'd0, 16'd4, 16'd0);
    records[44] = make_scale(32'sd7, 6'd2, 8'd9, 2'd0);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd8;
    cmd_opcode_i = ABI2_OPCODE_AVGPOOL_H;
    cmd_cout_i = 6'd4;
    cmd_hin_i = 6'd9;
    cmd_param_base_i = 11'd43;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_POOL, 1, 45, 2,
                  '0, 8'hff, 8'h00);

    records[47] = make_header(8'd1, 4'd0, 2'd0, 16'd4, 16'd0);
    records[48] = make_scale(32'sd7, 6'd2, 8'd13, 2'd0);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd9;
    cmd_opcode_i = ABI2_OPCODE_GAP_W;
    cmd_cout_i = 6'd4;
    cmd_width_i = 7'd13;
    cmd_param_base_i = 11'd47;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_POOL, 1, 49, 2,
                  '0, 8'hff, 8'h00);

    records[51] = make_header(8'd2, 4'd0, 2'd1, 16'd4, 16'd0);
    records[52] = make_scale(32'sd1, 6'd1, 8'd1, 2'd0);
    records[53] = make_scale(32'sd3, 6'd2, 8'd1, 2'd1);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd10;
    cmd_opcode_i = ABI2_OPCODE_RESADD;
    cmd_cout_i = 6'd4;
    cmd_param_base_i = 11'd51;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_RESADD2, 2, 54, 3,
                  '0, 8'hff, 8'h00);

    records[55] = make_header(8'd3, 4'd0, 2'd2, 16'd4, 16'd0);
    records[56] = make_scale(32'sd1, 6'd1, 8'd1, 2'd0);
    records[57] = make_scale(32'sd3, 6'd2, 8'd1, 2'd1);
    records[58] = make_scale(32'sd5, 6'd3, 8'd1, 2'd2);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd11;
    cmd_opcode_i = ABI2_OPCODE_RESADD;
    cmd_has_shortcut_i = 1'b1;
    cmd_cout_i = 6'd4;
    cmd_param_base_i = 11'd55;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_RESADD3, 3, 59, 4,
                  '0, 8'hff, 8'h00);

    // Maximum legal SSN body terminates exactly at record capacity.  Random
    // request stalls and response latency exercise all ready/valid holds.
    records[1887] = make_header(8'd160, 4'd0, 2'd0, 16'd32,
                                SSN_GROUP_COUNT);
    for (i = 0; i < 160; i = i + 1)
      records[1888 + i] = make_ssn(i, -64'sd1000 + i, i[5:0]);
    set_command_defaults();
    cmd_descriptor_index_i = 7'd12;
    cmd_opcode_i = ABI2_OPCODE_DWCONV;
    cmd_fuse_ssn_i = 1'b1;
    cmd_cout_i = 6'd32;
    cmd_param_base_i = 11'd1887;
    cmd_parameter_used_records_i = 12'd2048;
    random_req_backpressure = 1'b1;
    response_delay_cfg = -1;
    before_random_stalls = request_stall_count;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_SSN, 160, 2048, 161,
                  '0, 8'hff, 8'h00);
    check(request_stall_count > before_random_stalls,
          "random memory request backpressure was not exercised");
    random_req_backpressure = 1'b0;
    response_delay_cfg = 0;

    // Command metadata, header address and expected used-range gates issue no
    // SRAM request.
    set_command_defaults();
    cmd_descriptor_valid_i = 1'b0;
    start_command();
    expect_result(1'b0, ERR_COMMAND, PROFILE_AFFINE, 1, 5, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_fuse_ssn_i = 1'b1;
    start_command();
    expect_result(1'b0, ERR_COMMAND, PROFILE_AFFINE, 1, 5, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_cout_i = 6'd0;
    start_command();
    expect_result(1'b0, ERR_COMMAND, PROFILE_AFFINE, 0, 4, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_parameter_used_records_i = 12'd2049;
    start_command();
    expect_result(1'b0, ERR_COMMAND, PROFILE_AFFINE, 1, 5, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_lut_used_bytes_i = 13'd1;
    start_command();
    expect_result(1'b0, ERR_COMMAND, PROFILE_AFFINE, 1, 5, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_param_base_i = 11'd4;
    start_command();
    expect_result(1'b0, ERR_HEADER_ADDRESS, PROFILE_AFFINE, 1, 6, 0,
                  11'd4, 8'hff, 8'h00);

    set_command_defaults();
    cmd_parameter_used_records_i = 12'd3;
    start_command();
    expect_result(1'b0, ERR_HEADER_ADDRESS, PROFILE_AFFINE, 1, 5, 0,
                  11'd3, 8'hff, 8'h00);

    set_command_defaults();
    cmd_cout_i = 6'd2;
    cmd_parameter_used_records_i = 12'd5;
    start_command();
    expect_result(1'b0, ERR_USED_RANGE, PROFILE_AFFINE, 2, 6, 0,
                  11'd3, 8'hff, 8'h00);

    // Header memory and scalar decode errors preserve exact location/detail.
    records[63] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[64] = make_affine(0, 1, 0);
    set_command_defaults();
    cmd_param_base_i = 11'd63;
    inject_memory_error = 1'b1;
    memory_error_index = 11'd63;
    start_command();
    expect_result(1'b0, ERR_MEMORY, PROFILE_AFFINE, 1, 65, 1,
                  11'd63, 8'hff, 8'h00);
    inject_memory_error = 1'b0;

    records[67] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[67][PARAMETER_VERSION_LSB +: 4] = 4'd1;
    set_command_defaults();
    cmd_param_base_i = 11'd67;
    start_command();
    expect_result(1'b0, ERR_RECORD, PROFILE_AFFINE, 1, 69, 1,
                  11'd67, 8'hff, 8'h02);

    records[71] = make_affine(0, 1, 0);
    set_command_defaults();
    cmd_param_base_i = 11'd71;
    start_command();
    expect_result(1'b0, ERR_HEADER_TYPE, PROFILE_AFFINE, 1, 73, 1,
                  11'd71, 8'hff, 8'h00);

    records[75] = make_header(8'd1, 4'd0, 2'd0, 16'd2, 16'd0);
    set_command_defaults();
    cmd_param_base_i = 11'd75;
    start_command();
    expect_result(1'b0, ERR_HEADER_CONTRACT, PROFILE_AFFINE, 1, 77, 1,
                  11'd75, 8'hff, 8'h00);

    records[79] = make_header(8'd1, 4'd1, 2'd0, 16'd1, 16'd0);
    set_command_defaults();
    cmd_param_base_i = 11'd79;
    start_command();
    expect_result(1'b0, ERR_HEADER_CONTRACT, PROFILE_AFFINE, 1, 81, 1,
                  11'd79, 8'hff, 8'h00);

    records[83] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd1);
    set_command_defaults();
    cmd_param_base_i = 11'd83;
    start_command();
    expect_result(1'b0, ERR_HEADER_CONTRACT, PROFILE_AFFINE, 1, 85, 1,
                  11'd83, 8'hff, 8'h00);

    records[87] = make_header(8'd0, 4'd0, 2'd0, 16'd1, 16'd0);
    set_command_defaults();
    cmd_param_base_i = 11'd87;
    start_command();
    expect_result(1'b0, ERR_BODY_COUNT, PROFILE_AFFINE, 0, 88, 1,
                  11'd87, 8'hff, 8'h00);

    // A malicious zero-body COPY whose header claims one body is rejected by
    // its declared end before body-count comparison when the prefix ends at 88.
    records[87] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_COPY;
    cmd_param_base_i = 11'd87;
    cmd_parameter_used_records_i = 12'd88;
    start_command();
    expect_result(1'b0, ERR_USED_RANGE, PROFILE_NONE, 0, 88, 1,
                  11'd87, 8'hff, 8'h00);

    // Body memory/scalar/type failures stop immediately at the failing record.
    records[91] = make_header(8'd2, 4'd0, 2'd0, 16'd2, 16'd0);
    records[92] = make_affine(0, 1, 0);
    records[93] = make_affine(0, 1, 0);
    set_command_defaults();
    cmd_cout_i = 6'd2;
    cmd_param_base_i = 11'd91;
    inject_memory_error = 1'b1;
    memory_error_index = 11'd93;
    start_command();
    expect_result(1'b0, ERR_MEMORY, PROFILE_AFFINE, 2, 94, 3,
                  11'd93, 8'd1, 8'h00);
    inject_memory_error = 1'b0;

    records[95] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[96] = make_affine(0, -1, 0);
    set_command_defaults();
    cmd_param_base_i = 11'd95;
    start_command();
    expect_result(1'b0, ERR_RECORD, PROFILE_AFFINE, 1, 97, 2,
                  11'd96, 8'd0, 8'h06);

    records[99] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[100] = make_scale(1, 0, 1, 0);
    set_command_defaults();
    cmd_param_base_i = 11'd99;
    start_command();
    expect_result(1'b0, ERR_BODY_TYPE, PROFILE_AFFINE, 1, 101, 2,
                  11'd100, 8'd0, 8'h00);

    records[103] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[104] = make_scale(1, 0, 7, 1);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_AVGPOOL_H;
    cmd_hin_i = 6'd8;
    cmd_param_base_i = 11'd103;
    start_command();
    expect_result(1'b0, ERR_SCALE_CONTRACT, PROFILE_POOL, 1, 105, 2,
                  11'd104, 8'd0, 8'h00);

    records[107] = make_header(8'd2, 4'd0, 2'd1, 16'd1, 16'd0);
    records[108] = make_scale(1, 0, 1, 1);
    records[109] = make_scale(1, 0, 1, 0);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_RESADD;
    cmd_param_base_i = 11'd107;
    start_command();
    expect_result(1'b0, ERR_SCALE_CONTRACT, PROFILE_RESADD2, 2, 110, 2,
                  11'd108, 8'd0, 8'h00);

    records[111] = make_header(8'd2, 4'd0, 2'd1, 16'd1, 16'd0);
    records[112] = make_scale(1, 0, 2, 0);
    records[113] = make_scale(1, 0, 1, 1);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_RESADD;
    cmd_param_base_i = 11'd111;
    start_command();
    expect_result(1'b0, ERR_SCALE_CONTRACT, PROFILE_RESADD2, 2, 114, 2,
                  11'd112, 8'd0, 8'h00);

    records[115] = make_header(8'd2, 4'd3, 2'd0, 16'd1, 16'd0);
    records[116] = make_affine(0, 1, 0);
    records[117] = make_lut(4'd2);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_CONV2D;
    cmd_fuse_silu_i = 1'b1;
    cmd_param_base_i = 11'd115;
    cmd_lut_used_bytes_i = 13'd1024;
    start_command();
    expect_result(1'b0, ERR_LUT_CONTRACT, PROFILE_AFFINE_LUT, 2, 118, 3,
                  11'd117, 8'd1, 8'h00);

    records[119] = make_header(8'd2, 4'd2, 2'd0, 16'd1, 16'd0);
    records[120] = make_affine(0, 1, 0);
    records[121] = make_lut(4'd2);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_CONV2D;
    cmd_fuse_silu_i = 1'b1;
    cmd_param_base_i = 11'd119;
    cmd_lut_used_bytes_i = 13'd512;
    start_command();
    expect_result(1'b0, ERR_LUT_CONTRACT, PROFILE_AFFINE_LUT, 2, 122, 3,
                  11'd121, 8'd1, 8'h00);

    records[123] = make_header(8'd2, 4'd2, 2'd0, 16'd1, 16'd0);
    records[124] = make_affine(0, 1, 0);
    records[125] = make_lut(4'd2);
    records[125][PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
                 PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] = 12'd256;
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_CONV2D;
    cmd_fuse_silu_i = 1'b1;
    cmd_param_base_i = 11'd123;
    cmd_lut_used_bytes_i = 13'd1024;
    start_command();
    expect_result(1'b0, ERR_RECORD, PROFILE_AFFINE_LUT, 2, 126, 3,
                  11'd125, 8'd1, 8'h08);

    // Header rules specific to SSN and RESADD profiles.
    records[127] = make_header(8'd5, 4'd0, 2'd0, 16'd1, 16'd4);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_DWCONV;
    cmd_fuse_ssn_i = 1'b1;
    cmd_param_base_i = 11'd127;
    start_command();
    expect_result(1'b0, ERR_HEADER_CONTRACT, PROFILE_SSN, 5, 133, 1,
                  11'd127, 8'hff, 8'h00);

    records[131] = make_header(8'd2, 4'd0, 2'd0, 16'd1, 16'd0);
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_RESADD;
    cmd_param_base_i = 11'd131;
    start_command();
    expect_result(1'b0, ERR_HEADER_CONTRACT, PROFILE_RESADD2, 2, 134, 1,
                  11'd131, 8'hff, 8'h00);

    // Flush before a request handshake cancels without memory traffic.
    records[135] = make_header(8'd1, 4'd0, 2'd0, 16'd1, 16'd0);
    records[136] = make_affine(0, 1, 0);
    set_command_defaults();
    cmd_param_base_i = 11'd135;
    force_req_stall = 1'b1;
    start_command();
    timeout = 0;
    while (!param_req_valid_o && timeout < 20) begin
      @(negedge clk_i);
      timeout = timeout + 1;
    end
    check(param_req_valid_o, "request did not assert before flush test");
    before_flush_requests = request_count;
    flush_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b0;
    force_req_stall = 1'b0;
    #1;
    check(request_count == before_flush_requests,
          "flush-before-accept produced memory traffic");
    check(cmd_ready_o && !result_valid_o, "flush-before-accept did not cancel");

    // Flush after request acceptance must drain the stale response before a
    // following command is admitted.
    response_delay_cfg = 6;
    set_command_defaults();
    cmd_param_base_i = 11'd135;
    start_command();
    timeout = 0;
    while ((request_count == command_request_start) && timeout < 50) begin
      @(negedge clk_i);
      timeout = timeout + 1;
    end
    check(request_count == command_request_start + 1,
          "header request was not accepted for abort-drain test");
    flush_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b0;
    #1;
    check(!cmd_ready_o && !result_valid_o,
          "outstanding response was not quarantined after flush");
    timeout = 0;
    while (!cmd_ready_o && timeout < 100) begin
      @(negedge clk_i);
      check(!result_valid_o, "aborted command produced a result");
      timeout = timeout + 1;
    end
    check(cmd_ready_o, "abort drain did not retire stale response");
    response_delay_cfg = 0;

    // A clean command after the drain proves the stale header was not reused.
    set_command_defaults();
    cmd_opcode_i = ABI2_OPCODE_COPY;
    cmd_param_base_i = 11'd7;
    cmd_cout_i = 6'd5;
    cmd_descriptor_index_i = 7'd68;
    start_command();
    expect_result(1'b1, ERR_NONE, PROFILE_NONE, 0, 8, 1,
                  '0, 8'hff, 8'h00);

    $display("abi2_param_program_reader_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
