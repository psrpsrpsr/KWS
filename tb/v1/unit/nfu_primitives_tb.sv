`timescale 1ns/1ps

module nfu_primitives_tb;

  import kws_npu_pkg::*;

  localparam logic [2:0] MODE_DOT_MAC     = 3'd0;
  localparam logic [2:0] MODE_VECTOR_ADD  = 3'd1;
  localparam logic [2:0] MODE_VECTOR_MAX  = 3'd2;
  localparam logic [2:0] MODE_VECTOR_COPY = 3'd3;
  localparam logic [2:0] MODE_REDUCE_SUM  = 3'd4;
  localparam logic [2:0] MODE_REDUCE_AVG  = 3'd5;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;
  integer packet;
  integer lane;

  logic             agu_cmd_valid;
  logic             agu_cmd_ready;
  op_cmd_t          agu_cmd;
  logic             agu_meta_valid;
  logic             agu_meta_ready;
  logic [15:0]      agu_job_id;
  logic [6:0]       agu_op_tag;
  logic [6:0]       agu_desc_index;
  logic [6:0]       agu_w;
  logic [5:0]       agu_h;
  logic [5:0]       agu_c_base;
  logic [3:0]       agu_lane_valid;
  logic             agu_group_start;
  logic             agu_group_last;
  logic [3:0][1:0]  agu_src_buffer;
  logic [3:0][1:0]  agu_src_bank;
  logic [3:0][12:0] agu_src_addr;
  logic [3:0]       agu_src_in_bounds;
  logic [3:0][1:0]  agu_dst_buffer;
  logic [3:0][1:0]  agu_dst_bank;
  logic [3:0][12:0] agu_dst_addr;
  logic [3:0][1:0]  agu_aux_buffer;
  logic [3:0][1:0]  agu_aux_bank;
  logic [3:0][12:0] agu_aux_addr;
  logic signed [9:0] agu_tap_origin_h;
  logic signed [9:0] agu_tap_origin_w;
  logic [2:0]       agu_tap_kernel_h;
  logic [2:0]       agu_tap_kernel_w;
  logic [1:0]       agu_tap_dilation;
  logic             agu_err_valid;
  logic             agu_err_ready;
  npu_error_event_t agu_err;

  logic             alu_cmd_valid;
  logic             alu_cmd_ready;
  logic [15:0]      alu_cmd_job_id;
  logic [6:0]       alu_cmd_op_tag;
  logic [6:0]       alu_cmd_desc_index;
  logic [2:0]       alu_cmd_mode;
  logic             alu_cmd_group_start;
  logic             alu_cmd_group_last;
  logic [3:0]       alu_cmd_lane_valid;
  logic [3:0][23:0] alu_cmd_a;
  logic [3:0][7:0]  alu_cmd_weight;
  logic [3:0][23:0] alu_cmd_b;
  logic [3:0][23:0] alu_cmd_c;
  logic             alu_cmd_use_c;
  logic             alu_result_valid;
  logic             alu_result_ready;
  logic [15:0]      alu_result_job_id;
  logic [6:0]       alu_result_op_tag;
  logic [6:0]       alu_result_desc_index;
  logic [2:0]       alu_result_mode;
  logic [3:0]       alu_result_lane_valid;
  logic [3:0][39:0] alu_result_data;
  logic             alu_err_valid;
  logic             alu_err_ready;
  npu_error_event_t alu_err;

  nfu_agu u_agu (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .cmd_valid_i           (agu_cmd_valid),
    .cmd_ready_o           (agu_cmd_ready),
    .cmd_i                 (agu_cmd),
    .meta_valid_o          (agu_meta_valid),
    .meta_ready_i          (agu_meta_ready),
    .meta_job_id_o         (agu_job_id),
    .meta_op_tag_o         (agu_op_tag),
    .meta_desc_index_o     (agu_desc_index),
    .meta_w_o              (agu_w),
    .meta_h_o              (agu_h),
    .meta_c_base_o         (agu_c_base),
    .lane_valid_o          (agu_lane_valid),
    .group_start_o         (agu_group_start),
    .group_last_o          (agu_group_last),
    .src_buffer_o          (agu_src_buffer),
    .src_bank_o            (agu_src_bank),
    .src_addr_o            (agu_src_addr),
    .src_in_bounds_o       (agu_src_in_bounds),
    .dst_buffer_o          (agu_dst_buffer),
    .dst_bank_o            (agu_dst_bank),
    .dst_addr_o            (agu_dst_addr),
    .aux_buffer_o          (agu_aux_buffer),
    .aux_bank_o            (agu_aux_bank),
    .aux_addr_o            (agu_aux_addr),
    .tap_origin_h_o        (agu_tap_origin_h),
    .tap_origin_w_o        (agu_tap_origin_w),
    .tap_kernel_h_o        (agu_tap_kernel_h),
    .tap_kernel_w_o        (agu_tap_kernel_w),
    .tap_dilation_log2_o   (agu_tap_dilation),
    .err_valid_o           (agu_err_valid),
    .err_ready_i           (agu_err_ready),
    .err_o                 (agu_err)
  );

  vector_reduce_alu u_alu (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .cmd_valid_i           (alu_cmd_valid),
    .cmd_ready_o           (alu_cmd_ready),
    .cmd_job_id_i          (alu_cmd_job_id),
    .cmd_op_tag_i          (alu_cmd_op_tag),
    .cmd_desc_index_i      (alu_cmd_desc_index),
    .cmd_mode_i            (alu_cmd_mode),
    .cmd_group_start_i     (alu_cmd_group_start),
    .cmd_group_last_i      (alu_cmd_group_last),
    .cmd_lane_valid_i      (alu_cmd_lane_valid),
    .cmd_a_i               (alu_cmd_a),
    .cmd_weight_i          (alu_cmd_weight),
    .cmd_b_i               (alu_cmd_b),
    .cmd_c_i               (alu_cmd_c),
    .cmd_use_c_i           (alu_cmd_use_c),
    .result_valid_o        (alu_result_valid),
    .result_ready_i        (alu_result_ready),
    .result_job_id_o       (alu_result_job_id),
    .result_op_tag_o       (alu_result_op_tag),
    .result_desc_index_o   (alu_result_desc_index),
    .result_mode_o         (alu_result_mode),
    .result_lane_valid_o   (alu_result_lane_valid),
    .result_data_o         (alu_result_data),
    .err_valid_o           (alu_err_valid),
    .err_ready_i           (alu_err_ready),
    .err_o                 (alu_err)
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

  function automatic op_cmd_t make_agu_cmd(
    input npu_opcode_e opcode,
    input logic role_is_b,
    input npu_buffer_e src_sel,
    input npu_buffer_e dst_sel,
    input npu_buffer_e aux_sel,
    input int unsigned src_base,
    input int unsigned dst_base,
    input int unsigned cin,
    input int unsigned cout,
    input int unsigned hin,
    input int unsigned hout,
    input int unsigned width
  );
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                = 16'h4b57;
      value.op_tag                = 7'd9;
      value.desc_index            = 7'd9;
      value.src_role_is_b         = role_is_b;
      value.desc.opcode           = opcode;
      value.desc.engine           = ENG_NFU;
      value.desc.src_sel          = src_sel;
      value.desc.dst_sel          = dst_sel;
      value.desc.aux_sel          = aux_sel;
      value.desc.src_base         = src_base[12:0];
      value.desc.dst_base         = dst_base[12:0];
      value.desc.cin              = cin[5:0];
      value.desc.cout             = cout[5:0];
      value.desc.hin              = hin[5:0];
      value.desc.hout             = hout[5:0];
      value.desc.width            = width[6:0];
      value.desc.kernel_h         = 3'd1;
      value.desc.kernel_w         = 3'd1;
      value.desc.pad_mode         = PAD_VALID;
      value.expected_output_count = (width * hout * cout);
      return value;
    end
  endfunction

  task automatic send_agu_command(input op_cmd_t value);
    begin
      @(negedge clk);
      agu_cmd       = value;
      agu_cmd_valid = 1'b1;
      do begin
        @(posedge clk);
      end while (!agu_cmd_ready);
      #1;
      agu_cmd_valid = 1'b0;
    end
  endtask

  task automatic accept_agu_meta;
    begin
      @(negedge clk);
      agu_meta_ready = 1'b1;
      @(posedge clk);
      #1;
      agu_meta_ready = 1'b0;
    end
  endtask

  task automatic wait_agu_meta;
    integer timeout;
    begin
      timeout = 0;
      while (!agu_meta_valid && (timeout < 30)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(agu_meta_valid, "AGU metadata timeout");
      check(!agu_err_valid, "AGU raised error with metadata");
    end
  endtask

  task automatic send_alu_command(
    input logic [2:0] mode,
    input logic group_start,
    input logic group_last,
    input logic [3:0] lane_mask
  );
    begin
      @(negedge clk);
      alu_cmd_mode        = mode;
      alu_cmd_group_start = group_start;
      alu_cmd_group_last  = group_last;
      alu_cmd_lane_valid  = lane_mask;
      alu_cmd_valid       = 1'b1;
      do begin
        @(posedge clk);
      end while (!alu_cmd_ready);
      #1;
      alu_cmd_valid = 1'b0;
    end
  endtask

  task automatic wait_alu_result;
    integer timeout;
    begin
      timeout = 0;
      while (!alu_result_valid && (timeout < 30)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(alu_result_valid, "ALU result timeout");
      check(!alu_err_valid, "ALU result and error asserted together");
    end
  endtask

  task automatic accept_alu_result;
    begin
      @(negedge clk);
      alu_result_ready = 1'b1;
      @(posedge clk);
      #1;
      alu_result_ready = 1'b0;
    end
  endtask

  initial begin
    op_cmd_t command;
    logic [3:0][12:0] src_snapshot;
    logic [3:0][12:0] dst_snapshot;
    logic [3:0] lane_snapshot;
    logic [3:0][39:0] result_snapshot;
    npu_error_event_t error_snapshot;

    clk                 = 1'b0;
    rst_n               = 1'b0;
    flush               = 1'b0;
    failures            = 0;
    agu_cmd_valid       = 1'b0;
    agu_cmd             = '0;
    agu_meta_ready      = 1'b0;
    agu_err_ready       = 1'b0;
    alu_cmd_valid       = 1'b0;
    alu_cmd_job_id      = 16'h1234;
    alu_cmd_op_tag      = 7'd6;
    alu_cmd_desc_index  = 7'd6;
    alu_cmd_mode        = '0;
    alu_cmd_group_start = 1'b0;
    alu_cmd_group_last  = 1'b0;
    alu_cmd_lane_valid  = '0;
    alu_cmd_a           = '0;
    alu_cmd_weight      = '0;
    alu_cmd_b           = '0;
    alu_cmd_c           = '0;
    alu_cmd_use_c       = 1'b0;
    alu_result_ready    = 1'b0;
    alu_err_ready       = 1'b0;

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // ACT A -> B COPY: W=2, H=2, C=6.  Eight packets prove WHC order,
    // tail-lane mask, bank mapping, and monotonically contiguous addresses.
    command = make_agu_cmd(OP_COPY, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 100, 200, 6, 6, 2, 2, 2);
    send_agu_command(command);
    for (packet = 0; packet < 8; packet = packet + 1) begin
      wait_agu_meta();
      check(agu_w == (packet / 4), "AGU W order mismatch");
      check(agu_h == ((packet / 2) % 2), "AGU H order mismatch");
      check(agu_c_base == ((packet % 2) * 4), "AGU C-group order mismatch");
      check(agu_lane_valid == ((packet % 2) ? 4'b0011 : 4'b1111),
            "AGU tail lane mask mismatch");
      check(agu_group_start == (packet == 0), "AGU group_start mismatch");
      check(agu_group_last == (packet == 7), "AGU group_last mismatch");
      check((agu_src_buffer[0] == 0) && (agu_dst_buffer[0] == 1),
            "logical A/B role resolution mismatch");
      check((agu_src_addr[0] == (100 + packet)) &&
            (agu_dst_addr[0] == (200 + packet)), "ACT address order mismatch");
      check((agu_src_bank[0] == 0) && (agu_src_bank[1] == 1) &&
            (agu_src_bank[2] == 2) && (agu_src_bank[3] == 3),
            "AGU bank striping mismatch");

      if (packet == 0) begin
        src_snapshot  = agu_src_addr;
        dst_snapshot  = agu_dst_addr;
        lane_snapshot = agu_lane_valid;
        repeat (3) begin
          @(posedge clk);
          #1;
          check(agu_meta_valid, "AGU valid dropped under backpressure");
          check((agu_src_addr === src_snapshot) &&
                (agu_dst_addr === dst_snapshot) &&
                (agu_lane_valid === lane_snapshot),
                "AGU metadata changed under backpressure");
        end
      end
      accept_agu_meta();
    end

    // Role is intentionally not resolved in the AGU.  The SPAD is the sole
    // role decoder, so architectural selectors stay SRC/DST at this boundary.
    command = make_agu_cmd(OP_COPY, 1'b1, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 1, 2, 4, 4, 1, 1, 1);
    send_agu_command(command);
    wait_agu_meta();
    check((agu_src_buffer[0] == BUF_ACT_SRC) &&
          (agu_dst_buffer[0] == BUF_ACT_DST),
          "AGU unexpectedly resolved the role bit");
    accept_agu_meta();

    // P buffers always use H=1 and retain their physical selector.
    command = make_agu_cmd(OP_COPY, 1'b0, BUF_F1_P0, BUF_F1_P1,
                           BUF_ACT_SRC, 10, 20, 4, 4, 1, 1, 2);
    send_agu_command(command);
    for (packet = 0; packet < 2; packet = packet + 1) begin
      wait_agu_meta();
      check((agu_src_buffer[0] == 2) && (agu_dst_buffer[0] == 3),
            "F1 selector mapping mismatch");
      check((agu_src_addr[0] == (10 + packet)) &&
            (agu_dst_addr[0] == (20 + packet)), "F1 address mismatch");
      accept_agu_meta();
    end

    // Dense PW emits output-channel groups in commit order while its src
    // metadata remains at input-channel group zero for downstream K gather.
    command = make_agu_cmd(OP_PWCONV, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 30, 40, 4, 8, 1, 1, 1);
    send_agu_command(command);
    for (packet = 0; packet < 2; packet = packet + 1) begin
      wait_agu_meta();
      check((agu_src_addr[0] == 30) && (agu_dst_addr[0] == (40 + packet)),
            "PW source-gather/destination order mismatch");
      check(agu_c_base == (packet * 4), "PW output group mismatch");
      accept_agu_meta();
    end

    // The Normal BCResBlock height-reduced branch keeps its PW tensor in P0.
    // With H=1, source rows advance only at the W boundary and are replayed
    // for every output-channel group.
    command = make_agu_cmd(OP_PWCONV, 1'b0, BUF_F1_P0, BUF_F1_P1,
                           BUF_ACT_SRC, 70, 80, 4, 8, 1, 1, 2);
    send_agu_command(command);
    for (packet = 0; packet < 4; packet = packet + 1) begin
      wait_agu_meta();
      check((agu_src_buffer[0] == BUF_F1_P0) &&
            (agu_dst_buffer[0] == BUF_F1_P1),
            "F1 PW selector mismatch");
      check((agu_src_addr[0] == (70 + (packet >> 1))) &&
            (agu_dst_addr[0] == (80 + packet)),
            "F1 PW CxW source/destination address mismatch");
      check(agu_c_base == ((packet & 1) * 4),
            "F1 PW output group mismatch");
      accept_agu_meta();
    end

    // RESADD reads full-H f2 from ACT and broadcasts H=1 f1 from F1.  The ABI
    // has no aux_base, so the auxiliary buffer intentionally shares src_base.
    command = make_agu_cmd(OP_RESADD, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_F1_P0, 50, 60, 4, 4, 2, 2, 1);
    send_agu_command(command);
    for (packet = 0; packet < 2; packet = packet + 1) begin
      wait_agu_meta();
      check((agu_src_addr[0] == (50 + packet)) &&
            (agu_dst_addr[0] == (60 + packet)), "RESADD full-H address mismatch");
      check((agu_aux_buffer[0] == 2) && (agu_aux_addr[0] == 50),
            "RESADD F1 broadcast address mismatch");
      accept_agu_meta();
    end

    // DW 3x1 SAME: this primitive supplies first-tap origin/address only.
    // The first origin is padding, followed by source H=0 and H=1.
    command = make_agu_cmd(OP_DWCONV, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 100, 200, 4, 4, 3, 3, 1);
    command.desc.kernel_h = 3'd3;
    command.desc.pad_mode = PAD_SAME_ZERO;
    send_agu_command(command);
    for (packet = 0; packet < 3; packet = packet + 1) begin
      wait_agu_meta();
      check(agu_tap_origin_h == (packet - 1), "DW tap origin H mismatch");
      check((agu_tap_origin_w == 0) && (agu_tap_kernel_h == 3) &&
            (agu_tap_kernel_w == 1) && (agu_tap_dilation == 0),
            "DW frozen tap metadata mismatch");
      if (packet == 0) begin
        check(agu_src_in_bounds == 0, "padding tap attempted an SPAD read");
      end else begin
        check(agu_src_in_bounds == 4'hf, "valid DW tap suppressed");
        check(agu_src_addr[0] == (99 + packet), "DW first-tap address mismatch");
      end
      check(agu_dst_addr[0] == (200 + packet), "DW destination address mismatch");
      accept_agu_meta();
    end

    // Runtime source overflow: packet zero is legal at 8191, packet one must
    // stop metadata and report a stable SPAD_BOUNDS event.
    command = make_agu_cmd(OP_COPY, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 8191, 0, 4, 4, 1, 1, 2);
    send_agu_command(command);
    wait_agu_meta();
    check(agu_src_addr[0] == 8191, "last legal SPAD word mismatch");
    accept_agu_meta();
    while (!agu_err_valid) @(negedge clk);
    check(!agu_meta_valid, "out-of-range group produced metadata");
    check((agu_err.code == NPU_ERR_SPAD_BOUNDS) &&
          (agu_err.controller_state == CTRL_RUN), "wrong AGU bounds error");
    check(agu_err.address == 64'd8192, "AGU error address mismatch");
    error_snapshot = agu_err;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(agu_err_valid && (agu_err === error_snapshot),
            "AGU error changed under backpressure");
    end
    // Flush is synchronous and suppresses the currently blocked error in the
    // assertion cycle.  A subsequent command must start from fresh AGU state.
    @(negedge clk);
    flush = 1'b1;
    #1;
    check(!agu_err_valid && !agu_meta_valid && !agu_cmd_ready,
          "AGU exposed ready/valid while flush was asserted");
    @(posedge clk);
    #1;
    check(!u_agu.running_q && (u_agu.cmd_q == '0),
          "AGU command state survived flush");
    @(negedge clk);
    flush = 1'b0;
    #1;
    check(agu_cmd_ready && !agu_err_valid && !agu_meta_valid,
          "AGU did not return cleanly after flush");
    command = make_agu_cmd(OP_COPY, 1'b0, BUF_ACT_SRC, BUF_ACT_DST,
                           BUF_ACT_SRC, 77, 88, 4, 4, 1, 1, 1);
    command.job_id     = 16'h55aa;
    command.op_tag     = 7'd55;
    command.desc_index = 7'd55;
    send_agu_command(command);
    wait_agu_meta();
    check((agu_job_id == 16'h55aa) && (agu_op_tag == 7'd55) &&
          (agu_desc_index == 7'd55) && (agu_src_addr[0] == 77) &&
          agu_group_last,
          "post-flush AGU metadata was stale or incorrect");
    accept_agu_meta();

    // VECTOR_ADD with the optional third operand.
    alu_cmd_a[0] = 24'sd10;  alu_cmd_b[0] = -24'sd3; alu_cmd_c[0] = 24'sd2;
    alu_cmd_a[1] = -24'sd8;  alu_cmd_b[1] = 24'sd5;  alu_cmd_c[1] = -24'sd1;
    alu_cmd_a[2] = 24'sd1;   alu_cmd_b[2] = 24'sd2;  alu_cmd_c[2] = 24'sd3;
    alu_cmd_a[3] = -24'sd1;  alu_cmd_b[3] = -24'sd2; alu_cmd_c[3] = -24'sd3;
    alu_cmd_weight = '0;
    alu_cmd_use_c = 1'b1;
    send_alu_command(MODE_VECTOR_ADD, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check(($signed(alu_result_data[0]) == 40'sd9) &&
          ($signed(alu_result_data[1]) == -40'sd4) &&
          ($signed(alu_result_data[2]) == 40'sd6) &&
          ($signed(alu_result_data[3]) == -40'sd6), "VECTOR_ADD mismatch");
    accept_alu_result();

    // Signed max.
    alu_cmd_use_c = 1'b0;
    alu_cmd_a[0] = -24'sd5; alu_cmd_b[0] = -24'sd2;
    alu_cmd_a[1] = 24'sd7;  alu_cmd_b[1] = 24'sd3;
    alu_cmd_a[2] = -24'sd1; alu_cmd_b[2] = 24'sd1;
    alu_cmd_a[3] = 24'sd0;  alu_cmd_b[3] = -24'sd1;
    send_alu_command(MODE_VECTOR_MAX, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check(($signed(alu_result_data[0]) == -40'sd2) &&
          ($signed(alu_result_data[1]) == 40'sd7) &&
          ($signed(alu_result_data[2]) == 40'sd1) &&
          ($signed(alu_result_data[3]) == 40'sd0), "VECTOR_MAX mismatch");
    accept_alu_result();

    // COPY result remains stable and blocks another command while downstream
    // ready is low.
    alu_cmd_a[0] = -24'sd123; alu_cmd_a[1] = 24'sd456;
    alu_cmd_a[2] = 24'sd789;  alu_cmd_a[3] = -24'sd10;
    send_alu_command(MODE_VECTOR_COPY, 1'b1, 1'b1, 4'b0111);
    wait_alu_result();
    result_snapshot = alu_result_data;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(alu_result_valid && (alu_result_data === result_snapshot),
            "ALU result changed under backpressure");
      check(!alu_cmd_ready, "ALU accepted command with blocked result");
    end
    check((alu_result_lane_valid == 4'b0111) &&
          ($signed(alu_result_data[0]) == -40'sd123), "VECTOR_COPY mismatch");
    // Cancel a result held under backpressure.  All result and accumulator
    // context is cleared, and the next vector command cannot see the old tag.
    @(negedge clk);
    flush = 1'b1;
    #1;
    check(!alu_result_valid && !alu_err_valid && !alu_cmd_ready,
          "ALU exposed ready/valid while flush was asserted");
    @(posedge clk);
    #1;
    check(!u_alu.result_valid_q && !u_alu.err_valid_q &&
          !u_alu.group_active_q && (u_alu.acc_q == '0),
          "ALU result/error/accumulator state survived flush");
    @(negedge clk);
    flush = 1'b0;
    alu_cmd_job_id     = 16'hbeef;
    alu_cmd_op_tag     = 7'd61;
    alu_cmd_desc_index = 7'd61;
    alu_cmd_a[0] = 24'sd321; alu_cmd_a[1] = -24'sd654;
    alu_cmd_a[2] = 24'sd987; alu_cmd_a[3] = 24'sd11;
    send_alu_command(MODE_VECTOR_COPY, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check((alu_result_job_id == 16'hbeef) &&
          (alu_result_op_tag == 7'd61) &&
          (alu_result_desc_index == 7'd61) &&
          ($signed(alu_result_data[0]) == 40'sd321),
          "post-flush ALU result was stale or incorrect");
    accept_alu_result();

    // Restore the baseline tags used by the remaining arithmetic tests.
    alu_cmd_job_id     = 16'h1234;
    alu_cmd_op_tag     = 7'd6;
    alu_cmd_desc_index = 7'd6;

    // Also cancel a live multi-beat accumulator group, not only a completed
    // result.  This makes stale partial sums observable in the test.
    alu_cmd_a      = '0;
    alu_cmd_weight = '0;
    alu_cmd_a[0]      = 24'sd7;
    alu_cmd_weight[0] = 8'sd3;
    send_alu_command(MODE_DOT_MAC, 1'b1, 1'b0, 4'b0001);
    check(u_alu.group_active_q &&
          ($signed(u_alu.acc_q[0]) == 40'sd21) && !alu_result_valid,
          "partial DOT group did not establish accumulator state");
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    check(!u_alu.group_active_q && (u_alu.acc_q == '0) &&
          !alu_result_valid && !alu_err_valid,
          "flush did not clear a live DOT accumulator group");
    @(negedge clk);
    flush = 1'b0;

    // One-cycle DOT exercises signed A24/W8 extreme products.
    alu_cmd_a[0] = 24'sh7f_ffff; alu_cmd_weight[0] = 8'sd127;
    alu_cmd_a[1] = 24'sh80_0000; alu_cmd_weight[1] = 8'sh80;
    alu_cmd_a[2] = 24'sd1;       alu_cmd_weight[2] = -8'sd1;
    alu_cmd_a[3] = -24'sd1;      alu_cmd_weight[3] = 8'sd127;
    send_alu_command(MODE_DOT_MAC, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check(($signed(alu_result_data[0]) == 40'sd1_065_353_089) &&
          ($signed(alu_result_data[1]) == 40'sd1_073_741_824) &&
          ($signed(alu_result_data[2]) == -40'sd1) &&
          ($signed(alu_result_data[3]) == -40'sd127), "DOT extreme mismatch");
    accept_alu_result();

    // A new group_start must clear the old ACC without reading it.
    alu_cmd_a = '0;
    alu_cmd_weight = '0;
    send_alu_command(MODE_DOT_MAC, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check(alu_result_data == '0, "group_start failed to clear ACC");
    accept_alu_result();

    // Two-beat reduction, with lane3 masked for the whole group.
    alu_cmd_a[0] = 24'sd10; alu_cmd_a[1] = -24'sd4;
    alu_cmd_a[2] = 24'sd7;  alu_cmd_a[3] = 24'sd99;
    send_alu_command(MODE_REDUCE_SUM, 1'b1, 1'b0, 4'b0111);
    check(!alu_result_valid, "reduction emitted before group_last");
    alu_cmd_a[0] = -24'sd3; alu_cmd_a[1] = 24'sd9;
    alu_cmd_a[2] = -24'sd2; alu_cmd_a[3] = 24'sd88;
    send_alu_command(MODE_REDUCE_SUM, 1'b0, 1'b1, 4'b0111);
    wait_alu_result();
    check(($signed(alu_result_data[0]) == 40'sd7) &&
          ($signed(alu_result_data[1]) == 40'sd5) &&
          ($signed(alu_result_data[2]) == 40'sd5) &&
          (alu_result_lane_valid == 4'b0111), "REDUCE_SUM mismatch");
    accept_alu_result();

    // REDUCE_AVG intentionally emits the running sum. Division is deferred to
    // the shared post-op reciprocal multiply.
    alu_cmd_a[0] = 24'sd8; alu_cmd_a[1] = -24'sd8;
    alu_cmd_a[2] = 24'sd3; alu_cmd_a[3] = -24'sd3;
    send_alu_command(MODE_REDUCE_AVG, 1'b1, 1'b1, 4'hf);
    wait_alu_result();
    check(($signed(alu_result_data[0]) == 40'sd8) &&
          ($signed(alu_result_data[1]) == -40'sd8),
          "REDUCE_AVG performed unexpected division");
    accept_alu_result();

    // 516 maximum products fit ACC40; the 517th must produce NFU error instead
    // of wrapping. Only lane0 is active so the error address identifies lane0.
    alu_cmd_a = '0;
    alu_cmd_weight = '0;
    alu_cmd_a[0] = 24'sh7f_ffff;
    alu_cmd_weight[0] = 8'sd127;
    send_alu_command(MODE_DOT_MAC, 1'b1, 1'b0, 4'b0001);
    for (packet = 0; packet < 515; packet = packet + 1) begin
      send_alu_command(MODE_DOT_MAC, 1'b0, 1'b0, 4'b0001);
    end
    send_alu_command(MODE_DOT_MAC, 1'b0, 1'b1, 4'b0001);
    while (!alu_err_valid) @(negedge clk);
    check(!alu_result_valid, "overflow emitted wrapped ACC40 result");
    check((alu_err.code == NPU_ERR_NFU) && (alu_err.detail == 8'h01),
          "wrong ACC40 overflow error");
    error_snapshot = alu_err;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(alu_err_valid && (alu_err === error_snapshot),
            "ALU error changed under backpressure");
      check(!alu_cmd_ready, "ALU accepted command with blocked error");
    end
    @(negedge clk);
    alu_err_ready = 1'b1;
    @(posedge clk);
    #1;
    alu_err_ready = 1'b0;

    repeat (4) @(posedge clk);
    if (failures == 0) begin
      $display("PASS: NFU AGU and vector/reduction ALU primitive tests");
      $finish;
    end
    $fatal(1, "FAIL: %0d checks failed", failures);
  end

endmodule
