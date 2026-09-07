`timescale 1ns/1ps

module abi2_copy_engine_tb;
  import kws_npu_abi2_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic src_role_is_b;
  logic cmd_src_role_is_b;
  logic copy_spad_src_role_is_b;
  logic spad_src_role_is_b;
  logic expected_copy_role;

  logic          cmd_valid;
  logic          cmd_ready;
  abi2_buffer_e  cmd_src_sel;
  abi2_buffer_e  cmd_dst_sel;
  logic [12:0]   cmd_src_base;
  logic [12:0]   cmd_dst_base;
  logic [6:0]    cmd_width;
  logic [5:0]    cmd_height;
  logic [5:0]    cmd_channels;
  logic          done_valid;
  logic          done_ready;
  logic          done_error;
  logic          done_bounds_error;

  logic                                copy_rd_req_valid;
  logic                                copy_rd_req_ready;
  abi2_buffer_e                        copy_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]          copy_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    copy_rd_addr;
  logic                                copy_rd_rsp_valid;
  logic                                copy_rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0]          copy_rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0]     copy_rd_rsp_data;
  logic                                copy_rd_rsp_bounds_error;
  logic                                copy_wr_valid;
  logic                                copy_wr_ready;
  abi2_buffer_e                        copy_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]          copy_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    copy_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]     copy_wr_data;
  logic                                copy_wr_commit;
  logic                                copy_wr_bounds_error;

  logic                                host_select;
  logic                                host_rd_req_valid;
  abi2_buffer_e                        host_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]          host_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    host_rd_addr;
  logic                                host_rd_rsp_ready;
  logic                                host_wr_valid;
  abi2_buffer_e                        host_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]          host_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    host_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]     host_wr_data;

  logic                                allow_copy_rd_req;
  logic                                allow_copy_rd_rsp;
  logic                                allow_copy_wr;

  logic                                spad_rd_req_valid;
  logic                                spad_rd_req_ready;
  abi2_buffer_e                        spad_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]          spad_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    spad_rd_addr;
  logic                                spad_rd_rsp_valid;
  logic                                spad_rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0]          spad_rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0]     spad_rd_rsp_data;
  logic                                spad_rd_rsp_bounds_error;
  logic                                spad_wr_valid;
  logic                                spad_wr_ready;
  abi2_buffer_e                        spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]          spad_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]     spad_wr_data;
  logic                                spad_wr_commit;
  logic                                spad_wr_bounds_error;
  logic                                spad_bounds_error;

  int unsigned copy_read_accepts;
  int unsigned copy_write_accepts;
  logic [12:0] last_copy_read_addr;
  logic [SPAD_BANK_COUNT-1:0] last_copy_read_lanes;

  localparam int unsigned OVERLAP_WIDTH = 3;
  localparam int unsigned OVERLAP_HEIGHT = 1;
  localparam int unsigned OVERLAP_CHANNELS = 5;
  localparam int unsigned OVERLAP_GROUP_COUNT =
      (OVERLAP_CHANNELS + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
  localparam int unsigned OVERLAP_ENTRY_COUNT =
      OVERLAP_WIDTH * OVERLAP_HEIGHT * OVERLAP_GROUP_COUNT;
  localparam logic [12:0] HIGH_OVERLAP_SRC_BASE = 13'd500;
  localparam logic [12:0] HIGH_OVERLAP_DST_BASE =
      HIGH_OVERLAP_SRC_BASE + 1'b1;
  localparam logic [12:0] LOW_OVERLAP_DST_BASE = 13'd600;
  localparam logic [12:0] LOW_OVERLAP_SRC_BASE =
      LOW_OVERLAP_DST_BASE + 1'b1;
  localparam logic [SPAD_BANK_COUNT-1:0] OVERLAP_TAIL_LANES =
      {{(SPAD_BANK_COUNT-1){1'b0}}, 1'b1};

  abi2_copy_engine u_copy (
    .clk_i                      (clk),
    .rst_ni                     (rst_n),
    .flush_i                    (flush),
    .cmd_valid_i                (cmd_valid),
    .cmd_ready_o                (cmd_ready),
    .cmd_src_role_is_b_i        (cmd_src_role_is_b),
    .cmd_src_sel_i              (cmd_src_sel),
    .cmd_dst_sel_i              (cmd_dst_sel),
    .cmd_src_base_i             (cmd_src_base),
    .cmd_dst_base_i             (cmd_dst_base),
    .cmd_width_i                (cmd_width),
    .cmd_height_i               (cmd_height),
    .cmd_channels_i             (cmd_channels),
    .done_valid_o               (done_valid),
    .done_ready_i               (done_ready),
    .done_error_o               (done_error),
    .done_bounds_error_o        (done_bounds_error),
    .spad_src_role_is_b_o       (copy_spad_src_role_is_b),
    .spad_rd_req_valid_o        (copy_rd_req_valid),
    .spad_rd_req_ready_i        (copy_rd_req_ready),
    .spad_rd_buffer_o           (copy_rd_buffer),
    .spad_rd_lane_valid_o       (copy_rd_lane_valid),
    .spad_rd_addr_o             (copy_rd_addr),
    .spad_rd_rsp_valid_i        (copy_rd_rsp_valid),
    .spad_rd_rsp_ready_o        (copy_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i   (copy_rd_rsp_lane_valid),
    .spad_rd_rsp_data_i         (copy_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i (copy_rd_rsp_bounds_error),
    .spad_wr_valid_o            (copy_wr_valid),
    .spad_wr_ready_i            (copy_wr_ready),
    .spad_wr_buffer_o           (copy_wr_buffer),
    .spad_wr_lane_valid_o       (copy_wr_lane_valid),
    .spad_wr_addr_o             (copy_wr_addr),
    .spad_wr_data_o             (copy_wr_data),
    .spad_wr_commit_i           (copy_wr_commit),
    .spad_wr_bounds_error_i     (copy_wr_bounds_error)
  );

  activation_spad_a8 u_spad (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .src_role_is_b_i       (spad_src_role_is_b),
    .rd_req_valid_i        (spad_rd_req_valid),
    .rd_req_ready_o        (spad_rd_req_ready),
    .rd_buffer_i           (spad_rd_buffer),
    .rd_lane_valid_i       (spad_rd_lane_valid),
    .rd_addr_i             (spad_rd_addr),
    .rd_rsp_valid_o        (spad_rd_rsp_valid),
    .rd_rsp_ready_i        (spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o   (spad_rd_rsp_lane_valid),
    .rd_rsp_data_o         (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o (spad_rd_rsp_bounds_error),
    .wr_valid_i            (spad_wr_valid),
    .wr_ready_o            (spad_wr_ready),
    .wr_buffer_i           (spad_wr_buffer),
    .wr_lane_valid_i       (spad_wr_lane_valid),
    .wr_addr_i             (spad_wr_addr),
    .wr_data_i             (spad_wr_data),
    .wr_commit_o           (spad_wr_commit),
    .wr_bounds_error_o     (spad_wr_bounds_error),
    .bounds_error_o        (spad_bounds_error)
  );

  // Idle-side host mux.  The gates model arbitration/backpressure between the
  // engine and a real SPAD without changing either endpoint's handshake view.
  always_comb begin
    spad_src_role_is_b = host_select ? src_role_is_b :
                         copy_spad_src_role_is_b;
    spad_rd_req_valid = host_select ? host_rd_req_valid :
                        (copy_rd_req_valid && allow_copy_rd_req);
    spad_rd_buffer = host_select ? host_rd_buffer : copy_rd_buffer;
    spad_rd_lane_valid = host_select ? host_rd_lane_valid :
                         copy_rd_lane_valid;
    spad_rd_addr = host_select ? host_rd_addr : copy_rd_addr;
    copy_rd_req_ready = !host_select && allow_copy_rd_req &&
                        spad_rd_req_ready;

    spad_rd_rsp_ready = host_select ? host_rd_rsp_ready :
                        (copy_rd_rsp_ready && allow_copy_rd_rsp);
    copy_rd_rsp_valid = !host_select && allow_copy_rd_rsp &&
                        spad_rd_rsp_valid;
    copy_rd_rsp_lane_valid = spad_rd_rsp_lane_valid;
    copy_rd_rsp_data = spad_rd_rsp_data;
    copy_rd_rsp_bounds_error = spad_rd_rsp_bounds_error;

    spad_wr_valid = host_select ? host_wr_valid :
                    (copy_wr_valid && allow_copy_wr);
    spad_wr_buffer = host_select ? host_wr_buffer : copy_wr_buffer;
    spad_wr_lane_valid = host_select ? host_wr_lane_valid :
                         copy_wr_lane_valid;
    spad_wr_addr = host_select ? host_wr_addr : copy_wr_addr;
    spad_wr_data = host_select ? host_wr_data : copy_wr_data;
    copy_wr_ready = !host_select && allow_copy_wr && spad_wr_ready;
    copy_wr_commit = !host_select && spad_wr_commit;
    copy_wr_bounds_error = !host_select && spad_wr_bounds_error;
  end

  always #5 clk = ~clk;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      copy_read_accepts  <= 0;
      copy_write_accepts <= 0;
      last_copy_read_addr <= '0;
      last_copy_read_lanes <= '0;
    end else begin
      if (!host_select && spad_rd_req_valid && spad_rd_req_ready) begin
        copy_read_accepts <= copy_read_accepts + 1;
        last_copy_read_addr <= spad_rd_addr[0];
        last_copy_read_lanes <= spad_rd_lane_valid;
      end
      if (!host_select && spad_wr_valid && spad_wr_ready) begin
        copy_write_accepts <= copy_write_accepts + 1;
      end
      if (done_valid && !done_ready &&
          (copy_rd_req_valid || copy_wr_valid)) begin
        $fatal(1, "COPY produced SPAD side effects under completion backpressure");
      end
      if (!flush && !host_select && !cmd_ready &&
          (copy_spad_src_role_is_b !== expected_copy_role)) begin
        $fatal(1, "COPY role changed after command acceptance");
      end
    end
  end

  function automatic logic [7:0] main_value(
    input int unsigned position,
    input int unsigned group,
    input int unsigned lane
  );
    main_value = 8'h10 + position * 8 + group * 4 + lane;
  endfunction

  function automatic logic [7:0] overlap_value(
    input logic [7:0] tag,
    input int unsigned entry_offset,
    input int unsigned lane
  );
    overlap_value = tag + entry_offset * SPAD_BANK_COUNT + lane;
  endfunction

  task automatic host_write_word(
    input abi2_buffer_e                    buffer,
    input logic [12:0]                     entry,
    input logic [SPAD_BANK_COUNT-1:0]      lane_valid,
    input logic [SPAD_BANK_COUNT-1:0][7:0] data,
    input string                           name
  );
    begin
      if (!host_select) begin
        $fatal(1, "%s: host write attempted while COPY owned the SPAD", name);
      end
      @(negedge clk);
      host_wr_buffer = buffer;
      host_wr_lane_valid = lane_valid;
      host_wr_data = data;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        host_wr_addr[lane] = entry;
      end
      host_wr_valid = 1'b1;
      if (!spad_wr_ready) begin
        $fatal(1, "%s: host write SPAD not ready", name);
      end
      @(posedge clk);
      @(negedge clk);
      host_wr_valid = 1'b0;
      if (!spad_wr_commit || spad_wr_bounds_error) begin
        $fatal(1, "%s: host write failed commit=%0b error=%0b",
               name, spad_wr_commit, spad_wr_bounds_error);
      end
      @(posedge clk);
      @(negedge clk);
      if (spad_wr_commit || spad_wr_bounds_error) begin
        $fatal(1, "%s: host write status did not clear", name);
      end
    end
  endtask

  task automatic host_read_word(
    input abi2_buffer_e                    buffer,
    input logic [12:0]                     entry,
    input logic [SPAD_BANK_COUNT-1:0]      lane_valid,
    input logic [SPAD_BANK_COUNT-1:0][7:0] expected,
    input string                           name
  );
    begin
      if (!host_select) begin
        $fatal(1, "%s: host read attempted while COPY owned the SPAD", name);
      end
      @(negedge clk);
      host_rd_buffer = buffer;
      host_rd_lane_valid = lane_valid;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        host_rd_addr[lane] = entry;
      end
      host_rd_req_valid = 1'b1;
      host_rd_rsp_ready = 1'b0;
      if (!spad_rd_req_ready) begin
        $fatal(1, "%s: host read SPAD not ready", name);
      end
      @(posedge clk);
      @(negedge clk);
      host_rd_req_valid = 1'b0;
      if (!spad_rd_rsp_valid || spad_rd_rsp_bounds_error ||
          (spad_rd_rsp_lane_valid !== lane_valid) ||
          (spad_rd_rsp_data !== expected)) begin
        $fatal(1,
               "%s: host read mismatch valid=%0b err=%0b lanes=%h/%h data=%h/%h",
               name, spad_rd_rsp_valid, spad_rd_rsp_bounds_error,
               spad_rd_rsp_lane_valid, lane_valid,
               spad_rd_rsp_data, expected);
      end
      host_rd_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      host_rd_rsp_ready = 1'b0;
      if (spad_rd_rsp_valid) begin
        $fatal(1, "%s: host read response did not retire", name);
      end
    end
  endtask

  task automatic issue_copy(
    input abi2_buffer_e source,
    input abi2_buffer_e destination,
    input logic [12:0]  source_base,
    input logic [12:0]  destination_base,
    input logic [6:0]   width,
    input logic [5:0]   height,
    input logic [5:0]   channels,
    input string        name
  );
    begin
      host_select = 1'b0;
      @(negedge clk);
      cmd_src_role_is_b = src_role_is_b;
      expected_copy_role = src_role_is_b;
      cmd_src_sel  = source;
      cmd_dst_sel  = destination;
      cmd_src_base = source_base;
      cmd_dst_base = destination_base;
      cmd_width    = width;
      cmd_height   = height;
      cmd_channels = channels;
      cmd_valid    = 1'b1;
      if (!cmd_ready) begin
        $fatal(1, "%s: command endpoint not ready", name);
      end
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic wait_completion(
    input logic expected_error,
    input logic expected_bounds_error,
    input int unsigned hold_cycles,
    input string name
  );
    int unsigned cycles;
    begin
      cycles = 0;
      while (!done_valid && (cycles < 4000)) begin
        @(posedge clk);
        @(negedge clk);
        cycles = cycles + 1;
      end
      if (!done_valid) begin
        $fatal(1, "%s: completion timeout", name);
      end
      if (copy_spad_src_role_is_b !== expected_copy_role) begin
        $fatal(1, "%s: latched role changed before completion", name);
      end
      if ((done_error !== expected_error) ||
          (done_bounds_error !== expected_bounds_error) || cmd_ready) begin
        $fatal(1, "%s: bad completion error=%0b/%0b bounds=%0b/%0b ready=%0b",
               name, done_error, expected_error,
               done_bounds_error, expected_bounds_error, cmd_ready);
      end
      repeat (hold_cycles) begin
        if (!done_valid || (done_error !== expected_error) ||
            (done_bounds_error !== expected_bounds_error) ||
            copy_rd_req_valid || copy_wr_valid ||
            (copy_spad_src_role_is_b !== expected_copy_role)) begin
          $fatal(1, "%s: completion changed under backpressure", name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      done_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      done_ready = 1'b0;
      if (done_valid || !cmd_ready) begin
        $fatal(1, "%s: completion handshake did not return to idle", name);
      end
      if (copy_spad_src_role_is_b !== expected_copy_role) begin
        $fatal(1, "%s: role changed during completion handshake", name);
      end
      host_select = 1'b1;
    end
  endtask

  initial begin : p_watchdog
    #1000000;
    $fatal(1, "abi2_copy_engine_tb timeout");
  end

  initial begin : p_test
    logic [SPAD_BANK_COUNT-1:0][7:0] data;
    logic [SPAD_BANK_COUNT-1:0][7:0] expected;
    logic [SPAD_BANK_COUNT-1:0][12:0] held_addr;
    logic [SPAD_BANK_COUNT-1:0][7:0] held_data;
    logic [SPAD_BANK_COUNT-1:0] held_lanes;
    int unsigned reads_before;
    int unsigned writes_before;

    clk                      = 1'b0;
    rst_n                    = 1'b0;
    flush                    = 1'b0;
    src_role_is_b            = 1'b0;
    cmd_src_role_is_b        = 1'b0;
    expected_copy_role       = 1'b0;
    cmd_valid                = 1'b0;
    cmd_src_sel              = ABI2_BUFFER_ACT_SRC;
    cmd_dst_sel              = ABI2_BUFFER_ACT_DST;
    cmd_src_base             = '0;
    cmd_dst_base             = '0;
    cmd_width                = '0;
    cmd_height               = '0;
    cmd_channels             = '0;
    done_ready               = 1'b0;
    host_select              = 1'b1;
    host_rd_req_valid        = 1'b0;
    host_rd_buffer           = ABI2_BUFFER_ACT_SRC;
    host_rd_lane_valid       = '0;
    host_rd_addr             = '0;
    host_rd_rsp_ready        = 1'b0;
    host_wr_valid            = 1'b0;
    host_wr_buffer           = ABI2_BUFFER_ACT_SRC;
    host_wr_lane_valid       = '0;
    host_wr_addr             = '0;
    host_wr_data             = '0;
    allow_copy_rd_req        = 1'b1;
    allow_copy_rd_rsp        = 1'b1;
    allow_copy_wr            = 1'b1;

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    #1;
    if (!cmd_ready) begin
      $fatal(1, "COPY command endpoint did not leave reset");
    end

    // Seed a 3x2x5 tensor at nonzero bases.  Destination tail lanes contain
    // sentinels and must survive the C=5 final-group write mask.
    for (integer position = 0; position < 6; position = position + 1) begin
      for (integer group = 0; group < 2; group = group + 1) begin
        data = '0;
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          if ((group * SPAD_BANK_COUNT + lane) < 5) begin
            data[lane] = main_value(position, group, lane);
          end
        end
        host_write_word(ABI2_BUFFER_ACT_SRC, 7 + position * 2 + group,
                        (group == 0) ? 4'b1111 : 4'b0001,
                        data, "seed main source");
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          data[lane] = 8'he0 + lane;
        end
        host_write_word(ABI2_BUFFER_ACT_DST, 29 + position * 2 + group,
                        4'b1111, data, "seed main destination sentinel");
      end
    end

    // Force request, response and write backpressure on the first C4 word.
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    allow_copy_rd_req = 1'b0;
    allow_copy_rd_rsp = 1'b0;
    allow_copy_wr = 1'b0;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
               13'd7, 13'd29, 7'd3, 6'd2, 6'd5,
               "main backpressured COPY");
    if (!copy_rd_req_valid || (copy_rd_addr[0] != 7) ||
        (copy_rd_lane_valid != 4'b1111)) begin
      $fatal(1, "read request was not presented at the first C4 word");
    end
    held_addr = copy_rd_addr;
    held_lanes = copy_rd_lane_valid;
    repeat (3) begin
      @(posedge clk);
      @(negedge clk);
      if (!copy_rd_req_valid || (copy_rd_addr !== held_addr) ||
          (copy_rd_lane_valid !== held_lanes) || copy_wr_valid) begin
        $fatal(1, "read request changed under arbitration backpressure");
      end
    end
    allow_copy_rd_req = 1'b1;
    @(posedge clk);
    @(negedge clk);
    if (!spad_rd_rsp_valid || copy_rd_rsp_valid) begin
      $fatal(1, "read response backpressure setup failed");
    end
    held_data = spad_rd_rsp_data;
    repeat (3) begin
      @(posedge clk);
      @(negedge clk);
      if (!spad_rd_rsp_valid || (spad_rd_rsp_data !== held_data) ||
          copy_wr_valid) begin
        $fatal(1, "SPAD response changed under COPY response backpressure");
      end
    end
    allow_copy_rd_rsp = 1'b1;
    @(posedge clk);
    @(negedge clk);
    if (!copy_wr_valid || (copy_wr_addr[0] != 29) ||
        (copy_wr_data !== held_data) ||
        (copy_wr_lane_valid != 4'b1111)) begin
      $fatal(1, "write request was not derived from the held response");
    end
    held_addr = copy_wr_addr;
    held_data = copy_wr_data;
    held_lanes = copy_wr_lane_valid;
    repeat (3) begin
      @(posedge clk);
      @(negedge clk);
      if (!copy_wr_valid || (copy_wr_addr !== held_addr) ||
          (copy_wr_data !== held_data) ||
          (copy_wr_lane_valid !== held_lanes)) begin
        $fatal(1, "write request changed under arbitration backpressure");
      end
    end
    allow_copy_wr = 1'b1;
    wait_completion(1'b0, 1'b0, 4, "main backpressured COPY");
    if (((copy_read_accepts - reads_before) != 12) ||
        ((copy_write_accepts - writes_before) != 12)) begin
      $fatal(1, "main COPY transaction count mismatch reads=%0d writes=%0d",
             copy_read_accepts - reads_before,
             copy_write_accepts - writes_before);
    end

    for (integer position = 0; position < 6; position = position + 1) begin
      for (integer group = 0; group < 2; group = group + 1) begin
        expected = '0;
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          if ((group * SPAD_BANK_COUNT + lane) < 5) begin
            expected[lane] = main_value(position, group, lane);
          end else begin
            expected[lane] = 8'he0 + lane;
          end
        end
        host_read_word(ABI2_BUFFER_ACT_DST, 29 + position * 2 + group,
                       4'b1111, expected, "verify main destination");
      end
    end

    // Same-buffer dst=src+1 is the memmove-dangerous direction.  Seed the
    // union of both ranges, then verify each destination word against the
    // command-start snapshot.  With the old forward walk, every later source
    // word was polluted by the preceding write.
    for (integer entry_offset = 0;
         entry_offset <= OVERLAP_ENTRY_COUNT;
         entry_offset = entry_offset + 1) begin
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        data[lane] = overlap_value(8'h20, entry_offset, lane);
      end
      host_write_word(ABI2_BUFFER_ACT_SRC,
                      HIGH_OVERLAP_SRC_BASE + entry_offset,
                      '1, data, "seed high overlap range");
    end
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_SRC,
               HIGH_OVERLAP_SRC_BASE, HIGH_OVERLAP_DST_BASE,
               OVERLAP_WIDTH, OVERLAP_HEIGHT, OVERLAP_CHANNELS,
               "same-buffer higher overlapping COPY");
    if (!copy_rd_req_valid ||
        (copy_rd_addr[0] !=
         (HIGH_OVERLAP_SRC_BASE + OVERLAP_ENTRY_COUNT - 1)) ||
        (copy_rd_lane_valid != OVERLAP_TAIL_LANES)) begin
      $fatal(1, "higher overlap did not start at the reverse tail word");
    end
    wait_completion(1'b0, 1'b0, 3,
                    "same-buffer higher overlapping COPY");
    if ((last_copy_read_addr != HIGH_OVERLAP_SRC_BASE) ||
        (last_copy_read_lanes != '1)) begin
      $fatal(1, "higher overlap did not finish at the reverse head word");
    end
    if (((copy_read_accepts - reads_before) != OVERLAP_ENTRY_COUNT) ||
        ((copy_write_accepts - writes_before) != OVERLAP_ENTRY_COUNT)) begin
      $fatal(1, "higher overlap transaction count mismatch");
    end
    for (integer entry_offset = 0;
         entry_offset < OVERLAP_ENTRY_COUNT;
         entry_offset = entry_offset + 1) begin
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        if ((((entry_offset % OVERLAP_GROUP_COUNT) * SPAD_BANK_COUNT) + lane) <
            OVERLAP_CHANNELS) begin
          expected[lane] = overlap_value(8'h20, entry_offset, lane);
        end else begin
          expected[lane] = overlap_value(8'h20, entry_offset + 1, lane);
        end
      end
      host_read_word(ABI2_BUFFER_ACT_SRC,
                     HIGH_OVERLAP_DST_BASE + entry_offset,
                     '1, expected, "verify higher overlap snapshot");
    end

    // A lower overlapping destination is safe in the ordinary forward order.
    // Verify both the first/last traversal points and the same tail-lane rule.
    for (integer entry_offset = 0;
         entry_offset <= OVERLAP_ENTRY_COUNT;
         entry_offset = entry_offset + 1) begin
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        data[lane] = overlap_value(8'h80, entry_offset, lane);
      end
      host_write_word(ABI2_BUFFER_ACT_DST,
                      LOW_OVERLAP_DST_BASE + entry_offset,
                      '1, data, "seed low overlap range");
    end
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    issue_copy(ABI2_BUFFER_ACT_DST, ABI2_BUFFER_ACT_DST,
               LOW_OVERLAP_SRC_BASE, LOW_OVERLAP_DST_BASE,
               OVERLAP_WIDTH, OVERLAP_HEIGHT, OVERLAP_CHANNELS,
               "same-buffer lower overlapping COPY");
    if (!copy_rd_req_valid ||
        (copy_rd_addr[0] != LOW_OVERLAP_SRC_BASE) ||
        (copy_rd_lane_valid != '1)) begin
      $fatal(1, "lower overlap did not start at the forward head word");
    end
    wait_completion(1'b0, 1'b0, 3,
                    "same-buffer lower overlapping COPY");
    if ((last_copy_read_addr !=
         (LOW_OVERLAP_SRC_BASE + OVERLAP_ENTRY_COUNT - 1)) ||
        (last_copy_read_lanes != OVERLAP_TAIL_LANES)) begin
      $fatal(1, "lower overlap did not finish at the forward tail word");
    end
    if (((copy_read_accepts - reads_before) != OVERLAP_ENTRY_COUNT) ||
        ((copy_write_accepts - writes_before) != OVERLAP_ENTRY_COUNT)) begin
      $fatal(1, "lower overlap transaction count mismatch");
    end
    for (integer entry_offset = 0;
         entry_offset < OVERLAP_ENTRY_COUNT;
         entry_offset = entry_offset + 1) begin
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        if ((((entry_offset % OVERLAP_GROUP_COUNT) * SPAD_BANK_COUNT) + lane) <
            OVERLAP_CHANNELS) begin
          expected[lane] = overlap_value(8'h80, entry_offset + 1, lane);
        end else begin
          expected[lane] = overlap_value(8'h80, entry_offset, lane);
        end
      end
      host_read_word(ABI2_BUFFER_ACT_DST,
                     LOW_OVERLAP_DST_BASE + entry_offset,
                     '1, expected, "verify lower overlap snapshot");
    end

    // Role=1 reverses logical ACT_SRC/ACT_DST physical ownership.  Observe the
    // result again after returning to role=0 to prove the physical mapping.
    src_role_is_b = 1'b1;
    data = '{8'h44, 8'h33, 8'h22, 8'h11};
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd90, 4'b1111,
                    data, "seed role-1 logical source");
    expected = '{8'hd4, 8'hd3, 8'hd2, 8'hd1};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd110, 4'b1111,
                    expected, "seed role-1 logical destination");
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
               13'd90, 13'd110, 7'd1, 6'd1, 6'd4,
               "role-1 COPY");
    wait_completion(1'b0, 1'b0, 1, "role-1 COPY");
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd110, 4'b1111,
                   data, "verify role-1 destination");
    src_role_is_b = 1'b0;
    host_read_word(ABI2_BUFFER_ACT_SRC, 13'd110, 4'b1111,
                   data, "role-0 observes physical A result");
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd90, 4'b1111,
                   data, "role-0 observes physical B source");

    // The command role is part of the accepted command, not a live global
    // control.  Hold the first request, flip both external role inputs, then
    // prove that the entire transfer and completion still use role=0.
    data = '{8'h14, 8'h13, 8'h12, 8'h11};
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd700, '1,
                    data, "seed role-lock source physical A");
    expected = '{8'h24, 8'h23, 8'h22, 8'h21};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd700, '1,
                    expected, "seed role-lock source decoy physical B");
    expected = '{8'h34, 8'h33, 8'h32, 8'h31};
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd710, '1,
                    expected, "seed role-lock wrong destination physical A");
    expected = '{8'h44, 8'h43, 8'h42, 8'h41};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd710, '1,
                    expected, "seed role-lock destination physical B");
    allow_copy_rd_req = 1'b0;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
               13'd700, 13'd710, 7'd1, 6'd1, 6'd4,
               "role-lock COPY");
    if (!copy_rd_req_valid || copy_spad_src_role_is_b ||
        spad_src_role_is_b) begin
      $fatal(1, "role-lock COPY did not start with accepted role=0");
    end
    cmd_src_role_is_b = 1'b1;
    src_role_is_b = 1'b1;
    repeat (3) begin
      @(posedge clk);
      @(negedge clk);
      if (!copy_rd_req_valid || copy_spad_src_role_is_b ||
          spad_src_role_is_b) begin
        $fatal(1, "live role input changed a held COPY request");
      end
    end
    allow_copy_rd_req = 1'b1;
    wait_completion(1'b0, 1'b0, 4, "role-lock COPY");

    // host role=1 observes physical B through logical ACT_SRC and physical A
    // through logical ACT_DST.  Only physical B destination may have changed.
    data = '{8'h14, 8'h13, 8'h12, 8'h11};
    host_read_word(ABI2_BUFFER_ACT_SRC, 13'd710, '1,
                   data, "role-lock copied into physical B");
    expected = '{8'h34, 8'h33, 8'h32, 8'h31};
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd710, '1,
                   expected, "role-lock preserved physical A destination");
    expected = '{8'h24, 8'h23, 8'h22, 8'h21};
    host_read_word(ABI2_BUFFER_ACT_SRC, 13'd700, '1,
                   expected, "role-lock preserved physical B decoy");
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd700, '1,
                   data, "role-lock read physical A source");
    src_role_is_b = 1'b0;

    // Flush while a request is held off: neither the pending command nor its
    // presented write may survive, destination memory stays unchanged, and
    // the captured role is cleared.
    src_role_is_b = 1'b1;
    data = '{8'h84, 8'h83, 8'h82, 8'h81};
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd140, 4'b1111,
                    data, "seed flush source");
    expected = '{8'h94, 8'h93, 8'h92, 8'h91};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd150, 4'b1111,
                    expected, "seed flush destination");
    allow_copy_rd_req = 1'b0;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
               13'd140, 13'd150, 7'd1, 6'd1, 6'd4,
               "flushed COPY");
    if (!copy_rd_req_valid || !copy_spad_src_role_is_b ||
        !spad_src_role_is_b) begin
      $fatal(1, "flush test did not hold a role=1 COPY read request");
    end
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    if (copy_rd_req_valid || copy_wr_valid || done_valid || cmd_ready ||
        copy_spad_src_role_is_b || spad_src_role_is_b) begin
      $fatal(1, "flush did not synchronously cancel/block COPY");
    end
    flush = 1'b0;
    allow_copy_rd_req = 1'b1;
    #1;
    if (!cmd_ready) begin
      $fatal(1, "COPY did not recover after flush");
    end
    host_select = 1'b1;
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd150, 4'b1111,
                   expected, "flush preserved destination");
    src_role_is_b = 1'b0;

    // Malformed direct commands are rejected before group_count truncation or
    // any SPAD request.  Normal integration receives only decoded commands,
    // but this guard prevents channels=33..63 from deadlocking standalone use.
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
               13'd0, 13'd0, 7'd1, 6'd1, DESC_CIN_MAX + 1,
               "channels above ABI max");
    wait_completion(1'b1, 1'b0, 2, "channels above ABI max");
    if ((copy_read_accepts != reads_before) ||
        (copy_write_accepts != writes_before)) begin
      $fatal(1, "malformed command generated a SPAD side effect");
    end

    // A real SPAD read bounds response on the second C4 group must terminate
    // the command without writing that group or issuing anything afterwards.
    data = '{8'h74, 8'h73, 8'h72, 8'h71};
    host_write_word(ABI2_BUFFER_F1_P0,
                    F1_ENTRIES_PER_BANK - 1, 4'b1111,
                    data, "seed final legal F1 source");
    expected = '{8'hc4, 8'hc3, 8'hc2, 8'hc1};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd300, 4'b1111,
                    expected, "seed read-error destination group0");
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd301, 4'b1111,
                    expected, "seed read-error destination group1");
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    issue_copy(ABI2_BUFFER_F1_P0, ABI2_BUFFER_ACT_DST,
               F1_ENTRIES_PER_BANK - 1, 13'd300,
               7'd1, 6'd1, 6'd5, "read bounds COPY");
    wait_completion(1'b1, 1'b1, 4, "read bounds COPY");
    if (((copy_read_accepts - reads_before) != 2) ||
        ((copy_write_accepts - writes_before) != 1)) begin
      $fatal(1, "read-error side-effect count mismatch reads=%0d writes=%0d",
             copy_read_accepts - reads_before,
             copy_write_accepts - writes_before);
    end
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd300, 4'b1111,
                   data, "read error committed prior legal group");
    host_read_word(ABI2_BUFFER_ACT_DST, 13'd301, 4'b1111,
                   expected, "read error suppressed faulting group");

    // Exercise the write-error input as well: the second destination entry is
    // outside F1, so the SPAD atomically rejects it and the engine completes
    // with a sticky bounds indication.
    data = '{8'h64, 8'h63, 8'h62, 8'h61};
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd400, 4'b1111,
                    data, "seed write-error source group0");
    expected = '0;
    expected[0] = 8'h65;
    host_write_word(ABI2_BUFFER_ACT_SRC, 13'd401, 4'b0001,
                    expected, "seed write-error source group1");
    expected = '{8'hb4, 8'hb3, 8'hb2, 8'hb1};
    host_write_word(ABI2_BUFFER_F1_P1,
                    F1_ENTRIES_PER_BANK - 1, 4'b1111,
                    expected, "seed write-error F1 destination");
    reads_before = copy_read_accepts;
    writes_before = copy_write_accepts;
    issue_copy(ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_F1_P1,
               13'd400, F1_ENTRIES_PER_BANK - 1,
               7'd1, 6'd1, 6'd5, "write bounds COPY");
    wait_completion(1'b1, 1'b1, 4, "write bounds COPY");
    if (((copy_read_accepts - reads_before) != 2) ||
        ((copy_write_accepts - writes_before) != 2)) begin
      $fatal(1, "write-error transaction count mismatch reads=%0d writes=%0d",
             copy_read_accepts - reads_before,
             copy_write_accepts - writes_before);
    end
    data = '{8'h64, 8'h63, 8'h62, 8'h61};
    host_read_word(ABI2_BUFFER_F1_P1,
                   F1_ENTRIES_PER_BANK - 1, 4'b1111,
                   data, "write error committed prior legal group");

    $display("abi2_copy_engine_tb PASS");
    $finish;
  end

endmodule
