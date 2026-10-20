`timescale 1ns/1ps

module abi2_model_mem_tb;
  import kws_npu_abi2_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic load_locked;

  logic weight_load_valid;
  logic weight_load_ready;
  logic [1:0] weight_load_bank;
  logic [8:0] weight_load_row;
  logic [31:0] weight_load_data;
  logic [3:0] weight_load_strb;
  logic weight_load_commit;

  logic parameter_load_valid;
  logic parameter_load_ready;
  logic [1:0] parameter_load_bank;
  logic [8:0] parameter_load_row;
  logic [127:0] parameter_load_data;
  logic parameter_load_commit;

  logic lut_load_valid;
  logic lut_load_ready;
  logic [11:0] lut_load_addr;
  logic [7:0] lut_load_data;
  logic lut_load_commit;
  logic lut_load_bounds_error;

  logic weight_req_valid;
  logic weight_req_ready;
  logic [8:0] weight_req_row;
  logic weight_rsp_valid;
  logic weight_rsp_ready;
  logic [127:0] weight_rsp_data;

  logic parameter_req_valid;
  logic parameter_req_ready;
  logic [10:0] parameter_req_index;
  logic parameter_rsp_valid;
  logic parameter_rsp_ready;
  logic [127:0] parameter_rsp_data;

  logic lut_req_valid;
  logic lut_req_ready;
  logic [11:0] lut_req_addr;
  logic lut_rsp_valid;
  logic lut_rsp_ready;
  logic [7:0] lut_rsp_data;
  logic lut_rsp_bounds_error;

  abi2_model_mem dut (
    .clk_i(clk),
    .rst_ni(rst_n),
    .flush_i(flush),
    .load_locked_i(load_locked),
    .weight_load_valid_i(weight_load_valid),
    .weight_load_ready_o(weight_load_ready),
    .weight_load_bank_i(weight_load_bank),
    .weight_load_row_i(weight_load_row),
    .weight_load_data_i(weight_load_data),
    .weight_load_strb_i(weight_load_strb),
    .weight_load_commit_o(weight_load_commit),
    .parameter_load_valid_i(parameter_load_valid),
    .parameter_load_ready_o(parameter_load_ready),
    .parameter_load_bank_i(parameter_load_bank),
    .parameter_load_row_i(parameter_load_row),
    .parameter_load_data_i(parameter_load_data),
    .parameter_load_commit_o(parameter_load_commit),
    .lut_load_valid_i(lut_load_valid),
    .lut_load_ready_o(lut_load_ready),
    .lut_load_addr_i(lut_load_addr),
    .lut_load_data_i(lut_load_data),
    .lut_load_commit_o(lut_load_commit),
    .lut_load_bounds_error_o(lut_load_bounds_error),
    .weight_req_valid_i(weight_req_valid),
    .weight_req_ready_o(weight_req_ready),
    .weight_req_row_i(weight_req_row),
    .weight_rsp_valid_o(weight_rsp_valid),
    .weight_rsp_ready_i(weight_rsp_ready),
    .weight_rsp_data_o(weight_rsp_data),
    .parameter_req_valid_i(parameter_req_valid),
    .parameter_req_ready_o(parameter_req_ready),
    .parameter_req_index_i(parameter_req_index),
    .parameter_rsp_valid_o(parameter_rsp_valid),
    .parameter_rsp_ready_i(parameter_rsp_ready),
    .parameter_rsp_data_o(parameter_rsp_data),
    .lut_req_valid_i(lut_req_valid),
    .lut_req_ready_o(lut_req_ready),
    .lut_req_addr_i(lut_req_addr),
    .lut_rsp_valid_o(lut_rsp_valid),
    .lut_rsp_ready_i(lut_rsp_ready),
    .lut_rsp_data_o(lut_rsp_data),
    .lut_rsp_bounds_error_o(lut_rsp_bounds_error)
  );

  always #5 clk = ~clk;

  task automatic check(input logic condition, input string message);
    if (condition !== 1'b1) begin
      $fatal(1, "%s", message);
    end
  endtask

  task automatic load_weight(
    input logic [1:0] bank,
    input logic [8:0] row,
    input logic [31:0] data,
    input logic [3:0] strb
  );
    @(negedge clk);
    weight_load_bank  = bank;
    weight_load_row   = row;
    weight_load_data  = data;
    weight_load_strb  = strb;
    weight_load_valid = 1'b1;
    @(posedge clk);
    #1;
    check(weight_load_ready, "weight loader was not ready");
    check(weight_load_commit == (|strb), "weight commit mismatch");
    @(negedge clk);
    weight_load_valid = 1'b0;
  endtask

  task automatic load_parameter(
    input logic [1:0] bank,
    input logic [8:0] row,
    input logic [127:0] data
  );
    @(negedge clk);
    parameter_load_bank  = bank;
    parameter_load_row   = row;
    parameter_load_data  = data;
    parameter_load_valid = 1'b1;
    @(posedge clk);
    #1;
    check(parameter_load_ready && parameter_load_commit,
          "parameter load did not commit");
    @(negedge clk);
    parameter_load_valid = 1'b0;
  endtask

  task automatic load_lut(
    input logic [11:0] address,
    input logic [7:0] data,
    input logic expect_error
  );
    @(negedge clk);
    lut_load_addr  = address;
    lut_load_data  = data;
    lut_load_valid = 1'b1;
    @(posedge clk);
    #1;
    check(lut_load_ready, "LUT loader was not ready");
    check(lut_load_bounds_error == expect_error,
          "LUT load bounds result mismatch");
    check(lut_load_commit == !expect_error, "LUT load commit mismatch");
    @(negedge clk);
    lut_load_valid = 1'b0;
  endtask

  task automatic read_weight(
    input logic [8:0] row,
    input logic [127:0] expected
  );
    @(negedge clk);
    weight_req_row   = row;
    weight_req_valid = 1'b1;
    weight_rsp_ready = 1'b0;
    @(posedge clk);
    #1;
    check(weight_rsp_valid && (weight_rsp_data == expected),
          "weight read data mismatch");
    @(negedge clk);
    weight_req_valid = 1'b0;
    weight_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    check(!weight_rsp_valid, "weight read response did not retire");
    @(negedge clk);
    weight_rsp_ready = 1'b0;
  endtask

  task automatic read_parameter(
    input logic [10:0] index,
    input logic [127:0] expected
  );
    @(negedge clk);
    parameter_req_index = index;
    parameter_req_valid = 1'b1;
    parameter_rsp_ready = 1'b0;
    @(posedge clk);
    #1;
    check(parameter_rsp_valid && (parameter_rsp_data == expected),
          "parameter read data mismatch");
    @(negedge clk);
    parameter_req_valid = 1'b0;
    parameter_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    check(!parameter_rsp_valid, "parameter read response did not retire");
    @(negedge clk);
    parameter_rsp_ready = 1'b0;
  endtask

  task automatic read_lut(
    input logic [11:0] address,
    input logic [7:0] expected,
    input logic expect_error
  );
    @(negedge clk);
    lut_req_addr   = address;
    lut_req_valid  = 1'b1;
    lut_rsp_ready  = 1'b0;
    @(posedge clk);
    #1;
    check(lut_rsp_valid &&
          (lut_rsp_bounds_error == expect_error) &&
          (lut_rsp_data == expected),
          "LUT read data/error mismatch");
    @(negedge clk);
    lut_req_valid = 1'b0;
    lut_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    check(!lut_rsp_valid, "LUT read response did not retire");
    @(negedge clk);
    lut_rsp_ready = 1'b0;
  endtask

  initial begin
    logic [127:0] held_weight;
    logic [127:0] parameter_pattern;
    logic [127:0] parameter_first;
    logic [127:0] parameter_last;
    logic [127:0] byte_lane_expected;
    logic [31:0] byte_lane_initial;
    logic [31:0] byte_lane_patch;

    clk = 1'b0;
    rst_n = 1'b0;
    flush = 1'b0;
    load_locked = 1'b0;
    weight_load_valid = 1'b0;
    weight_load_bank = '0;
    weight_load_row = '0;
    weight_load_data = '0;
    weight_load_strb = '0;
    parameter_load_valid = 1'b0;
    parameter_load_bank = '0;
    parameter_load_row = '0;
    parameter_load_data = '0;
    lut_load_valid = 1'b0;
    lut_load_addr = '0;
    lut_load_data = '0;
    weight_req_valid = 1'b0;
    weight_req_row = '0;
    weight_rsp_ready = 1'b0;
    parameter_req_valid = 1'b0;
    parameter_req_index = '0;
    parameter_rsp_ready = 1'b0;
    lut_req_valid = 1'b0;
    lut_req_addr = '0;
    lut_rsp_ready = 1'b0;

    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    load_weight(2'd0, 9'd7, 32'h4433_2211, 4'hf);
    load_weight(2'd1, 9'd7, 32'h8877_6655, 4'hf);
    load_weight(2'd2, 9'd7, 32'hccbb_aa99, 4'hf);
    load_weight(2'd3, 9'd7, 32'h00ff_eedd, 4'hf);

    @(negedge clk);
    weight_req_row = 9'd7;
    weight_req_valid = 1'b1;
    @(posedge clk);
    #1;
    check(weight_rsp_valid, "weight read did not respond");
    check(weight_rsp_data == 128'h00ff_eedd_ccbb_aa99_8877_6655_4433_2211,
          "weight physical-bank packing mismatch");
    held_weight = weight_rsp_data;
    @(negedge clk);
    weight_req_valid = 1'b0;
    weight_req_row = 9'd9;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(weight_rsp_valid && weight_rsp_data == held_weight,
            "weight response changed under backpressure");
    end
    @(negedge clk);
    weight_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    weight_rsp_ready = 1'b0;
    check(!weight_rsp_valid, "weight response did not retire");

    // Endpoint rows and byte strobes use the physical 512x32 bank contract.
    load_weight(2'd0, 9'd0, 32'ha1b2_c3d4, 4'hf);
    load_weight(2'd1, 9'd0, 32'h0000_0000, 4'hf);
    load_weight(2'd2, 9'd0, 32'h0000_0000, 4'hf);
    load_weight(2'd3, 9'd0, 32'h0000_0000, 4'hf);
    load_weight(2'd0, 9'd0, 32'h1122_3344, 4'b0101);
    read_weight(9'd0, 128'h0000_0000_0000_0000_0000_0000_a122_c344);

    // A zero-strobe transfer is an accepted no-op and must not pulse commit or
    // modify the previous byte-strobed value.
    load_weight(2'd0, 9'd0, 32'hffff_ffff, 4'h0);
    read_weight(9'd0, 128'h0000_0000_0000_0000_0000_0000_a122_c344);

    load_weight(2'd0, 9'd511, 32'h0302_0100, 4'hf);
    load_weight(2'd1, 9'd511, 32'h0706_0504, 4'hf);
    load_weight(2'd2, 9'd511, 32'h0b0a_0908, 4'hf);
    load_weight(2'd3, 9'd511, 32'h0f0e_0d0c, 4'hf);
    read_weight(9'd511, 128'h0f0e_0d0c_0b0a_0908_0706_0504_0302_0100);

    // Each physical bank/byte SRAM has an independent write enable. Check
    // every one-hot strobe immediately so a byte-enable or bank alias cannot
    // be hidden by a later overwrite of the same logical 16-byte line.
    byte_lane_expected = '0;
    for (integer bank = 0; bank < 4; bank = bank + 1) begin
      byte_lane_initial = 32'h1020_3040 + bank * 32'h0101_0101;
      load_weight(bank, 9'd37, byte_lane_initial, 4'hf);
      byte_lane_expected[bank*32 +: 32] = byte_lane_initial;
    end
    for (integer bank = 0; bank < 4; bank = bank + 1) begin
      for (integer lane = 0; lane < 4; lane = lane + 1) begin
        byte_lane_patch = (128 + bank*16 + lane) * 32'h0101_0101;
        load_weight(bank, 9'd37, byte_lane_patch, 4'b0001 << lane);
        byte_lane_expected[bank*32+lane*8 +: 8] = 128 + bank*16 + lane;
        read_weight(9'd37, byte_lane_expected);
      end
    end

    // Consume row 0 and accept row 511 on the same edge.  The one-entry
    // response buffer must replace without dropping valid or inserting a gap.
    @(negedge clk);
    weight_req_row   = 9'd0;
    weight_req_valid = 1'b1;
    weight_rsp_ready = 1'b0;
    @(posedge clk);
    #1;
    check(weight_rsp_valid &&
          (weight_rsp_data ==
           128'h0000_0000_0000_0000_0000_0000_a122_c344),
          "replacement setup response mismatch");
    @(negedge clk);
    weight_req_row   = 9'd511;
    weight_req_valid = 1'b1;
    weight_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    check(weight_rsp_valid &&
          (weight_rsp_data ==
           128'h0f0e_0d0c_0b0a_0908_0706_0504_0302_0100),
          "same-cycle response replacement failed");
    @(negedge clk);
    weight_req_valid = 1'b0;
    @(posedge clk);
    #1;
    check(!weight_rsp_valid, "replacement response did not retire");
    @(negedge clk);
    weight_rsp_ready = 1'b0;

    parameter_pattern = 128'hfedc_ba98_7654_3210_0123_4567_89ab_cdef;
    load_parameter(2'd2, 9'd3, parameter_pattern);
    @(negedge clk);
    parameter_req_index = 11'd14;
    parameter_req_valid = 1'b1;
    @(posedge clk);
    #1;
    check(parameter_rsp_valid, "parameter read did not respond");
    check(parameter_rsp_data == parameter_pattern,
          "global parameter bank/row mapping mismatch");
    @(negedge clk);
    parameter_req_valid = 1'b0;
    repeat (2) begin
      @(posedge clk);
      #1;
      check(parameter_rsp_valid && parameter_rsp_data == parameter_pattern,
            "parameter response changed under backpressure");
    end
    @(negedge clk);
    parameter_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    parameter_rsp_ready = 1'b0;

    parameter_first = 128'h0011_2233_4455_6677_8899_aabb_ccdd_eeff;
    parameter_last  = 128'hff00_eedd_ccbb_aa99_7766_5544_3322_1100;
    load_parameter(2'd0, 9'd0, parameter_first);
    load_parameter(2'd3, 9'd511, parameter_last);
    read_parameter(11'd0, parameter_first);
    read_parameter(11'd2047, parameter_last);

    // A scalar LUT response has the same hold-under-backpressure contract as
    // the wider memories.
    load_lut(12'd100, 8'ha6, 1'b0);
    load_lut(12'd101, 8'h5b, 1'b0);
    @(negedge clk);
    lut_req_addr  = 12'd100;
    lut_req_valid = 1'b1;
    lut_rsp_ready = 1'b0;
    @(posedge clk);
    #1;
    check(lut_rsp_valid && !lut_rsp_bounds_error && (lut_rsp_data == 8'ha6),
          "LUT backpressure setup response mismatch");
    @(negedge clk);
    lut_req_valid = 1'b0;
    lut_req_addr  = 12'd101;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(lut_rsp_valid && !lut_rsp_bounds_error && (lut_rsp_data == 8'ha6),
            "LUT response changed under backpressure");
    end
    @(negedge clk);
    lut_rsp_ready = 1'b1;
    @(posedge clk);
    #1;
    check(!lut_rsp_valid, "held LUT response did not retire");
    @(negedge clk);
    lut_rsp_ready = 1'b0;

    load_lut(12'd3071, 8'ha5, 1'b0);
    @(negedge clk);
    lut_req_addr = 12'd3071;
    lut_req_valid = 1'b1;
    @(posedge clk);
    #1;
    check(lut_rsp_valid && !lut_rsp_bounds_error && lut_rsp_data == 8'ha5,
          "last legal LUT byte read mismatch");
    @(negedge clk);
    lut_req_valid = 1'b0;
    lut_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    lut_rsp_ready = 1'b0;

    load_lut(12'd3072, 8'h5a, 1'b1);
    @(negedge clk);
    lut_req_addr = 12'd3072;
    lut_req_valid = 1'b1;
    @(posedge clk);
    #1;
    check(lut_rsp_valid && lut_rsp_bounds_error && lut_rsp_data == 8'h00,
          "illegal LUT read did not fail closed");
    @(negedge clk);
    lut_req_valid = 1'b0;
    lut_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    lut_rsp_ready = 1'b0;

    // A running/preflight job freezes all model-image writes.  Drive legal
    // overwrite attempts and then prove that every target retained its value.
    load_locked       = 1'b1;
    weight_load_bank  = 2'd0;
    weight_load_row   = 9'd0;
    weight_load_data  = 32'hdead_beef;
    weight_load_strb  = 4'hf;
    weight_load_valid = 1'b1;
    parameter_load_bank  = 2'd0;
    parameter_load_row   = 9'd0;
    parameter_load_data  = 128'hdead_beef_dead_beef_dead_beef_dead_beef;
    parameter_load_valid = 1'b1;
    lut_load_addr   = 12'd100;
    lut_load_data   = 8'h5a;
    lut_load_valid  = 1'b1;
    repeat (2) begin
      @(posedge clk);
      #1;
      check(!weight_load_ready && !parameter_load_ready && !lut_load_ready,
            "load lock did not backpressure every model write port");
      check(!weight_load_commit && !parameter_load_commit && !lut_load_commit,
            "load lock allowed a model-memory side effect");
    end
    @(negedge clk);
    weight_load_valid = 1'b0;
    parameter_load_valid = 1'b0;
    lut_load_valid = 1'b0;
    load_locked = 1'b0;
    read_weight(9'd0, 128'h0000_0000_0000_0000_0000_0000_a122_c344);
    read_parameter(11'd0, parameter_first);
    read_lut(12'd100, 8'ha6, 1'b0);

    // Flush cancels a held runtime response without touching memory contents.
    weight_req_row = 9'd7;
    weight_req_valid = 1'b1;
    @(posedge clk);
    #1;
    check(weight_rsp_valid, "flush setup read did not respond");
    @(negedge clk);
    weight_req_valid = 1'b0;
    flush = 1'b1;
    @(posedge clk);
    #1;
    check(!weight_rsp_valid && !parameter_rsp_valid && !lut_rsp_valid,
          "flush did not clear outstanding model responses");
    @(negedge clk);
    flush = 1'b0;
    read_weight(9'd7, 128'h00ff_eedd_ccbb_aa99_8877_6655_4433_2211);
    read_parameter(11'd0, parameter_first);
    read_lut(12'd100, 8'ha6, 1'b0);

    $display("abi2_model_mem_tb PASS");
    $finish;
  end
endmodule
