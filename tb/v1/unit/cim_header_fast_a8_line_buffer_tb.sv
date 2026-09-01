`timescale 1ns/1ps

module cim_header_fast_a8_line_buffer_tb;
  import kws_npu_pkg::*;

  localparam integer HIN      = 5;
  localparam integer HOUT     = 3;
  localparam integer WIDTH    = 7;
  localparam integer SRC_BASE = 100;

  logic clk;
  logic rst_n;
  logic flush;
  logic clear_sat_count;

  logic req_valid;
  logic req_ready;
  op_cmd_t req_cmd;
  logic [6:0] req_output_w;
  logic [5:0] req_output_h;
  logic signed [15:0] req_pre_mult;
  logic [5:0] req_pre_shift;
  npu_round_e req_pre_round;

  logic rsp_valid;
  logic rsp_ready;
  logic [511:0] rsp_xin;
  logic [6:0] rsp_valid_count;
  logic [63:0] rsp_padding_zero;
  logic [6:0] rsp_output_w;
  logic [5:0] rsp_output_h;
  logic rsp_unsupported;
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

  logic [31:0] saturation_count;
  logic busy;

  logic allow_spad_request;
  logic physical_pending_q;
  logic [3:0] pending_lanes_q;
  logic [3:0][12:0] pending_addr_q;
  logic inject_mask_once;
  logic inject_bounds_once;
  integer physical_read_count;
  integer checks;

  cim_header_fast_a8_line_buffer u_dut (
    .clk_i                       (clk),
    .rst_ni                      (rst_n),
    .flush_i                     (flush),
    .clear_sat_count_i           (clear_sat_count),
    .req_valid_i                 (req_valid),
    .req_ready_o                 (req_ready),
    .req_cmd_i                   (req_cmd),
    .req_output_w_i              (req_output_w),
    .req_output_h_i              (req_output_h),
    .req_pre_mult_i              (req_pre_mult),
    .req_pre_shift_i             (req_pre_shift),
    .req_pre_round_i             (req_pre_round),
    .rsp_valid_o                 (rsp_valid),
    .rsp_ready_i                 (rsp_ready),
    .rsp_xin_o                   (rsp_xin),
    .rsp_valid_count_o           (rsp_valid_count),
    .rsp_padding_zero_o          (rsp_padding_zero),
    .rsp_output_w_o              (rsp_output_w),
    .rsp_output_h_o              (rsp_output_h),
    .rsp_unsupported_o           (rsp_unsupported),
    .rsp_error_o                 (rsp_error),
    .rsp_error_event_o           (rsp_error_event),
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
    .saturation_count_o          (saturation_count),
    .busy_o                      (busy)
  );

  always #5 clk = ~clk;

  function automatic integer pixel_value(input integer w, input integer h);
    return ((w * 17 + h * 5) % 31) - 15;
  endfunction

  function automatic logic signed [23:0] memory_value(input integer row);
    integer offset;
    integer w;
    integer h;
    begin
      offset = row - SRC_BASE;
      w = offset / HIN;
      h = offset % HIN;
      memory_value = pixel_value(w, h);
    end
  endfunction

  function automatic integer quantized_value(
    input integer value,
    input integer multiplier
  );
    integer product;
    begin
      product = value * multiplier;
      if (product > 127) product = 127;
      if (product < -128) product = -128;
      return product;
    end
  endfunction

  function automatic op_cmd_t make_header_cmd;
    op_cmd_t value;
    begin
      value = '0;
      value.job_id                = 16'h6a01;
      value.op_tag                = 7'h12;
      value.desc_index            = 7'h03;
      value.src_role_is_b         = 1'b0;
      value.desc.opcode           = OP_CONV2D;
      value.desc.engine           = ENG_CIM;
      value.desc.pad_mode         = PAD_SAME_ZERO;
      value.desc.stride_h_2       = 1'b1;
      value.desc.stride_w_2       = 1'b0;
      value.desc.dilation_log2    = 2'd0;
      value.desc.kernel_h         = 3'd5;
      value.desc.kernel_w         = 3'd5;
      value.desc.cin              = 6'd1;
      value.desc.cout             = 6'd16;
      value.desc.hin              = HIN;
      value.desc.hout             = HOUT;
      value.desc.width            = WIDTH;
      value.desc.src_base         = SRC_BASE;
      value.desc.src_sel          = BUF_ACT_SRC;
      value.expected_output_count = WIDTH * HOUT * 16;
      return value;
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (!condition) $fatal(1, "CHECK FAILED: %s", message);
      checks = checks + 1;
    end
  endtask

  task automatic launch_request(
    input op_cmd_t command,
    input integer output_w,
    input integer output_h,
    input integer pre_mult,
    input integer pre_shift,
    input npu_round_e pre_round
  );
    begin
      @(negedge clk);
      req_cmd       = command;
      req_output_w  = output_w;
      req_output_h  = output_h;
      req_pre_mult  = pre_mult;
      req_pre_shift = pre_shift;
      req_pre_round = pre_round;
      req_valid     = 1'b1;
      do @(posedge clk); while (!(req_valid && req_ready));
      @(negedge clk);
      req_valid = 1'b0;
    end
  endtask

  task automatic check_success_payload(
    input integer output_w,
    input integer output_h,
    input integer pre_mult
  );
    integer tap_h;
    integer tap_w;
    integer lane;
    integer input_h;
    integer input_w;
    integer expected;
    integer actual;
    logic expected_padding;
    begin
      check(!rsp_error && !rsp_unsupported,
            "successful response carried error/unsupported");
      check((rsp_output_w == output_w) && (rsp_output_h == output_h),
            "response coordinate echo mismatch");
      check(rsp_valid_count == 25, "successful K64 valid count was not 25");
      for (tap_h = 0; tap_h < 5; tap_h = tap_h + 1) begin
        for (tap_w = 0; tap_w < 5; tap_w = tap_w + 1) begin
          lane = tap_h * 5 + tap_w;
          input_h = output_h * 2 + tap_h - 2;
          input_w = output_w + tap_w - 2;
          expected_padding = (input_h < 0) || (input_h >= HIN) ||
                             (input_w < 0) || (input_w >= WIDTH);
          expected = expected_padding ? 0 :
              quantized_value(pixel_value(input_w, input_h), pre_mult);
          actual = $signed(rsp_xin[lane*8 +: 8]);
          check(actual == expected,
                $sformatf("K64 lane %0d mismatch at output (%0d,%0d)",
                          lane, output_w, output_h));
          check(rsp_padding_zero[lane] == expected_padding,
                $sformatf("padding mask lane %0d mismatch", lane));
        end
      end
      for (lane = 25; lane < 64; lane = lane + 1) begin
        check(rsp_xin[lane*8 +: 8] == 8'h00,
              $sformatf("K64 tail lane %0d was not zero", lane));
      end
    end
  endtask

  task automatic consume_success(
    input integer output_w,
    input integer output_h,
    input integer pre_mult,
    input integer stall_cycles
  );
    logic [511:0] held_xin;
    logic [63:0] held_padding;
    integer cycle;
    begin
      while (!rsp_valid) @(negedge clk);
      check_success_payload(output_w, output_h, pre_mult);
      held_xin = rsp_xin;
      held_padding = rsp_padding_zero;
      for (cycle = 0; cycle < stall_cycles; cycle = cycle + 1) begin
        @(posedge clk);
        #1;
        check(rsp_valid && (rsp_xin == held_xin) &&
              (rsp_padding_zero == held_padding),
              "response payload changed under backpressure");
      end
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_ready = 1'b0;
      check(!rsp_valid, "response did not retire after handshake");
    end
  endtask

  task automatic consume_unsupported(input integer reads_before);
    begin
      while (!rsp_valid) @(negedge clk);
      check(rsp_unsupported && !rsp_error,
            "unsupported profile did not return fallback response");
      check(rsp_valid_count == 0, "unsupported response exposed valid data");
      check(physical_read_count == reads_before,
            "unsupported profile touched SPAD");
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_ready = 1'b0;
    end
  endtask

  task automatic consume_error(
    input npu_error_e expected_code,
    input logic [7:0] expected_detail,
    input integer reads_before,
    input integer expected_new_reads
  );
    begin
      while (!rsp_valid) @(negedge clk);
      check(rsp_error && !rsp_unsupported,
            "runtime fault did not return an error response");
      check((rsp_error_event.code == expected_code) &&
            (rsp_error_event.detail == expected_detail),
            "runtime error code/detail mismatch");
      check(physical_read_count == reads_before + expected_new_reads,
            "runtime error used an unexpected number of SPAD reads");
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_ready = 1'b0;
    end
  endtask

  assign spad_req_ready = allow_spad_request && !physical_pending_q &&
                          !spad_rsp_valid;

  always_ff @(posedge clk or negedge rst_n) begin : p_spad_model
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
    end else begin
      if (spad_rsp_valid && spad_rsp_ready) begin
        spad_rsp_valid  <= 1'b0;
        spad_rsp_lanes  <= '0;
        spad_rsp_data   <= '0;
        spad_rsp_bounds <= 1'b0;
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
            spad_rsp_data[lane] <= memory_value(pending_addr_q[lane]);
          end
        end
      end

      if (spad_req_valid && spad_req_ready) begin
        check(spad_req_buffer == BUF_ACT_SRC,
              "fast frontend selected the wrong SPAD buffer");
        check(spad_req_lanes == 4'b0001,
              "Cin=1 fast frontend issued a non-bank0 request");
        physical_pending_q  <= 1'b1;
        pending_lanes_q     <= spad_req_lanes;
        pending_addr_q      <= spad_req_addr;
        physical_read_count <= physical_read_count + 1;
      end
    end
  end

  initial begin : watchdog
    repeat (20000) @(posedge clk);
    $fatal(1, "cim_header_fast_a8_line_buffer_tb watchdog expired");
  end

  initial begin : stimulus
    op_cmd_t command;
    op_cmd_t malformed;
    integer w;
    integer h;
    integer reads_before;
    logic [3:0] held_lanes;
    logic [3:0][12:0] held_addr;

    clk                = 1'b0;
    rst_n              = 1'b0;
    flush              = 1'b0;
    clear_sat_count    = 1'b0;
    req_valid          = 1'b0;
    req_cmd            = '0;
    req_output_w       = '0;
    req_output_h       = '0;
    req_pre_mult       = 16'sd1;
    req_pre_shift      = '0;
    req_pre_round      = ROUND_ARSHIFT;
    rsp_ready          = 1'b0;
    allow_spad_request = 1'b1;
    inject_mask_once   = 1'b0;
    inject_bounds_once = 1'b0;
    checks             = 0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);
    check(req_ready && !busy, "DUT did not become idle after reset");

    command = make_header_cmd();

    // Hold the first miss request to prove the native SPAD request is elastic.
    allow_spad_request = 1'b0;
    launch_request(command, 0, 0, 1, 0, ROUND_ARSHIFT);
    while (!spad_req_valid) @(negedge clk);
    held_lanes = spad_req_lanes;
    held_addr  = spad_req_addr;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(spad_req_valid && (spad_req_lanes == held_lanes) &&
            (spad_req_addr == held_addr),
            "SPAD request changed while ready was low");
    end
    allow_spad_request = 1'b1;
    consume_success(0, 0, 1, 3);

    // H-fast request order.  Every real source column must be fetched once,
    // despite twenty-one 5x5 windows and response backpressure.
    for (h = 1; h < HOUT; h = h + 1) begin
      launch_request(command, 0, h, 1, 0, ROUND_ARSHIFT);
      consume_success(0, h, 1, h & 1);
    end
    for (w = 1; w < WIDTH; w = w + 1) begin
      for (h = 0; h < HOUT; h = h + 1) begin
        reads_before = physical_read_count;
        launch_request(command, w, h, 1, 0, ROUND_ARSHIFT);
        consume_success(w, h, 1, (w + h) & 1);
        if (h != 0) begin
          check(physical_read_count == reads_before,
                "same-W H-fast request missed a resident column");
        end
      end
    end
    check(physical_read_count == WIDTH * HIN,
          "sequential Header scan did not fetch each source pixel once");
    check(saturation_count == 0,
          "A8-exact-range input unexpectedly saturated");

    // Unsupported geometry is a side-effect-free fallback response.
    malformed = command;
    malformed.desc.kernel_w = 3'd3;
    reads_before = physical_read_count;
    launch_request(malformed, 0, 0, 1, 0, ROUND_ARSHIFT);
    consume_unsupported(reads_before);

    // Bad coordinates and bad pre-quant parameters are runtime request errors,
    // not unsupported geometry, and are rejected before any SPAD access.
    reads_before = physical_read_count;
    launch_request(command, WIDTH, 0, 1, 0, ROUND_ARSHIFT);
    consume_error(NPU_ERR_CIM, 8'h60, reads_before, 0);
    reads_before = physical_read_count;
    launch_request(command, 0, 0, 1, 40, ROUND_ARSHIFT);
    consume_error(NPU_ERR_CIM, 8'h60, reads_before, 0);

    // A malformed native response becomes an architectural CIM error after
    // exactly one physical read.
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    inject_mask_once = 1'b1;
    reads_before = physical_read_count;
    launch_request(command, 0, 0, 1, 0, ROUND_ARSHIFT);
    consume_error(NPU_ERR_CIM, 8'h62, reads_before, 1);
    inject_mask_once = 1'b0;

    // Recovery after the error and cache-key invalidation on a quantization
    // change.  The second request must refill and return doubled A8 values.
    launch_request(command, 0, 0, 1, 0, ROUND_ARSHIFT);
    consume_success(0, 0, 1, 0);
    reads_before = physical_read_count;
    launch_request(command, 0, 0, 2, 0, ROUND_ARSHIFT);
    consume_success(0, 0, 2, 0);
    check(physical_read_count == reads_before + 3 * HIN,
          "pre-quant key change did not invalidate the three cached columns");

    // Flush cancels a stalled cache fill and immediately restores request
    // readiness without allowing a response from the killed transaction.
    allow_spad_request = 1'b0;
    launch_request(command, WIDTH-1, 0, 2, 0, ROUND_ARSHIFT);
    while (!spad_req_valid) @(negedge clk);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    #1;
    check(!rsp_valid && !busy && !spad_req_valid,
          "flush did not cancel stalled fast-frontend work");
    @(negedge clk);
    flush = 1'b0;
    allow_spad_request = 1'b1;
    repeat (2) @(posedge clk);
    check(req_ready, "flush did not restore request readiness");

    launch_request(command, WIDTH-1, HOUT-1, 1, 0, ROUND_ARSHIFT);
    consume_success(WIDTH-1, HOUT-1, 1, 2);

    $display("cim_header_fast_a8_line_buffer_tb PASS (%0d checks)", checks);
    $finish;
  end

endmodule
