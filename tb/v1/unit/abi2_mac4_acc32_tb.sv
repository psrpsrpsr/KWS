`timescale 1ns/1ps

module abi2_mac4_acc32_tb;
  import kws_npu_abi2_pkg::*;

  logic             clk;
  logic             rst_n;
  logic             flush;
  logic             in_valid;
  logic             in_ready;
  logic             group_start;
  logic             group_last;
  logic [3:0]       lane_valid;
  act8_t [3:0]      a8;
  weight8_t [3:0]   weight8;

  logic             result_valid;
  logic             result_ready;
  logic [3:0]       result_lane_valid;
  acc32_t [3:0]     result_acc;

  logic             error_valid;
  logic             error_ready;
  logic             error_protocol;
  logic             error_overflow;

  abi2_mac4_acc32 u_dut (
    .clk_i                (clk),
    .rst_ni               (rst_n),
    .flush_i              (flush),
    .in_valid_i           (in_valid),
    .in_ready_o           (in_ready),
    .group_start_i        (group_start),
    .group_last_i         (group_last),
    .lane_valid_i         (lane_valid),
    .a8_i                 (a8),
    .weight8_i            (weight8),
    .result_valid_o       (result_valid),
    .result_ready_i       (result_ready),
    .result_lane_valid_o  (result_lane_valid),
    .result_acc_o         (result_acc),
    .error_valid_o        (error_valid),
    .error_ready_i        (error_ready),
    .error_protocol_o     (error_protocol),
    .error_overflow_o     (error_overflow)
  );

  always #5 clk = ~clk;

  always @(posedge clk) begin
    if (rst_n && !flush && result_valid && error_valid) begin
      $fatal(1, "result and error responses were valid together");
    end
  end

  task automatic drive_beat(
    input logic           start_value,
    input logic           last_value,
    input logic [3:0]     mask_value,
    input act8_t [3:0]    a8_value,
    input weight8_t [3:0] weight_value,
    input string          case_name
  );
    begin
      @(negedge clk);
      group_start = start_value;
      group_last  = last_value;
      lane_valid  = mask_value;
      a8          = a8_value;
      weight8     = weight_value;
      in_valid    = 1'b1;
      #1;
      if (!in_ready) begin
        $fatal(1, "%s: input beat was not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      in_valid = 1'b0;
    end
  endtask

  task automatic expect_quiet(input string case_name);
    begin
      if (result_valid || error_valid) begin
        $fatal(1, "%s: unexpected response result=%0b error=%0b",
               case_name, result_valid, error_valid);
      end
    end
  endtask

  task automatic consume_result(
    input logic [3:0]    expected_mask,
    input acc32_t [3:0] expected_acc,
    input integer        hold_cycles,
    input string         case_name
  );
    logic [3:0] held_mask;
    acc32_t [3:0] held_acc;
    integer cycle;
    begin
      result_ready = 1'b0;
      error_ready  = 1'b0;
      if (!result_valid || error_valid ||
          (result_lane_valid !== expected_mask) ||
          (result_acc !== expected_acc)) begin
        $fatal(1,
               "%s: bad result valid=%0b error=%0b mask=%h/%h acc=%h/%h",
               case_name, result_valid, error_valid, result_lane_valid,
               expected_mask, result_acc, expected_acc);
      end
      held_mask = result_lane_valid;
      held_acc  = result_acc;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        group_start = ~group_start;
        group_last  = ~group_last;
        lane_valid  = ~lane_valid;
        a8[cycle % 4] = act8_t'(cycle + 1);
        weight8[cycle % 4] = weight8_t'(-(cycle + 1));
        #1;
        if (in_ready || !result_valid || error_valid ||
            (result_lane_valid !== held_mask) || (result_acc !== held_acc)) begin
          $fatal(1, "%s: result changed under backpressure", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      result_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      result_ready = 1'b0;
      if (result_valid || error_valid || !in_ready) begin
        $fatal(1, "%s: result did not retire", case_name);
      end
    end
  endtask

  task automatic consume_error(
    input logic   expected_protocol,
    input logic   expected_overflow,
    input integer hold_cycles,
    input string  case_name
  );
    integer cycle;
    begin
      result_ready = 1'b0;
      error_ready  = 1'b0;
      if (!error_valid || result_valid ||
          (error_protocol !== expected_protocol) ||
          (error_overflow !== expected_overflow) ||
          (error_protocol && error_overflow)) begin
        $fatal(1,
               "%s: bad error valid=%0b result=%0b protocol=%0b/%0b overflow=%0b/%0b",
               case_name, error_valid, result_valid, error_protocol,
               expected_protocol, error_overflow, expected_overflow);
      end
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        group_start = ~group_start;
        group_last  = ~group_last;
        lane_valid  = ~lane_valid;
        #1;
        if (in_ready || !error_valid || result_valid ||
            (error_protocol !== expected_protocol) ||
            (error_overflow !== expected_overflow)) begin
          $fatal(1, "%s: error changed under backpressure", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      error_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      error_ready = 1'b0;
      if (error_valid || result_valid || !in_ready) begin
        $fatal(1, "%s: error did not retire", case_name);
      end
    end
  endtask

  initial begin : p_watchdog
    #200000;
    $fatal(1, "abi2_mac4_acc32_tb timeout");
  end

  initial begin : p_test
    act8_t [3:0]      act_value;
    weight8_t [3:0]  weight_value;
    acc32_t [3:0]    expected_acc;

    clk          = 1'b0;
    rst_n        = 1'b0;
    flush        = 1'b0;
    in_valid     = 1'b0;
    group_start  = 1'b0;
    group_last   = 1'b0;
    lane_valid   = '0;
    a8           = '0;
    weight8      = '0;
    result_ready = 1'b0;
    error_ready  = 1'b0;

    if (($bits(act8_t) != 8) || ($bits(weight8_t) != 8) ||
        ($bits(product16_t) != 16) || ($bits(acc32_t) != 32)) begin
      $fatal(1, "ABI2 arithmetic type widths changed");
    end

    repeat (4) @(posedge clk);
    @(negedge clk);
    if (in_ready) begin
      $fatal(1, "input became ready during reset");
    end
    rst_n = 1'b1;
    #1;
    if (!in_ready) begin
      $fatal(1, "input did not become ready after reset");
    end

    // Single-beat inclusive-last group with positive and negative products.
    act_value = '0;
    weight_value = '0;
    act_value[0] = 8'sd127;  weight_value[0] = 8'sd2;
    act_value[1] = -8'sd128; weight_value[1] = -8'sd2;
    act_value[2] = -8'sd3;   weight_value[2] = -8'sd4;
    act_value[3] = 8'sd7;    weight_value[3] = -8'sd8;
    drive_beat(1'b1, 1'b1, 4'b1111, act_value, weight_value,
               "single-beat inclusive last");
    expected_acc = '0;
    expected_acc[0] = 32'sd254;
    expected_acc[1] = 32'sd256;
    expected_acc[2] = 32'sd12;
    expected_acc[3] = -32'sd56;
    consume_result(4'b1111, expected_acc, 5,
                   "signed products/result backpressure");

    // A group must contain at least one active lane.  Reject both inclusive
    // single-beat and partial-group forms without producing an empty result or
    // leaving an empty active group behind.
    act_value = '0;
    weight_value = '0;
    drive_beat(1'b1, 1'b1, 4'b0000, act_value, weight_value,
               "empty-mask inclusive start");
    consume_error(1'b1, 1'b0, 2, "empty-mask inclusive rejection");
    if (u_dut.group_active_q || result_valid) begin
      $fatal(1, "empty-mask inclusive start left group/result state");
    end

    drive_beat(1'b1, 1'b0, 4'b0000, act_value, weight_value,
               "empty-mask partial start");
    consume_error(1'b1, 1'b0, 1, "empty-mask partial rejection");
    if (u_dut.group_active_q || result_valid) begin
      $fatal(1, "empty-mask partial start left group/result state");
    end

    // Three-beat group.  The tail mask is fixed at lanes 0 and 2, and the
    // final beat must be included in the returned accumulator.
    act_value = '0;
    weight_value = '0;
    act_value[0] = 8'sd10;  weight_value[0] = 8'sd3;
    act_value[2] = -8'sd5;  weight_value[2] = 8'sd6;
    drive_beat(1'b1, 1'b0, 4'b0101, act_value, weight_value,
               "multibeat start");
    expect_quiet("multibeat start quiet");

    act_value[0] = -8'sd4; weight_value[0] = 8'sd5;
    act_value[2] = 8'sd7;  weight_value[2] = -8'sd8;
    drive_beat(1'b0, 1'b0, 4'b0101, act_value, weight_value,
               "multibeat middle");
    expect_quiet("multibeat middle quiet");

    act_value[0] = -8'sd2;   weight_value[0] = -8'sd9;
    act_value[2] = -8'sd128; weight_value[2] = 8'sd1;
    drive_beat(1'b0, 1'b1, 4'b0101, act_value, weight_value,
               "multibeat inclusive last");
    expected_acc = '0;
    expected_acc[0] = 32'sd28;
    expected_acc[2] = -32'sd214;
    consume_result(4'b0101, expected_acc, 2,
                   "multibeat tail/inclusive last");

    // A continuation without an active group is a protocol error.
    act_value = '0;
    weight_value = '0;
    drive_beat(1'b0, 1'b1, 4'b0001, act_value, weight_value,
               "orphan continuation");
    consume_error(1'b1, 1'b0, 3, "orphan continuation error");

    // A second start cannot overwrite an active group.
    drive_beat(1'b1, 1'b0, 4'b0011, act_value, weight_value,
               "start group for overwrite");
    expect_quiet("overwrite setup quiet");
    drive_beat(1'b1, 1'b1, 4'b0011, act_value, weight_value,
               "illegal active-group overwrite");
    consume_error(1'b1, 1'b0, 1, "active-group overwrite error");

    // Continuation lane masks must match the start beat exactly.
    drive_beat(1'b1, 1'b0, 4'b0011, act_value, weight_value,
               "start group for mask mismatch");
    drive_beat(1'b0, 1'b1, 4'b0001, act_value, weight_value,
               "lane mask mismatch");
    consume_error(1'b1, 1'b0, 2, "lane mask mismatch error");

    // Seed internal state near INT32 limits after a legal start beat.  This
    // keeps the unit test short while exercising the same 33-bit checked adder
    // used on every accepted beat.
    drive_beat(1'b1, 1'b0, 4'b0001, act_value, weight_value,
               "positive overflow group start");
    @(negedge clk);
    u_dut.accum_q[0] = 32'sh7fff_fff0;
    act_value = '0;
    weight_value = '0;
    act_value[0] = 8'sd1;
    weight_value[0] = 8'sd32;
    drive_beat(1'b0, 1'b1, 4'b0001, act_value, weight_value,
               "positive INT32 overflow");
    consume_error(1'b0, 1'b1, 4, "positive overflow error/backpressure");
    if (u_dut.group_active_q || result_valid) begin
      $fatal(1, "positive overflow did not clear group/suppress result");
    end

    act_value = '0;
    weight_value = '0;
    drive_beat(1'b1, 1'b0, 4'b0001, act_value, weight_value,
               "negative overflow group start");
    @(negedge clk);
    u_dut.accum_q[0] = 32'sh8000_0010;
    act_value[0] = -8'sd1;
    weight_value[0] = 8'sd32;
    drive_beat(1'b0, 1'b1, 4'b0001, act_value, weight_value,
               "negative INT32 overflow");
    consume_error(1'b0, 1'b1, 2, "negative overflow error");
    if (u_dut.group_active_q || result_valid) begin
      $fatal(1, "negative overflow did not clear group/suppress result");
    end

    // Flush clears an active partial group.  Its old continuation is therefore
    // rejected after recovery.
    act_value = '0;
    weight_value = '0;
    drive_beat(1'b1, 1'b0, 4'b0101, act_value, weight_value,
               "flush active-group setup");
    @(negedge clk);
    flush = 1'b1;
    #1;
    if (in_ready) begin
      $fatal(1, "input stayed ready during flush");
    end
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    #1;
    if (!in_ready || result_valid || error_valid || u_dut.group_active_q) begin
      $fatal(1, "flush did not clear active group and responses");
    end
    drive_beat(1'b0, 1'b1, 4'b0101, act_value, weight_value,
               "continuation after flushed group");
    consume_error(1'b1, 1'b0, 0, "flushed group continuation error");

    // Flush also cancels a pending, backpressured result.
    drive_beat(1'b1, 1'b1, 4'b0001, act_value, weight_value,
               "pending result flush setup");
    if (!result_valid) begin
      $fatal(1, "pending result flush setup produced no result");
    end
    @(negedge clk);
    flush = 1'b1;
    #1;
    if (in_ready) begin
      $fatal(1, "result-pending input stayed ready during flush");
    end
    @(posedge clk);
    @(negedge clk);
    if (result_valid || error_valid) begin
      $fatal(1, "flush did not cancel pending result");
    end
    flush = 1'b0;
    #1;

    // And a pending error response is canceled identically.
    drive_beat(1'b0, 1'b1, 4'b0001, act_value, weight_value,
               "pending error flush setup");
    if (!error_valid) begin
      $fatal(1, "pending error flush setup produced no error");
    end
    @(negedge clk);
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    if (result_valid || error_valid) begin
      $fatal(1, "flush did not cancel pending error");
    end
    flush = 1'b0;
    #1;
    if (!in_ready) begin
      $fatal(1, "input did not recover after error flush");
    end

    $display("abi2_mac4_acc32_tb PASS");
    $finish;
  end

endmodule
