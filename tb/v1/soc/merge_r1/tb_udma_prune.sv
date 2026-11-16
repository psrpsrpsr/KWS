// Adapted from imported SoC v4 pruning boundary tests.
`timescale 1ns/1ps

// Directed register, clock and event checks against the production uDMA subsystem.
module tb_udma_prune;
  import udma_cfg_pkg::*;
  import i2s_pkg::*;

  localparam logic [31:0] CG_ADDR = 32'h1a10_2000;
  localparam logic [31:0] UART_RX_CFG = 32'h1a10_2088;
  localparam logic [31:0] QSPI_RX_CFG = 32'h1a10_2108;
  localparam logic [31:0] I2S_RX_CFG = 32'h1a10_2208;
  localparam logic [31:0] I2S_BASE = 32'h1a10_2200;
  localparam logic [31:0] LEFT_WORD = 32'h1357_9bdf;
  localparam logic [31:0] RIGHT_WORD = 32'h2468_ace0;
  localparam logic [31:0] ACTIVE_CLOCKS = 32'hb;
  localparam logic [15:0] REMOVED_RESOURCES = 16'h00e8;
  localparam logic [127:0] REMOVED_EVENTS = {112'hffffffffffffffffffffffffffff, 16'h0f00};

  logic sys_clk = 0;
  logic per_clk = 0;
  logic rst_n = 1;
  always #5 sys_clk = ~sys_clk;
  always #9 per_clk = ~per_clk;

  logic [31:0] addr = 0;
  logic [31:0] wdata = 0;
  logic write_en = 0;
  logic select = 0;
  logic access_en = 0;
  wire [31:0] rdata;
  wire ready;
  wire slverr;
  wire [127:0] events;
  wire [15:0] present, supported, idle, stop_ack, fault;
  logic set_valid = 0;
  logic clear_valid = 0;
  logic [31:0] set_mask = 0;
  logic [31:0] clear_mask = 0;
  logic [15:0] managed = 0;
  wire [31:0] cg_value, cg_ack;
  wire l2_read_req, l2_write_req;
  wire [31:0] l2_write_addr, l2_write_data;
  wire [3:0] l2_write_be;
  logic l2_write_response = 0;
  logic finite_window = 0;
  wire l2_write_grant = l2_write_req && finite_window;
  int committed_words = 0;
  int direct_words = 0;
  int rejected_accesses = 0;
  int retained_reads = 0;
  wire stream_clk, stream_valid, stream_channel, stream_active, stream_fault;
  wire [31:0] stream_data, stream_seq;
  logic mic_enabled = 0;
  logic ext_bclk = 0, ext_ws = 1, ext_data = 0;
  logic last_ws = 1, started = 0;
  int slot_bit = 0;
  int sample_bit = -1;
  logic [31:0] sample = 0;
  pad_to_i2s_t i2s_pads;
  assign i2s_pads = '{master_sck_in:0, master_ws_in:0, slave_sd0_in:ext_data,
                     slave_sd1_in:0, slave_sck_in:ext_bclk, slave_ws_in:ext_ws};

  always #137.25 ext_bclk = ~ext_bclk;
  always @(negedge ext_bclk) begin
    // Standard I2S changes WS on the last bit of the preceding word.
    ext_data = 0;
    if (!mic_enabled) begin
      ext_ws = 1;
      last_ws = 1;
      started = 0;
      slot_bit = 0;
      sample_bit = -1;
    end else begin
      if (slot_bit == 31) begin
        ext_ws = ~ext_ws;
        slot_bit = 0;
      end else slot_bit++;
      if (sample_bit >= 0) begin
        ext_data = sample[sample_bit];
        sample_bit--;
      end
      if (ext_ws != last_ws && (started || !ext_ws)) begin
        sample = ext_ws ? RIGHT_WORD : LEFT_WORD;
        sample_bit = 31;
        started = 1;
      end
      last_ws = ext_ws;
    end
  end

  always @(posedge stream_clk) begin
    if (rst_n && stream_valid) begin
      if (!stream_active || stream_fault || stream_seq !== 32'd1 ||
          stream_channel !== direct_words[0] ||
          stream_data !== (direct_words[0] ? RIGHT_WORD : LEFT_WORD))
        $fatal(1, "direct word %0d got data=%08x channel=%b sequence=%0d",
               direct_words, stream_data, stream_channel, stream_seq);
      direct_words++;
    end
  end

  always @(posedge sys_clk) begin
    if(rst_n && finite_window && u_dut.i_udmacore.u_rx_channels.s_push_l2)
      $display("UDMA_PRUNE_ENQUEUE size=%0d bytes=%0d leaf_bytes=%0d grant=%b counters=%0d input_size=%0d",
        u_dut.i_udmacore.u_rx_channels.r_size,u_dut.i_udmacore.u_rx_channels.s_bytes,
        u_dut.i_udmacore.u_rx_channels.s_lin_curr_bytes[CH_ID_LIN_RX_I2S],
        u_dut.i_udmacore.u_rx_channels.r_grant,
        u_dut.lin_ch_rx[CH_ID_LIN_RX_I2S].bytes_left,u_dut.lin_ch_rx[CH_ID_LIN_RX_I2S].datasize);
    l2_write_response <= l2_write_grant;
    if (rst_n && (l2_read_req || (l2_write_req && !finite_window)))
      $fatal(1, "unexpected L2 traffic outside the finite I2S RX window");
    if (rst_n && l2_write_grant) begin
      if (committed_words >= 2 || l2_write_addr !== 32'h1c00_0100 + 4 * committed_words ||
          l2_write_be !== 4'hf || l2_write_data !== (committed_words[0] ? RIGHT_WORD : LEFT_WORD))
        $fatal(1, "L2 write %0d addr=%08x data=%08x be=%x transfer_size=%0d bytes_minus_one=%0d",
               committed_words, l2_write_addr, l2_write_data, l2_write_be,
               u_dut.i_udmacore.u_rx_channels.s_l2_transf_size, u_dut.i_udmacore.u_rx_channels.s_l2_bytes);
      committed_words++;
    end
  end

  udma_subsystem #(
    .APB_ADDR_WIDTH(32), .NPU_I2S_STREAM_ENABLE(1'b1), .I2S_USE_SOC_CLK(1'b1)
  ) u_dut (
    .sys_clk_i(sys_clk), .periph_clk_i(per_clk), .sys_resetn_i(rst_n),
    .udma_apb_paddr(addr), .udma_apb_pwdata(wdata), .udma_apb_pwrite(write_en),
    .udma_apb_psel(select), .udma_apb_penable(access_en),
    .udma_apb_prdata(rdata), .udma_apb_pready(ready), .udma_apb_pslverr(slverr),
    .resource_managed_i(managed), .resource_stop_req_i('0),
    .resource_present_o(present), .resource_supported_o(supported),
    .resource_idle_o(idle), .resource_stop_ack_o(stop_ack), .resource_fault_o(fault),
    .cg_set_valid_i(set_valid), .cg_set_mask_i(set_mask),
    .cg_clr_valid_i(clear_valid), .cg_clr_mask_i(clear_mask),
    .udma_global_lock_i(1'b0), .udma_cg_value_o(cg_value), .udma_cg_ack_o(cg_ack),
    .i2s_stream_available_i(1'b1), .i2s_stream_ready_i(1'b1),
    .i2s_stream_clk_o(stream_clk), .i2s_stream_data_o(stream_data),
    .i2s_stream_valid_o(stream_valid), .i2s_stream_channel_o(stream_channel),
    .i2s_stream_active_o(stream_active), .i2s_stream_fault_o(stream_fault),
    .i2s_stream_seq_o(stream_seq),
    .events_o(events), .event_valid_i(1'b0), .event_data_i('0),
    .L2_ro_req_o(l2_read_req), .L2_ro_gnt_i(1'b0), .L2_ro_rvalid_i(1'b0),
    .L2_ro_rdata_i('0), .L2_wo_req_o(l2_write_req), .L2_wo_gnt_i(l2_write_grant),
    .L2_wo_addr_o(l2_write_addr), .L2_wo_wdata_o(l2_write_data), .L2_wo_be_o(l2_write_be),
    .L2_wo_rvalid_i(l2_write_response), .L2_wo_error_i(1'b0), .L2_wo_rdata_i('0),
    .dft_test_mode_i(1'b0), .dft_cg_enable_i(1'b0),
    .pad_to_uart('1), .pad_to_i2c('1), .pad_to_i2s(i2s_pads), .pad_to_qspi('0)
  );

  task automatic apb_access(
    input logic [31:0] address, input logic is_write, input logic [31:0] data,
    input logic expect_error, output logic [31:0] read_data
  );
    int cycles;
    @(negedge sys_clk);
    addr = address;
    wdata = data;
    write_en = is_write;
    select = 1;
    @(negedge sys_clk);
    access_en = 1;
    @(posedge sys_clk);
    cycles = 0;
    while (ready !== 1'b1 && cycles < 16) begin
      @(posedge sys_clk);
      cycles++;
    end
    if (ready !== 1'b1 || slverr !== expect_error)
      $fatal(1, "APB %08x write=%0b ready=%0b error=%0b expected=%0b",
             address, is_write, ready, slverr, expect_error);
    read_data = rdata;
    @(negedge sys_clk);
    access_en = 0;
    select = 0;
  endtask

  task automatic expect_register(
    input logic [31:0] address, input logic [31:0] mask, input logic [31:0] expected
  );
    logic [31:0] value;
    apb_access(address, 0, 0, 0, value);
    if ((value & mask) !== expected)
      $fatal(1, "register %08x read %08x, expected %08x masked by %08x",
             address, value, expected, mask);
    retained_reads++;
  endtask

  task automatic expect_rejected_window(input logic [31:0] address);
    logic [31:0] value;
    apb_access(address, 0, 0, 1, value);
    if (value !== 32'b0) $fatal(1, "removed window %08x returned %08x", address, value);
    apb_access(address, 1, 32'hffff_ffff, 1, value);
    rejected_accesses += 2;
  endtask

  task automatic expect_clocks(input logic [31:0] expected);
    repeat (16) @(negedge sys_clk);
    if (cg_value !== expected || cg_ack !== expected)
      $fatal(1, "CG value=%08x ack=%08x expected=%08x", cg_value, cg_ack, expected);
  endtask

  initial begin : check_pruned_subsystem
    logic [31:0] unused_read_data;
    if (N_STREAMS != 0 || N_RX_EXT_CHANNELS != 0 || N_TX_EXT_CHANNELS != 0 ||
        PER_ID_I2S != 3 || CH_ID_LIN_RX_I2S != 2 || CH_ID_LIN_TX_I2S != 3)
      $fatal(1, "wrong default uDMA channel or I2S slot configuration");

    #1 rst_n = 0;
    repeat (8) @(negedge sys_clk);
    rst_n = 1;
    expect_clocks(0);
    if (present !== 16'h0713 || (supported & REMOVED_RESOURCES) !== 16'b0 ||
        ((idle | stop_ack | fault) & REMOVED_RESOURCES) !== 16'b0)
      $fatal(1, "resource present=%04x supported=%04x idle=%04x ack=%04x fault=%04x",
             present, supported, idle, stop_ack, fault);

    apb_access(CG_ADDR, 1, 32'hffff_ffff, 0, unused_read_data);
    expect_clocks(ACTIVE_CLOCKS);
    if (supported !== 16'h0011)
      $fatal(1, "supported=%04x after enabling retained clocks", supported);
    expect_register(CG_ADDR, 32'hffff_ffff, ACTIVE_CLOCKS);

    apb_access(UART_RX_CFG, 1, 32'h1, 0, unused_read_data);
    apb_access(QSPI_RX_CFG, 1, 32'h1, 0, unused_read_data);
    apb_access(I2S_RX_CFG, 1, 32'h5, 0, unused_read_data);

    // Use the RX configuration offset in each removed window to detect aliasing.
    expect_rejected_window(32'h1a10_2188);
    expect_rejected_window(32'h1a10_2288);
    expect_rejected_window(32'h1a10_2308);
    expect_rejected_window(32'h1a10_2388);
    expect_rejected_window(32'h1a10_2408);
    expect_register(UART_RX_CFG, 32'h1, 32'h1);
    expect_register(QSPI_RX_CFG, 32'h1, 32'h1);
    expect_register(I2S_RX_CFG, 32'h7, 32'h5);
    if ({l2_read_req, l2_write_req} !== 2'b00)
      $fatal(1, "configuration-only transactions requested DMA");

    // Stimulate the event bus at the leaf boundary and check exact event placement.
    force u_dut.s_evt_i2s = 4'ha;
    #1;
    if (events[15:12] !== 4'ha || (events & REMOVED_EVENTS) !== 128'b0)
      $fatal(1, "I2S or removed events mapped incorrectly: %032x", events);
    release u_dut.s_evt_i2s;

    @(negedge sys_clk);
    clear_mask = 32'hc;
    clear_valid = 1;
    @(negedge sys_clk);
    clear_valid = 0;
    expect_clocks(32'h3);
    set_mask = 32'h4;
    set_valid = 1;
    @(negedge sys_clk);
    set_valid = 0;
    expect_clocks(32'h3);
    set_mask = 32'hc;
    set_valid = 1;
    @(negedge sys_clk);
    set_valid = 0;
    expect_clocks(ACTIVE_CLOCKS);

    // Switch to the managed external-pad RX profile used by the KWS audio path.
    managed = 16'h0010;
    apb_access(I2S_BASE + 'h28, 1, 32'h0000_1f00, 0, unused_read_data);
    apb_access(I2S_BASE + 'h2c, 1, 0, 0, unused_read_data);
    apb_access(I2S_BASE + 'h30, 1, 0, 0, unused_read_data);
    apb_access(I2S_BASE + 'h34, 1, 0, 0, unused_read_data);
    apb_access(I2S_BASE + 'h20, 1, 32'h3100_0001, 0, unused_read_data);
    apb_access(I2S_BASE + 'h24, 1, 32'h8000_1f00, 0, unused_read_data);
    mic_enabled = 1;
    repeat (20) @(negedge sys_clk);
    apb_access(I2S_BASE + 'h50, 1, 1, 0, unused_read_data);
    wait (direct_words >= 4);
    apb_access(I2S_BASE + 'h48, 1, 1, 0, unused_read_data);
    wait (!stream_active && idle[4]);
    if (stream_fault) $fatal(1, "direct stream fault during retirement");
    mic_enabled = 0;
    repeat (4) @(negedge ext_bclk);

    // Two serial words take the retained linear RX path through real L2 responses.
    finite_window = 1;
    apb_access(I2S_BASE, 1, 32'h100, 0, unused_read_data);
    apb_access(I2S_BASE + 'h04, 1, 32'h8, 0, unused_read_data);
    apb_access(I2S_RX_CFG, 1, 32'h14, 0, unused_read_data);
    mic_enabled = 1;
    wait (committed_words == 2 && idle[4]);
    expect_register(I2S_BASE + 'h40, 32'hffff_ffff, 2);
    expect_register(I2S_BASE + 'h38, 32'h3f, 32'h26);
    finite_window = 0;
    mic_enabled = 0;

    $display("KWS_UDMA_PRUNE_PASS rejected=%0d retained_reads=%0d event_routes=1 cg_checks=5 direct_words=%0d l2_writes=%0d",
             rejected_accesses, retained_reads, direct_words, committed_words);
    $finish;
  end

  initial begin
    #250000;
    $fatal(1, "uDMA prune test timed out direct=%0d l2=%0d idle=%b fault=%b",
           direct_words, committed_words, idle[4], fault[4]);
  end
endmodule
