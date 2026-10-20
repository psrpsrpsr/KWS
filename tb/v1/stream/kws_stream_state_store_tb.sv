`timescale 1ns/1ps

module kws_stream_state_store_tb;
  localparam integer ENTRIES = 17;
  logic clk = 0, rst_n = 0, flush = 0;
  always #5 clk = ~clk;
  logic rd_valid = 0, rd_ready, rsp_valid, rsp_ready = 0, rsp_error;
  logic [3:0] rd_lanes = 0, rsp_lanes;
  logic [3:0][12:0] rd_addr = '0;
  logic [3:0][7:0] rsp_data;
  logic wr_valid = 0, wr_ready, wr_commit, wr_error;
  logic [3:0] wr_lanes = 0;
  logic [3:0][12:0] wr_addr = '0;
  logic [3:0][7:0] wr_data = '0;
  logic [3:0][7:0] held_data;
  logic [3:0] held_lanes;
  logic held_error;
  bit held = 0;
  integer failures = 0, checks = 0, hold_cycles = 0;
  integer reads = 0, writes = 0, rejected_writes = 0, conflicts = 0;

  kws_stream_state_store #(.ENTRIES(ENTRIES)) dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .rd_valid_i(rd_valid), .rd_ready_o(rd_ready), .rd_lanes_i(rd_lanes), .rd_addr_i(rd_addr),
    .rd_valid_o(rsp_valid), .rd_ready_i(rsp_ready), .rd_lanes_o(rsp_lanes),
    .rd_data_o(rsp_data), .rd_error_o(rsp_error),
    .wr_valid_i(wr_valid), .wr_ready_o(wr_ready), .wr_lanes_i(wr_lanes), .wr_addr_i(wr_addr),
    .wr_data_i(wr_data), .wr_commit_o(wr_commit), .wr_error_o(wr_error)
  );

  task automatic check(input bit okay, input string message);
    checks = checks + 1;
    if (!okay) begin
      failures = failures + 1;
      $display("STATE STORE FAIL: %s @%0t", message, $time);
    end
  endtask

  always @(posedge clk) begin
    if (!rst_n || flush) held = 0;
    else begin
      if (held) begin
        check(rsp_valid && rsp_data === held_data && rsp_lanes === held_lanes &&
            rsp_error === held_error, "read payload changed under backpressure");
        hold_cycles = hold_cycles + 1;
      end
      held = rsp_valid && !rsp_ready;
      if (held) begin held_data = rsp_data; held_lanes = rsp_lanes; held_error = rsp_error; end
      if (rd_valid && rd_ready) reads = reads + 1;
      if (wr_valid && wr_ready) writes = writes + 1;
      if (wr_error) rejected_writes = rejected_writes + 1;
      if (rd_valid && wr_valid && wr_ready && !rd_ready) conflicts = conflicts + 1;
    end
  end

  task automatic write_word(input integer address, input logic [3:0] lanes,
      input logic [31:0] data, input bit error_expected);
    @(negedge clk);
    wr_valid = 1; wr_lanes = lanes; wr_data = data;
    for (integer b = 0; b < 4; b = b + 1) wr_addr[b] = address;
    check(wr_ready, "idle write readiness");
    @(posedge clk); @(negedge clk);
    wr_valid = 0;
    check(wr_commit == !error_expected && wr_error == error_expected, "write acknowledgement");
    @(posedge clk); @(negedge clk);
    check(!wr_commit && !wr_error, "write acknowledgement is one cycle");
  endtask

  task automatic request_read(input integer address, input logic [3:0] lanes);
    @(negedge clk);
    rd_valid = 1; rd_lanes = lanes;
    for (integer b = 0; b < 4; b = b + 1) rd_addr[b] = address;
    do @(posedge clk); while (!rd_ready);
    @(negedge clk); rd_valid = 0;
    check(rsp_valid, "synchronous read response");
  endtask

  task automatic consume_read(input logic [3:0] lanes, input logic [31:0] data,
      input bit error_expected);
    check(rsp_valid && rsp_lanes == lanes && rsp_data === data &&
        rsp_error == error_expected, "read lanes/data/error");
    rsp_ready = 1;
    @(posedge clk); @(negedge clk); rsp_ready = 0;
    check(!rsp_valid, "response owner retired");
  endtask

  initial begin
    repeat (3) @(negedge clk); rst_n = 1;
    write_word(0, 4'hf, 32'h807f02fe, 0);
    write_word(16, 4'hf, 32'h11223344, 0);
    request_read(0, 4'hf);
    repeat (5) @(negedge clk);
    // Captured read data must survive a write to the same physical entries.
    write_word(0, 4'hf, 32'ha1b2c3d4, 0);
    consume_read(4'hf, 32'h807f02fe, 0);
    request_read(0, 4'hf); consume_read(4'hf, 32'ha1b2c3d4, 0);

    // Channel-tail writes do not touch the other bank bytes.
    write_word(0, 4'b0101, 32'h55ee66ff, 0);
    request_read(0, 4'hf); consume_read(4'hf, 32'ha1eec3ff, 0);
    request_read(0, 4'b0101); consume_read(4'b0101, 32'h00ee00ff, 0);

    // Read/write conflict: write has priority; held read observes the write.
    @(negedge clk);
    wr_valid = 1; wr_lanes = 4'hf; wr_data = 32'h12345678;
    rd_valid = 1; rd_lanes = 4'hf;
    for (integer b = 0; b < 4; b = b + 1) begin wr_addr[b] = 3; rd_addr[b] = 3; end
    #1; check(wr_ready && !rd_ready, "write priority on a shared SRAM port");
    @(posedge clk); @(negedge clk);
    wr_valid = 0;
    check(wr_commit && !rsp_valid, "only write accepted on conflict edge");
    @(posedge clk); @(negedge clk); rd_valid = 0;
    consume_read(4'hf, 32'h12345678, 0);

    // An invalid active lane rejects the WHOLE write, including valid lanes.
    @(negedge clk);
    wr_valid = 1; wr_lanes = 4'hf; wr_data = 32'hdeadbeef;
    for (integer b = 0; b < 4; b = b + 1) wr_addr[b] = 16;
    wr_addr[2] = ENTRIES;
    @(posedge clk); @(negedge clk); wr_valid = 0;
    check(wr_error && !wr_commit, "out-of-bounds write is rejected atomically");
    @(posedge clk); @(negedge clk);
    request_read(16, 4'hf); consume_read(4'hf, 32'h11223344, 0);

    // An invalid masked lane is ignored; active lanes retain C4 placement.
    @(negedge clk);
    wr_valid = 1; wr_lanes = 4'b1011; wr_data = 32'h99aa88bb;
    for (integer b = 0; b < 4; b = b + 1) wr_addr[b] = 16;
    wr_addr[2] = ENTRIES;
    @(posedge clk); @(negedge clk); wr_valid = 0;
    check(wr_commit && !wr_error, "masked invalid lane does not poison write");
    @(posedge clk); @(negedge clk);
    request_read(16, 4'hf); consume_read(4'hf, 32'h992288bb, 0);
    request_read(ENTRIES, 4'hf);
    repeat (3) @(negedge clk);
    consume_read(4'hf, 32'h00000000, 1);

    // Full independent lane addresses, rather than a broadcast-only model.
    @(negedge clk); wr_valid = 1; wr_lanes = 4'hf; wr_data = 32'h10203040;
    for (integer b = 0; b < 4; b = b + 1) wr_addr[b] = 5+b;
    @(posedge clk); @(negedge clk); wr_valid = 0;
    check(wr_commit && !wr_error, "independent bank-address write");
    @(posedge clk); @(negedge clk);
    rd_valid = 1; rd_lanes = 4'hf;
    for (integer b = 0; b < 4; b = b + 1) rd_addr[b] = 5+b;
    @(posedge clk); @(negedge clk); rd_valid = 0;
    consume_read(4'hf, 32'h10203040, 0);

    // Common flush cancels a held read owner, but cannot clear the SRAM.
    request_read(0, 4'hf);
    repeat (2) @(negedge clk);
    flush = 1;
    #1; check(!rd_ready && !wr_ready, "flush blocks new transactions");
    @(posedge clk); @(negedge clk); flush = 0;
    check(!rsp_valid && !wr_commit && !wr_error, "flush cancels response ownership");
    request_read(0, 4'hf); consume_read(4'hf, 32'ha1eec3ff, 0);
    request_read(16, 4'hf); consume_read(4'hf, 32'h992288bb, 0);

    // Reset also clears ownership only; data arrays have no reset path.
    request_read(3, 4'hf); rst_n = 0;
    @(posedge clk); @(negedge clk); rst_n = 1;
    check(!rsp_valid, "reset cancels held response");
    request_read(3, 4'hf); consume_read(4'hf, 32'h12345678, 0);
    check(hold_cycles >= 10 && conflicts == 1 && rejected_writes == 1,
        "held/conflict/atomic-rejection coverage");
    if (failures) $fatal(1, "kws_stream_state_store_tb FAIL failures=%0d", failures);
    $display("kws_stream_state_store_tb PASS checks=%0d reads=%0d writes=%0d holds=%0d", checks,reads,writes,hold_cycles);
    $finish;
  end
  initial begin #100000; $fatal(1, "state-store watchdog"); end
endmodule
