`timescale 1ns/1ps

module cim_spatial_line_fetch_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;

  logic req_valid;
  logic req_ready;
  op_cmd_t req_cmd;
  logic [6:0] req_output_w;
  logic [5:0] req_output_h;
  logic [10:0] req_k_base;
  logic [6:0] req_count;

  logic rsp_valid;
  logic rsp_ready;
  logic [CIM_N-1:0][23:0] rsp_data;
  logic [CIM_N-1:0] rsp_padding;
  logic rsp_error;
  npu_error_event_t rsp_error_event;

  logic spad_req_valid;
  logic spad_req_ready;
  npu_buffer_e spad_req_buffer;
  logic [3:0] spad_req_lanes;
  logic [3:0][12:0] spad_req_addr;
  logic spad_rsp_valid;
  logic spad_rsp_ready;
  logic [3:0] spad_rsp_lanes;
  logic [3:0][23:0] spad_rsp_data;
  logic spad_rsp_bounds;
  logic busy;

  logic allow_spad_request;
  logic physical_pending_q;
  logic [3:0] pending_lanes_q;
  logic [3:0][12:0] pending_addr_q;
  logic inject_bounds_once;
  logic inject_mask_once;
  integer physical_read_count;

  integer checks;

  cim_spatial_line_fetch u_dut (
    .clk_i                       (clk),
    .rst_ni                      (rst_n),
    .flush_i                     (flush),
    .line_req_valid_i            (req_valid),
    .line_req_ready_o            (req_ready),
    .line_cmd_i                  (req_cmd),
    .line_output_w_i             (req_output_w),
    .line_output_h_i             (req_output_h),
    .line_k_base_i               (req_k_base),
    .line_valid_count_i          (req_count),
    .line_rsp_valid_o            (rsp_valid),
    .line_rsp_ready_i            (rsp_ready),
    .line_rsp_data_o             (rsp_data),
    .line_rsp_padding_zero_o     (rsp_padding),
    .line_rsp_error_o            (rsp_error),
    .line_rsp_error_event_o      (rsp_error_event),
    .spad_rd_req_valid_o         (spad_req_valid),
    .spad_rd_req_ready_i         (spad_req_ready),
    .spad_rd_buffer_o            (spad_req_buffer),
    .spad_rd_lane_valid_o        (spad_req_lanes),
    .spad_rd_addr_o              (spad_req_addr),
    .spad_rd_rsp_valid_i         (spad_rsp_valid),
    .spad_rd_rsp_ready_o         (spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i    (spad_rsp_lanes),
    .spad_rd_rsp_data_i          (spad_rsp_data),
    .spad_rd_rsp_bounds_error_i  (spad_rsp_bounds),
    .busy_o                      (busy)
  );

  always #5 clk = ~clk;

  function automatic logic [23:0] memory_value (
    input integer bank,
    input integer row
  );
    begin
      // This is injective over the legal 4 x 8192 activation SPAD space.
      memory_value = 24'h100000 + (row << 2) + bank;
    end
  endfunction

  function automatic op_cmd_t make_header_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id               = 16'h5101;
      value.op_tag               = 7'h21;
      value.desc_index           = 7'h03;
      value.desc.opcode          = OP_CONV2D;
      value.desc.engine          = ENG_CIM;
      value.desc.pad_mode        = PAD_SAME_ZERO;
      value.desc.stride_h_2      = 1'b1;
      value.desc.stride_w_2      = 1'b0;
      value.desc.dilation_log2   = 2'd0;
      value.desc.kernel_h        = 3'd5;
      value.desc.kernel_w        = 3'd5;
      value.desc.cin             = 6'd1;
      value.desc.cout            = 6'd16;
      value.desc.hin             = 6'd40;
      value.desc.hout            = 6'd20;
      value.desc.width           = 7'd101;
      value.desc.src_base        = 13'd100;
      value.desc.src_sel         = BUF_ACT_SRC;
      value.expected_output_count = 17'd32320;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_valid_3x5_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id               = 16'h5102;
      value.op_tag               = 7'h22;
      value.desc_index           = 7'h04;
      value.desc.opcode          = OP_CONV2D;
      value.desc.engine          = ENG_CIM;
      value.desc.pad_mode        = PAD_VALID;
      value.desc.stride_h_2      = 1'b1;
      value.desc.stride_w_2      = 1'b1;
      value.desc.dilation_log2   = 2'd1;
      value.desc.kernel_h        = 3'd3;
      value.desc.kernel_w        = 3'd5;
      value.desc.cin             = 6'd5;
      value.desc.cout            = 6'd8;
      value.desc.hin             = 6'd9;
      value.desc.hout            = 6'd3;
      value.desc.width           = 7'd13;
      value.desc.src_base        = 13'd500;
      value.desc.src_sel         = BUF_ACT_DST;
      return value;
    end
  endfunction

  function automatic op_cmd_t make_cin_tail_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id               = 16'h5103;
      value.op_tag               = 7'h23;
      value.desc_index           = 7'h05;
      value.desc.opcode          = OP_CONV2D;
      value.desc.engine          = ENG_CIM;
      value.desc.pad_mode        = PAD_VALID;
      value.desc.kernel_h        = 3'd1;
      value.desc.kernel_w        = 3'd1;
      value.desc.cin             = 6'd18;
      value.desc.cout            = 6'd2;
      value.desc.hin             = 6'd1;
      value.desc.hout            = 6'd1;
      value.desc.width           = 7'd3;
      value.desc.src_base        = 13'd900;
      value.desc.src_sel         = BUF_ACT_SRC;
      return value;
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      checks = checks + 1;
      if (!condition) begin
        $fatal(1, "CHECK FAILED: %s", message);
      end
    end
  endtask

  task automatic launch_line (
    input op_cmd_t command,
    input integer output_w,
    input integer output_h,
    input integer k_base,
    input integer valid_count
  );
    begin
      @(negedge clk);
      req_cmd      = command;
      req_output_w = output_w[6:0];
      req_output_h = output_h[5:0];
      req_k_base   = k_base[10:0];
      req_count    = valid_count[6:0];
      req_valid    = 1'b1;
      while (!req_ready) @(negedge clk);
      @(posedge clk);
      #1 req_valid = 1'b0;
    end
  endtask

  task automatic consume_success (
    input op_cmd_t command,
    input integer output_w,
    input integer output_h,
    input integer k_base,
    input integer valid_count,
    input integer reads_before
  );
    integer index;
    integer k_value;
    integer tap_linear;
    integer tap_h;
    integer tap_w;
    integer ic;
    integer dilation;
    integer effective_h;
    integer effective_w;
    integer pad_h;
    integer pad_w;
    integer input_h;
    integer input_w;
    integer cin_groups;
    integer row;
    integer bank;
    integer expected_reads;
    logic [CIM_N-1:0][23:0] held_data;
    logic [CIM_N-1:0] held_padding;
    npu_error_event_t held_event;
    begin
      while (!rsp_valid) @(negedge clk);
      check(!rsp_error, "successful line reported an error");
      held_data = rsp_data;
      held_padding = rsp_padding;
      held_event = rsp_error_event;
      repeat (3) begin
        @(posedge clk);
        #1;
        check(rsp_valid && !rsp_error,
              "line response was not held under backpressure");
        check((rsp_data == held_data) &&
              (rsp_padding == held_padding) &&
              (rsp_error_event == held_event),
              "line response payload changed while stalled");
      end

      dilation = 1 << command.desc.dilation_log2;
      effective_h = (int'(command.desc.kernel_h) - 1) * dilation + 1;
      effective_w = (int'(command.desc.kernel_w) - 1) * dilation + 1;
      pad_h = (command.desc.pad_mode == PAD_SAME_ZERO) ?
              ((effective_h - 1) >> 1) : 0;
      pad_w = (command.desc.pad_mode == PAD_SAME_ZERO) ?
              ((effective_w - 1) >> 1) : 0;
      cin_groups = (int'(command.desc.cin) + 3) >> 2;
      expected_reads = 0;
      for (index = 0; index < CIM_N; index = index + 1) begin
        if (index < valid_count) begin
          k_value = k_base + index;
          tap_linear = k_value / int'(command.desc.cin);
          ic = k_value % int'(command.desc.cin);
          tap_h = tap_linear / int'(command.desc.kernel_w);
          tap_w = tap_linear % int'(command.desc.kernel_w);
          input_h = output_h * (command.desc.stride_h_2 ? 2 : 1) +
                    tap_h * dilation - pad_h;
          input_w = output_w * (command.desc.stride_w_2 ? 2 : 1) +
                    tap_w * dilation - pad_w;
          if ((input_h < 0) || (input_h >= int'(command.desc.hin)) ||
              (input_w < 0) || (input_w >= int'(command.desc.width))) begin
            check(command.desc.pad_mode == PAD_SAME_ZERO,
                  "VALID line produced an outside coordinate");
            check(rsp_padding[index] && (rsp_data[index] == 0),
                  "padding element was not returned as zero");
          end else begin
            bank = ic & 3;
            row = int'(command.desc.src_base) +
                  (input_w * int'(command.desc.hin) + input_h) *
                  cin_groups + (ic >> 2);
            check(!rsp_padding[index],
                  "real element was incorrectly tagged as padding");
            check(rsp_data[index] == memory_value(bank, row),
                  "WHC bank/row gather data mismatch");
            expected_reads = expected_reads + 1;
          end
        end else begin
          check((rsp_data[index] == 0) && !rsp_padding[index],
                "unused response lane was not canonical zero");
        end
      end
      check((physical_read_count - reads_before) == expected_reads,
            "padding suppression or physical read count mismatch");

      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      #1 rsp_ready = 1'b0;
      check(!rsp_valid && !busy, "response handshake did not return idle");
    end
  endtask

  task automatic consume_error (
    input npu_error_e expected_code,
    input logic [7:0] expected_detail,
    input integer reads_before
  );
    logic [CIM_N-1:0][23:0] held_data;
    npu_error_event_t held_event;
    begin
      while (!rsp_valid) @(negedge clk);
      check(rsp_error, "malformed/faulted line did not report an error");
      check((rsp_error_event.code == expected_code) &&
            (rsp_error_event.detail == expected_detail),
            "line error code/detail mismatch");
      held_data = rsp_data;
      held_event = rsp_error_event;
      repeat (2) begin
        @(posedge clk);
        #1;
        check(rsp_valid && rsp_error &&
              (rsp_data == held_data) &&
              (rsp_error_event == held_event),
              "error response changed under backpressure");
      end
      check(physical_read_count >= reads_before,
            "physical read counter moved backwards");
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      #1 rsp_ready = 1'b0;
      check(!rsp_valid && !busy, "error response did not return idle");
    end
  endtask

  assign spad_req_ready = allow_spad_request &&
                          !physical_pending_q && !spad_rsp_valid;

  // One-cycle-later SPAD model.  Its response is held until the DUT accepts it.
  always_ff @(posedge clk or negedge rst_n) begin
    integer lane;
    if (!rst_n) begin
      physical_pending_q <= 1'b0;
      pending_lanes_q    <= '0;
      pending_addr_q     <= '0;
      spad_rsp_valid     <= 1'b0;
      spad_rsp_lanes     <= '0;
      spad_rsp_data      <= '0;
      spad_rsp_bounds    <= 1'b0;
      physical_read_count <= 0;
    end else if (flush) begin
      physical_pending_q <= 1'b0;
      spad_rsp_valid     <= 1'b0;
      spad_rsp_lanes     <= '0;
      spad_rsp_data      <= '0;
      spad_rsp_bounds    <= 1'b0;
    end else begin
      if (spad_rsp_valid && spad_rsp_ready) begin
        spad_rsp_valid <= 1'b0;
      end

      if (physical_pending_q && !spad_rsp_valid) begin
        physical_pending_q <= 1'b0;
        spad_rsp_valid  <= 1'b1;
        spad_rsp_lanes  <= inject_mask_once ?
                           (pending_lanes_q ^ 4'b0011) : pending_lanes_q;
        spad_rsp_bounds <= inject_bounds_once;
        spad_rsp_data   <= '0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (pending_lanes_q[lane]) begin
            spad_rsp_data[lane] <= memory_value(lane, pending_addr_q[lane]);
          end
        end
      end

      if (spad_req_valid && spad_req_ready) begin
        physical_pending_q  <= 1'b1;
        pending_lanes_q     <= spad_req_lanes;
        pending_addr_q      <= spad_req_addr;
        physical_read_count <= physical_read_count + 1;
      end
    end
  end

  initial begin : watchdog
    repeat (20000) @(posedge clk);
    $fatal(1, "cim_spatial_line_fetch_tb watchdog expired");
  end

  initial begin : stimulus
    op_cmd_t command;
    op_cmd_t malformed;
    integer reads_before;
    logic [3:0] held_lanes;
    logic [3:0][12:0] held_addr;
    npu_buffer_e held_buffer;

    clk                = 1'b0;
    rst_n              = 1'b0;
    flush              = 1'b0;
    req_valid          = 1'b0;
    req_cmd            = '0;
    req_output_w       = '0;
    req_output_h       = '0;
    req_k_base         = '0;
    req_count          = '0;
    rsp_ready          = 1'b0;
    allow_spad_request = 1'b1;
    inject_bounds_once = 1'b0;
    inject_mask_once   = 1'b0;
    checks             = 0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);
    check(req_ready && !busy, "DUT did not become idle after reset");

    command = make_header_cmd();

    // Production Header now fits in one K64 request: K[0:25]. Hold its first
    // real physical request to prove payload stability. SAME_ZERO lanes are
    // generated locally and therefore do not issue SPAD reads.
    reads_before = physical_read_count;
    allow_spad_request = 1'b0;
    launch_line(command, 0, 0, 0, 25);
    while (!spad_req_valid) @(negedge clk);
    held_lanes  = spad_req_lanes;
    held_addr   = spad_req_addr;
    held_buffer = spad_req_buffer;
    repeat (4) begin
      @(posedge clk);
      #1;
      check(spad_req_valid && (spad_req_lanes == held_lanes) &&
            (spad_req_addr == held_addr) &&
            (spad_req_buffer == held_buffer),
            "physical request changed while ready was low");
    end
    allow_spad_request = 1'b1;
    consume_success(command, 0, 0, 0, 25, reads_before);

    // Exercise all remaining image corners plus an in-bounds center.
    reads_before = physical_read_count;
    launch_line(command, 100, 0, 0, 25);
    consume_success(command, 100, 0, 0, 25, reads_before);

    reads_before = physical_read_count;
    launch_line(command, 0, 19, 0, 25);
    consume_success(command, 0, 19, 0, 25, reads_before);

    reads_before = physical_read_count;
    launch_line(command, 100, 19, 0, 25);
    consume_success(command, 100, 19, 0, 25, reads_before);

    reads_before = physical_read_count;
    launch_line(command, 50, 10, 0, 25);
    consume_success(command, 50, 10, 0, 25, reads_before);

    // VALID, 3x5, stride-H/W=2, dilation=2 and Cin=5 exercises the generic
    // flattened-k decode rather than the Header special case. The first
    // request contains all 64 lanes, proving the FSM crosses the former K16
    // boundary; the second request covers the aligned K64 tail K[64:75].
    command = make_valid_3x5_cmd();
    reads_before = physical_read_count;
    launch_line(command, 2, 2, 0, 64);
    consume_success(command, 2, 2, 0, 64, reads_before);

    reads_before = physical_read_count;
    launch_line(command, 2, 2, 64, 11);
    consume_success(command, 2, 2, 64, 11, reads_before);

    // Cin=18 is a short K64 line; its final two channels occupy banks 0/1 in
    // group four and the remaining response lanes stay canonical zero.
    command = make_cin_tail_cmd();
    reads_before = physical_read_count;
    launch_line(command, 2, 0, 0, 18);
    consume_success(command, 2, 0, 0, 18, reads_before);

    // Alignment/range errors complete without touching the SPAD.
    command = make_header_cmd();
    reads_before = physical_read_count;
    launch_line(command, 0, 0, 8, 16);
    consume_error(NPU_ERR_CIM, 8'h41, reads_before);
    check(physical_read_count == reads_before,
          "misaligned K request touched the SPAD");

    reads_before = physical_read_count;
    launch_line(command, 0, 0, 0, 26);
    consume_error(NPU_ERR_CIM, 8'h41, reads_before);
    check(physical_read_count == reads_before,
          "out-of-range K request touched the SPAD");

    malformed = command;
    malformed.desc.src_base = 13'd8180;
    reads_before = physical_read_count;
    launch_line(malformed, 0, 0, 0, 25);
    consume_error(NPU_ERR_SPAD_BOUNDS, 8'h42, reads_before);
    check(physical_read_count == reads_before,
          "descriptor bounds error touched the SPAD");

    // A physical bounds fault and a malformed response mask are converted to
    // stable line-level errors after exactly one request.
    reads_before = physical_read_count;
    inject_bounds_once = 1'b1;
    launch_line(command, 50, 10, 0, 25);
    consume_error(NPU_ERR_SPAD_BOUNDS, 8'h43, reads_before);
    inject_bounds_once = 1'b0;
    check(physical_read_count == (reads_before + 1),
          "bounds injection did not stop after one request");

    reads_before = physical_read_count;
    inject_mask_once = 1'b1;
    launch_line(command, 50, 10, 0, 25);
    consume_error(NPU_ERR_CIM, 8'h43, reads_before);
    inject_mask_once = 1'b0;
    check(physical_read_count == (reads_before + 1),
          "mask injection did not stop after one request");

    // Flush a physical request while it is stalled.  No response may escape,
    // and the unit must immediately accept a clean request afterwards.
    allow_spad_request = 1'b0;
    launch_line(command, 50, 10, 0, 25);
    while (!spad_req_valid) @(negedge clk);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    flush = 1'b0;
    check(!busy && !spad_req_valid && !rsp_valid,
          "flush did not cancel a stalled physical request");
    allow_spad_request = 1'b1;

    reads_before = physical_read_count;
    launch_line(command, 50, 10, 0, 25);
    consume_success(command, 50, 10, 0, 25, reads_before);

    // Flush also discards an already-complete but backpressured line response.
    launch_line(command, 0, 0, 0, 25);
    while (!rsp_valid) @(negedge clk);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    flush = 1'b0;
    #1;
    check(!rsp_valid && !busy && req_ready,
          "flush did not discard a stalled line response");

    $display("cim_spatial_line_fetch_tb PASS (%0d checks)", checks);
    $finish;
  end

endmodule
