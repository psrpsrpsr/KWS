`timescale 1ns/1ps

module desc_decode_dispatch_tb;

  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_RESERVED    = 8'h02;
  localparam logic [7:0] DETAIL_FETCH_RANGE = 8'h01;
  localparam logic [7:0] DETAIL_ENUM_ENGINE = 8'h03;
  localparam logic [7:0] DETAIL_FLAGS       = 8'h04;
  localparam logic [7:0] DETAIL_SHAPE       = 8'h05;
  localparam logic [7:0] DETAIL_GEOMETRY    = 8'h06;
  localparam logic [7:0] DETAIL_LAST        = 8'h07;
  localparam logic [7:0] DETAIL_SPAD_RANGE  = 8'h08;
  localparam logic [7:0] DETAIL_WEIGHT      = 8'h09;
  localparam logic [7:0] DETAIL_PARAMETER   = 8'h0a;

  logic clk;
  logic rst_n;

  logic        fetch_valid;
  logic        fetch_ready;
  logic [15:0] fetch_job_id;
  logic [6:0]  fetch_desc_index;
  logic        fetch_desc_bank;
  logic        fetch_src_role_is_b;
  logic [6:0]  fetch_desc_count;

  logic          mem_req_valid;
  logic          mem_req_ready;
  logic          mem_req_bank;
  logic [6:0]    mem_req_index;
  logic [6:0]    mem_req_count;
  logic          mem_rsp_valid;
  logic          mem_rsp_ready;
  npu_desc_raw_t mem_rsp_raw;
  logic          mem_rsp_bounds_error;
  npu_desc_raw_t desc_mem [0:DESC_DEPTH-1];
  logic          bounds_mem [0:DESC_DEPTH-1];

  logic             dec_op_valid;
  logic             dec_op_ready;
  op_cmd_t          dec_op;
  logic             dec_err_valid;
  logic             dec_err_ready;
  npu_error_event_t dec_err;

  logic             disp_cmd_valid;
  logic             disp_cmd_ready;
  op_cmd_t          disp_cmd;
  logic             ctrl_valid;
  logic             ctrl_ready;
  op_cmd_t          ctrl_cmd;
  logic             nfu_valid;
  logic             nfu_ready;
  op_cmd_t          nfu_cmd;
  logic             cim_valid;
  logic             cim_ready;
  op_cmd_t          cim_cmd;
  logic             disp_err_valid;
  logic             disp_err_ready;
  npu_error_event_t disp_err;

  integer failures;
  integer i;

  desc_fetch_decode u_decoder (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .fetch_valid_i            (fetch_valid),
    .fetch_ready_o            (fetch_ready),
    .fetch_job_id_i           (fetch_job_id),
    .fetch_desc_index_i       (fetch_desc_index),
    .fetch_desc_bank_i        (fetch_desc_bank),
    .fetch_src_role_is_b_i    (fetch_src_role_is_b),
    .fetch_desc_count_i       (fetch_desc_count),
    .desc_req_valid_o         (mem_req_valid),
    .desc_req_ready_i         (mem_req_ready),
    .desc_req_bank_o          (mem_req_bank),
    .desc_req_index_o         (mem_req_index),
    .desc_req_count_o         (mem_req_count),
    .desc_rsp_valid_i         (mem_rsp_valid),
    .desc_rsp_ready_o         (mem_rsp_ready),
    .desc_rsp_raw_i           (mem_rsp_raw),
    .desc_rsp_bounds_error_i  (mem_rsp_bounds_error),
    .op_valid_o               (dec_op_valid),
    .op_ready_i               (dec_op_ready),
    .op_o                     (dec_op),
    .err_valid_o              (dec_err_valid),
    .err_ready_i              (dec_err_ready),
    .err_o                    (dec_err)
  );

  op_dispatcher u_dispatcher (
    .cmd_valid_i       (disp_cmd_valid),
    .cmd_ready_o       (disp_cmd_ready),
    .cmd_i             (disp_cmd),
    .ctrl_cmd_valid_o  (ctrl_valid),
    .ctrl_cmd_ready_i  (ctrl_ready),
    .ctrl_cmd_o        (ctrl_cmd),
    .nfu_cmd_valid_o   (nfu_valid),
    .nfu_cmd_ready_i   (nfu_ready),
    .nfu_cmd_o         (nfu_cmd),
    .cim_cmd_valid_o   (cim_valid),
    .cim_cmd_ready_i   (cim_ready),
    .cim_cmd_o         (cim_cmd),
    .err_valid_o       (disp_err_valid),
    .err_ready_i       (disp_err_ready),
    .err_o             (disp_err)
  );

  always #5 clk = ~clk;

  // One-cycle synchronous descriptor memory response. A response remains
  // stable until accepted, although this decoder is ready throughout ST_RSP.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mem_rsp_valid <= 1'b0;
      mem_rsp_raw   <= '0;
      mem_rsp_bounds_error <= 1'b0;
    end else begin
      if (mem_rsp_valid && mem_rsp_ready) begin
        mem_rsp_valid <= 1'b0;
      end
      if (mem_req_valid && mem_req_ready) begin
        mem_rsp_valid <= 1'b1;
        mem_rsp_raw   <= desc_mem[mem_req_index];
        mem_rsp_bounds_error <= bounds_mem[mem_req_index];
      end
    end
  end

  // A command can be visible on exactly one route. This assertion also covers
  // the dispatcher's defensive illegal-command path.
  always @(posedge clk) begin
    if (rst_n) begin
      if ((int'(ctrl_valid) + int'(nfu_valid) + int'(cim_valid) +
           int'(disp_err_valid)) > 1) begin
        $error("dispatcher double launch");
        failures = failures + 1;
      end
    end
  end

  function automatic npu_desc_raw_t make_desc(
    input npu_opcode_e opcode,
    input npu_engine_e engine,
    input logic        last,
    input int unsigned cin,
    input int unsigned cout,
    input int unsigned hin,
    input int unsigned hout,
    input int unsigned width
  );
    npu_desc_raw_t value;
    begin
      value = '0;
      value.w0[4:0]   = opcode;
      value.w0[6:5]   = engine;
      value.w0[7]     = last;
      value.w0[19:18] = PAD_VALID;
      value.w0[23:22] = 2'd0; // kernel_h = 1
      value.w0[25:24] = 2'd0; // kernel_w = 1
      value.w1[5:0]   = cin[5:0];
      value.w1[11:6]  = cout[5:0];
      value.w1[17:12] = hin[5:0];
      value.w1[23:18] = hout[5:0];
      value.w1[30:24] = width[6:0];
      return value;
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  task automatic issue_descriptor(
    input npu_desc_raw_t raw,
    input logic [6:0] index,
    input logic [6:0] count,
    input logic role_is_b
  );
    begin
      desc_mem[index] = raw;
      @(negedge clk);
      fetch_job_id       = 16'h4b57;
      fetch_desc_index   = index;
      fetch_desc_count   = count;
      fetch_src_role_is_b = role_is_b;
      fetch_valid        = 1'b1;
      do begin
        @(posedge clk);
      end while (!fetch_ready);
      #1;
      fetch_valid = 1'b0;
    end
  endtask

  task automatic expect_decoder_op(
    input npu_opcode_e expected_opcode,
    input npu_engine_e expected_engine,
    input int unsigned expected_count,
    input logic        expected_role,
    input int unsigned hold_cycles
  );
    op_cmd_t snapshot;
    int unsigned timeout;
    begin
      timeout = 0;
      while (!dec_op_valid && (timeout < 30)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(dec_op_valid, "decoder did not produce a legal op");
      snapshot = dec_op;
      check(dec_op.desc.opcode == expected_opcode, "decoded opcode mismatch");
      check(dec_op.desc.engine == expected_engine, "decoded engine mismatch");
      check(dec_op.expected_output_count == expected_count[16:0],
            "expected output count mismatch");
      check(dec_op.src_role_is_b == expected_role, "role bit mismatch");
      check(!dec_err_valid, "legal descriptor also raised error");
      repeat (hold_cycles) begin
        @(posedge clk);
        #1;
        check(dec_op_valid, "op valid dropped under backpressure");
        check(dec_op === snapshot, "op payload changed under backpressure");
      end
      @(negedge clk);
      dec_op_ready = 1'b1;
      @(posedge clk);
      #1;
      dec_op_ready = 1'b0;
    end
  endtask

  task automatic expect_decoder_error(input logic [7:0] expected_detail);
    npu_error_event_t snapshot;
    int unsigned timeout;
    begin
      timeout = 0;
      while (!dec_err_valid && (timeout < 30)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(dec_err_valid, "decoder did not produce an error");
      snapshot = dec_err;
      check(dec_err.code == NPU_ERR_BAD_DESCRIPTOR, "wrong decoder error code");
      check(dec_err.controller_state == CTRL_DECODE, "wrong decoder error state");
      check(dec_err.detail == expected_detail, "wrong decoder error detail");
      check(dec_err.address == 0, "descriptor error address must be zero");
      check(!dec_op_valid, "illegal descriptor produced an op");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(dec_err_valid, "error valid dropped under backpressure");
        check(dec_err === snapshot, "error payload changed under backpressure");
      end
      @(negedge clk);
      dec_err_ready = 1'b1;
      @(posedge clk);
      #1;
      dec_err_ready = 1'b0;
    end
  endtask

  task automatic exercise_dispatch_route(
    input npu_opcode_e opcode,
    input npu_engine_e engine,
    input int unsigned route,
    input logic [6:0]  tag
  );
    op_cmd_t snapshot;
    npu_error_event_t error_snapshot;
    begin
      @(negedge clk);
      disp_cmd                 = '0;
      disp_cmd.job_id          = 16'h1234;
      disp_cmd.op_tag          = tag;
      disp_cmd.desc_index      = tag;
      disp_cmd.desc.opcode     = opcode;
      disp_cmd.desc.engine     = engine;
      disp_cmd_valid           = 1'b1;
      ctrl_ready               = 1'b0;
      nfu_ready                = 1'b0;
      cim_ready                = 1'b0;
      disp_err_ready           = 1'b0;
      #1;
      snapshot = disp_cmd;
      error_snapshot = disp_err;

      check(!disp_cmd_ready, "dispatcher accepted a blocked command");
      check(ctrl_valid == (route == 0), "CTRL route mismatch");
      check(nfu_valid  == (route == 1), "NFU route mismatch");
      check(cim_valid  == (route == 2), "CIM route mismatch");
      check(disp_err_valid == (route == 3), "error route mismatch");

      repeat (3) begin
        @(posedge clk);
        #1;
        check(disp_cmd === snapshot, "dispatcher source payload was disturbed");
        case (route)
          0: begin
            check(ctrl_valid, "CTRL valid dropped under backpressure");
            check(ctrl_cmd === snapshot, "CTRL payload changed under backpressure");
          end
          1: begin
            check(nfu_valid, "NFU valid dropped under backpressure");
            check(nfu_cmd === snapshot, "NFU payload changed under backpressure");
          end
          2: begin
            check(cim_valid, "CIM valid dropped under backpressure");
            check(cim_cmd === snapshot, "CIM payload changed under backpressure");
          end
          default: begin
            check(disp_err_valid, "dispatch error valid dropped under backpressure");
            check(disp_err.code == NPU_ERR_DISPATCH, "wrong dispatch error code");
            check(disp_err === error_snapshot,
                  "dispatch error payload changed under backpressure");
          end
        endcase
      end

      @(negedge clk);
      case (route)
        0: ctrl_ready     = 1'b1;
        1: nfu_ready      = 1'b1;
        2: cim_ready      = 1'b1;
        default: disp_err_ready = 1'b1;
      endcase
      #1;
      check(disp_cmd_ready, "dispatcher did not propagate selected ready");
      @(posedge clk);
      #1;
      disp_cmd_valid = 1'b0;
      ctrl_ready     = 1'b0;
      nfu_ready      = 1'b0;
      cim_ready      = 1'b0;
      disp_err_ready = 1'b0;
    end
  endtask

  initial begin
    npu_desc_raw_t raw;
    clk                    = 1'b0;
    rst_n                  = 1'b0;
    failures               = 0;
    fetch_valid            = 1'b0;
    fetch_job_id           = '0;
    fetch_desc_index       = '0;
    fetch_desc_bank        = 1'b0;
    fetch_src_role_is_b    = 1'b0;
    fetch_desc_count       = '0;
    mem_req_ready          = 1'b1;
    dec_op_ready           = 1'b0;
    dec_err_ready          = 1'b0;
    disp_cmd_valid         = 1'b0;
    disp_cmd               = '0;
    ctrl_ready             = 1'b0;
    nfu_ready              = 1'b0;
    cim_ready              = 1'b0;
    disp_err_ready         = 1'b0;
    for (i = 0; i < DESC_DEPTH; i = i + 1) begin
      desc_mem[i] = '0;
      bounds_mem[i] = 1'b0;
    end

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Invalid fetch context is rejected before touching descriptor memory.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b0, 4, 8, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd0, 1'b0);
    expect_decoder_error(DETAIL_FETCH_RANGE);
    check(!mem_req_valid, "invalid fetch context issued a memory request");

    // Legal NFU PW: also hold the descriptor request and op response to prove
    // stable payload on both ready/valid boundaries.
    mem_req_ready = 1'b0;
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 3, 3, 7);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b1);
    while (!mem_req_valid) @(negedge clk);
    repeat (3) begin
      @(posedge clk);
      #1;
      check(mem_req_valid && (mem_req_index == 0),
            "descriptor request changed under backpressure");
    end
    @(negedge clk);
    mem_req_ready = 1'b1;
    expect_decoder_op(OP_PWCONV, ENG_NFU, 168, 1'b1, 3);

    // Legal CIM PW.
    raw = make_desc(OP_PWCONV, ENG_CIM, 1'b1, 4, 8, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_op(OP_PWCONV, ENG_CIM, 80, 1'b0, 0);

    // A physical descriptor-memory bounds response has priority over raw
    // decode and is reported without launching an op.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    bounds_mem[1] = 1'b1;
    issue_descriptor(raw, 7'd1, 7'd2, 1'b0);
    expect_decoder_error(DETAIL_FETCH_RANGE);
    bounds_mem[1] = 1'b0;

    // DW is accepted on NFU and rejected on CIM.
    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_op(OP_DWCONV, ENG_NFU, 40, 1'b0, 0);

    // ABI v1.2 code 2 is the Classifier DW5x5 profile: H is VALID
    // (5 -> 1), while W is symmetrically zero padded (101 -> 101).
    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 20, 20, 5, 1, 101);
    raw.w0[19:18] = PAD_VALID_H_SAME_W;
    raw.w0[23:22] = 2'd2; // kernel_h = 5
    raw.w0[25:24] = 2'd2; // kernel_w = 5
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    while (!dec_op_valid) @(negedge clk);
    check(dec_op.desc.pad_mode == PAD_VALID_H_SAME_W,
          "asymmetric padding code was not preserved");
    expect_decoder_op(OP_DWCONV, ENG_NFU, 2020, 1'b0, 0);

    // Code 2 belongs only to the NFU spatial frontend.  A CIM spatial
    // descriptor and a non-spatial NFU descriptor must both fail at decode.
    raw = make_desc(OP_CONV2D, ENG_CIM, 1'b1, 4, 4, 5, 1, 101);
    raw.w0[19:18] = PAD_VALID_H_SAME_W;
    raw.w0[23:22] = 2'd2;
    raw.w0[25:24] = 2'd2;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_ENUM_ENGINE);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 4, 1, 1, 5);
    raw.w0[19:18] = PAD_VALID_H_SAME_W;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_ENUM_ENGINE);

    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 1, 1, 5);
    raw.w0[19:18] = PAD_ILLEGAL3;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_ENUM_ENGINE);

    // Normal BCResBlock F1 sources are legal only at H=1.  Cover both the
    // scalar PW path and a dilated temporal DW path.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 1, 1, 5);
    raw.w2[27:26] = BUF_F1_P0;
    raw.w2[29:28] = BUF_F1_P1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    while (!dec_op_valid) @(negedge clk);
    check((dec_op.desc.src_sel == BUF_F1_P0) &&
          (dec_op.desc.dst_sel == BUF_F1_P1),
          "legal F1 PW selectors were not preserved");
    expect_decoder_op(OP_PWCONV, ENG_NFU, 40, 1'b0, 0);

    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 1, 1, 9);
    raw.w0[17:16] = 2'd2;
    raw.w0[19:18] = PAD_SAME_ZERO;
    raw.w0[25:24] = 2'd1; // kernel_w=3
    raw.w2[27:26] = BUF_F1_P1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_op(OP_DWCONV, ENG_NFU, 36, 1'b0, 0);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w2[27:26] = BUF_F1_P0;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_SHAPE);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w2[29:28] = BUF_F1_P1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_SHAPE);

    // Keep decode and the executable NFU v1 capability set identical: the
    // real block reduces from ACT_DST, while RESADD's full-height f2 tensor is
    // also resident in an ACT buffer.  F1 remains legal for COPY/DW/PW at H=1.
    raw = make_desc(OP_AVGPOOL_H, ENG_NFU, 1'b1, 4, 4, 1, 1, 5);
    raw.w2[27:26] = BUF_F1_P0;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_GEOMETRY);

    raw = make_desc(OP_RESADD, ENG_NFU, 1'b1, 4, 4, 1, 1, 5);
    raw.w2[27:26] = BUF_F1_P1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_GEOMETRY);

    // SSN is legal for NFU operators that have an explicit output-row
    // coordinate. Four channels consume exactly 5*Cout=20 records, so base
    // 2028 exercises the v1.1 end-exclusive boundary (2028+20=2048).
    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 2, 2, 5);
    raw.w0[13]    = 1'b1;
    raw.w3[23:13] = 11'd2028;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    while (!dec_op_valid) @(negedge clk);
    check(dec_op.desc.fuse_ssn, "legal DW SSN flag was not preserved");
    check(dec_op.desc.param_base == 11'd2028,
          "legal DW SSN parameter base was not preserved");
    expect_decoder_op(OP_DWCONV, ENG_NFU, 40, 1'b0, 0);

    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 2, 2, 5);
    raw.w0[13]     = 1'b1;
    raw.w3[23:13] = 11'd2029;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_PARAMETER);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[12] = 1'b1;
    raw.w0[13] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_FLAGS);

    // FC has no output-row coordinate and CIM does not transport the NFU SSN
    // row metadata, so both combinations are rejected as flag/capability
    // mismatches even though the underlying engine/opcode pairs are legal.
    raw = make_desc(OP_FC, ENG_NFU, 1'b1, 4, 8, 1, 1, 1);
    raw.w0[13] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_FLAGS);

    raw = make_desc(OP_PWCONV, ENG_CIM, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[13] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_FLAGS);

    raw = make_desc(OP_DWCONV, ENG_CIM, 1'b1, 4, 4, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_ENUM_ENGINE);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[4:0] = 5'h1f;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_ENUM_ENGINE);

    // Reserved field rejection.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[31] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_RESERVED);

    // Mutually exclusive activation flags.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[14] = 1'b1;
    raw.w0[15] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_FLAGS);

    // swap_on_done requires a phase barrier.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[9] = 1'b1;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_FLAGS);

    // Zero shape and PW kernel mismatch.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 0, 8, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_SHAPE);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    raw.w0[23:22] = 2'd1; // kernel_h=3 is illegal for PW
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_GEOMETRY);

    // Both early-last and missing-final-last are rejected.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 2, 2, 5);
    issue_descriptor(raw, 7'd0, 7'd2, 1'b0);
    expect_decoder_error(DETAIL_LAST);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b0, 4, 8, 2, 2, 5);
    issue_descriptor(raw, 7'd1, 7'd2, 1'b0);
    expect_decoder_error(DETAIL_LAST);

    // Basic SPAD, weight, and parameter end-exclusive bounds.
    raw = make_desc(OP_COPY, ENG_NFU, 1'b1, 8, 8, 1, 1, 2);
    raw.w2[12:0] = 13'd8190;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_SPAD_RANGE);

    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 1, 1, 1);
    raw.w3[12:0] = 13'd8190;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_WEIGHT);

    // Dense weights are 16-byte aligned; depthwise weights are 4-byte aligned.
    raw = make_desc(OP_PWCONV, ENG_NFU, 1'b1, 4, 8, 1, 1, 1);
    raw.w3[12:0] = 13'd4;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_WEIGHT);

    raw = make_desc(OP_DWCONV, ENG_NFU, 1'b1, 4, 4, 1, 1, 1);
    raw.w3[12:0] = 13'd2;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_WEIGHT);

    raw = make_desc(OP_COPY, ENG_NFU, 1'b1, 8, 8, 1, 1, 1);
    raw.w3[23:13] = 11'd2041;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_error(DETAIL_PARAMETER);

    // AVGPOOL/GAP use one shared reciprocal record rather than Cout records.
    raw = make_desc(OP_AVGPOOL_H, ENG_NFU, 1'b1, 8, 8, 2, 1, 1);
    raw.w3[23:13] = 11'd2047;
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_op(OP_AVGPOOL_H, ENG_NFU, 8, 1'b0, 0);

    // Large legal tensor verifies the exact 17-bit output count calculation:
    // 101 * 10 * 32 = 32320, with exactly 8080 words per physical bank.
    raw = make_desc(OP_COPY, ENG_NFU, 1'b1, 32, 32, 10, 10, 101);
    issue_descriptor(raw, 7'd0, 7'd1, 1'b0);
    expect_decoder_op(OP_COPY, ENG_NFU, 32320, 1'b0, 0);

    // Direct dispatcher tests: all three legal routes remain stable while
    // blocked, and an impossible DW/CIM pair goes only to the error channel.
    exercise_dispatch_route(OP_NOP,    ENG_CTRL, 0, 7'd1);
    exercise_dispatch_route(OP_PWCONV, ENG_NFU,  1, 7'd2);
    exercise_dispatch_route(OP_PWCONV, ENG_CIM,  2, 7'd3);
    exercise_dispatch_route(OP_DWCONV, ENG_CIM,  3, 7'd4);

    repeat (3) @(posedge clk);
    if (failures == 0) begin
      $display("PASS: desc_fetch_decode/op_dispatcher unit tests");
      $finish;
    end
    $fatal(1, "FAIL: %0d checks failed", failures);
  end

endmodule
