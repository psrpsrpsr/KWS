`timescale 1ns/1ps

module dma_spad_frontends_tb;
  import kws_npu_pkg::*;

  localparam int unsigned INPUT_BEATS  = INPUT_ELEMENTS / 2;
  localparam int unsigned OUTPUT_BEATS = OUTPUT_ELEMENTS / 2;

  logic clk_i;
  logic rst_ni;
  logic frontend_flush;
  logic [31:0] cycle_q;

  // Input loader configuration, stream and completion.
  logic        il_cfg_valid;
  logic        il_cfg_ready;
  logic [63:0] il_input_address;
  logic        il_busy;
  logic        il_dma_valid;
  logic        il_dma_ready;
  logic [63:0] il_dma_data;
  logic        il_dma_last;
  logic        il_done_valid;
  logic        il_done_ready;
  logic        il_done_error;
  logic        il_error_valid;
  logic        il_error_ready;
  npu_error_event_t il_error_event;

  logic        il_spad_wr_valid;
  logic        il_spad_wr_ready;
  npu_buffer_e il_spad_wr_buffer;
  logic [3:0]  il_spad_wr_lanes;
  logic [3:0][12:0] il_spad_wr_addr;
  logic [3:0][23:0] il_spad_wr_data;
  logic        il_spad_wr_commit;
  logic        il_spad_bounds_error;

  // Output writer configuration, SPAD read and DMA stream.
  logic        ow_cfg_valid;
  logic        ow_cfg_ready;
  logic [63:0] ow_output_address;
  npu_buffer_e ow_logit_buffer;
  logic        ow_busy;
  logic        ow_spad_req_valid;
  logic        ow_spad_req_ready;
  npu_buffer_e ow_spad_buffer;
  logic [3:0]  ow_spad_req_lanes;
  logic [3:0][12:0] ow_spad_req_addr;
  logic        ow_spad_rsp_valid;
  logic        ow_spad_rsp_ready;
  logic [3:0]  ow_spad_rsp_lanes;
  logic [3:0][23:0] ow_spad_rsp_data;
  logic        ow_spad_rsp_bounds;
  logic        ow_dma_valid;
  logic        ow_dma_ready;
  logic [63:0] ow_dma_data;
  logic [7:0]  ow_dma_strb;
  logic        ow_dma_last;
  logic        ow_done_valid;
  logic        ow_done_ready;
  logic        ow_done_error;
  logic        ow_error_valid;
  logic        ow_error_ready;
  npu_error_event_t ow_error_event;

  // Shared activation SPAD pins and deterministic stall gates.
  logic        spad_rd_req_valid;
  logic        spad_rd_req_ready;
  logic        spad_rd_rsp_valid;
  logic        spad_rd_rsp_ready;
  logic [3:0]  spad_rd_rsp_lanes;
  logic [3:0][23:0] spad_rd_rsp_data;
  logic        spad_rd_rsp_bounds;
  logic        spad_wr_valid;
  logic        spad_wr_ready;
  logic        spad_wr_commit;
  logic        spad_bounds_error;
  logic        wr_stall_enable;
  logic        rd_req_stall_enable;
  logic        rd_rsp_stall_enable;
  logic        wr_gate;
  logic        rd_req_gate;
  logic        rd_rsp_gate;
  logic        inject_output_bounds;

  int unsigned loader_write_count;
  int unsigned writer_read_count;
  int unsigned writer_stream_count;
  logic        monitor_loader_mapping;
  logic        monitor_writer_mapping;

  logic        il_wr_stalled_q;
  logic [3:0]  il_wr_lanes_stalled_q;
  logic [3:0][12:0] il_wr_addr_stalled_q;
  logic [3:0][23:0] il_wr_data_stalled_q;
  logic        ow_req_stalled_q;
  logic [3:0]  ow_req_lanes_stalled_q;
  logic [3:0][12:0] ow_req_addr_stalled_q;
  logic        ow_dma_stalled_q;
  logic [63:0] ow_dma_data_stalled_q;
  logic [7:0]  ow_dma_strb_stalled_q;
  logic        ow_dma_last_stalled_q;

  input_loader u_input_loader (
    .clk_i,
    .rst_ni,
    .flush_i                  (frontend_flush),
    .cfg_valid_i              (il_cfg_valid),
    .cfg_ready_o              (il_cfg_ready),
    .input_address_i          (il_input_address),
    .busy_o                   (il_busy),
    .dma_read_valid_i         (il_dma_valid),
    .dma_read_ready_o         (il_dma_ready),
    .dma_read_data_i          (il_dma_data),
    .dma_read_last_i          (il_dma_last),
    .spad_wr_valid_o          (il_spad_wr_valid),
    .spad_wr_ready_i          (il_spad_wr_ready),
    .spad_wr_buffer_o         (il_spad_wr_buffer),
    .spad_wr_lane_valid_o     (il_spad_wr_lanes),
    .spad_wr_addr_o           (il_spad_wr_addr),
    .spad_wr_data_o           (il_spad_wr_data),
    .spad_wr_commit_i         (il_spad_wr_commit),
    .spad_bounds_error_i      (il_spad_bounds_error),
    .done_valid_o             (il_done_valid),
    .done_ready_i             (il_done_ready),
    .done_error_o             (il_done_error),
    .error_valid_o            (il_error_valid),
    .error_ready_i            (il_error_ready),
    .error_event_o            (il_error_event)
  );

  output_writer u_output_writer (
    .clk_i,
    .rst_ni,
    .flush_i                  (frontend_flush),
    .cfg_valid_i              (ow_cfg_valid),
    .cfg_ready_o              (ow_cfg_ready),
    .output_address_i         (ow_output_address),
    .logit_buffer_i           (ow_logit_buffer),
    .busy_o                   (ow_busy),
    .spad_rd_req_valid_o      (ow_spad_req_valid),
    .spad_rd_req_ready_i      (ow_spad_req_ready),
    .spad_rd_buffer_o         (ow_spad_buffer),
    .spad_rd_lane_valid_o     (ow_spad_req_lanes),
    .spad_rd_addr_o           (ow_spad_req_addr),
    .spad_rd_rsp_valid_i      (ow_spad_rsp_valid),
    .spad_rd_rsp_ready_o      (ow_spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i (ow_spad_rsp_lanes),
    .spad_rd_rsp_data_i       (ow_spad_rsp_data),
    .spad_rd_rsp_bounds_error_i(ow_spad_rsp_bounds),
    .dma_write_valid_o        (ow_dma_valid),
    .dma_write_ready_i        (ow_dma_ready),
    .dma_write_data_o         (ow_dma_data),
    .dma_write_strb_o         (ow_dma_strb),
    .dma_write_last_o         (ow_dma_last),
    .done_valid_o             (ow_done_valid),
    .done_ready_i             (ow_done_ready),
    .done_error_o             (ow_done_error),
    .error_valid_o            (ow_error_valid),
    .error_ready_i            (ow_error_ready),
    .error_event_o            (ow_error_event)
  );

  activation_spad u_activation_spad (
    .clk_i,
    .rst_ni,
    .src_role_is_b_i          (1'b0),
    .rd_req_valid_i           (spad_rd_req_valid),
    .rd_req_ready_o           (spad_rd_req_ready),
    .rd_buffer_i              (ow_spad_buffer),
    .rd_lane_valid_i          (ow_spad_req_lanes),
    .rd_addr_i                (ow_spad_req_addr),
    .rd_rsp_valid_o           (spad_rd_rsp_valid),
    .rd_rsp_ready_i           (spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o      (spad_rd_rsp_lanes),
    .rd_rsp_data_o            (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o    (spad_rd_rsp_bounds),
    .wr_valid_i               (spad_wr_valid),
    .wr_ready_o               (spad_wr_ready),
    .wr_buffer_i              (il_spad_wr_buffer),
    .wr_lane_valid_i          (il_spad_wr_lanes),
    .wr_addr_i                (il_spad_wr_addr),
    .wr_data_i                (il_spad_wr_data),
    .wr_commit_o              (spad_wr_commit),
    .bounds_error_o           (spad_bounds_error)
  );

  always #5 clk_i = ~clk_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) cycle_q <= 32'b0;
    else cycle_q <= cycle_q + 1'b1;
  end

  assign wr_gate     = !wr_stall_enable || (cycle_q[1:0] != 2'b01);
  assign rd_req_gate = !rd_req_stall_enable || (cycle_q[2:0] != 3'b010);
  assign rd_rsp_gate = !rd_rsp_stall_enable || (cycle_q[2:0] != 3'b101);

  assign il_spad_wr_ready    = spad_wr_ready && wr_gate;
  assign spad_wr_valid       = il_spad_wr_valid && wr_gate;
  assign il_spad_wr_commit   = spad_wr_commit;
  assign il_spad_bounds_error = spad_bounds_error;

  assign ow_spad_req_ready = spad_rd_req_ready && rd_req_gate;
  assign spad_rd_req_valid  = ow_spad_req_valid && rd_req_gate;
  assign ow_spad_rsp_valid  = spad_rd_rsp_valid && rd_rsp_gate;
  assign spad_rd_rsp_ready  = ow_spad_rsp_ready && rd_rsp_gate;
  assign ow_spad_rsp_lanes  = spad_rd_rsp_lanes;
  assign ow_spad_rsp_data   = spad_rd_rsp_data;
  assign ow_spad_rsp_bounds = spad_rd_rsp_bounds || inject_output_bounds;

  task automatic fail(input string message);
    $error("dma_spad_frontends_tb failure: %s", message);
    $fatal(1);
  endtask

  function automatic logic [23:0] sample_value(input int unsigned index);
    logic [23:0] value;
    begin
      value = index[23:0];
      if (index[0]) value[23] = 1'b1;
      return value;
    end
  endfunction

  function automatic logic [31:0] sample_container(input int unsigned index);
    logic [23:0] value;
    begin
      value = sample_value(index);
      return {{8{value[23]}}, value};
    end
  endfunction

  // Mapping and stable-under-backpressure checks at the frontend boundaries.
  always @(posedge clk_i) begin
    int unsigned elem0;
    int unsigned bank0;
    int unsigned bank1;
    int unsigned row0;
    int unsigned row1;
    logic [3:0] expected_lanes;
    if (!rst_ni) begin
      loader_write_count <= 0;
      writer_read_count  <= 0;
      writer_stream_count <= 0;
      il_wr_stalled_q    <= 1'b0;
      ow_req_stalled_q   <= 1'b0;
      ow_dma_stalled_q   <= 1'b0;
    end else begin
      if (il_cfg_valid && il_cfg_ready) loader_write_count <= 0;
      if (ow_cfg_valid && ow_cfg_ready) begin
        writer_read_count   <= 0;
        writer_stream_count <= 0;
      end

      if (il_wr_stalled_q &&
          ((!il_spad_wr_valid) ||
           (il_spad_wr_lanes !== il_wr_lanes_stalled_q) ||
           (il_spad_wr_addr !== il_wr_addr_stalled_q) ||
           (il_spad_wr_data !== il_wr_data_stalled_q)))
        fail("input loader SPAD request changed while stalled");
      il_wr_stalled_q <= il_spad_wr_valid && !il_spad_wr_ready;
      if (il_spad_wr_valid && !il_spad_wr_ready) begin
        il_wr_lanes_stalled_q <= il_spad_wr_lanes;
        il_wr_addr_stalled_q  <= il_spad_wr_addr;
        il_wr_data_stalled_q  <= il_spad_wr_data;
      end

      if (ow_req_stalled_q &&
          ((!ow_spad_req_valid) ||
           (ow_spad_req_lanes !== ow_req_lanes_stalled_q) ||
           (ow_spad_req_addr !== ow_req_addr_stalled_q)))
        fail("output writer SPAD request changed while stalled");
      ow_req_stalled_q <= ow_spad_req_valid && !ow_spad_req_ready;
      if (ow_spad_req_valid && !ow_spad_req_ready) begin
        ow_req_lanes_stalled_q <= ow_spad_req_lanes;
        ow_req_addr_stalled_q  <= ow_spad_req_addr;
      end

      if (ow_dma_stalled_q &&
          ((!ow_dma_valid) || (ow_dma_data !== ow_dma_data_stalled_q) ||
           (ow_dma_strb !== ow_dma_strb_stalled_q) ||
           (ow_dma_last !== ow_dma_last_stalled_q)))
        fail("output DMA stream changed while stalled");
      ow_dma_stalled_q <= ow_dma_valid && !ow_dma_ready;
      if (ow_dma_valid && !ow_dma_ready) begin
        ow_dma_data_stalled_q <= ow_dma_data;
        ow_dma_strb_stalled_q <= ow_dma_strb;
        ow_dma_last_stalled_q <= ow_dma_last;
      end

      if (monitor_loader_mapping && il_spad_wr_valid && il_spad_wr_ready) begin
        // The production input is W101xH40xC1 in flat WHC order.  Both
        // elements of every 64-bit beat therefore collide on bank 0 and the
        // loader must retire them as two ordered SPAD transactions.
        elem0 = loader_write_count;
        bank0 = 0;
        row0 = elem0;
        expected_lanes = 4'b0001;
        if (il_spad_wr_buffer !== BUF_ACT_SRC)
          fail("input loader did not target logical ACT_SRC");
        if (il_spad_wr_lanes !== expected_lanes)
          fail("input loader bank mask mismatch");
        if (il_spad_wr_addr[bank0] !== row0)
          fail("input loader row mapping mismatch");
        if (il_spad_wr_data[bank0] !== sample_value(elem0))
          fail("input loader A24 unpack mismatch");
        loader_write_count <= loader_write_count + 1;
      end

      if (monitor_writer_mapping && ow_spad_req_valid && ow_spad_req_ready) begin
        elem0 = writer_read_count * 2;
        bank0 = elem0 % 4;
        bank1 = (elem0 + 1) % 4;
        row0 = elem0 / 4;
        row1 = (elem0 + 1) / 4;
        expected_lanes = (4'b0001 << bank0) | (4'b0001 << bank1);
        if (ow_spad_buffer !== BUF_ACT_SRC)
          fail("output writer logical buffer mismatch");
        if (ow_spad_req_lanes !== expected_lanes)
          fail("output writer lane mask mismatch");
        if ((ow_spad_req_addr[bank0] !== row0) ||
            (ow_spad_req_addr[bank1] !== row1))
          fail("output writer class row mismatch");
        writer_read_count <= writer_read_count + 1;
      end

      if (monitor_writer_mapping && ow_dma_valid && ow_dma_ready) begin
        writer_stream_count <= writer_stream_count + 1;
      end
      if (ow_done_valid && !ow_done_error &&
          (writer_stream_count < OUTPUT_BEATS))
        fail("output writer completed before sixth DMA beat commit");
    end
  end

  task automatic configure_loader(input logic [63:0] base_address);
    @(negedge clk_i);
    il_input_address = base_address;
    il_cfg_valid = 1'b1;
    while (!il_cfg_ready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    il_cfg_valid = 1'b0;
  endtask

  task automatic drive_input_beat(
    input int unsigned beat_index,
    input logic last,
    input int sign_fault_lane
  );
    logic [31:0] low_container;
    logic [31:0] high_container;
    begin
      low_container  = sample_container(beat_index * 2);
      high_container = sample_container(beat_index * 2 + 1);
      if (sign_fault_lane == 0) low_container[31:24] ^= 8'hff;
      if (sign_fault_lane == 1) high_container[31:24] ^= 8'hff;
      @(negedge clk_i);
      il_dma_data  = {high_container, low_container};
      il_dma_last  = last;
      il_dma_valid = 1'b1;
      while (!il_dma_ready) @(negedge clk_i);
      @(posedge clk_i);
      @(negedge clk_i);
      il_dma_valid = 1'b0;
    end
  endtask

  task automatic accept_loader_result(
    input logic expected_error,
    input npu_error_e expected_code,
    input logic [7:0] expected_detail,
    input logic [63:0] expected_address
  );
    npu_error_event_t held;
    begin
      while (!il_done_valid) @(negedge clk_i);
      if (il_done_error !== expected_error)
        fail("input loader done_error mismatch");
      if (expected_error) begin
        while (!il_error_valid) @(negedge clk_i);
        held = il_error_event;
        if ((held.code !== expected_code) ||
            (held.controller_state !== CTRL_INPUT_DMA) ||
            (held.detail !== expected_detail) ||
            (held.address !== expected_address))
          fail("input loader error event mismatch");
      end
      repeat (2) begin
        @(posedge clk_i);
        @(negedge clk_i);
        if (!il_done_valid || (il_done_error !== expected_error))
          fail("input loader completion not stable under backpressure");
        if (expected_error &&
            (!il_error_valid || (il_error_event !== held)))
          fail("input loader error event not stable under backpressure");
      end
      il_done_ready  = 1'b1;
      il_error_ready = expected_error;
      @(posedge clk_i);
      @(negedge clk_i);
      il_done_ready  = 1'b0;
      il_error_ready = 1'b0;
      while (!il_cfg_ready) @(negedge clk_i);
    end
  endtask

  task automatic configure_writer(
    input logic [63:0] base_address,
    input npu_buffer_e buffer
  );
    @(negedge clk_i);
    ow_output_address = base_address;
    ow_logit_buffer   = buffer;
    ow_cfg_valid      = 1'b1;
    while (!ow_cfg_ready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    ow_cfg_valid = 1'b0;
  endtask

  task automatic consume_output_stream;
    int unsigned beat;
    int unsigned cycles;
    logic [63:0] expected;
    begin
      beat = 0;
      cycles = 0;
      while (beat < OUTPUT_BEATS) begin
        @(negedge clk_i);
        ow_dma_ready = ((cycles % 4) != 1);
        @(posedge clk_i);
        if (ow_dma_valid && ow_dma_ready) begin
          expected = {sample_container(beat * 2 + 1),
                      sample_container(beat * 2)};
          if (ow_dma_data !== expected)
            fail("output writer packed/sign-extended data mismatch");
          if (ow_dma_strb !== 8'hff)
            fail("output writer WSTRB is not full width");
          if (ow_dma_last !== (beat == (OUTPUT_BEATS - 1)))
            fail("output writer last mismatch");
          beat++;
        end
        cycles++;
      end
      @(negedge clk_i);
      ow_dma_ready = 1'b0;
    end
  endtask

  task automatic accept_writer_result(
    input logic expected_error,
    input npu_error_e expected_code,
    input logic [7:0] expected_detail
  );
    npu_error_event_t held;
    begin
      while (!ow_done_valid) @(negedge clk_i);
      if (ow_done_error !== expected_error)
        fail("output writer done_error mismatch");
      if (expected_error) begin
        while (!ow_error_valid) @(negedge clk_i);
        held = ow_error_event;
        if ((held.code !== expected_code) ||
            (held.controller_state !== CTRL_OUTPUT_DMA) ||
            (held.detail !== expected_detail))
          fail("output writer error event mismatch");
      end
      repeat (2) begin
        @(posedge clk_i);
        @(negedge clk_i);
        if (!ow_done_valid || (ow_done_error !== expected_error))
          fail("output writer completion not stable");
        if (expected_error &&
            (!ow_error_valid || (ow_error_event !== held)))
          fail("output writer error event not stable");
      end
      ow_done_ready  = 1'b1;
      ow_error_ready = expected_error;
      @(posedge clk_i);
      @(negedge clk_i);
      ow_done_ready  = 1'b0;
      ow_error_ready = 1'b0;
      while (!ow_cfg_ready) @(negedge clk_i);
    end
  endtask

  initial begin
    clk_i                 = 1'b0;
    rst_ni                = 1'b0;
    frontend_flush        = 1'b0;
    il_cfg_valid          = 1'b0;
    il_input_address      = 64'b0;
    il_dma_valid          = 1'b0;
    il_dma_data           = 64'b0;
    il_dma_last           = 1'b0;
    il_done_ready         = 1'b0;
    il_error_ready        = 1'b0;
    ow_cfg_valid          = 1'b0;
    ow_output_address     = 64'b0;
    ow_logit_buffer       = BUF_ACT_SRC;
    ow_dma_ready          = 1'b0;
    ow_done_ready         = 1'b0;
    ow_error_ready        = 1'b0;
    wr_stall_enable       = 1'b0;
    rd_req_stall_enable   = 1'b0;
    rd_rsp_stall_enable   = 1'b0;
    inject_output_bounds  = 1'b0;
    monitor_loader_mapping = 1'b0;
    monitor_writer_mapping = 1'b0;

    repeat (5) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;

    // Preserve sentinels in banks 1..3 so the production C=1 load also proves
    // that no nonzero channel bank is touched.
    for (int unsigned bank = 1; bank < ACT_BANKS; bank++) begin
      for (int unsigned row = 0; row < INPUT_ELEMENTS; row++) begin
        u_activation_spad.act_a_mem[bank][row] =
            24'h5a0000 ^ (bank << 12) ^ row;
      end
    end

    // Load all 4040 W101xH40xC1 WHC elements.  Every 64-bit beat contains two
    // bank-0 elements, so it exercises the serialized collision path and the
    // final completion waits for both SPAD commits.
    wr_stall_enable = 1'b1;
    monitor_loader_mapping = 1'b1;
    configure_loader(64'h0000_0000_1000_0000);
    for (int unsigned beat = 0; beat < INPUT_BEATS; beat++) begin
      drive_input_beat(beat, beat == (INPUT_BEATS - 1), -1);
    end
    accept_loader_result(1'b0, NPU_ERR_NONE, 8'b0, 64'b0);
    if (loader_write_count != INPUT_ELEMENTS)
      fail("input loader did not commit exactly 4040 serialized writes");
    monitor_loader_mapping = 1'b0;

    for (int unsigned row = 0; row < INPUT_ELEMENTS; row++) begin
      if (u_activation_spad.act_a_mem[0][row] !== sample_value(row))
        fail("production input tensor was not stored in bank0 row order");
      for (int unsigned bank = 1; bank < ACT_BANKS; bank++) begin
        if (u_activation_spad.act_a_mem[bank][row] !==
            (24'h5a0000 ^ (bank << 12) ^ row))
          fail("production C=1 input modified a nonzero channel bank");
      end
    end

    // The output writer is independently class-striped.  Populate its twelve
    // logical logits explicitly rather than relying on the C=1 input layout.
    for (int unsigned element = 0; element < OUTPUT_ELEMENTS; element++) begin
      u_activation_spad.act_a_mem[element % ACT_BANKS]
                                     [element / ACT_BANKS] =
          sample_value(element);
    end

    // Read class 0..11 back from logical ACT_SRC and pack six DMA beats.
    rd_req_stall_enable = 1'b1;
    rd_rsp_stall_enable = 1'b1;
    monitor_writer_mapping = 1'b1;
    configure_writer(64'h0000_0000_2000_0000, BUF_ACT_SRC);
    consume_output_stream();
    accept_writer_result(1'b0, NPU_ERR_NONE, 8'b0);
    if ((writer_read_count != OUTPUT_BEATS) ||
        (writer_stream_count != OUTPUT_BEATS))
      fail("output writer transaction count mismatch");
    monitor_writer_mapping = 1'b0;

    // Malformed sign extension is rejected before any SPAD write.
    wr_stall_enable = 1'b0;
    monitor_loader_mapping = 1'b1;
    configure_loader(64'h0000_0000_3000_0000);
    drive_input_beat(0, 1'b0, 0);
    accept_loader_result(1'b1, NPU_ERR_BAD_JOB_CFG, 8'h01,
                         64'h0000_0000_3000_0000);
    if (loader_write_count != 0)
      fail("malformed input beat modified SPAD");
    monitor_loader_mapping = 1'b0;

    // Early stream last is an AXI protocol/count error.
    configure_loader(64'h0000_0000_4000_0000);
    drive_input_beat(0, 1'b1, -1);
    accept_loader_result(1'b1, NPU_ERR_AXI_PROTOCOL, 8'h03,
                         64'h0000_0000_4000_0000);

    // Missing last on the 2020th beat is checked after 2019 valid commits.
    monitor_loader_mapping = 1'b1;
    configure_loader(64'h0000_0000_5000_0000);
    for (int unsigned beat = 0; beat < INPUT_BEATS; beat++) begin
      drive_input_beat(beat, 1'b0, -1);
    end
    accept_loader_result(1'b1, NPU_ERR_AXI_PROTOCOL, 8'h03,
                         64'h0000_0000_5000_3f18);
    if (loader_write_count != (INPUT_ELEMENTS - 2))
      fail("missing-last case committed the offending final beat");
    monitor_loader_mapping = 1'b0;

    // Only logical ACT_SRC/ACT_DST are legal output buffers.
    configure_writer(64'h0000_0000_6000_0000, BUF_F1_P0);
    accept_writer_result(1'b1, NPU_ERR_BAD_JOB_CFG, 8'h11);

    // A SPAD read bounds response is surfaced with OUTPUT_DMA context.
    inject_output_bounds = 1'b1;
    configure_writer(64'h0000_0000_7000_0000, BUF_ACT_SRC);
    accept_writer_result(1'b1, NPU_ERR_SPAD_BOUNDS, 8'h12);
    inject_output_bounds = 1'b0;

    $display("dma_spad_frontends_tb PASS");
    $finish;
  end

endmodule
