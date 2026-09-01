`timescale 1ns/1ps

module v1_memory_unit_tb;
  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;

  logic                        desc_req_valid;
  logic                        desc_req_ready;
  logic [DESC_INDEX_W-1:0]     desc_req_index;
  logic                        desc_rsp_valid;
  logic                        desc_rsp_ready;
  npu_desc_raw_t               desc_rsp_raw;
  logic                        desc_rsp_bounds_error;

  logic                        spad_rd_req_valid;
  logic                        spad_src_role_is_b;
  logic                        spad_rd_req_ready;
  npu_buffer_e                 spad_rd_buffer;
  logic [3:0]                  spad_rd_lane_valid;
  logic [3:0][12:0]            spad_rd_addr;
  logic                        spad_rd_rsp_valid;
  logic                        spad_rd_rsp_ready;
  logic [3:0]                  spad_rd_rsp_lane_valid;
  logic [3:0][23:0]            spad_rd_rsp_data;
  logic                        spad_rd_rsp_bounds_error;
  logic                        spad_wr_valid;
  logic                        spad_wr_ready;
  npu_buffer_e                 spad_wr_buffer;
  logic [3:0]                  spad_wr_lane_valid;
  logic [3:0][12:0]            spad_wr_addr;
  logic [3:0][23:0]            spad_wr_data;
  logic                        spad_wr_commit;
  logic                        spad_bounds_error;

  logic                        weight_req_valid;
  logic                        weight_req_ready;
  logic [8:0]                  weight_req_row;
  logic                        weight_rsp_valid;
  logic                        weight_rsp_ready;
  logic [127:0]                weight_rsp_data;
  logic                        param_req_valid;
  logic                        param_req_ready;
  logic [8:0]                  param_req_row;
  logic                        param_rsp_valid;
  logic                        param_rsp_ready;
  logic [511:0]                param_rsp_data;
  logic                        lut_req_valid;
  logic                        lut_req_ready;
  logic [3:0][7:0]             lut_req_addr;
  logic                        lut_rsp_valid;
  logic                        lut_rsp_ready;
  logic [3:0][7:0]             lut_rsp_data;

  descriptor_mem #(
    .DESC_COUNT (4)
  ) dut_desc (
    .clk_i              (clk),
    .rst_ni             (rst_n),
    .req_valid_i        (desc_req_valid),
    .req_ready_o        (desc_req_ready),
    .req_index_i        (desc_req_index),
    .rsp_valid_o        (desc_rsp_valid),
    .rsp_ready_i        (desc_rsp_ready),
    .rsp_raw_o          (desc_rsp_raw),
    .rsp_bounds_error_o (desc_rsp_bounds_error)
  );

  activation_spad dut_spad (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .src_role_is_b_i          (spad_src_role_is_b),
    .rd_req_valid_i           (spad_rd_req_valid),
    .rd_req_ready_o           (spad_rd_req_ready),
    .rd_buffer_i              (spad_rd_buffer),
    .rd_lane_valid_i          (spad_rd_lane_valid),
    .rd_addr_i                (spad_rd_addr),
    .rd_rsp_valid_o           (spad_rd_rsp_valid),
    .rd_rsp_ready_i           (spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o      (spad_rd_rsp_lane_valid),
    .rd_rsp_data_o            (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o    (spad_rd_rsp_bounds_error),
    .wr_valid_i               (spad_wr_valid),
    .wr_ready_o               (spad_wr_ready),
    .wr_buffer_i              (spad_wr_buffer),
    .wr_lane_valid_i          (spad_wr_lane_valid),
    .wr_addr_i                (spad_wr_addr),
    .wr_data_i                (spad_wr_data),
    .wr_commit_o              (spad_wr_commit),
    .bounds_error_o           (spad_bounds_error)
  );

  model_sram_subsys dut_model (
    .clk_i                (clk),
    .rst_ni               (rst_n),
    .weight_req_valid_i   (weight_req_valid),
    .weight_req_ready_o   (weight_req_ready),
    .weight_req_row_i     (weight_req_row),
    .weight_rsp_valid_o   (weight_rsp_valid),
    .weight_rsp_ready_i   (weight_rsp_ready),
    .weight_rsp_data_o    (weight_rsp_data),
    .param_req_valid_i    (param_req_valid),
    .param_req_ready_o    (param_req_ready),
    .param_req_row_i      (param_req_row),
    .param_rsp_valid_o    (param_rsp_valid),
    .param_rsp_ready_i    (param_rsp_ready),
    .param_rsp_data_o     (param_rsp_data),
    .lut_req_valid_i      (lut_req_valid),
    .lut_req_ready_o      (lut_req_ready),
    .lut_req_addr_i       (lut_req_addr),
    .lut_rsp_valid_o      (lut_rsp_valid),
    .lut_rsp_ready_i      (lut_rsp_ready),
    .lut_rsp_data_o       (lut_rsp_data)
  );

  always #5 clk = ~clk;

  task automatic read_descriptor(
    input logic [DESC_INDEX_W-1:0] index,
    input logic [127:0]            expected_raw,
    input logic                    expected_error,
    input integer                  hold_cycles,
    input string                   case_name
  );
    logic [127:0] held_raw;
    integer cycle;
    begin
      @(negedge clk);
      desc_req_index = index;
      desc_req_valid = 1'b1;
      desc_rsp_ready = 1'b0;
      if (!desc_req_ready || desc_rsp_valid) begin
        $fatal(1, "%s: descriptor request was not accepted from idle",
               case_name);
      end
      @(posedge clk);
      @(negedge clk);
      desc_req_valid = 1'b0;
      if (!desc_rsp_valid ||
          (desc_rsp_bounds_error !== expected_error) ||
          (desc_rsp_raw !== expected_raw)) begin
        $fatal(1, "%s: bad descriptor response", case_name);
      end

      held_raw = desc_rsp_raw;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (desc_req_ready || !desc_rsp_valid ||
            (desc_rsp_raw !== held_raw) ||
            (desc_rsp_bounds_error !== expected_error)) begin
          $fatal(1, "%s: descriptor response changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end

      desc_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      desc_rsp_ready = 1'b0;
      if (desc_rsp_valid || !desc_req_ready) begin
        $fatal(1, "%s: descriptor response did not retire", case_name);
      end
    end
  endtask

  task automatic write_spad(
    input npu_buffer_e       buffer,
    input logic [3:0]        lane_valid,
    input logic [3:0][12:0]  addr,
    input logic [3:0][23:0]  data,
    input logic              expected_error,
    input logic              expected_commit,
    input string             case_name
  );
    begin
      @(negedge clk);
      spad_wr_buffer     = buffer;
      spad_wr_lane_valid = lane_valid;
      spad_wr_addr       = addr;
      spad_wr_data       = data;
      spad_wr_valid      = 1'b1;
      if (!spad_wr_ready) begin
        $fatal(1, "%s: SPAD write port not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      spad_wr_valid = 1'b0;
      if ((spad_bounds_error !== expected_error) ||
          (spad_wr_commit !== expected_commit)) begin
        $fatal(1,
               "%s: write pulse mismatch bounds=%0b commit=%0b",
               case_name, spad_bounds_error, spad_wr_commit);
      end
      @(posedge clk);
      @(negedge clk);
      if (spad_bounds_error || spad_wr_commit) begin
        $fatal(1, "%s: SPAD write status was not a one-cycle pulse",
               case_name);
      end
    end
  endtask

  task automatic read_spad(
    input npu_buffer_e       buffer,
    input logic [3:0]        lane_valid,
    input logic [3:0][12:0]  addr,
    input logic [3:0][23:0]  expected_data,
    input logic              expected_error,
    input integer            hold_cycles,
    input string             case_name
  );
    logic [3:0][23:0] held_data;
    integer cycle;
    begin
      @(negedge clk);
      spad_rd_buffer     = buffer;
      spad_rd_lane_valid = lane_valid;
      spad_rd_addr       = addr;
      spad_rd_req_valid  = 1'b1;
      spad_rd_rsp_ready  = 1'b0;
      if (!spad_rd_req_ready || spad_rd_rsp_valid) begin
        $fatal(1, "%s: SPAD read request was not accepted", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      spad_rd_req_valid = 1'b0;
      if (!spad_rd_rsp_valid ||
          (spad_rd_rsp_lane_valid !== lane_valid) ||
          (spad_rd_rsp_bounds_error !== expected_error) ||
          (spad_rd_rsp_data !== expected_data)) begin
        $fatal(1,
               "%s: bad SPAD response valid=%0b lanes=%h/%h error=%0b/%0b data=%h expected=%h",
               case_name, spad_rd_rsp_valid, spad_rd_rsp_lane_valid,
               lane_valid, spad_rd_rsp_bounds_error, expected_error,
               spad_rd_rsp_data, expected_data);
      end
      if (spad_bounds_error !== expected_error) begin
        $fatal(1, "%s: SPAD bounds pulse mismatch", case_name);
      end

      held_data = spad_rd_rsp_data;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (spad_rd_req_ready || !spad_rd_rsp_valid ||
            (spad_rd_rsp_data !== held_data) ||
            (spad_rd_rsp_lane_valid !== lane_valid) ||
            (spad_rd_rsp_bounds_error !== expected_error)) begin
          $fatal(1, "%s: SPAD response changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end

      spad_rd_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      spad_rd_rsp_ready = 1'b0;
      if (spad_rd_rsp_valid || !spad_rd_req_ready) begin
        $fatal(1, "%s: SPAD response did not retire", case_name);
      end
    end
  endtask

  task automatic read_weight(
    input logic [8:0]   row,
    input logic [127:0] expected,
    input integer       hold_cycles,
    input string        case_name
  );
    logic [127:0] held_data;
    integer cycle;
    begin
      @(negedge clk);
      weight_req_row   = row;
      weight_req_valid = 1'b1;
      weight_rsp_ready = 1'b0;
      if (!weight_req_ready || weight_rsp_valid) begin
        $fatal(1, "%s: weight request was not accepted", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      weight_req_valid = 1'b0;
      if (!weight_rsp_valid || (weight_rsp_data !== expected)) begin
        $fatal(1, "%s: bad weight response", case_name);
      end
      held_data = weight_rsp_data;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (weight_req_ready || !weight_rsp_valid ||
            (weight_rsp_data !== held_data)) begin
          $fatal(1, "%s: weight response changed under backpressure",
                 case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      weight_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      weight_rsp_ready = 1'b0;
      if (weight_rsp_valid || !weight_req_ready) begin
        $fatal(1, "%s: weight response did not retire", case_name);
      end
    end
  endtask

  task automatic read_param(
    input logic [8:0]   row,
    input logic [511:0] expected,
    input string        case_name
  );
    begin
      @(negedge clk);
      param_req_row   = row;
      param_req_valid = 1'b1;
      param_rsp_ready = 1'b0;
      if (!param_req_ready || param_rsp_valid) begin
        $fatal(1, "%s: parameter request was not accepted", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      param_req_valid = 1'b0;
      if (!param_rsp_valid || (param_rsp_data !== expected)) begin
        $fatal(1, "%s: bad parameter response", case_name);
      end
      param_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      param_rsp_ready = 1'b0;
      if (param_rsp_valid) begin
        $fatal(1, "%s: parameter response did not retire", case_name);
      end
    end
  endtask

  task automatic read_lut(
    input logic [3:0][7:0] addr,
    input logic [3:0][7:0] expected,
    input integer          hold_cycles,
    input string           case_name
  );
    logic [3:0][7:0] held_data;
    integer cycle;
    begin
      @(negedge clk);
      lut_req_addr  = addr;
      lut_req_valid = 1'b1;
      lut_rsp_ready = 1'b0;
      if (!lut_req_ready || lut_rsp_valid) begin
        $fatal(1, "%s: LUT request was not accepted", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      lut_req_valid = 1'b0;
      if (!lut_rsp_valid || (lut_rsp_data !== expected)) begin
        $fatal(1, "%s: bad LUT response", case_name);
      end
      held_data = lut_rsp_data;
      for (cycle = 0; cycle < hold_cycles; cycle = cycle + 1) begin
        if (lut_req_ready || !lut_rsp_valid ||
            (lut_rsp_data !== held_data)) begin
          $fatal(1, "%s: LUT response changed under backpressure", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      lut_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      lut_rsp_ready = 1'b0;
      if (lut_rsp_valid || !lut_req_ready) begin
        $fatal(1, "%s: LUT response did not retire", case_name);
      end
    end
  endtask

  initial begin : p_test
    logic [3:0][12:0] addr4;
    logic [3:0][23:0] data4;
    logic [3:0][23:0] expected4;
    logic [3:0][7:0]  lut_addr4;
    logic [3:0][7:0]  lut_data4;
    logic [127:0]      weight_expected;
    logic [511:0]      param_expected;
    integer bank;

    clk                        = 1'b0;
    rst_n                      = 1'b0;
    desc_req_valid             = 1'b0;
    desc_req_index             = '0;
    desc_rsp_ready             = 1'b0;
    spad_rd_req_valid          = 1'b0;
    spad_src_role_is_b         = 1'b0;
    spad_rd_buffer             = BUF_ACT_SRC;
    spad_rd_lane_valid         = '0;
    spad_rd_addr               = '0;
    spad_rd_rsp_ready          = 1'b0;
    spad_wr_valid              = 1'b0;
    spad_wr_buffer             = BUF_ACT_SRC;
    spad_wr_lane_valid         = '0;
    spad_wr_addr               = '0;
    spad_wr_data               = '0;
    weight_req_valid           = 1'b0;
    weight_req_row             = '0;
    weight_rsp_ready           = 1'b0;
    param_req_valid            = 1'b0;
    param_req_row              = '0;
    param_rsp_ready            = 1'b0;
    lut_req_valid              = 1'b0;
    lut_req_addr               = '0;
    lut_rsp_ready              = 1'b0;

    // Initialize only locations consumed by this test.  RAM reset behavior is
    // intentionally not used or assumed.
    dut_desc.desc_mem[0] = 128'h0000_0003_0000_0002_0000_0001_0000_0000;
    dut_desc.desc_mem[3] = 128'hd3d3_d3d3_c2c2_c2c2_b1b1_b1b1_a0a0_a0a0;
    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      dut_model.weight_mem[bank][9'd17] = 32'h1100_0000 + bank;
      dut_model.param_mem[bank][9'd31] =
          128'h1000_0000_0000_0000_0000_0000_0000_0000 + bank;
      // Rows 127/128 straddle record indices 511/512.  Row 511 contains
      // the final legal record, index 2047, in bank 3.
      dut_model.param_mem[bank][9'd127] =
          128'h1270_0000_0000_0000_0000_0000_0000_0000 + bank;
      dut_model.param_mem[bank][9'd128] =
          128'h1280_0000_0000_0000_0000_0000_0000_0000 + bank;
      dut_model.param_mem[bank][9'd511] =
          128'h5110_0000_0000_0000_0000_0000_0000_0000 + bank;
      dut_model.lut_mem[bank][8'h20 + bank] = 8'h80 + bank;
    end

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    #1;

    if ((PARAM_BANK_DEPTH != 512) || (PARAM_RECORDS != 2048) ||
        (PARAM_INDEX_W != 11) || (PARAM_ROW_W != 9)) begin
      $fatal(1, "parameter SRAM capacity/width constants mismatch");
    end

    if (!desc_req_ready || !spad_rd_req_ready || !spad_wr_ready ||
        !weight_req_ready || !param_req_ready || !lut_req_ready) begin
      $fatal(1, "memory ports did not become ready after reset");
    end

    read_descriptor(7'd3,
                    128'hd3d3_d3d3_c2c2_c2c2_b1b1_b1b1_a0a0_a0a0,
                    1'b0, 3, "descriptor valid/backpressure");
    read_descriptor(7'd4, 128'd0, 1'b1, 2,
                    "descriptor DESC_COUNT boundary");

    // Four-bank A write/read and response backpressure.
    addr4 = '{13'd7, 13'd7, 13'd7, 13'd7};
    data4 = '{24'h400004, 24'h300003, 24'h200002, 24'h100001};
    write_spad(BUF_ACT_SRC, 4'b1111, addr4, data4, 1'b0, 1'b1,
               "A four-bank write");
    read_spad(BUF_ACT_SRC, 4'b1111, addr4, data4, 1'b0, 4,
              "A four-bank read/backpressure");

    // Same-edge read/write of the same locations must return the old values.
    @(negedge clk);
    spad_rd_buffer     = BUF_ACT_SRC;
    spad_rd_lane_valid = 4'b1111;
    spad_rd_addr       = addr4;
    spad_rd_req_valid  = 1'b1;
    spad_rd_rsp_ready  = 1'b0;
    spad_wr_buffer     = BUF_ACT_SRC;
    spad_wr_lane_valid = 4'b1111;
    spad_wr_addr       = addr4;
    spad_wr_data       = '{24'h444444, 24'h333333,
                           24'h222222, 24'h111111};
    spad_wr_valid      = 1'b1;
    if (!spad_rd_req_ready || !spad_wr_ready) begin
      $fatal(1, "READ_FIRST setup was not accepted");
    end
    @(posedge clk);
    @(negedge clk);
    spad_rd_req_valid = 1'b0;
    spad_wr_valid     = 1'b0;
    if (!spad_rd_rsp_valid || (spad_rd_rsp_data !== data4) ||
        !spad_wr_commit || spad_bounds_error) begin
      $fatal(1, "same-address access was not READ_FIRST");
    end
    spad_rd_rsp_ready = 1'b1;
    @(posedge clk);
    @(negedge clk);
    spad_rd_rsp_ready = 1'b0;
    expected4 = '{24'h444444, 24'h333333, 24'h222222, 24'h111111};
    read_spad(BUF_ACT_SRC, 4'b1111, addr4, expected4, 1'b0, 0,
              "READ_FIRST write became visible");

    // Logical A/B role swap must preserve the physical contents while
    // exchanging the meanings of ACT_SRC and ACT_DST.
    addr4 = '{13'd30, 13'd30, 13'd30, 13'd30};
    data4 = '{24'h13579b, 24'h13579b, 24'h13579b, 24'h13579b};
    spad_src_role_is_b = 1'b0;
    write_spad(BUF_ACT_SRC, 4'b1111, addr4, data4, 1'b0, 1'b1,
               "role0 logical source writes physical A");
    spad_src_role_is_b = 1'b1;
    read_spad(BUF_ACT_DST, 4'b1111, addr4, data4, 1'b0, 0,
              "role1 logical destination reads physical A");
    data4 = '{24'h2468ac, 24'h2468ac, 24'h2468ac, 24'h2468ac};
    write_spad(BUF_ACT_SRC, 4'b1111, addr4, data4, 1'b0, 1'b1,
               "role1 logical source writes physical B");
    spad_src_role_is_b = 1'b0;
    read_spad(BUF_ACT_DST, 4'b1111, addr4, data4, 1'b0, 0,
              "role0 logical destination reads physical B");

    // A/B maximum legal row (8191).
    addr4 = '{13'd8191, 13'd8191, 13'd8191, 13'd8191};
    data4 = '{24'h800004, 24'h700003, 24'h600002, 24'h500001};
    write_spad(BUF_ACT_DST, 4'b1111, addr4, data4, 1'b0, 1'b1,
               "B last legal row");
    read_spad(BUF_ACT_DST, 4'b1111, addr4, data4, 1'b0, 0,
              "B last legal row read");

    // P maximum legal row and first illegal row.
    addr4 = '{13'd511, 13'd511, 13'd511, 13'd511};
    data4 = '{24'h040404, 24'h030303, 24'h020202, 24'h010101};
    write_spad(BUF_F1_P0, 4'b1111, addr4, data4, 1'b0, 1'b1,
               "P0 last legal row");
    read_spad(BUF_F1_P0, 4'b1111, addr4, data4, 1'b0, 0,
              "P0 last legal row read");

    addr4 = '0;
    data4 = '0;
    expected4 = '0;
    addr4[0] = 13'd512;
    read_spad(BUF_F1_P0, 4'b0001, addr4, expected4, 1'b1, 2,
              "P0 first illegal read row");

    // Atomic invalid write: bank 0 has a legal row, bank 1 is illegal.  The
    // legal bank must retain its previous value.
    addr4 = '0;
    data4 = '0;
    addr4[0] = 13'd20;
    data4[0] = 24'h0abcde;
    write_spad(BUF_F1_P1, 4'b0001, addr4, data4, 1'b0, 1'b1,
               "P1 atomic baseline");
    addr4[0] = 13'd20;
    addr4[1] = 13'd512;
    data4[0] = 24'hffffff;
    data4[1] = 24'heeeeee;
    write_spad(BUF_F1_P1, 4'b0011, addr4, data4, 1'b1, 1'b0,
               "P1 atomic out-of-bounds reject");
    addr4 = '0;
    expected4 = '0;
    addr4[0] = 13'd20;
    expected4[0] = 24'h0abcde;
    read_spad(BUF_F1_P1, 4'b0001, addr4, expected4, 1'b0, 0,
              "P1 rejected write left RAM unchanged");

    weight_expected = '0;
    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      weight_expected[bank*32 +: 32] = 32'h1100_0000 + bank;
    end
    read_weight(9'd17, weight_expected, 4,
                "weight four-bank read/backpressure");

    param_expected = '0;
    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      param_expected[bank*128 +: 128] =
          128'h1000_0000_0000_0000_0000_0000_0000_0000 + bank;
    end
    read_param(9'd31, param_expected, "parameter four-record read");

    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      param_expected[bank*128 +: 128] =
          128'h1270_0000_0000_0000_0000_0000_0000_0000 + bank;
    end
    read_param(9'd127, param_expected, "parameter record 511 row");

    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      param_expected[bank*128 +: 128] =
          128'h1280_0000_0000_0000_0000_0000_0000_0000 + bank;
    end
    read_param(9'd128, param_expected, "parameter record 512 row");

    for (bank = 0; bank < ACT_BANKS; bank = bank + 1) begin
      param_expected[bank*128 +: 128] =
          128'h5110_0000_0000_0000_0000_0000_0000_0000 + bank;
    end
    read_param(9'd511, param_expected, "parameter record 2047 row");

    lut_addr4 = '{8'h23, 8'h22, 8'h21, 8'h20};
    lut_data4 = '{8'h83, 8'h82, 8'h81, 8'h80};
    read_lut(lut_addr4, lut_data4, 3, "four-copy LUT read/backpressure");

    $display("PASS: KWS-NPU v1 descriptor, SPAD, weight, parameter and LUT memories");
    $finish;
  end

endmodule
