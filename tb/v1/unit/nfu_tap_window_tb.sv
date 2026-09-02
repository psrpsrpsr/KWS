`timescale 1ns/1ps

module nfu_tap_window_tb;

  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_GEOMETRY = 8'h01;
  localparam logic [7:0] DETAIL_COORD    = 8'h02;
  localparam logic [7:0] DETAIL_TAP      = 8'h03;
  localparam logic [7:0] DETAIL_GROUP    = 8'h04;
  localparam logic [7:0] DETAIL_BOUNDS   = 8'h05;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;

  logic       req_valid;
  logic       req_ready;
  op_cmd_t    req_cmd;
  logic [6:0] output_w;
  logic [5:0] output_h;
  logic [3:0] channel_group;
  logic [4:0] tap_index;

  logic             rsp_valid;
  logic             rsp_ready;
  logic [15:0]      rsp_job_id;
  logic [6:0]       rsp_op_tag;
  logic [6:0]       rsp_desc_index;
  npu_buffer_e      src_buffer;
  logic [3:0]       lane_valid;
  logic [3:0]       padding_zero;
  logic [3:0]       spad_read_mask;
  logic [3:0][1:0]  src_bank;
  logic [3:0][12:0] src_addr;
  logic [3:0][12:0] weight_byte_index;
  logic [2:0]       tap_h;
  logic [2:0]       tap_w;
  logic signed [9:0] input_h;
  logic signed [9:0] input_w;
  logic             tap_last;

  logic             err_valid;
  logic             err_ready;
  npu_error_event_t err;

  nfu_tap_window dut (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .req_valid_i           (req_valid),
    .req_ready_o           (req_ready),
    .cmd_i                 (req_cmd),
    .output_w_i            (output_w),
    .output_h_i            (output_h),
    .channel_group_i       (channel_group),
    .tap_index_i           (tap_index),
    .rsp_valid_o           (rsp_valid),
    .rsp_ready_i           (rsp_ready),
    .rsp_job_id_o          (rsp_job_id),
    .rsp_op_tag_o          (rsp_op_tag),
    .rsp_desc_index_o      (rsp_desc_index),
    .src_buffer_o          (src_buffer),
    .lane_valid_o          (lane_valid),
    .padding_zero_o        (padding_zero),
    .spad_read_mask_o      (spad_read_mask),
    .src_bank_o            (src_bank),
    .src_addr_o            (src_addr),
    .weight_byte_index_o   (weight_byte_index),
    .tap_h_o               (tap_h),
    .tap_w_o               (tap_w),
    .input_h_o             (input_h),
    .input_w_o             (input_w),
    .tap_last_o            (tap_last),
    .err_valid_o           (err_valid),
    .err_ready_i           (err_ready),
    .err_o                 (err)
  );

  always #5 clk = ~clk;

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  function automatic op_cmd_t make_cmd(
    input npu_opcode_e opcode,
    input int unsigned cin,
    input int unsigned cout,
    input int unsigned hin,
    input int unsigned hout,
    input int unsigned width,
    input int unsigned kernel_h,
    input int unsigned kernel_w,
    input int unsigned dilation_log2,
    input npu_pad_e pad_mode,
    input logic stride_h_2,
    input logic stride_w_2,
    input int unsigned src_base
  );
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                 = 16'h521a;
      value.op_tag                 = 7'd37;
      value.desc_index             = 7'd23;
      value.desc.opcode            = opcode;
      value.desc.engine            = ENG_NFU;
      value.desc.src_sel           = BUF_ACT_SRC;
      value.desc.cin               = cin[5:0];
      value.desc.cout              = cout[5:0];
      value.desc.hin               = hin[5:0];
      value.desc.hout              = hout[5:0];
      value.desc.width             = width[6:0];
      value.desc.kernel_h          = kernel_h[2:0];
      value.desc.kernel_w          = kernel_w[2:0];
      value.desc.dilation_log2     = dilation_log2[1:0];
      value.desc.pad_mode          = pad_mode;
      value.desc.stride_h_2        = stride_h_2;
      value.desc.stride_w_2        = stride_w_2;
      value.desc.src_base          = src_base[12:0];
      value.desc.weight_base       = 13'd128;
      return value;
    end
  endfunction

  task automatic issue_request(
    input op_cmd_t command,
    input int unsigned w_value,
    input int unsigned h_value,
    input int unsigned group_value,
    input int unsigned tap_value
  );
    begin
      @(negedge clk);
      while (!req_ready) begin
        @(negedge clk);
      end
      req_cmd       = command;
      output_w      = w_value[6:0];
      output_h      = h_value[5:0];
      channel_group = group_value[3:0];
      tap_index     = tap_value[4:0];
      req_valid     = 1'b1;
      @(posedge clk);
      #1;
      req_valid = 1'b0;
    end
  endtask

  task automatic expect_normal;
    begin
      check(rsp_valid && !err_valid, "request did not produce a normal response");
      check((rsp_job_id == 16'h521a) && (rsp_op_tag == 7'd37) &&
            (rsp_desc_index == 7'd23), "normal response metadata mismatch");
    end
  endtask

  task automatic release_normal;
    begin
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      rsp_ready = 1'b0;
      check(!rsp_valid && !err_valid, "normal response did not retire");
    end
  endtask

  task automatic expect_error(
    input npu_error_e code,
    input logic [7:0] detail
  );
    begin
      check(err_valid && !rsp_valid, "illegal request did not select error channel");
      check(err.code == code, "error code mismatch");
      check(err.detail == detail, "error detail mismatch");
      check((err.desc_index == 7'd23) &&
            (err.controller_state == CTRL_RUN), "error metadata mismatch");
    end
  endtask

  task automatic release_error;
    begin
      @(negedge clk);
      err_ready = 1'b1;
      @(posedge clk);
      #1;
      err_ready = 1'b0;
      check(!rsp_valid && !err_valid, "error response did not retire");
    end
  endtask

  initial begin
    op_cmd_t command;
    logic [3:0][12:0] held_addr;
    logic [3:0][12:0] held_weight;
    logic [3:0] held_lane_valid;
    logic [3:0] held_padding;

    clk           = 1'b0;
    rst_n         = 1'b0;
    flush         = 1'b0;
    failures      = 0;
    req_valid     = 1'b0;
    req_cmd       = '0;
    output_w      = '0;
    output_h      = '0;
    channel_group = '0;
    tap_index     = '0;
    rsp_ready     = 1'b0;
    err_ready     = 1'b0;

    repeat (3) @(posedge clk);
    #1;
    check(!req_ready && !rsp_valid && !err_valid,
          "ready/valid must be reset-gated");
    @(negedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    #1;
    check(req_ready, "empty tap-window slot must accept a request");

    // Dense 1x1: WHC address and Cin=6 tail.  channel_group is the input
    // channel group, and weight indices are k within one W[oc][k] row.
    command = make_cmd(OP_CONV2D, 6, 8, 3, 3, 5, 1, 1, 0,
                       PAD_VALID, 1'b0, 1'b0, 100);
    issue_request(command, 4, 2, 1, 0);
    expect_normal();
    check(src_buffer == BUF_ACT_SRC, "source buffer echo mismatch");
    check(lane_valid == 4'b0011, "dense Cin tail mask mismatch");
    check((padding_zero == 4'b0000) && (spad_read_mask == 4'b0011),
          "dense read/padding masks mismatch");
    check((src_bank[0] == 0) && (src_bank[1] == 1),
          "dense bank mapping mismatch");
    check((src_addr[0] == 13'd129) && (src_addr[1] == 13'd129),
          "dense WHC bank-local address mismatch");
    check((weight_byte_index[0] == 13'd4) &&
          (weight_byte_index[1] == 13'd5),
          "dense 1x1 K index mismatch");
    check((input_h == 2) && (input_w == 4) && tap_last,
          "dense 1x1 coordinate/tap-last mismatch");

    // Hold the response for three cycles: payload must remain stable and no
    // additional request may overwrite it.
    held_addr       = src_addr;
    held_weight     = weight_byte_index;
    held_lane_valid = lane_valid;
    held_padding    = padding_zero;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(rsp_valid && !req_ready, "backpressured slot lost valid/exposed ready");
      check((src_addr == held_addr) &&
            (weight_byte_index == held_weight) &&
            (lane_valid == held_lane_valid) &&
            (padding_zero == held_padding),
            "backpressured tap payload changed");
    end
    release_normal();

    // Both stride encodings are implemented.  Wout is derived internally;
    // with Win=5, K=1, S=2 it is three, so output w=2 reads input w=4.
    command = make_cmd(OP_CONV2D, 4, 4, 3, 3, 5, 1, 1, 0,
                       PAD_VALID, 1'b0, 1'b1, 7);
    issue_request(command, 2, 2, 0, 0);
    expect_normal();
    check((input_h == 2) && (input_w == 4), "stride-W=2 coordinate mismatch");
    check(src_addr[0] == 13'd21, "stride-W=2 WHC address mismatch");
    release_normal();

    // VALID 3x1, stride-H=2: Hout=(5-3)/2+1=2.  Tap 2 of output h=1
    // maps to input h=4.  This also exercises dilation=1.
    command = make_cmd(OP_CONV2D, 5, 8, 5, 2, 4, 3, 1, 0,
                       PAD_VALID, 1'b1, 1'b0, 100);
    issue_request(command, 2, 1, 1, 2);
    expect_normal();
    check((tap_h == 2) && (tap_w == 0) && tap_last,
          "3x1 tap decode mismatch");
    check((input_h == 4) && (input_w == 2),
          "VALID stride-H=2 coordinate mismatch");
    check((lane_valid == 4'b0001) && (src_addr[0] == 13'd129),
          "3x1 tail/address mismatch");
    check(weight_byte_index[0] == 13'd14,
          "3x1 flattened K index mismatch");
    release_normal();

    // SAME_ZERO 3x1, dilation=4: the top tap at h=0 is padding and must
    // produce zero without a SPAD request.
    command = make_cmd(OP_DWCONV, 4, 4, 9, 9, 3, 3, 1, 2,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 20);
    issue_request(command, 1, 0, 0, 0);
    expect_normal();
    check((input_h == -4) && (input_w == 1),
          "dilation=4 SAME origin mismatch");
    check((lane_valid == 4'b1111) && (padding_zero == 4'b1111) &&
          (spad_read_mask == 4'b0000), "padding-zero suppression mismatch");
    check(src_addr == '0, "padding lane leaked a SPAD address");
    release_normal();

    // 1x3 time path at maximum dilation=8.  The three taps select -8/0/+8
    // around the output coordinate, matching the 17-column history contract.
    command = make_cmd(OP_DWCONV, 4, 4, 1, 1, 17, 1, 3, 3,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 30);
    issue_request(command, 0, 0, 0, 0);
    expect_normal();
    check((tap_h == 0) && (tap_w == 0) && (input_w == -8) &&
          (padding_zero == 4'b1111), "dilation=8 left tap mismatch");
    release_normal();

    issue_request(command, 8, 0, 0, 0);
    expect_normal();
    check((input_w == 0) && (src_addr[0] == 13'd30),
          "dilation=8 history start address mismatch");
    release_normal();

    issue_request(command, 8, 0, 0, 2);
    expect_normal();
    check((tap_w == 2) && (input_w == 16) && tap_last,
          "dilation=8 right tap mismatch");
    check(src_addr[0] == 13'd46, "dilation=8 history end address mismatch");
    release_normal();

    // SAME 5x5 at dilation=2.  Tap 24 from center (4,4) reaches (8,8).
    command = make_cmd(OP_CONV2D, 4, 4, 9, 9, 9, 5, 5, 1,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 4, 4, 0, 24);
    expect_normal();
    check((tap_h == 4) && (tap_w == 4) &&
          (input_h == 8) && (input_w == 8) && tap_last,
          "5x5 dilation=2 tap decode mismatch");
    check(src_addr[0] == 13'd80, "5x5 dilation=2 address mismatch");
    check((weight_byte_index[0] == 13'd96) &&
          (weight_byte_index[3] == 13'd99),
          "5x5 dense K index mismatch");
    release_normal();

    // Classifier DW5x5 uses VALID height and SAME width.  The first tap at
    // W=0 is horizontal padding even though H=0 is a real input row.
    command = make_cmd(OP_DWCONV, 20, 20, 5, 1, 101, 5, 5, 0,
                       PAD_VALID_H_SAME_W, 1'b0, 1'b0, 100);
    issue_request(command, 0, 0, 0, 0);
    expect_normal();
    check((input_h == 0) && (input_w == -2),
          "VALID-H/SAME-W origin mismatch");
    check((lane_valid == 4'b1111) && (padding_zero == 4'b1111) &&
          (spad_read_mask == 4'b0000),
          "VALID-H/SAME-W left padding was not suppressed");
    release_normal();

    // The center-width tap reaches the first real pixel.  Five channel groups
    // encode C=20, and the DW tap-major K index begins at 2*20.
    issue_request(command, 0, 0, 0, 2);
    expect_normal();
    check((input_h == 0) && (input_w == 0) &&
          (src_addr[0] == 13'd100),
          "VALID-H/SAME-W first real pixel address mismatch");
    check((weight_byte_index[0] == 13'd40) &&
          (weight_byte_index[3] == 13'd43),
          "VALID-H/SAME-W DW weight index mismatch");
    release_normal();

    // Generic 3x3 is legal in the descriptor ABI.  Tap 8 is (2,2), and
    // input channel group 1 begins at flattened K index 8*6+4.
    command = make_cmd(OP_CONV2D, 6, 8, 5, 5, 5, 3, 3, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 100);
    issue_request(command, 2, 2, 1, 8);
    expect_normal();
    check((tap_h == 2) && (tap_w == 2) && tap_last,
          "3x3 tap decode mismatch");
    check((input_h == 3) && (input_w == 3) &&
          (src_addr[0] == 13'd137), "3x3 address mismatch");
    check((lane_valid == 4'b0011) &&
          (weight_byte_index[0] == 13'd52) &&
          (weight_byte_index[1] == 13'd53),
          "3x3 Cin-tail K index mismatch");
    release_normal();

    // Asymmetric 5x3 exercises the final threshold in the width-three tap
    // decoder.  Tap 14 is (4,2), not an alias of an earlier row.
    command = make_cmd(OP_DWCONV, 5, 5, 7, 7, 5, 5, 3, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 50);
    issue_request(command, 2, 3, 1, 14);
    expect_normal();
    check((tap_h == 4) && (tap_w == 2) && tap_last,
          "5x3 final tap decode mismatch");
    check((input_h == 5) && (input_w == 3) &&
          (src_addr[0] == 13'd103), "5x3 address mismatch");
    check((lane_valid == 4'b0001) &&
          (weight_byte_index[0] == 13'd74),
          "5x3 DW tail K index mismatch");
    release_normal();

    // Complete the nine-combination kernel matrix at each remaining final
    // tap.  These checks guard the explicit threshold decoder against row
    // aliasing without introducing division/modulo into RTL.
    command = make_cmd(OP_DWCONV, 4, 4, 5, 5, 5, 1, 5, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 2, 2, 0, 4);
    expect_normal();
    check((tap_h == 0) && (tap_w == 4) && tap_last &&
          (input_h == 2) && (input_w == 4) &&
          (src_addr[0] == 13'd22) &&
          (weight_byte_index[0] == 13'd16),
          "1x5 final tap mismatch");
    release_normal();

    command = make_cmd(OP_DWCONV, 4, 4, 5, 5, 5, 5, 1, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 2, 2, 0, 4);
    expect_normal();
    check((tap_h == 4) && (tap_w == 0) && tap_last &&
          (input_h == 4) && (input_w == 2) &&
          (src_addr[0] == 13'd14) &&
          (weight_byte_index[0] == 13'd16),
          "5x1 final tap mismatch");
    release_normal();

    command = make_cmd(OP_DWCONV, 4, 4, 5, 5, 5, 3, 5, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 2, 2, 0, 14);
    expect_normal();
    check((tap_h == 2) && (tap_w == 4) && tap_last &&
          (input_h == 3) && (input_w == 4) &&
          (src_addr[0] == 13'd23) &&
          (weight_byte_index[0] == 13'd56),
          "3x5 final tap mismatch");
    release_normal();

    // VALID 5x5: Win=Hin=7 produces a 3x3 output domain.  This case proves
    // the standalone unit is not limited to SAME padding.
    command = make_cmd(OP_CONV2D, 4, 4, 7, 3, 7, 5, 5, 0,
                       PAD_VALID, 1'b0, 1'b0, 0);
    issue_request(command, 2, 2, 0, 24);
    expect_normal();
    check((input_h == 6) && (input_w == 6) && (src_addr[0] == 13'd48),
          "VALID 5x5 bottom-right address mismatch");
    release_normal();

    // DW tail uses the same tap-major byte index, but the consumer can add
    // weight_base directly because each lane is its own output channel.
    command = make_cmd(OP_DWCONV, 6, 6, 1, 1, 5, 1, 3, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 10);
    issue_request(command, 2, 0, 1, 2);
    expect_normal();
    check((lane_valid == 4'b0011) && (padding_zero == 0),
          "DW channel tail mask mismatch");
    check((src_addr[0] == 13'd17) && (src_addr[1] == 13'd17),
          "DW tail SPAD address mismatch");
    check((weight_byte_index[0] == 13'd16) &&
          (weight_byte_index[1] == 13'd17),
          "DW tap-major weight index mismatch");
    release_normal();

    // Illegal geometry: decoded kernels are exactly 1/3/5 in each dimension.
    command = make_cmd(OP_CONV2D, 4, 4, 5, 4, 5, 2, 3, 0,
                       PAD_VALID, 1'b0, 1'b0, 0);
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);
    release_error();

    // Illegal DW geometry: depthwise requires Cin=Cout.
    command = make_cmd(OP_DWCONV, 4, 5, 5, 5, 5, 3, 1, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);
    release_error();

    // The asymmetric code is legal only on the NFU spatial route, and code 3
    // remains reserved in ABI v1.2.
    command = make_cmd(OP_DWCONV, 4, 4, 5, 1, 5, 5, 5, 0,
                       PAD_VALID_H_SAME_W, 1'b0, 1'b0, 0);
    command.desc.engine = ENG_CIM;
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);
    release_error();

    command.desc.engine = ENG_NFU;
    command.desc.pad_mode = PAD_ILLEGAL3;
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);
    release_error();

    // Descriptor Hout must agree with the convolution equation.
    command = make_cmd(OP_CONV2D, 4, 4, 5, 3, 4, 3, 1, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);
    release_error();

    // Coordinate, tap and channel-group ranges have distinct diagnostics.
    command = make_cmd(OP_CONV2D, 4, 4, 3, 3, 5, 1, 1, 0,
                       PAD_VALID, 1'b0, 1'b1, 0);
    issue_request(command, 3, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_COORD);
    release_error();

    command = make_cmd(OP_DWCONV, 4, 4, 1, 1, 5, 1, 3, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 2, 0, 0, 3);
    expect_error(NPU_ERR_NFU, DETAIL_TAP);
    release_error();

    command = make_cmd(OP_DWCONV, 6, 6, 1, 1, 5, 1, 3, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    issue_request(command, 2, 0, 2, 1);
    expect_error(NPU_ERR_NFU, DETAIL_GROUP);
    release_error();

    // A legal non-padding coordinate that exceeds the bank-local ACT depth is
    // a runtime SPAD_BOUNDS fault rather than a descriptor geometry fault.
    command = make_cmd(OP_CONV2D, 4, 4, 1, 1, 2, 1, 1, 0,
                       PAD_VALID, 1'b0, 1'b0, 8191);
    issue_request(command, 1, 0, 0, 0);
    expect_error(NPU_ERR_SPAD_BOUNDS, DETAIL_BOUNDS);
    check(err.address == 64'd8192, "SPAD bounds address mismatch");
    release_error();

    // F1 is a legal H=1 spatial source.  A 1x3 DW at dilation=2 uses the
    // CxW P-buffer address directly; tap 2 at output W=4 reads W=6.
    command = make_cmd(OP_DWCONV, 4, 4, 1, 1, 9, 1, 3, 1,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 20);
    command.desc.src_sel = BUF_F1_P1;
    issue_request(command, 4, 0, 0, 2);
    expect_normal();
    check((src_buffer == BUF_F1_P1) && (input_h == 0) &&
          (input_w == 6) && (src_addr[0] == 13'd26) && tap_last,
          "F1 DW1x3 dilation address mismatch");
    release_normal();

    // P tensors cannot claim a full-height spatial source.
    command = make_cmd(OP_DWCONV, 4, 4, 3, 3, 1, 3, 1, 0,
                       PAD_SAME_ZERO, 1'b0, 1'b0, 0);
    command.desc.src_sel = BUF_F1_P0;
    issue_request(command, 0, 0, 0, 0);
    expect_error(NPU_ERR_NFU, DETAIL_GEOMETRY);

    // flush_i must discard a stalled error and restore a clean request slot.
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    check(!rsp_valid && !err_valid && !req_ready,
          "flush did not synchronously suppress the occupied slot");
    @(negedge clk);
    flush = 1'b0;
    @(posedge clk);
    #1;
    check(req_ready && !rsp_valid && !err_valid,
          "tap-window did not recover after flush");

    if (failures != 0) begin
      $fatal(1, "nfu_tap_window_tb failed with %0d error(s)", failures);
    end
    $display("nfu_tap_window_tb PASS");
    $finish;
  end

endmodule
