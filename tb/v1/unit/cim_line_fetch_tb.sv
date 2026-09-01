`timescale 1ns/1ps

module cim_line_fetch_tb;
  import kws_npu_pkg::*;

  logic clk, rst_n, flush;

  logic s_req_v, s_req_r, s_rsp_v, s_rsp_r, s_rsp_e, s_busy;
  npu_buffer_e s_buf;
  logic [12:0] s_pos, s_row;
  logic [10:0] s_ch;
  logic [6:0] s_count;
  logic [CIM_N-1:0][23:0] s_data;
  logic sp_req_v, sp_req_r, sp_rsp_v, sp_rsp_r, sp_bounds;
  npu_buffer_e sp_buf;
  logic [3:0] sp_lanes, sp_rsp_lanes;
  logic [3:0][12:0] sp_addr;
  logic [3:0][23:0] sp_data;

  logic w_req_v, w_req_r, w_rsp_v, w_rsp_r, w_rsp_e, w_busy;
  logic [12:0] w_base;
  logic [3:0] w_group;
  logic [5:0] w_cout;
  logic [10:0] w_k_total;
  logic [4:0] w_ktile;
  logic [6:0] w_count;
  logic [CIM_M-1:0][CIM_N-1:0][7:0] w_data;
  logic phy_req_v, phy_req_r, phy_rsp_v, phy_rsp_r;
  logic [8:0] phy_row;
  logic [127:0] phy_data;

  integer spad_read_count;
  integer weight_read_count;

  cim_spad_line_fetch u_spad (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .line_req_valid_i(s_req_v), .line_req_ready_o(s_req_r),
    .line_buffer_i(s_buf), .line_position_i(s_pos),
    .line_channel_base_i(s_ch), .line_row_base_i(s_row),
    .line_valid_count_i(s_count), .line_rsp_valid_o(s_rsp_v),
    .line_rsp_ready_i(s_rsp_r), .line_rsp_data_o(s_data),
    .line_rsp_error_o(s_rsp_e), .spad_rd_req_valid_o(sp_req_v),
    .spad_rd_req_ready_i(sp_req_r), .spad_rd_buffer_o(sp_buf),
    .spad_rd_lane_valid_o(sp_lanes), .spad_rd_addr_o(sp_addr),
    .spad_rd_rsp_valid_i(sp_rsp_v), .spad_rd_rsp_ready_o(sp_rsp_r),
    .spad_rd_rsp_lane_valid_i(sp_rsp_lanes),
    .spad_rd_rsp_data_i(sp_data),
    .spad_rd_rsp_bounds_error_i(sp_bounds), .busy_o(s_busy));

  cim_weight_line_fetch u_weight (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .line_req_valid_i(w_req_v), .line_req_ready_o(w_req_r),
    .line_base_i(w_base), .line_oc_group_i(w_group),
    .line_k_tile_i(w_ktile), .line_valid_count_i(w_count),
    .line_k_total_i(w_k_total), .line_cout_i(w_cout),
    .line_rsp_valid_o(w_rsp_v), .line_rsp_ready_i(w_rsp_r),
    .line_rsp_data_o(w_data), .line_rsp_error_o(w_rsp_e),
    .weight_req_valid_o(phy_req_v), .weight_req_ready_i(phy_req_r),
    .weight_req_row_o(phy_row), .weight_rsp_valid_i(phy_rsp_v),
    .weight_rsp_ready_o(phy_rsp_r), .weight_rsp_data_i(phy_data),
    .busy_o(w_busy));

  always #5 clk = ~clk;

  function automatic logic [23:0] activation_value(input integer k_index);
    activation_value = 24'h5a0000 + k_index;
  endfunction

  function automatic logic [7:0] weight_byte(input integer byte_addr);
    weight_byte = byte_addr[7:0];
  endfunction

  task automatic issue_spad_line(
    input logic [10:0] channel_base,
    input logic [12:0] row_base,
    input logic [6:0] valid_count);
    begin
      @(negedge clk);
      s_ch = channel_base; s_row = row_base; s_count = valid_count;
      s_req_v = 1'b1;
      while (!s_req_r) @(negedge clk);
      @(posedge clk); #1 s_req_v = 1'b0;
    end
  endtask

  task automatic service_spad_read(
    input integer expected_group,
    input integer request_stall_cycles,
    input integer response_delay_cycles,
    input logic [3:0] response_lane_mask,
    input logic inject_bounds_error);
    integer lane;
    logic [3:0] request_lane_mask;
    begin
      while (!sp_req_v) @(negedge clk);
      if (sp_buf != s_buf) $fatal(1, "SPAD buffer selection changed");
      if (sp_addr[0] != (s_row + expected_group))
        $fatal(1, "SPAD row mismatch: got %0d expected %0d",
               sp_addr[0], s_row + expected_group);
      for (lane = 1; lane < 4; lane = lane + 1)
        if (sp_addr[lane] != sp_addr[0])
          $fatal(1, "SPAD banks did not use one common row");
      repeat (request_stall_cycles) begin
        @(negedge clk);
        if (!sp_req_v) $fatal(1, "SPAD request was not held");
      end
      request_lane_mask = sp_lanes;
      sp_req_r = 1'b1;
      @(posedge clk); #1 sp_req_r = 1'b0;
      repeat (response_delay_cycles) @(negedge clk);
      for (lane = 0; lane < 4; lane = lane + 1)
        sp_data[lane] = activation_value(expected_group * 4 + lane);
      sp_rsp_lanes = response_lane_mask;
      sp_bounds = inject_bounds_error;
      sp_rsp_v = 1'b1;
      while (!sp_rsp_r) @(negedge clk);
      @(posedge clk); #1 begin
        sp_rsp_v = 1'b0; sp_rsp_lanes = '0; sp_bounds = 1'b0;
      end
      spad_read_count = spad_read_count + 1;
      if (!inject_bounds_error && request_lane_mask != response_lane_mask &&
          !(expected_group == 0 && s_count == 6))
        $fatal(1, "unexpected SPAD lane-mask mismatch");
    end
  endtask

  task automatic consume_spad_response(input logic expected_error);
    logic [CIM_N-1:0][23:0] held_data;
    begin
      while (!s_rsp_v) @(negedge clk);
      if (s_rsp_e != expected_error)
        $fatal(1, "SPAD error got %0b expected %0b", s_rsp_e, expected_error);
      held_data = s_data;
      repeat (3) begin
        @(posedge clk); #1;
        if (!s_rsp_v || s_data !== held_data || s_rsp_e != expected_error)
          $fatal(1, "SPAD line response was not held under backpressure");
      end
      s_rsp_r = 1'b1; @(posedge clk); #1 s_rsp_r = 1'b0;
    end
  endtask

  task automatic issue_weight_line(
    input logic [12:0] base,
    input logic [3:0] group_index,
    input logic [4:0] tile_index,
    input logic [6:0] valid_count,
    input logic [10:0] k_total,
    input logic [5:0] cout);
    begin
      @(negedge clk);
      w_base = base; w_group = group_index; w_ktile = tile_index;
      w_count = valid_count; w_k_total = k_total; w_cout = cout;
      w_req_v = 1'b1;
      while (!w_req_r) @(negedge clk);
      @(posedge clk); #1 w_req_v = 1'b0;
    end
  endtask

  task automatic service_weight_reads(input integer number_of_reads);
    integer read_index, byte_lane, captured_row;
    begin
      for (read_index = 0; read_index < number_of_reads;
           read_index = read_index + 1) begin
        while (!phy_req_v) @(negedge clk);
        if ((read_index % 3) == 1) begin
          @(negedge clk);
          if (!phy_req_v) $fatal(1, "weight request was not held");
        end
        captured_row = phy_row;
        phy_req_r = 1'b1;
        @(posedge clk); #1 phy_req_r = 1'b0;
        if ((read_index % 2) != 0) @(negedge clk);
        for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
          phy_data[byte_lane*8 +: 8] =
              weight_byte(captured_row * 16 + byte_lane);
        phy_rsp_v = 1'b1;
        while (!phy_rsp_r) @(negedge clk);
        @(posedge clk); #1 phy_rsp_v = 1'b0;
        weight_read_count = weight_read_count + 1;
      end
    end
  endtask

  task automatic consume_weight_response(input logic expected_error);
    logic [CIM_M-1:0][CIM_N-1:0][7:0] held_data;
    begin
      while (!w_rsp_v) @(negedge clk);
      if (w_rsp_e != expected_error)
        $fatal(1, "weight error got %0b expected %0b", w_rsp_e, expected_error);
      held_data = w_data;
      repeat (3) begin
        @(posedge clk); #1;
        if (!w_rsp_v || w_data !== held_data || w_rsp_e != expected_error)
          $fatal(1, "weight response was not held under backpressure");
      end
      w_rsp_r = 1'b1; @(posedge clk); #1 w_rsp_r = 1'b0;
    end
  endtask

  integer i, lane, reads_before, expected_addr;
  logic [3:0] expected_lane_mask;

  initial begin
    clk = 0; rst_n = 0; flush = 0;
    s_req_v = 0; s_buf = BUF_ACT_SRC; s_pos = 0; s_ch = 0;
    s_row = 0; s_count = 0; s_rsp_r = 0;
    sp_req_r = 0; sp_rsp_v = 0; sp_rsp_lanes = 0;
    sp_data = 0; sp_bounds = 0;
    w_req_v = 0; w_base = 0; w_group = 0; w_ktile = 0;
    w_count = 0; w_k_total = 0; w_cout = 0; w_rsp_r = 0;
    phy_req_r = 0; phy_rsp_v = 0; phy_data = 0;
    spad_read_count = 0; weight_read_count = 0;
    repeat (4) @(posedge clk); rst_n = 1;

    // Full K64 point line: sixteen native four-bank SPAD reads.
    issue_spad_line(0, 100, 64);
    for (i = 0; i < 16; i = i + 1)
      service_spad_read(i, i % 2, i % 3, 4'b1111, 0);
    if (spad_read_count != 16) $fatal(1, "K64 SPAD read count mismatch");
    while (!s_rsp_v) @(negedge clk);
    for (i = 0; i < 64; i = i + 1)
      if (s_data[i] !== activation_value(i))
        $fatal(1, "K64 activation mismatch at K=%0d", i);
    consume_spad_response(0);

    // K=63 has a three-bank final request and a zero-filled lane 63.
    reads_before = spad_read_count;
    issue_spad_line(64, 200, 63);
    for (i = 0; i < 16; i = i + 1) begin
      expected_lane_mask = (i == 15) ? 4'b0111 : 4'b1111;
      service_spad_read(i, 0, 0, expected_lane_mask, 0);
    end
    if (spad_read_count - reads_before != 16) $fatal(1, "K63 read count");
    while (!s_rsp_v) @(negedge clk);
    for (i = 0; i < 63; i = i + 1)
      if (s_data[i] !== activation_value(i)) $fatal(1, "K63 data %0d", i);
    if (s_data[63] !== 0) $fatal(1, "K63 tail not zero");
    consume_spad_response(0);

    // K=1 uses one bank in one native read.
    reads_before = spad_read_count;
    issue_spad_line(128, 300, 1);
    service_spad_read(0, 1, 1, 4'b0001, 0);
    while (!s_rsp_v) @(negedge clk);
    if (spad_read_count - reads_before != 1 ||
        s_data[0] !== activation_value(0)) $fatal(1, "K1 line mismatch");
    for (i = 1; i < 64; i = i + 1)
      if (s_data[i] !== 0) $fatal(1, "K1 tail not zero");
    consume_spad_response(0);

    // Unaligned K base and row-range overflow complete without SPAD traffic.
    reads_before = spad_read_count;
    issue_spad_line(1, 0, 64); consume_spad_response(1);
    issue_spad_line(0, 8177, 64); consume_spad_response(1);
    if (spad_read_count != reads_before || sp_req_v)
      $fatal(1, "invalid activation line touched SPAD");

    // Native lane-mask and bounds faults propagate to the line response.
    issue_spad_line(0, 400, 6);
    service_spad_read(0, 0, 0, 4'b0111, 0);
    consume_spad_response(1);
    issue_spad_line(0, 500, 4);
    service_spad_read(0, 0, 0, 4'b1111, 1);
    consume_spad_response(1);

    // Compact W[OC][K], K=70: seven OC lines start unaligned, so one M8xK64
    // line consumes 39 physical 16-byte Weight SRAM rows.
    reads_before = weight_read_count;
    issue_weight_line(32, 0, 0, 64, 70, 8);
    service_weight_reads(39);
    if (weight_read_count - reads_before != 39) $fatal(1, "M8 K64 count");
    while (!w_rsp_v) @(negedge clk);
    for (lane = 0; lane < 8; lane = lane + 1)
      for (i = 0; i < 64; i = i + 1) begin
        expected_addr = 32 + lane * 70 + i;
        if (w_data[lane][i] !== weight_byte(expected_addr))
          $fatal(1, "M8 K64 data lane=%0d k=%0d", lane, i);
      end
    consume_weight_response(0);

    // K-tail=6: OC2 and OC5 cross a physical row; upper K lanes stay zero.
    reads_before = weight_read_count;
    issue_weight_line(32, 0, 1, 6, 70, 8);
    service_weight_reads(10);
    if (weight_read_count - reads_before != 10) $fatal(1, "Ktail count");
    while (!w_rsp_v) @(negedge clk);
    for (lane = 0; lane < 8; lane = lane + 1) begin
      for (i = 0; i < 6; i = i + 1) begin
        expected_addr = 32 + lane * 70 + 64 + i;
        if (w_data[lane][i] !== weight_byte(expected_addr))
          $fatal(1, "Ktail data lane=%0d k=%0d", lane, i);
      end
      for (i = 6; i < 64; i = i + 1)
        if (w_data[lane][i] !== 0) $fatal(1, "Ktail nonzero lane=%0d", lane);
    end
    consume_weight_response(0);

    // OC-tail group 1 contains only OC8..OC10 when Cout=11.
    reads_before = weight_read_count;
    issue_weight_line(16, 1, 0, 64, 64, 11);
    service_weight_reads(12);
    if (weight_read_count - reads_before != 12) $fatal(1, "OCtail count");
    while (!w_rsp_v) @(negedge clk);
    for (lane = 0; lane < 3; lane = lane + 1)
      for (i = 0; i < 64; i = i + 1) begin
        expected_addr = 16 + (8 + lane) * 64 + i;
        if (w_data[lane][i] !== weight_byte(expected_addr))
          $fatal(1, "OCtail data lane=%0d k=%0d", lane, i);
      end
    for (lane = 3; lane < 8; lane = lane + 1)
      for (i = 0; i < 64; i = i + 1)
        if (w_data[lane][i] !== 0) $fatal(1, "inactive OC lane not zero");
    consume_weight_response(0);

    // Invalid K tile, group and base are rejected before physical traffic.
    reads_before = weight_read_count;
    issue_weight_line(32, 0, 1, 7, 70, 8); consume_weight_response(1);
    issue_weight_line(32, 1, 0, 64, 64, 8); consume_weight_response(1);
    issue_weight_line(1, 0, 0, 64, 64, 8); consume_weight_response(1);
    if (weight_read_count != reads_before || phy_req_v)
      $fatal(1, "invalid weight line touched SRAM");

    // OC0..OC6 fit at the end of the 8-KiB store. OC7 must be rejected
    // before its first physical read: exactly 7*4=28 reads are legal.
    reads_before = weight_read_count;
    issue_weight_line(7696, 0, 0, 64, 64, 8);
    service_weight_reads(28);
    consume_weight_response(1);
    if (weight_read_count - reads_before != 28 || phy_req_v)
      $fatal(1, "late OC bounds check issued an invalid read");

    if (s_busy || w_busy) $fatal(1, "fetcher busy after final response");
    $display("cim_line_fetch_tb PASS");
    $finish;
  end

  initial begin
    repeat (30000) @(posedge clk);
    $fatal(1, "cim_line_fetch_tb timeout");
  end
endmodule
