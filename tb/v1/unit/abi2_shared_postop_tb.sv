`timescale 1ns/1ps

module abi2_shared_postop_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned PTYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PVERSION_WIDTH =
      PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;

  logic clk;
  logic rst_n;
  logic flush;
  logic hard_flush_i = 1'b0;

  logic cmd_valid;
  logic cmd_ready;
  abi2_op_command_t cmd;
  logic acc_valid;
  logic acc_ready;
  abi2_acc32_packet_t acc;
  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch0;
  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch1;
  act8_t [SPAD_BANK_COUNT-1:0] resadd_branch2;

  logic parameter_req_valid;
  logic parameter_req_ready;
  abi2_param_index_t parameter_req_index;
  logic parameter_rsp_valid;
  logic parameter_rsp_ready;
  abi2_parameter_record_raw_t parameter_rsp_record;
  logic parameter_rsp_error;

  logic lut_req_valid;
  logic lut_req_ready;
  logic [11:0] lut_req_addr;
  logic lut_rsp_valid;
  logic lut_rsp_ready;
  logic [7:0] lut_rsp_data;
  logic lut_rsp_error;

  logic commit_valid;
  logic commit_ready;
  abi2_a8_commit_packet_t commit;
  logic error_valid;
  logic error_ready;
  abi2_runtime_error_t error_info;
  logic [31:0] saturation_count;
  logic busy;

  abi2_parameter_record_raw_t parameter_mem [0:255];
  logic [7:0] lut_mem [0:LUT_BACKING_SECTION_BYTES-1];

  logic parameter_pending_q;
  abi2_param_index_t parameter_pending_index_q;
  logic parameter_rsp_valid_q;
  abi2_parameter_record_raw_t parameter_rsp_record_q;
  logic parameter_response_enable;
  logic parameter_request_enable;

  logic lut_pending_q;
  logic [11:0] lut_pending_addr_q;
  logic lut_rsp_valid_q;
  logic [7:0] lut_rsp_data_q;
  logic lut_response_enable;
  logic lut_request_enable;

  integer checks;
  integer phase;
  integer cycles;

  abi2_shared_postop dut (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .flush_i                  (flush),
    .hard_flush_i(hard_flush_i),
    .cmd_valid_i              (cmd_valid),
    .cmd_ready_o              (cmd_ready),
    .cmd_i                    (cmd),
    .acc_valid_i              (acc_valid),
    .acc_ready_o              (acc_ready),
    .acc_i                    (acc),
    .resadd_branch0_i         (resadd_branch0),
    .resadd_branch1_i         (resadd_branch1),
    .resadd_branch2_i         (resadd_branch2),
    .parameter_req_valid_o    (parameter_req_valid),
    .parameter_req_ready_i    (parameter_req_ready),
    .parameter_req_index_o    (parameter_req_index),
    .parameter_rsp_valid_i    (parameter_rsp_valid),
    .parameter_rsp_ready_o    (parameter_rsp_ready),
    .parameter_rsp_record_i   (parameter_rsp_record),
    .parameter_rsp_error_i    (parameter_rsp_error),
    .lut_req_valid_o          (lut_req_valid),
    .lut_req_ready_i          (lut_req_ready),
    .lut_req_addr_o           (lut_req_addr),
    .lut_rsp_valid_i          (lut_rsp_valid),
    .lut_rsp_ready_o          (lut_rsp_ready),
    .lut_rsp_data_i           (lut_rsp_data),
    .lut_rsp_error_i          (lut_rsp_error),
    .commit_valid_o           (commit_valid),
    .commit_ready_i           (commit_ready),
    .commit_o                 (commit),
    .error_valid_o            (error_valid),
    .error_ready_i            (error_ready),
    .error_o                  (error_info),
    .saturation_count_o       (saturation_count),
    .busy_o                   (busy)
  );

  always #5 clk = ~clk;

  always @(posedge clk) begin
    if (rst_n) begin
      cycles = cycles + 1;
      if (cycles > 1000)
        $fatal(1, "watchdog phase=%0d state=%0d error=%h/%h",
               phase, dut.state_q, error_info.error_class, error_info.detail);
    end
  end

  assign parameter_req_ready = rst_n && parameter_request_enable &&
                               !parameter_pending_q &&
                               (!parameter_rsp_valid_q || parameter_rsp_ready);
  assign parameter_rsp_valid = parameter_rsp_valid_q;
  assign parameter_rsp_record = parameter_rsp_record_q;
  assign parameter_rsp_error = 1'b0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n || hard_flush_i) begin
      parameter_pending_q <= 1'b0;
      parameter_pending_index_q <= '0;
      parameter_rsp_valid_q <= 1'b0;
      parameter_rsp_record_q <= '0;
    end else begin
      if (parameter_rsp_valid_q && parameter_rsp_ready)
        parameter_rsp_valid_q <= 1'b0;
      if (parameter_req_valid && parameter_req_ready) begin
        parameter_pending_q <= 1'b1;
        parameter_pending_index_q <= parameter_req_index;
      end
      if (parameter_pending_q && parameter_response_enable &&
          (!parameter_rsp_valid_q || parameter_rsp_ready)) begin
        parameter_pending_q <= 1'b0;
        parameter_rsp_valid_q <= 1'b1;
        parameter_rsp_record_q <= parameter_mem[parameter_pending_index_q];
      end
    end
  end

  assign lut_req_ready = rst_n && lut_request_enable && !lut_pending_q &&
                         (!lut_rsp_valid_q || lut_rsp_ready);
  assign lut_rsp_valid = lut_rsp_valid_q;
  assign lut_rsp_data = lut_rsp_data_q;
  assign lut_rsp_error = 1'b0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n || hard_flush_i) begin
      lut_pending_q <= 1'b0;
      lut_pending_addr_q <= '0;
      lut_rsp_valid_q <= 1'b0;
      lut_rsp_data_q <= '0;
    end else begin
      if (lut_rsp_valid_q && lut_rsp_ready)
        lut_rsp_valid_q <= 1'b0;
      if (lut_req_valid && lut_req_ready) begin
        lut_pending_q <= 1'b1;
        lut_pending_addr_q <= lut_req_addr;
      end
      if (lut_pending_q && lut_response_enable &&
          (!lut_rsp_valid_q || lut_rsp_ready)) begin
        lut_pending_q <= 1'b0;
        lut_rsp_valid_q <= 1'b1;
        lut_rsp_data_q <= lut_mem[lut_pending_addr_q];
      end
    end
  end

  function automatic abi2_parameter_record_raw_t base_record(
    input abi2_parameter_type_e record_ptype
  );
    begin
      base_record = '0;
      base_record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH] = record_ptype;
      base_record[PARAMETER_VERSION_LSB +: PVERSION_WIDTH] =
          PARAMETER_RECORD_VERSION;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t affine_record(
    input acc32_t record_bias,
    input acc32_t record_multiplier,
    input logic [PARAM_AFFINE_OC_SHIFT_WIDTH-1:0] record_shift
  );
    begin
      affine_record = base_record(ABI2_PARAMETER_TYPE_AFFINE_OC);
      affine_record[PARAM_AFFINE_OC_BIAS_LSB +:
                    PARAM_AFFINE_OC_BIAS_WIDTH] = record_bias;
      affine_record[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                    PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = record_multiplier;
      affine_record[PARAM_AFFINE_OC_SHIFT_LSB +:
                    PARAM_AFFINE_OC_SHIFT_WIDTH] = record_shift;
      affine_record[PARAM_AFFINE_OC_FLAGS_LSB +:
                    PARAM_AFFINE_OC_FLAGS_WIDTH] =
          PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t ssn_record(
    input acc32_t record_multiplier,
    input numerator64_t record_offset,
    input logic [PARAM_SSN_CG_SHIFT_WIDTH-1:0] record_shift
  );
    begin
      ssn_record = base_record(ABI2_PARAMETER_TYPE_SSN_CG);
      ssn_record[PARAM_SSN_CG_MULTIPLIER_LSB +:
                 PARAM_SSN_CG_MULTIPLIER_WIDTH] = record_multiplier;
      ssn_record[PARAM_SSN_CG_OFFSET_LSB +:
                 PARAM_SSN_CG_OFFSET_WIDTH] = record_offset;
      ssn_record[PARAM_SSN_CG_SHIFT_LSB +:
                 PARAM_SSN_CG_SHIFT_WIDTH] = record_shift;
      ssn_record[PARAM_SSN_CG_FLAGS_LSB +:
                 PARAM_SSN_CG_FLAGS_WIDTH] =
          PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t scale_record(
    input acc32_t record_multiplier,
    input logic [PARAM_SCALE_SHIFT_WIDTH-1:0] record_shift,
    input logic [PARAM_SCALE_DIVISOR_WIDTH-1:0] record_divisor,
    input logic [PARAM_SCALE_BRANCH_ID_WIDTH-1:0] record_branch_id
  );
    begin
      scale_record = base_record(ABI2_PARAMETER_TYPE_SCALE);
      scale_record[PARAM_SCALE_MULTIPLIER_LSB +:
                   PARAM_SCALE_MULTIPLIER_WIDTH] = record_multiplier;
      scale_record[PARAM_SCALE_SHIFT_LSB +:
                   PARAM_SCALE_SHIFT_WIDTH] = record_shift;
      scale_record[PARAM_SCALE_DIVISOR_LSB +:
                   PARAM_SCALE_DIVISOR_WIDTH] = record_divisor;
      scale_record[PARAM_SCALE_BRANCH_ID_LSB +:
                   PARAM_SCALE_BRANCH_ID_WIDTH] = record_branch_id;
      scale_record[PARAM_SCALE_FLAGS_LSB +:
                   PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t lut_meta_record(
    input logic [11:0] base,
    input logic [3:0] id
  );
    begin
      lut_meta_record = base_record(ABI2_PARAMETER_TYPE_LUT_META);
      lut_meta_record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +:
                      PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] = base;
      lut_meta_record[PARAM_LUT_META_LUT_ID_LSB +:
                      PARAM_LUT_META_LUT_ID_WIDTH] = id;
      lut_meta_record[PARAM_LUT_META_LUT_BYTES_LSB +:
                      PARAM_LUT_META_LUT_BYTES_WIDTH] = LUT_ENTRY_COUNT;
    end
  endfunction

  task automatic start_command(
    input abi2_opcode_e opcode,
    input logic [5:0] cout,
    input logic [5:0] hout,
    input logic [10:0] param_base,
    input logic fuse_bias,
    input logic fuse_ssn,
    input logic fuse_relu,
    input logic fuse_silu,
    input logic has_shortcut,
    input logic [6:0] tag
  );
    begin
      while (!cmd_ready) @(negedge clk);
      cmd = '0;
      cmd.job_id = 16'h5a01;
      cmd.op_tag = tag;
      cmd.descriptor_index = tag;
      cmd.descriptor.opcode = opcode;
      cmd.descriptor.cout = cout;
      cmd.descriptor.hin = 6'd3;
      cmd.descriptor.hout = hout;
      cmd.descriptor.width = 7'd1;
      cmd.descriptor.param_base = param_base;
      cmd.descriptor.fuse_bias = fuse_bias;
      cmd.descriptor.fuse_ssn = fuse_ssn;
      cmd.descriptor.fuse_relu = fuse_relu;
      cmd.descriptor.fuse_silu = fuse_silu;
      cmd.descriptor.has_shortcut = has_shortcut;
      cmd_valid = 1'b1;
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic send_packet;
    begin
      while (!acc_ready) @(negedge clk);
      acc_valid = 1'b1;
      @(posedge clk);
      @(negedge clk);
      acc_valid = 1'b0;
    end
  endtask

  task automatic expect_commit(
    input logic [3:0] expected_lane_valid,
    input act8_t expected0,
    input act8_t expected1,
    input act8_t expected2,
    input act8_t expected3,
    input integer stall_cycles,
    input string name
  );
    abi2_a8_commit_packet_t held;
    begin
      commit_ready = 1'b0;
      while (!commit_valid) @(negedge clk);
      checks = checks + 1;
      if ((commit.job_id != acc.job_id) ||
          (commit.op_tag != acc.op_tag) ||
          (commit.descriptor_index != acc.descriptor_index) ||
          (commit.lane_valid !== expected_lane_valid) ||
          (commit.dst_addr !== acc.dst_addr) ||
          (commit.last_elem !== acc.last_elem) ||
          (commit.lane_data[0] !== expected0) ||
          (commit.lane_data[1] !== expected1) ||
          (commit.lane_data[2] !== expected2) ||
          (commit.lane_data[3] !== expected3)) begin
        $fatal(1, "%s commit mismatch data=%h", name, commit.lane_data);
      end
      held = commit;
      repeat (stall_cycles) begin
        @(negedge clk);
        if (!commit_valid || (commit !== held))
          $fatal(1, "%s output changed under backpressure", name);
      end
      commit_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      commit_ready = 1'b0;
    end
  endtask

  task automatic expect_error(
    input logic [7:0] expected_detail,
    input string name
  );
    abi2_runtime_error_t held;
    begin
      error_ready = 1'b0;
      while (!error_valid) @(negedge clk);
      checks = checks + 1;
      if ((error_info.error_class != ABI2_RUNTIME_ERROR_POSTOP) ||
          (error_info.detail != expected_detail)) begin
        $fatal(1, "%s error=%h/%h expected POSTOP/%h", name,
               error_info.error_class, error_info.detail, expected_detail);
      end
      held = error_info;
      repeat (2) begin
        @(negedge clk);
        if (!error_valid || (error_info !== held))
          $fatal(1, "%s error changed under backpressure", name);
      end
      error_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      error_ready = 1'b0;
    end
  endtask


  task automatic hard_cancel_pending(input logic lut_phase,
                                     input logic soft_first);
    begin
      while (!(lut_phase ? lut_pending_q : parameter_pending_q))
        @(negedge clk);
      if (soft_first) begin
        flush = 1;
        repeat (2) @(negedge clk);
        flush = 0;
        if (!busy || cmd_ready) $fatal(1, "soft drain lost owner");
      end
      hard_flush_i = 1;
      #1;
      if (parameter_rsp_ready || lut_rsp_ready || commit_valid || error_valid)
        $fatal(1, "post-op hard cancel did not gate handshakes");
      repeat (3) @(negedge clk);
      hard_flush_i = 0;
      repeat (6) begin
        @(negedge clk);
        if (!cmd_ready || busy || commit_valid || error_valid ||
            parameter_req_valid || lut_req_valid)
          $fatal(1, "post-op hard cancel orphan drain/output");
      end
      parameter_response_enable = 1;
      lut_response_enable = 1;
      checks = checks + 1;
    end
  endtask

  task automatic init_packet(input logic [6:0] tag);
    begin
      acc = '0;
      acc.job_id = 16'h5a01;
      acc.op_tag = tag;
      acc.descriptor_index = tag;
      acc.lane_valid = 4'hf;
      acc.h = '0;
      acc.last_elem = 1'b1;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        acc.oc[lane] = lane;
        acc.dst_addr[lane] = 13'd100 + lane;
        resadd_branch0[lane] = '0;
        resadd_branch1[lane] = '0;
        resadd_branch2[lane] = '0;
      end
    end
  endtask

  initial begin
    clk = 1'b0;
    rst_n = 1'b0;
    flush = 1'b0;
    cmd_valid = 1'b0;
    cmd = '0;
    acc_valid = 1'b0;
    acc = '0;
    commit_ready = 1'b0;
    error_ready = 1'b0;
    parameter_response_enable = 1'b1;
    parameter_request_enable = 1'b1;
    lut_response_enable = 1'b1;
    lut_request_enable = 1'b1;
    checks = 0;
    phase = 0;
    cycles = 0;
    for (integer index = 0; index < 256; index = index + 1)
      parameter_mem[index] = '0;
    for (integer index = 0; index < LUT_BACKING_SECTION_BYTES;
         index = index + 1)
      lut_mem[index] = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      resadd_branch0[lane] = '0;
      resadd_branch1[lane] = '0;
      resadd_branch2[lane] = '0;
    end

    repeat (3) @(posedge clk);
    rst_n = 1'b1;
    @(negedge clk);

    // AFFINE: bias is included before multiply; signed RNE, ReLU and clipping
    // match the frozen Python path.  Negative values removed by ReLU do not
    // count as saturation.
    phase = 1;
    parameter_mem[4] = affine_record(1, 3, 2);
    parameter_mem[5] = affine_record(0, 1, 0);
    parameter_mem[6] = affine_record(0, 1, 0);
    parameter_mem[7] = affine_record(0, 1, 1);

    for (integer soft_first = 0; soft_first < 2; soft_first++) begin
      parameter_response_enable = 0;
      start_command(ABI2_OPCODE_CONV2D, 4, 2, 3,
                    1'b1, 1'b0, 1'b1, 1'b0, 1'b0, 7'd1);
      init_packet(7'd1);
      acc.lane_data[0] = 5; acc.lane_data[1] = 200;
      acc.lane_data[2] = -200; acc.lane_data[3] = -7;
      for (integer lane = 0; lane < 4; lane++)
        acc.param_index[lane] = 4 + lane;
      send_packet();
      hard_cancel_pending(0, soft_first != 0);
      start_command(ABI2_OPCODE_CONV2D, 4, 2, 3,
                    1'b1, 1'b0, 1'b1, 1'b0, 1'b0, 7'd1);
      send_packet();
      expect_commit(4'hf, 4, 127, 0, 0, 2, "parameter hard cancel recovery");
    end
    start_command(ABI2_OPCODE_CONV2D, 4, 2, 3,
                  1'b1, 1'b0, 1'b1, 1'b0, 1'b0, 7'd1);
    init_packet(7'd1);
    acc.lane_data[0] = 5;
    acc.lane_data[1] = 200;
    acc.lane_data[2] = -200;
    acc.lane_data[3] = -7;
    for (integer lane = 0; lane < 4; lane = lane + 1)
      acc.param_index[lane] = 4 + lane;
    send_packet();
    expect_commit(4'hf, 4, 127, 0, 0, 3, "AFFINE/ReLU/saturate");
    if (saturation_count != 1)
      $fatal(1, "AFFINE saturation_count=%0d expected=1", saturation_count);

    // SiLU uses the saturated pre-LUT byte as an unsigned biased index.  Hold
    // the LUT request off briefly to exercise request-side backpressure.
    phase = 2;
    parameter_mem[12] = affine_record(0, 1, 0);
    parameter_mem[13] = affine_record(0, 1, 0);
    parameter_mem[16] = lut_meta_record(12'd256, 4'd1);
    lut_mem[256] = 8'd7;
    lut_mem[511] = -8'sd9;

    for (integer soft_first = 0; soft_first < 2; soft_first++) begin
      lut_response_enable = 0;
      start_command(ABI2_OPCODE_DWCONV, 4, 2, 11,
                    1'b1, 1'b0, 1'b0, 1'b1, 1'b0, 7'd2);
      init_packet(7'd2);
      acc.lane_valid = 4'b0011;
      acc.lane_data[0] = -128; acc.lane_data[1] = 200;
      acc.param_index[0] = 12; acc.param_index[1] = 13;
      send_packet();
      hard_cancel_pending(1, soft_first != 0);
      start_command(ABI2_OPCODE_DWCONV, 4, 2, 11,
                    1'b1, 1'b0, 1'b0, 1'b1, 1'b0, 7'd2);
      send_packet();
      expect_commit(4'b0011, 7, -9, 0, 0, 2, "LUT hard cancel recovery");
    end
    $display("ABI2_POSTOP_HARD_CANCEL_PASS cases=4 recovery=4");
    start_command(ABI2_OPCODE_DWCONV, 4, 2, 11,
                  1'b1, 1'b0, 1'b0, 1'b1, 1'b0, 7'd2);
    init_packet(7'd2);
    acc.lane_valid = 4'b0011;
    acc.lane_data[0] = -128;
    acc.lane_data[1] = 200;
    acc.param_index[0] = 12;
    acc.param_index[1] = 13;
    lut_request_enable = 1'b0;
    send_packet();
    while (!lut_req_valid) @(negedge clk);
    repeat (3) begin
      @(negedge clk);
      if (!lut_req_valid || (lut_req_addr != 12'd256))
        $fatal(1, "SiLU request changed under backpressure");
    end
    lut_request_enable = 1'b1;
    expect_commit(4'b0011, 7, -9, 0, 0, 2, "SiLU LUT");
    if (saturation_count != 1)
      $fatal(1, "SiLU pre-LUT saturation_count=%0d expected=1",
             saturation_count);

    // SSN record index is group-major: base+1+group*Cout+oc.
    // h=7,hout=10 selects group floor(7*5/10)=3.
    phase = 3;
    parameter_mem[32] = ssn_record(-2, 1, 1);
    parameter_mem[33] = ssn_record(3, -1, 1);
    start_command(ABI2_OPCODE_DWCONV, 4, 10, 19,
                  1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 7'd3);
    init_packet(7'd3);
    acc.lane_valid = 4'b0011;
    acc.h = 7;
    acc.lane_data[0] = -3;
    acc.lane_data[1] = 3;
    acc.param_index[0] = 32;
    acc.param_index[1] = 33;
    send_packet();
    expect_commit(4'b0011, 4, 4, 0, 0, 1, "SSN group-major");

    // Wider channel counts must not truncate group*Cout during index
    // generation: base39+1+group4*20 gives records 120/121.
    phase = 31;
    parameter_mem[120] = ssn_record(1, 0, 0);
    parameter_mem[121] = ssn_record(1, 0, 0);
    start_command(ABI2_OPCODE_DWCONV, 20, 10, 39,
                  1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 7'd9);
    init_packet(7'd9);
    acc.lane_valid = 4'b0011;
    acc.h = 9;
    acc.lane_data[0] = 11;
    acc.lane_data[1] = -12;
    acc.param_index[0] = 120;
    acc.param_index[1] = 121;
    send_packet();
    expect_commit(4'b0011, 11, -12, 0, 0, 1,
                  "SSN wide group-major index");

    // An AFFINE record may carry a nonzero audit/folded bias while the
    // descriptor disables fuse_bias; runtime must then ignore that field.
    phase = 32;
    parameter_mem[132] = affine_record(100, 1, 0);
    start_command(ABI2_OPCODE_FC, 4, 1, 131,
                  1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 7'd10);
    init_packet(7'd10);
    acc.lane_valid = 4'b0001;
    acc.lane_data[0] = 5;
    acc.param_index[0] = 132;
    send_packet();
    expect_commit(4'b0001, 5, 0, 0, 0, 1, "AFFINE bias disabled");

    // Pool divisor is provenance only: M/2**S already contains 1/divisor.
    phase = 4;
    parameter_mem[41] = scale_record(1, 1, 3, 0);
    start_command(ABI2_OPCODE_AVGPOOL_H, 4, 1, 40,
                  1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 7'd4);
    init_packet(7'd4);
    acc.lane_valid = 4'b0001;
    acc.lane_data[0] = 12;
    acc.param_index[0] = 41;
    send_packet();
    expect_commit(4'b0001, 6, 0, 0, 0, 1, "pool SCALE no divide");

    // RESADD2: common shift=max(1,2)=2, numerator=3*1*2 + 2*1=8,
    // RNE(8,2)=2.  The aligned INT64 sum never travels through ACC32.
    phase = 5;
    parameter_mem[52] = scale_record(1, 1, 1, 0);
    parameter_mem[53] = scale_record(1, 2, 1, 1);
    start_command(ABI2_OPCODE_RESADD, 4, 2, 51,
                  1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 7'd5);
    init_packet(7'd5);
    acc.lane_valid = 4'b0001;
    resadd_branch0[0] = 3;
    resadd_branch1[0] = 2;
    send_packet();
    expect_commit(4'b0001, 2, 0, 0, 0, 2, "RESADD2 aligned INT64");

    // RESADD3 adds the shortcut in graph order and applies ReLU after RNE.
    phase = 6;
    parameter_mem[60] = scale_record(1, 0, 1, 0);
    parameter_mem[61] = scale_record(1, 0, 1, 1);
    parameter_mem[62] = scale_record(1, 0, 1, 2);
    start_command(ABI2_OPCODE_RESADD, 4, 2, 59,
                  1'b0, 1'b0, 1'b1, 1'b0, 1'b1, 7'd6);
    init_packet(7'd6);
    acc.lane_valid = 4'b0011;
    resadd_branch0[0] = 10;
    resadd_branch1[0] = 20;
    resadd_branch2[0] = 30;
    resadd_branch0[1] = -10;
    resadd_branch1[1] = -20;
    resadd_branch2[1] = -30;
    send_packet();
    expect_commit(4'b0011, 60, 0, 0, 0, 1, "RESADD3/ReLU");

    // A wrong per-lane parameter index is rejected before any SRAM access.
    phase = 7;
    parameter_mem[72] = affine_record(0, 1, 0);
    start_command(ABI2_OPCODE_FC, 4, 1, 71,
                  1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 7'd7);
    init_packet(7'd7);
    acc.lane_valid = 4'b0001;
    acc.param_index[0] = 73;
    send_packet();
    expect_error(8'h07, "bad parameter index");

    // Flush after an accepted parameter request must drain its eventual stale
    // response before a new command can be accepted.
    phase = 8;
    parameter_mem[81] = affine_record(0, 1, 0);
    start_command(ABI2_OPCODE_FC, 4, 1, 80,
                  1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 7'd8);
    init_packet(7'd8);
    acc.lane_valid = 4'b0001;
    acc.param_index[0] = 81;
    parameter_response_enable = 1'b0;
    send_packet();
    while (!parameter_pending_q) @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    if (cmd_ready)
      $fatal(1, "flush exposed cmd_ready before stale parameter response drain");
    parameter_response_enable = 1'b1;
    while (!cmd_ready) @(negedge clk);
    checks = checks + 1;

    if (busy || error_valid || commit_valid)
      $fatal(1, "post-op was not idle after abort drain");
    $display("abi2_shared_postop_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
