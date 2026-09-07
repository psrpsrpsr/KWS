`timescale 1ns/1ps

module activation_spad_a8_tb;
  import kws_npu_abi2_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic src_role_is_b;

  logic                                rd_req_valid;
  logic                                rd_req_ready;
  abi2_buffer_e                        rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]          rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    rd_addr;
  logic                                rd_rsp_valid;
  logic                                rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0]          rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0]     rd_rsp_data;
  logic                                rd_rsp_bounds_error;

  logic                                wr_valid;
  logic                                wr_ready;
  abi2_buffer_e                        wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]          wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0]    wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]     wr_data;
  logic                                wr_commit;
  logic                                wr_bounds_error;
  logic                                bounds_error;

  activation_spad_a8 u_dut (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .src_role_is_b_i       (src_role_is_b),
    .rd_req_valid_i        (rd_req_valid),
    .rd_req_ready_o        (rd_req_ready),
    .rd_buffer_i           (rd_buffer),
    .rd_lane_valid_i       (rd_lane_valid),
    .rd_addr_i             (rd_addr),
    .rd_rsp_valid_o        (rd_rsp_valid),
    .rd_rsp_ready_i        (rd_rsp_ready),
    .rd_rsp_lane_valid_o   (rd_rsp_lane_valid),
    .rd_rsp_data_o         (rd_rsp_data),
    .rd_rsp_bounds_error_o (rd_rsp_bounds_error),
    .wr_valid_i            (wr_valid),
    .wr_ready_o            (wr_ready),
    .wr_buffer_i           (wr_buffer),
    .wr_lane_valid_i       (wr_lane_valid),
    .wr_addr_i             (wr_addr),
    .wr_data_i             (wr_data),
    .wr_commit_o           (wr_commit),
    .wr_bounds_error_o     (wr_bounds_error),
    .bounds_error_o        (bounds_error)
  );

  always #5 clk = ~clk;

  task automatic write_transaction(
    input abi2_buffer_e                     buffer,
    input logic [SPAD_BANK_COUNT-1:0]       lane_valid,
    input logic [SPAD_BANK_COUNT-1:0][12:0] address,
    input logic [SPAD_BANK_COUNT-1:0][7:0]  data,
    input logic                             expected_error,
    input logic                             expected_commit,
    input string                            case_name
  );
    begin
      @(negedge clk);
      wr_buffer     = buffer;
      wr_lane_valid = lane_valid;
      wr_addr       = address;
      wr_data       = data;
      wr_valid      = 1'b1;
      if (!wr_ready) begin
        $fatal(1, "%s: write port was not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      wr_valid = 1'b0;
      if ((wr_bounds_error !== expected_error) ||
          (wr_commit !== expected_commit) ||
          (bounds_error !== expected_error)) begin
        $fatal(1,
               "%s: write status error=%0b/%0b commit=%0b/%0b global=%0b",
               case_name, wr_bounds_error, expected_error, wr_commit,
               expected_commit, bounds_error);
      end
      @(posedge clk);
      @(negedge clk);
      if (wr_bounds_error || wr_commit || bounds_error) begin
        $fatal(1, "%s: write status was not a one-cycle pulse", case_name);
      end
    end
  endtask

  task automatic read_transaction(
    input abi2_buffer_e                     buffer,
    input logic [SPAD_BANK_COUNT-1:0]       lane_valid,
    input logic [SPAD_BANK_COUNT-1:0][12:0] address,
    input logic [SPAD_BANK_COUNT-1:0][7:0]  expected_data,
    input logic                             expected_error,
    input integer                           hold_cycles,
    input string                            case_name
  );
    logic [SPAD_BANK_COUNT-1:0][7:0] held_data;
    logic [SPAD_BANK_COUNT-1:0] held_lanes;
    integer cycle;
    begin
      @(negedge clk);
      rd_buffer     = buffer;
      rd_lane_valid = lane_valid;
      rd_addr       = address;
      rd_req_valid  = 1'b1;
      rd_rsp_ready  = 1'b0;
      if (!rd_req_ready || rd_rsp_valid) begin
        $fatal(1, "%s: read request was not accepted from idle", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      rd_req_valid = 1'b0;
      if (!rd_rsp_valid ||
          (rd_rsp_lane_valid !== lane_valid) ||
          (rd_rsp_bounds_error !== expected_error) ||
          (rd_rsp_data !== expected_data) ||
          (bounds_error !== expected_error)) begin
        $fatal(1,
               "%s: bad response valid=%0b lanes=%h/%h error=%0b/%0b data=%h/%h global=%0b",
               case_name, rd_rsp_valid, rd_rsp_lane_valid, lane_valid,
               rd_rsp_bounds_error, expected_error, rd_rsp_data,
               expected_data, bounds_error);
      end

      held_data  = rd_rsp_data;
      held_lanes = rd_rsp_lane_valid;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (rd_req_ready || !rd_rsp_valid ||
            (rd_rsp_data !== held_data) ||
            (rd_rsp_lane_valid !== held_lanes) ||
            (rd_rsp_bounds_error !== expected_error)) begin
          $fatal(1, "%s: response changed under backpressure", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end

      rd_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rd_rsp_ready = 1'b0;
      if (rd_rsp_valid || !rd_req_ready) begin
        $fatal(1, "%s: response did not retire", case_name);
      end
    end
  endtask

  initial begin : p_watchdog
    #200000;
    $fatal(1, "activation_spad_a8_tb timeout");
  end

  initial begin : p_test
    logic [SPAD_BANK_COUNT-1:0][12:0] address;
    logic [SPAD_BANK_COUNT-1:0][7:0]  data;
    logic [SPAD_BANK_COUNT-1:0][7:0]  expected;

    clk               = 1'b0;
    rst_n             = 1'b0;
    flush             = 1'b0;
    src_role_is_b     = 1'b0;
    rd_req_valid      = 1'b0;
    rd_buffer         = ABI2_BUFFER_ACT_SRC;
    rd_lane_valid     = '0;
    rd_addr           = '0;
    rd_rsp_ready      = 1'b0;
    wr_valid          = 1'b0;
    wr_buffer         = ABI2_BUFFER_ACT_SRC;
    wr_lane_valid     = '0;
    wr_addr           = '0;
    wr_data           = '0;

    if ((SPAD_BANK_COUNT != 4) || (SPAD_WORD_BYTES != 4) ||
        (ACTIVATION_ENTRIES_PER_BANK != 8192) ||
        (F1_ENTRIES_PER_BANK != 512)) begin
      $fatal(1, "ABI2 packed-SPAD constants changed");
    end

    repeat (4) @(posedge clk);
    @(negedge clk);
    if (rd_req_ready || wr_ready) begin
      $fatal(1, "ports became ready while reset was asserted");
    end
    rst_n = 1'b1;
    #1;
    if (!rd_req_ready || !wr_ready) begin
      $fatal(1, "ports did not become ready after reset");
    end

    // Four logical bytes in one physical ACT-A word.  Each narrow write must
    // preserve the other three bytes.
    address = '0;
    data = '0;
    address[0] = 13'd0; data[0] = 8'h11;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, data,
                      1'b0, 1'b1, "ACT-A byte0");
    address[0] = 13'd1; data[0] = 8'h22;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, data,
                      1'b0, 1'b1, "ACT-A byte1 preserve");
    address[0] = 13'd2; data[0] = 8'h33;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, data,
                      1'b0, 1'b1, "ACT-A byte2 preserve");
    address[0] = 13'd3; data[0] = 8'h44;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, data,
                      1'b0, 1'b1, "ACT-A byte3 preserve");
    if (u_dut.act_a_mem[0][0] !== 32'h4433_2211) begin
      $fatal(1, "logical-entry to row/byte mapping or byte preserve failed");
    end

    expected = '0;
    expected[0] = 8'h22;
    address[0] = 13'd1;
    read_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, expected,
                     1'b0, 4, "synchronous read/backpressure");

    // Hold a response while changing every request-side selector.  Response
    // data must remain bound to the physical A/byte1 request accepted above.
    @(negedge clk);
    src_role_is_b = 1'b0;
    rd_buffer     = ABI2_BUFFER_ACT_SRC;
    rd_lane_valid = 4'b0001;
    rd_addr       = address;
    rd_req_valid  = 1'b1;
    rd_rsp_ready  = 1'b0;
    @(posedge clk);
    @(negedge clk);
    rd_req_valid  = 1'b0;
    if (!rd_rsp_valid || (rd_rsp_data !== expected)) begin
      $fatal(1, "selector-stability setup produced a bad response");
    end
    src_role_is_b = 1'b1;
    rd_buffer     = ABI2_BUFFER_F1_P1;
    rd_lane_valid = 4'b1110;
    rd_addr       = '{13'd511, 13'd510, 13'd509, 13'd508};
    repeat (3) begin
      if (rd_req_ready || !rd_rsp_valid ||
          (rd_rsp_lane_valid !== 4'b0001) ||
          (rd_rsp_data !== expected) || rd_rsp_bounds_error) begin
        $fatal(1, "response followed request-side role/buffer/address changes");
      end
      @(posedge clk);
      @(negedge clk);
    end
    rd_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    rd_rsp_ready = 1'b0;
    src_role_is_b = 1'b0;
    if (rd_rsp_valid || !rd_req_ready) begin
      $fatal(1, "selector-stability response did not retire");
    end

    // Captured physical selection must survive a logical role change.  The
    // physical A bytes written as role-0 SRC appear as role-1 DST.
    src_role_is_b = 1'b1;
    expected[0] = 8'h44;
    address[0] = 13'd3;
    read_transaction(ABI2_BUFFER_ACT_DST, 4'b0001, address, expected,
                     1'b0, 1, "ACT role swap maps physical A");

    // Write physical B through role-1 SRC, then observe it through role-0 DST.
    address = '0;
    data = '0;
    address[1] = 13'd9;
    data[1] = 8'hb6;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0010, address, data,
                      1'b0, 1'b1, "ACT role-1 physical B write");
    src_role_is_b = 1'b0;
    expected = '0;
    expected[1] = 8'hb6;
    read_transaction(ABI2_BUFFER_ACT_DST, 4'b0010, address, expected,
                     1'b0, 0, "ACT role-0 physical B read");

    // F1 buffers never role-swap.  Also cover the final legal logical entry,
    // which maps to physical row 127 byte 3.
    address = '0;
    data = '0;
    address[2] = 13'd511;
    data[2] = 8'hf2;
    write_transaction(ABI2_BUFFER_F1_P0, 4'b0100, address, data,
                      1'b0, 1'b1, "F1 final legal entry");
    src_role_is_b = 1'b1;
    expected = '0;
    expected[2] = 8'hf2;
    read_transaction(ABI2_BUFFER_F1_P0, 4'b0100, address, expected,
                     1'b0, 0, "F1 ignores role");

    // ACT final legal entry maps to row 2047 byte 3.
    src_role_is_b = 1'b0;
    address = '0;
    data = '0;
    address[3] = 13'd8191;
    data[3] = 8'h7f;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b1000, address, data,
                      1'b0, 1'b1, "ACT final legal entry");
    expected = '0;
    expected[3] = 8'h7f;
    read_transaction(ABI2_BUFFER_ACT_SRC, 4'b1000, address, expected,
                     1'b0, 0, "ACT final legal read");

    // Seed one byte in every ACT bank for the collision test below.
    address = '0;
    data = '0;
    expected = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      address[lane] = 13'd40 + lane;
      data[lane] = 8'h50 + lane;
      expected[lane] = 8'h50 + lane;
    end
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b1111, address, data,
                      1'b0, 1'b1, "four-bank atomic seed");

    // Seed the same values in F1 P1, then prove that one F1 address at the
    // first illegal entry (512) rejects all four byte writes atomically.  ACT
    // uses the entire 13-bit address domain, so its first illegal entry cannot
    // be represented on the frozen ABI2 logical-entry port.
    write_transaction(ABI2_BUFFER_F1_P1, 4'b1111, address, data,
                      1'b0, 1'b1, "four-bank F1 atomic seed");
    data = '{8'ha4, 8'ha3, 8'ha2, 8'ha1};
    address[2] = 13'd512;
    write_transaction(ABI2_BUFFER_F1_P1, 4'b1111, address, data,
                      1'b1, 1'b0, "atomic reject on one illegal F1 lane");
    address[2] = 13'd42;
    read_transaction(ABI2_BUFFER_F1_P1, 4'b1111, address, expected,
                     1'b0, 2, "atomic reject preserved every bank");

    // Mixed legal/illegal read returns the legal byte, zeros the bad lane and
    // reports one response-level bounds error.
    address[1] = 13'd512;
    expected = '0;
    expected[0] = 8'h50;
    read_transaction(ABI2_BUFFER_F1_P1, 4'b0011, address, expected,
                     1'b1, 1, "mixed read bounds");
    address[1] = 13'd41;

    // Empty writes are accepted no-ops, not architectural commits.
    data = '0;
    write_transaction(ABI2_BUFFER_ACT_SRC, 4'b0000, address, data,
                      1'b0, 1'b0, "empty write no-op");

    // Same-edge collision is READ_FIRST.  The response sees 0x50, while a
    // following read sees the new 0x9a byte.
    expected = '0;
    expected[0] = 8'h50;
    data = '0;
    data[0] = 8'h9a;
    @(negedge clk);
    rd_buffer     = ABI2_BUFFER_ACT_SRC;
    rd_lane_valid = 4'b0001;
    rd_addr       = address;
    rd_req_valid  = 1'b1;
    rd_rsp_ready  = 1'b0;
    wr_buffer     = ABI2_BUFFER_ACT_SRC;
    wr_lane_valid = 4'b0001;
    wr_addr       = address;
    wr_data       = data;
    wr_valid      = 1'b1;
    if (!rd_req_ready || !wr_ready) begin
      $fatal(1, "READ_FIRST collision ports were not ready");
    end
    @(posedge clk);
    @(negedge clk);
    rd_req_valid = 1'b0;
    wr_valid = 1'b0;
    if (!rd_rsp_valid || (rd_rsp_data !== expected) || !wr_commit) begin
      $fatal(1, "READ_FIRST collision did not return old data");
    end
    rd_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    rd_rsp_ready = 1'b0;
    @(posedge clk);
    @(negedge clk);
    if (wr_commit) begin
      $fatal(1, "collision commit pulse did not clear");
    end
    expected[0] = 8'h9a;
    read_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, expected,
                     1'b0, 0, "READ_FIRST collision committed new byte");

    // Flush cancels a pending response and blocks both ports.  A presented
    // write during flush must not modify memory or raise status.
    expected[0] = 8'h9a;
    @(negedge clk);
    rd_buffer     = ABI2_BUFFER_ACT_SRC;
    rd_lane_valid = 4'b0001;
    rd_addr       = address;
    rd_req_valid  = 1'b1;
    rd_rsp_ready  = 1'b0;
    @(posedge clk);
    @(negedge clk);
    rd_req_valid = 1'b0;
    if (!rd_rsp_valid) begin
      $fatal(1, "flush setup did not create a pending response");
    end
    flush         = 1'b1;
    wr_buffer     = ABI2_BUFFER_ACT_SRC;
    wr_lane_valid = 4'b0001;
    wr_addr       = address;
    wr_data[0]    = 8'hee;
    wr_valid      = 1'b1;
    #1;
    if (rd_req_ready || wr_ready) begin
      $fatal(1, "ports stayed ready while flush was asserted");
    end
    @(posedge clk);
    @(negedge clk);
    if (rd_rsp_valid || rd_req_ready || wr_ready || wr_commit ||
        wr_bounds_error || bounds_error) begin
      $fatal(1, "flush did not clear/block transactional state");
    end
    wr_valid = 1'b0;
    flush = 1'b0;
    #1;
    if (!rd_req_ready || !wr_ready) begin
      $fatal(1, "ports did not recover after flush");
    end
    read_transaction(ABI2_BUFFER_ACT_SRC, 4'b0001, address, expected,
                     1'b0, 0, "flush blocked presented write");

    // F1 address 512 is the first illegal logical entry.
    address = '0;
    data = '0;
    address[0] = 13'd512;
    data[0] = 8'hff;
    write_transaction(ABI2_BUFFER_F1_P1, 4'b0001, address, data,
                      1'b1, 1'b0, "F1 first illegal entry");

    $display("activation_spad_a8_tb PASS");
    $finish;
  end

endmodule
