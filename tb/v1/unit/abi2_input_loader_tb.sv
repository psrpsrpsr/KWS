`timescale 1ns/1ps

module abi2_input_loader_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic hard_flush;
  logic cmd_valid;
  logic cmd_ready;
  abi2_job_id_t cmd_job_id;
  abi2_desc_index_t cmd_op_tag;
  abi2_desc_index_t cmd_descriptor_index;
  logic cmd_role;
  abi2_buffer_e cmd_target;
  abi2_spad_addr_t cmd_base;
  abi2_width_t cmd_width;
  abi2_height_t cmd_height;
  abi2_channel_t cmd_channels;
  logic stream_valid;
  logic stream_ready;
  logic [63:0] stream_data;
  logic [7:0] stream_keep;
  logic stream_last;
  logic spad_role;
  logic spad_wr_valid;
  logic spad_wr_ready;
  abi2_buffer_e spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] spad_wr_lane_valid;
  abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] spad_wr_data;
  logic spad_wr_commit;
  logic spad_wr_bounds_error;
  logic done_valid;
  logic done_ready;
  abi2_engine_completion_t done;

  logic [15:0] lfsr_q;
  logic inject_bounds_q;
  logic monitor_writes_q;
  int unsigned write_request_count_q;
  int unsigned expected_write_index_q;
  int unsigned expected_base_q;
  logic expected_role_q;

  abi2_input_loader u_dut (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .flush_i                  (flush),
    .hard_flush_i             (hard_flush),
    .cmd_valid_i              (cmd_valid),
    .cmd_ready_o              (cmd_ready),
    .cmd_job_id_i             (cmd_job_id),
    .cmd_op_tag_i             (cmd_op_tag),
    .cmd_descriptor_index_i   (cmd_descriptor_index),
    .cmd_src_role_is_b_i      (cmd_role),
    .cmd_target_sel_i         (cmd_target),
    .cmd_base_i               (cmd_base),
    .cmd_width_i              (cmd_width),
    .cmd_height_i             (cmd_height),
    .cmd_channels_i           (cmd_channels),
    .stream_valid_i           (stream_valid),
    .stream_ready_o           (stream_ready),
    .stream_data_i            (stream_data),
    .stream_keep_i            (stream_keep),
    .stream_last_i            (stream_last),
    .spad_src_role_is_b_o     (spad_role),
    .spad_wr_valid_o          (spad_wr_valid),
    .spad_wr_ready_i          (spad_wr_ready),
    .spad_wr_buffer_o         (spad_wr_buffer),
    .spad_wr_lane_valid_o     (spad_wr_lane_valid),
    .spad_wr_addr_o           (spad_wr_addr),
    .spad_wr_data_o           (spad_wr_data),
    .spad_wr_commit_i         (spad_wr_commit),
    .spad_wr_bounds_error_i   (spad_wr_bounds_error),
    .done_valid_o             (done_valid),
    .done_ready_i             (done_ready),
    .done_o                   (done)
  );

  always #5 clk = ~clk;

  // Deterministic randomized SPAD backpressure and one-cycle write response.
  assign spad_wr_ready = rst_n && !flush && !hard_flush && (lfsr_q[0] || lfsr_q[3]);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lfsr_q               <= 16'h1;
      spad_wr_commit       <= 1'b0;
      spad_wr_bounds_error <= 1'b0;
      inject_bounds_q      <= 1'b0;
      write_request_count_q <= 0;
      expected_write_index_q <= 0;
    end else begin
      lfsr_q <= {lfsr_q[14:0],
                 lfsr_q[15] ^ lfsr_q[13] ^ lfsr_q[12] ^ lfsr_q[10]};
      spad_wr_commit       <= 1'b0;
      spad_wr_bounds_error <= 1'b0;
      if (spad_wr_valid && spad_wr_ready) begin
        write_request_count_q <= write_request_count_q + 1;
        if (monitor_writes_q) begin
          if ((spad_wr_buffer != ABI2_BUFFER_ACT_SRC) ||
              (spad_wr_lane_valid != 4'b0001) ||
              (spad_wr_addr[0] != (expected_base_q + expected_write_index_q)) ||
              (spad_wr_data[0] != expected_write_index_q[7:0]) ||
              (spad_role != expected_role_q)) begin
            $fatal(1,
                   "input write mismatch index=%0d role=%0b buffer=%0d lanes=%h addr=%0d data=%h",
                   expected_write_index_q, spad_role, spad_wr_buffer,
                   spad_wr_lane_valid, spad_wr_addr[0], spad_wr_data[0]);
          end
          expected_write_index_q <= expected_write_index_q + 1;
        end
        if (inject_bounds_q) begin
          spad_wr_bounds_error <= 1'b1;
          inject_bounds_q      <= 1'b0;
        end else begin
          spad_wr_commit <= 1'b1;
        end
      end
    end
  end

  task automatic launch(
    input logic role,
    input abi2_buffer_e target,
    input int unsigned base,
    input int unsigned width,
    input int unsigned height,
    input int unsigned channels,
    input int unsigned tag
  );
    begin
      @(negedge clk);
      cmd_job_id          = 16'h7a10 + tag;
      cmd_op_tag          = abi2_desc_index_t'(tag);
      cmd_descriptor_index = abi2_desc_index_t'(tag);
      cmd_role            = role;
      cmd_target          = target;
      cmd_base            = abi2_spad_addr_t'(base);
      cmd_width           = abi2_width_t'(width);
      cmd_height          = abi2_height_t'(height);
      cmd_channels        = abi2_channel_t'(channels);
      cmd_valid           = 1'b1;
      do @(posedge clk); while (!cmd_ready);
      @(negedge clk);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic send_beat(
    input int unsigned first_byte,
    input logic [7:0] keep,
    input logic last
  );
    logic [63:0] value;
    begin
      value = '0;
      for (int unsigned lane = 0; lane < 8; lane = lane + 1)
        value[lane*8 +: 8] = (first_byte + lane) & 8'hff;
      // Deterministic producer bubbles complement the randomized SPAD stalls.
      repeat ((lfsr_q[2:1] == 0) ? 2 : 0) @(posedge clk);
      @(negedge clk);
      stream_data  = value;
      stream_keep  = keep;
      stream_last  = last;
      stream_valid = 1'b1;
      do @(posedge clk); while (!stream_ready);
      @(negedge clk);
      stream_valid = 1'b0;
    end
  endtask

  task automatic collect_done(
    input abi2_runtime_error_class_e expected_class,
    input int unsigned expected_count,
    input int unsigned expected_tag,
    input string name
  );
    abi2_engine_completion_t held;
    begin
      while (!done_valid) @(posedge clk);
      @(negedge clk);
      held = done;
      if ((done.error_class != expected_class) ||
          (done.produced_count != expected_count) ||
          (done.op_tag != expected_tag) ||
          (done.descriptor_index != expected_tag)) begin
        $fatal(1,
               "%s completion mismatch class=%0d count=%0d tag=%0d detail=%h",
               name, done.error_class, done.produced_count, done.op_tag,
               done.error_detail);
      end
      repeat (3) begin
        @(posedge clk);
        @(negedge clk);
        if (!done_valid || (done !== held))
          $fatal(1, "%s completion changed under backpressure", name);
      end
      done_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      done_ready = 1'b0;
      if (done_valid)
        $fatal(1, "%s completion did not retire", name);
    end
  endtask

  initial begin : p_watchdog
    #2000000;
    $fatal(1, "abi2_input_loader_tb timeout");
  end

  initial begin : p_test
    int unsigned writes_before;

    clk                  = 1'b0;
    rst_n                = 1'b0;
    flush                = 1'b0;
    hard_flush           = 1'b0;
    cmd_valid            = 1'b0;
    cmd_job_id           = '0;
    cmd_op_tag           = '0;
    cmd_descriptor_index = '0;
    cmd_role             = 1'b0;
    cmd_target           = ABI2_BUFFER_ACT_SRC;
    cmd_base             = '0;
    cmd_width            = '0;
    cmd_height           = '0;
    cmd_channels         = '0;
    stream_valid         = 1'b0;
    stream_data          = '0;
    stream_keep          = '0;
    stream_last          = 1'b0;
    done_ready           = 1'b0;
    monitor_writes_q     = 1'b0;
    expected_base_q      = 0;
    expected_role_q      = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Production ingress: 505 full beats, 4,040 A8 writes, random stalls.
    expected_base_q  = 9;
    expected_role_q  = 1'b1;
    expected_write_index_q = 0;
    monitor_writes_q = 1'b1;
    writes_before = write_request_count_q;
    launch(1'b1, ABI2_BUFFER_ACT_SRC, expected_base_q, 101, 40, 1, 1);
    // Prove that live command pins cannot alter the accepted role snapshot.
    cmd_role = 1'b0;
    for (int unsigned beat = 0; beat < (INPUT_ELEMENTS / 8);
         beat = beat + 1)
      send_beat(beat * 8, 8'hff,
                beat == ((INPUT_ELEMENTS / 8) - 1));
    collect_done(ABI2_RUNTIME_ERROR_NONE, INPUT_ELEMENTS, 1,
                 "production input");
    monitor_writes_q = 1'b0;
    if (((write_request_count_q - writes_before) != INPUT_ELEMENTS) ||
        (expected_write_index_q != INPUT_ELEMENTS))
      $fatal(1, "production input write count mismatch requests=%0d checked=%0d",
             write_request_count_q - writes_before, expected_write_index_q);

    // Early LAST: the bad beat is rejected before any new SPAD side effect.
    writes_before = write_request_count_q;
    launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 2);
    send_beat(0, 8'hff, 1'b1);
    collect_done(ABI2_RUNTIME_ERROR_PROTOCOL, 0, 2, "early LAST");
    if (write_request_count_q != writes_before)
      $fatal(1, "early LAST created a SPAD write");

    // Late LAST: beat 505 lacks LAST, so that beat and all later bytes drain.
    launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 3);
    for (int unsigned beat = 0; beat < (INPUT_ELEMENTS / 8);
         beat = beat + 1)
      send_beat(beat * 8, 8'hff, 1'b0);
    send_beat(INPUT_ELEMENTS, 8'hff, 1'b1);
    collect_done(ABI2_RUNTIME_ERROR_PROTOCOL, INPUT_ELEMENTS - 8, 3,
                 "late LAST");

    // Non-LAST keep must be full and any keep must be LSB-contiguous.
    launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 4);
    send_beat(0, 8'hf7, 1'b0);
    send_beat(8, 8'hff, 1'b1);
    collect_done(ABI2_RUNTIME_ERROR_PROTOCOL, 0, 4, "bad KEEP");

    // A SPAD fault stops writes but drains the already-started AXI frame.
    launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 5);
    inject_bounds_q = 1'b1;
    send_beat(0, 8'hff, 1'b0);
    while (!stream_ready) @(posedge clk);
    send_beat(8, 8'hff, 1'b1);
    collect_done(ABI2_RUNTIME_ERROR_SPAD_BOUNDS, 0, 5,
                 "SPAD bounds response");

    // Flush suppresses completion and drains through the next LAST boundary.
    launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 6);
    send_beat(0, 8'hff, 1'b0);
    repeat (2) @(posedge clk);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    send_beat(8, 8'hff, 1'b1);
    repeat (3) @(posedge clk);
    if (done_valid || !cmd_ready)
      $fatal(1, "flush drain did not return idle without completion");

    // Common hard flush must not wait for a LAST from a cancelled source.
    // Exercise before any beat, across consume/write microstates, and while
    // already soft-draining. No synthetic LAST is supplied after cancellation.
    for (int boundary = 0; boundary < 12; boundary++) begin
      launch(1'b0, ABI2_BUFFER_ACT_SRC, 0, 101, 40, 1, 20+boundary);
      if (boundary != 0) send_beat(0, 8'hff, 1'b0);
      repeat (boundary % 10) @(negedge clk);
      if (boundary == 11) begin
        @(negedge clk); flush = 1'b1;
        @(negedge clk); flush = 1'b0;
      end
      @(negedge clk); hard_flush = 1'b1;
      #1;
      if (stream_ready || spad_wr_valid || done_valid || cmd_ready)
        $fatal(1, "hard flush exposed a transaction boundary=%0d", boundary);
      repeat (2) @(negedge clk);
      hard_flush = 1'b0;
      repeat (3) @(negedge clk);
      if (done_valid || !cmd_ready || stream_ready || spad_wr_valid)
        $fatal(1, "hard flush did not cancel without LAST boundary=%0d", boundary);
    end
    $display("ABI2_INPUT_HARD_FLUSH_PASS boundaries=12 no_last=1 no_completion=1");

    // Invalid command is rejected without consuming a stream beat.
    launch(1'b0, ABI2_BUFFER_ACT_DST, 0, 101, 40, 1, 7);
    collect_done(ABI2_RUNTIME_ERROR_BAD_JOB, 0, 7, "bad input target");

    $display("abi2_input_loader_tb PASS input_beats=505 writes=%0d",
             write_request_count_q);
    $finish;
  end
endmodule
