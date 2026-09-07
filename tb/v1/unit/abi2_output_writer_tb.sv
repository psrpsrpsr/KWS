`timescale 1ns/1ps

module abi2_output_writer_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic cmd_valid;
  logic cmd_ready;
  abi2_job_id_t cmd_job_id;
  abi2_desc_index_t cmd_op_tag;
  abi2_desc_index_t cmd_descriptor_index;
  logic cmd_role;
  abi2_buffer_e cmd_source;
  abi2_spad_addr_t cmd_base;
  logic spad_role;
  logic rd_req_valid;
  logic rd_req_ready;
  abi2_buffer_e rd_buffer;
  logic [SPAD_BANK_COUNT-1:0] rd_lane_valid;
  abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] rd_addr;
  logic rd_rsp_valid;
  logic rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0] rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0] rd_rsp_data;
  logic rd_rsp_bounds_error;
  logic stream_valid;
  logic stream_ready;
  logic [63:0] stream_data;
  logic [7:0] stream_keep;
  logic stream_last;
  logic done_valid;
  logic done_ready;
  abi2_engine_completion_t done;

  logic [15:0] lfsr_q;
  logic force_stream_stall_q;
  logic inject_bounds_q;
  logic inject_lane_error_q;
  logic monitor_reads_q;
  logic monitor_stream_q;
  logic expected_role_q;
  abi2_buffer_e expected_buffer_q;
  int unsigned expected_base_q;
  int unsigned read_request_count_q;
  int unsigned stream_beat_count_q;
  logic stalled_q;
  logic [63:0] stalled_data_q;
  logic [7:0] stalled_keep_q;
  logic stalled_last_q;

  abi2_output_writer u_dut (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .flush_i                  (flush),
    .cmd_valid_i              (cmd_valid),
    .cmd_ready_o              (cmd_ready),
    .cmd_job_id_i             (cmd_job_id),
    .cmd_op_tag_i             (cmd_op_tag),
    .cmd_descriptor_index_i   (cmd_descriptor_index),
    .cmd_src_role_is_b_i      (cmd_role),
    .cmd_source_sel_i         (cmd_source),
    .cmd_base_i               (cmd_base),
    .spad_src_role_is_b_o     (spad_role),
    .spad_rd_req_valid_o      (rd_req_valid),
    .spad_rd_req_ready_i      (rd_req_ready),
    .spad_rd_buffer_o         (rd_buffer),
    .spad_rd_lane_valid_o     (rd_lane_valid),
    .spad_rd_addr_o           (rd_addr),
    .spad_rd_rsp_valid_i      (rd_rsp_valid),
    .spad_rd_rsp_ready_o      (rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i (rd_rsp_lane_valid),
    .spad_rd_rsp_data_i       (rd_rsp_data),
    .spad_rd_rsp_bounds_error_i(rd_rsp_bounds_error),
    .stream_valid_o           (stream_valid),
    .stream_ready_i           (stream_ready),
    .stream_data_o            (stream_data),
    .stream_keep_o            (stream_keep),
    .stream_last_o            (stream_last),
    .done_valid_o             (done_valid),
    .done_ready_i             (done_ready),
    .done_o                   (done)
  );

  always #5 clk = ~clk;
  assign rd_req_ready = rst_n && !flush && !rd_rsp_valid &&
                        (lfsr_q[0] || lfsr_q[4]);
  assign stream_ready = rst_n && !flush && !force_stream_stall_q &&
                        (lfsr_q[1] || lfsr_q[5]);

  function automatic logic [7:0] logit(input int unsigned index);
    logit = 8'h80 + index[7:0];
  endfunction

  // Synchronous SPAD response model with stable response-level backpressure.
  always @(posedge clk or negedge rst_n) begin
    int unsigned group_index;
    if (!rst_n) begin
      lfsr_q                  <= 16'h2d;
      rd_rsp_valid            <= 1'b0;
      rd_rsp_lane_valid       <= '0;
      rd_rsp_data             <= '0;
      rd_rsp_bounds_error     <= 1'b0;
      inject_bounds_q         <= 1'b0;
      inject_lane_error_q     <= 1'b0;
      read_request_count_q    <= 0;
      stream_beat_count_q     <= 0;
      stalled_q               <= 1'b0;
      stalled_data_q          <= '0;
      stalled_keep_q          <= '0;
      stalled_last_q          <= 1'b0;
    end else if (flush) begin
      lfsr_q              <= {lfsr_q[14:0], lfsr_q[15] ^ lfsr_q[13]};
      rd_rsp_valid        <= 1'b0;
      rd_rsp_lane_valid   <= '0;
      rd_rsp_data         <= '0;
      rd_rsp_bounds_error <= 1'b0;
      stalled_q           <= 1'b0;
    end else begin
      lfsr_q <= {lfsr_q[14:0],
                 lfsr_q[15] ^ lfsr_q[13] ^ lfsr_q[12] ^ lfsr_q[10]};
      if (rd_rsp_valid && rd_rsp_ready)
        rd_rsp_valid <= 1'b0;

      if (rd_req_valid && rd_req_ready) begin
        read_request_count_q <= read_request_count_q + 1;
        if (monitor_reads_q) begin
          if ((rd_buffer != expected_buffer_q) ||
              (rd_lane_valid != {SPAD_BANK_COUNT{1'b1}}) ||
              (rd_addr[0] != (expected_base_q +
                              (read_request_count_q % 3))) ||
              (rd_addr[1] != rd_addr[0]) ||
              (rd_addr[2] != rd_addr[0]) ||
              (rd_addr[3] != rd_addr[0]) ||
              (spad_role != expected_role_q)) begin
            $fatal(1,
                   "output SPAD request mismatch count=%0d buffer=%0d lanes=%h addr=%0d role=%0b",
                   read_request_count_q, rd_buffer, rd_lane_valid,
                   rd_addr[0], spad_role);
          end
        end
        group_index = int'(rd_addr[0]) - expected_base_q;
        for (int unsigned lane = 0; lane < SPAD_BANK_COUNT;
             lane = lane + 1)
          rd_rsp_data[lane] <= logit(group_index * SPAD_BANK_COUNT + lane);
        rd_rsp_lane_valid <= inject_lane_error_q ? 4'b0111 : 4'b1111;
        rd_rsp_bounds_error <= inject_bounds_q;
        rd_rsp_valid        <= 1'b1;
        inject_bounds_q     <= 1'b0;
        inject_lane_error_q <= 1'b0;
      end

      if (stream_valid && !stream_ready) begin
        if (stalled_q) begin
          if ((stream_data !== stalled_data_q) ||
              (stream_keep !== stalled_keep_q) ||
              (stream_last !== stalled_last_q))
            $fatal(1, "output stream changed under backpressure");
        end else begin
          stalled_q      <= 1'b1;
          stalled_data_q <= stream_data;
          stalled_keep_q <= stream_keep;
          stalled_last_q <= stream_last;
        end
      end else if (stream_valid && stream_ready) begin
        stalled_q <= 1'b0;
        if (monitor_stream_q) begin
          if (stream_keep != 8'hff)
            $fatal(1, "output KEEP must be FF");
          if (stream_beat_count_q == 0) begin
            for (int unsigned index = 0; index < 8; index = index + 1)
              if (stream_data[index*8 +: 8] != logit(index))
                $fatal(1, "first output beat byte %0d mismatch", index);
            if (stream_last)
              $fatal(1, "first output beat asserted LAST");
          end else if (stream_beat_count_q == 1) begin
            for (int unsigned index = 0; index < 4; index = index + 1)
              if (stream_data[index*8 +: 8] != logit(8 + index))
                $fatal(1, "second output beat byte %0d mismatch", index);
            if ((stream_data[63:32] != 0) || !stream_last)
              $fatal(1, "second output beat padding/LAST mismatch");
          end else begin
            $fatal(1, "more than two output stream beats");
          end
          stream_beat_count_q <= stream_beat_count_q + 1;
        end
      end else begin
        stalled_q <= 1'b0;
      end
    end
  end

  task automatic launch(
    input logic role,
    input abi2_buffer_e source,
    input int unsigned base,
    input int unsigned tag
  );
    begin
      @(negedge clk);
      cmd_job_id           = 16'h6b00 + tag;
      cmd_op_tag           = abi2_desc_index_t'(tag);
      cmd_descriptor_index = abi2_desc_index_t'(tag);
      cmd_role             = role;
      cmd_source           = source;
      cmd_base             = abi2_spad_addr_t'(base);
      cmd_valid            = 1'b1;
      do @(posedge clk); while (!cmd_ready);
      @(negedge clk);
      cmd_valid = 1'b0;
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
          (done.descriptor_index != expected_tag))
        $fatal(1,
               "%s completion mismatch class=%0d count=%0d tag=%0d detail=%h",
               name, done.error_class, done.produced_count, done.op_tag,
               done.error_detail);
      repeat (2) begin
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
    #500000;
    $fatal(1, "abi2_output_writer_tb timeout");
  end

  initial begin : p_test
    int unsigned reads_before;

    clk                  = 1'b0;
    rst_n                = 1'b0;
    flush                = 1'b0;
    cmd_valid            = 1'b0;
    cmd_job_id           = '0;
    cmd_op_tag           = '0;
    cmd_descriptor_index = '0;
    cmd_role             = 1'b0;
    cmd_source           = ABI2_BUFFER_ACT_SRC;
    cmd_base             = '0;
    done_ready           = 1'b0;
    force_stream_stall_q = 1'b0;
    monitor_reads_q      = 1'b0;
    monitor_stream_q     = 1'b0;
    expected_role_q      = 1'b0;
    expected_buffer_q    = ABI2_BUFFER_ACT_SRC;
    expected_base_q      = 0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Three C4 reads become exactly two full 64-bit output beats.
    expected_role_q   = 1'b1;
    expected_buffer_q = ABI2_BUFFER_ACT_DST;
    expected_base_q   = 100;
    stream_beat_count_q = 0;
    monitor_reads_q   = 1'b1;
    monitor_stream_q  = 1'b1;
    reads_before      = read_request_count_q;
    launch(1'b1, expected_buffer_q, expected_base_q, 10);
    cmd_role = 1'b0;
    collect_done(ABI2_RUNTIME_ERROR_NONE, OUTPUT_ELEMENTS, 10,
                 "production output");
    monitor_reads_q  = 1'b0;
    monitor_stream_q = 1'b0;
    if (((read_request_count_q - reads_before) != 3) ||
        (stream_beat_count_q != 2))
      $fatal(1, "production output read/beat count mismatch reads=%0d beats=%0d",
             read_request_count_q - reads_before, stream_beat_count_q);

    // F1 has only 512 entries; base 510 cannot contain three C4 groups.
    reads_before = read_request_count_q;
    launch(1'b0, ABI2_BUFFER_F1_P0, 510, 11);
    collect_done(ABI2_RUNTIME_ERROR_SPAD_BOUNDS, 0, 11,
                 "output command bounds");
    if (read_request_count_q != reads_before)
      $fatal(1, "invalid output command issued a SPAD read");

    // Response-level bounds and lane-integrity faults never emit a DMA beat.
    expected_role_q   = 1'b0;
    expected_buffer_q = ABI2_BUFFER_ACT_SRC;
    expected_base_q   = 40;
    inject_bounds_q   = 1'b1;
    launch(1'b0, expected_buffer_q, expected_base_q, 12);
    collect_done(ABI2_RUNTIME_ERROR_SPAD_BOUNDS, 0, 12,
                 "output SPAD bounds");

    expected_base_q     = 50;
    inject_lane_error_q = 1'b1;
    launch(1'b0, expected_buffer_q, expected_base_q, 13);
    collect_done(ABI2_RUNTIME_ERROR_PROTOCOL, 0, 13,
                 "output lane response");

    // Hold the first beat, prove stability, then flush it without completion.
    expected_base_q      = 60;
    force_stream_stall_q = 1'b1;
    launch(1'b0, expected_buffer_q, expected_base_q, 14);
    while (!stream_valid) @(posedge clk);
    repeat (3) @(posedge clk);
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    force_stream_stall_q = 1'b0;
    repeat (3) @(posedge clk);
    if (done_valid || stream_valid || !cmd_ready)
      $fatal(1, "output flush did not cancel and return idle");

    $display("abi2_output_writer_tb PASS reads=%0d output_beats=2",
             read_request_count_q);
    $finish;
  end
endmodule
