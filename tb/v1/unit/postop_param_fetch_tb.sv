`timescale 1ns/1ps

module postop_param_fetch_tb;
  import kws_npu_pkg::*;

  logic clk, rst_n, flush;
  logic in_valid, in_ready;
  eng_result_t in_result;
  logic req_valid, req_ready;
  logic [PARAM_ROW_W-1:0] req_row;
  logic rsp_valid, rsp_ready;
  logic [511:0] rsp_data;
  logic out_valid, out_ready;
  eng_result_t out_result;
  logic [3:0][127:0] out_param;
  logic busy;
  integer request_count;

  postop_param_fetch dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .result_valid_i(in_valid), .result_ready_o(in_ready),
    .result_i(in_result),
    .param_req_valid_o(req_valid), .param_req_ready_i(req_ready),
    .param_req_row_o(req_row), .param_rsp_valid_i(rsp_valid),
    .param_rsp_ready_o(rsp_ready), .param_rsp_data_i(rsp_data),
    .result_valid_o(out_valid), .result_ready_i(out_ready),
    .result_o(out_result), .param_raw_o(out_param), .busy_o(busy)
  );

  always #5 clk = ~clk;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      request_count <= 0;
    end else if (req_valid && req_ready) begin
      request_count <= request_count + 1;
    end
  end

  task automatic accept_input(input eng_result_t value);
    begin
      @(negedge clk);
      in_result = value;
      in_valid = 1'b1;
      while (!in_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      in_valid = 1'b0;
    end
  endtask

  task automatic return_row(
    input logic [PARAM_ROW_W-1:0] expected_row,
    input logic [511:0] value
  );
    begin
      while (!req_valid) @(negedge clk);
      if (req_row != expected_row) $fatal(1, "wrong parameter row request");
      req_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      req_ready = 1'b0;
      while (!rsp_ready) @(negedge clk);
      rsp_data = value;
      rsp_valid = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rsp_valid = 1'b0;
    end
  endtask

  initial begin
    eng_result_t packet;
    logic [511:0] row5;
    logic [511:0] row6;
    logic [511:0] row127;
    logic [511:0] row128;
    logic [511:0] row511;
    eng_result_t held_result;
    logic [3:0][127:0] held_param;
    integer request_before;

    clk = 1'b0; rst_n = 1'b0; flush = 1'b0;
    in_valid = 1'b0; in_result = '0;
    req_ready = 1'b0; rsp_valid = 1'b0; rsp_data = '0;
    out_ready = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    if ((PARAM_BANK_DEPTH != 512) || (PARAM_RECORDS != 2048) ||
        (PARAM_INDEX_W != 11) || (PARAM_ROW_W != 9)) begin
      $fatal(1, "parameter SRAM capacity/width constants mismatch");
    end

    row5 = {128'h5003, 128'h5002, 128'h5001, 128'h5000};
    row6 = {128'h6003, 128'h6002, 128'h6001, 128'h6000};
    packet = '0;
    packet.job_id = 16'h1234;
    packet.op_tag = 7'd8;
    packet.lane_valid = 4'hf;
    // Unaligned consecutive records 22..25 span rows 5 and 6.
    packet.param_index[0] = 11'd22;
    packet.param_index[1] = 11'd23;
    packet.param_index[2] = 11'd24;
    packet.param_index[3] = 11'd25;
    accept_input(packet);
    return_row(9'd5, row5);
    return_row(9'd6, row6);
    while (!out_valid) @(negedge clk);
    if ((out_result !== packet) ||
        (out_param[0] != 128'h5002) ||
        (out_param[1] != 128'h5003) ||
        (out_param[2] != 128'h6000) ||
        (out_param[3] != 128'h6001) || (request_count != 2)) begin
      $fatal(1, "unaligned parameter gather mismatch");
    end
    held_result = out_result;
    held_param = out_param;
    repeat (3) begin
      @(posedge clk);
      #1;
      if (!out_valid || (out_result !== held_result) ||
          (out_param !== held_param) || in_ready) begin
        $fatal(1, "parameter packet changed under output backpressure");
      end
    end
    out_ready = 1'b1;
    @(posedge clk);
    #1 out_ready = 1'b0;
    if (out_valid || !in_ready) $fatal(1, "parameter packet did not retire");

    // A tail packet fetches only active lanes and zeroes the rest.
    packet = '0;
    packet.lane_valid = 4'b0011;
    packet.param_index[0] = 11'd20;
    packet.param_index[1] = 11'd21;
    accept_input(packet);
    return_row(9'd5, row5);
    while (!out_valid) @(negedge clk);
    if ((out_param[0] != 128'h5000) ||
        (out_param[1] != 128'h5001) ||
        (out_param[2] != 0) || (out_param[3] != 0)) begin
      $fatal(1, "tail-lane parameter gather mismatch");
    end
    out_ready = 1'b1;
    @(posedge clk);
    #1 out_ready = 1'b0;

    // Exercise both sides of the old 512-record boundary and the final legal
    // record.  PARAM_RECORDS=2048 is the end-exclusive boundary; an index of
    // 2048 is intentionally not representable in the 11-bit result ABI.
    row127 = {128'h1273, 128'h1272, 128'h1271, 128'h1270};
    row128 = {128'h1283, 128'h1282, 128'h1281, 128'h1280};
    row511 = {128'h5113, 128'h5112, 128'h5111, 128'h5110};
    packet = '0;
    packet.lane_valid = 4'b0111;
    packet.param_index[0] = 11'd511;
    packet.param_index[1] = 11'd512;
    packet.param_index[2] = 11'd2047;
    request_before = request_count;
    accept_input(packet);
    return_row(9'd127, row127);
    return_row(9'd128, row128);
    return_row(9'd511, row511);
    while (!out_valid) @(negedge clk);
    if ((out_result !== packet) ||
        (out_param[0] != 128'h1273) ||
        (out_param[1] != 128'h1280) ||
        (out_param[2] != 128'h5113) ||
        (out_param[3] != 0) ||
        (request_count != request_before + 3)) begin
      $fatal(1, "expanded parameter-index gather mismatch");
    end
    out_ready = 1'b1;
    @(posedge clk);
    #1 out_ready = 1'b0;

    $display("postop_param_fetch_tb PASS");
    $finish;
  end

endmodule
