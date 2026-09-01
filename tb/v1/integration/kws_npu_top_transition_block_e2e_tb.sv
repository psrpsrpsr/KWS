`timescale 1ns/1ps

// Six-descriptor Transition BCResBlock T-05 NFU-only integration test.
module kws_npu_top_transition_block_e2e_tb;

  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY = 2'b00;
  localparam logic [63:0] INPUT_BASE   = 64'h0000_0000_0000_1000;
  localparam logic [63:0] OUTPUT_BASE  = 64'h0000_0000_0001_0000;
  localparam logic [15:0] TEST_JOB_ID  = 16'h7a05;
  localparam logic [31:0] TEST_MODEL_ID = 32'h5452_0001;
  localparam logic [31:0] TEST_PROGRAM_ID = 32'h5452_1001;
  localparam logic [7:0]  TEST_PROFILE = 8'h01;
  localparam integer INPUT_BEATS       = kws_npu_pkg::INPUT_BYTES / 8;
  localparam integer OUTPUT_BEATS      = kws_npu_pkg::OUTPUT_BYTES / 8;
  localparam integer MAX_JOB_CYCLES    = 1_000_000;

  // T-05 preserves Transition block0's real H/C configuration and six-op
  // topology.  W is deliberately reduced from production 101 to 12 so the
  // complete Cin16 tensor fits the ABI's fixed 4040-element input transfer.
  localparam integer TEST_W               = 12;
  localparam integer TEST_H               = 20;
  localparam integer TEST_CIN             = 16;
  localparam integer TEST_COUT            = 8;
  localparam integer INPUT_CGROUPS         = TEST_CIN / 4;
  localparam integer OUTPUT_CGROUPS        = TEST_COUT / 4;
  localparam integer INPUT_ROWS            = TEST_W * TEST_H * INPUT_CGROUPS;
  localparam integer OUTPUT_ROWS           = TEST_W * TEST_H * OUTPUT_CGROUPS;
  localparam integer VALID_INPUT_ELEMENTS  = TEST_W * TEST_H * TEST_CIN;
  localparam integer TAIL_POISON_ELEMENTS  =
      kws_npu_pkg::INPUT_ELEMENTS - VALID_INPUT_ELEMENTS;

  logic clk;
  logic rst_n;

  logic [11:0] s_axil_awaddr;
  logic [2:0]  s_axil_awprot;
  logic        s_axil_awvalid;
  logic        s_axil_awready;
  logic [31:0] s_axil_wdata;
  logic [3:0]  s_axil_wstrb;
  logic        s_axil_wvalid;
  logic        s_axil_wready;
  logic [1:0]  s_axil_bresp;
  logic        s_axil_bvalid;
  logic        s_axil_bready;
  logic [11:0] s_axil_araddr;
  logic [2:0]  s_axil_arprot;
  logic        s_axil_arvalid;
  logic        s_axil_arready;
  logic [31:0] s_axil_rdata;
  logic [1:0]  s_axil_rresp;
  logic        s_axil_rvalid;
  logic        s_axil_rready;

  logic        irq;

  logic        m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0]  m_axi_arlen;
  logic [2:0]  m_axi_arsize;
  logic [1:0]  m_axi_arburst;
  logic        m_axi_arlock;
  logic [3:0]  m_axi_arcache;
  logic [2:0]  m_axi_arprot;
  logic [3:0]  m_axi_arqos;
  logic        m_axi_arvalid;
  logic        m_axi_arready;
  logic        m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0]  m_axi_rresp;
  logic        m_axi_rlast;
  logic        m_axi_rvalid;
  logic        m_axi_rready;

  logic        m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0]  m_axi_awlen;
  logic [2:0]  m_axi_awsize;
  logic [1:0]  m_axi_awburst;
  logic        m_axi_awlock;
  logic [3:0]  m_axi_awcache;
  logic [2:0]  m_axi_awprot;
  logic [3:0]  m_axi_awqos;
  logic        m_axi_awvalid;
  logic        m_axi_awready;
  logic [63:0] m_axi_wdata;
  logic [7:0]  m_axi_wstrb;
  logic        m_axi_wlast;
  logic        m_axi_wvalid;
  logic        m_axi_wready;
  logic        m_axi_bid;
  logic [1:0]  m_axi_bresp;
  logic        m_axi_bvalid;
  logic        m_axi_bready;

  logic [31:0] output_words [0:kws_npu_pkg::OUTPUT_ELEMENTS-1];
  npu_desc_raw_t descriptor_program [0:5];

  integer failures;
  integer ar_burst_count;
  integer r_beat_count;
  integer aw_burst_count;
  integer w_beat_count;
  integer b_response_count;
  integer completion_count;
  integer irq_rise_count;
  integer role_swap_count;
  integer barrier_entry_count;
  logic [5:0] barrier_desc_seen;
  integer dispatch_count;
  integer nfu_launch_count;
  integer cim_launch_count;
  integer postop_cfg_count;
  integer commit_cfg_count;
  integer engine_rsp_count;
  integer commit_rsp_count;
  integer sequencer_error_count;
  integer runtime_error_count;
  integer tail_poison_elements_accepted;
  integer d0_input_lane_read_count;
  integer d0_max_input_row;
  logic [255:0] lut_addr_seen;
  logic   irq_q;
  logic   barrier_ok_q;
  npu_ctrl_state_e sequencer_state_q;

  // AXI read-slave state.  RVALID is intentionally generated with gaps and
  // held with stable payload until the NPU accepts it.
  logic        read_burst_active_q;
  logic [63:0] read_burst_addr_q;
  logic [7:0]  read_burst_len_q;
  logic [7:0]  read_beat_index_q;
  logic [2:0]  read_gap_q;

  // AXI write-slave state.  WREADY remains independent of AWREADY after the
  // address handshake; BVALID is delayed and then held until BREADY.
  logic        write_burst_active_q;
  logic [63:0] write_burst_addr_q;
  logic [7:0]  write_burst_len_q;
  logic [7:0]  write_beat_index_q;
  logic        write_response_pending_q;
  logic [2:0]  write_response_gap_q;

  integer output_index;
  integer check_w;
  integer check_h;
  integer check_c;
  integer check_row;
  integer check_bank;
  integer program_desc;
  integer lut_index;
  integer lut_unique_count;
  integer observed_checksum;
  integer observed_nonzero;
  integer observed_min;
  integer observed_max;
  logic signed [23:0] actual_spad_value;
  integer timeout;
  logic [31:0] csr_data;
  logic [1:0]  csr_resp;

  kws_npu_top #(
    .INPUT_WIDTH_P        (101),
    .INPUT_HEIGHT_P       (1),
    .INPUT_CHANNELS_P     (40),
    .MODEL_IMAGE_VALID_P (1'b1),
    .MODEL_ID_P          (TEST_MODEL_ID),
    .MODEL_PROFILE_P     (TEST_PROFILE),
    .DESC_COUNT_P        (0),
    .DESC_INIT_FILE_P    (""),
    .WEIGHT_INIT_FILE0_P ("model_image/weight_bank0.mem"),
    .WEIGHT_INIT_FILE1_P ("model_image/weight_bank1.mem"),
    .WEIGHT_INIT_FILE2_P ("model_image/weight_bank2.mem"),
    .WEIGHT_INIT_FILE3_P ("model_image/weight_bank3.mem"),
    .PARAM_INIT_FILE0_P  ("model_image/param_bank0.mem"),
    .PARAM_INIT_FILE1_P  ("model_image/param_bank1.mem"),
    .PARAM_INIT_FILE2_P  ("model_image/param_bank2.mem"),
    .PARAM_INIT_FILE3_P  ("model_image/param_bank3.mem"),
    .LUT_INIT_FILE_P     ("model_image/lut.mem")
  ) u_dut (
    .clk_i             (clk),
    .rst_ni            (rst_n),
    .s_axil_awaddr     (s_axil_awaddr),
    .s_axil_awprot     (s_axil_awprot),
    .s_axil_awvalid    (s_axil_awvalid),
    .s_axil_awready    (s_axil_awready),
    .s_axil_wdata      (s_axil_wdata),
    .s_axil_wstrb      (s_axil_wstrb),
    .s_axil_wvalid     (s_axil_wvalid),
    .s_axil_wready     (s_axil_wready),
    .s_axil_bresp      (s_axil_bresp),
    .s_axil_bvalid     (s_axil_bvalid),
    .s_axil_bready     (s_axil_bready),
    .s_axil_araddr     (s_axil_araddr),
    .s_axil_arprot     (s_axil_arprot),
    .s_axil_arvalid    (s_axil_arvalid),
    .s_axil_arready    (s_axil_arready),
    .s_axil_rdata      (s_axil_rdata),
    .s_axil_rresp      (s_axil_rresp),
    .s_axil_rvalid     (s_axil_rvalid),
    .s_axil_rready     (s_axil_rready),
    .irq_o             (irq),
    .m_axi_arid        (m_axi_arid),
    .m_axi_araddr      (m_axi_araddr),
    .m_axi_arlen       (m_axi_arlen),
    .m_axi_arsize      (m_axi_arsize),
    .m_axi_arburst     (m_axi_arburst),
    .m_axi_arlock      (m_axi_arlock),
    .m_axi_arcache     (m_axi_arcache),
    .m_axi_arprot      (m_axi_arprot),
    .m_axi_arqos       (m_axi_arqos),
    .m_axi_arvalid     (m_axi_arvalid),
    .m_axi_arready     (m_axi_arready),
    .m_axi_rid         (m_axi_rid),
    .m_axi_rdata       (m_axi_rdata),
    .m_axi_rresp       (m_axi_rresp),
    .m_axi_rlast       (m_axi_rlast),
    .m_axi_rvalid      (m_axi_rvalid),
    .m_axi_rready      (m_axi_rready),
    .m_axi_awid        (m_axi_awid),
    .m_axi_awaddr      (m_axi_awaddr),
    .m_axi_awlen       (m_axi_awlen),
    .m_axi_awsize      (m_axi_awsize),
    .m_axi_awburst     (m_axi_awburst),
    .m_axi_awlock      (m_axi_awlock),
    .m_axi_awcache     (m_axi_awcache),
    .m_axi_awprot      (m_axi_awprot),
    .m_axi_awqos       (m_axi_awqos),
    .m_axi_awvalid     (m_axi_awvalid),
    .m_axi_awready     (m_axi_awready),
    .m_axi_wdata       (m_axi_wdata),
    .m_axi_wstrb       (m_axi_wstrb),
    .m_axi_wlast       (m_axi_wlast),
    .m_axi_wvalid      (m_axi_wvalid),
    .m_axi_wready      (m_axi_wready),
    .m_axi_bid         (m_axi_bid),
    .m_axi_bresp       (m_axi_bresp),
    .m_axi_bvalid      (m_axi_bvalid),
    .m_axi_bready      (m_axi_bready)
  );

  always #5 clk = ~clk;

  assign m_axi_rid   = 1'b0;
  assign m_axi_rresp = AXI_RESP_OKAY;
  assign m_axi_bid   = 1'b0;
  assign m_axi_bresp = AXI_RESP_OKAY;

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  function automatic integer signed tensor_value(
    input integer w,
    input integer h,
    input integer c
  );
    return ((w*17321 + h*7919 + c*12347 + 34567) % 400001) -
           200000;
  endfunction

  function automatic integer signed sat24(input integer signed value);
    begin
      if (value > 8_388_607) begin
        sat24 = 8_388_607;
      end else if (value < -8_388_608) begin
        sat24 = -8_388_608;
      end else begin
        sat24 = value;
      end
    end
  endfunction

  function automatic integer signed golden_pw0(
    input integer w,
    input integer h,
    input integer c
  );
    integer signed affine;
    begin
      affine = tensor_value(w, h, c) +
               tensor_value(w, h, c + TEST_COUT) + 65536;
      if (affine < 0) begin
        affine = 0;
      end
      golden_pw0 = sat24(affine);
    end
  endfunction

  function automatic integer signed golden_dw_h(
    input integer w,
    input integer h,
    input integer c
  );
    integer signed acc;
    begin
      acc = 2 * golden_pw0(w, h, c);
      if (h > 0) begin
        acc = acc + golden_pw0(w, h - 1, c);
      end
      if (h + 1 < TEST_H) begin
        acc = acc - golden_pw0(w, h + 1, c);
      end
      golden_dw_h = sat24(acc - 32768);
    end
  endfunction

  function automatic integer signed golden_pool(
    input integer w,
    input integer c
  );
    integer h;
    integer signed acc;
    begin
      acc = 0;
      for (h = 0; h < TEST_H; h = h + 1) begin
        acc = acc + golden_dw_h(w, h, c);
      end
      golden_pool = sat24(acc >>> 4);
    end
  endfunction

  function automatic integer signed golden_dw_w_silu(
    input integer w,
    input integer c
  );
    integer address;
    integer lut_value;
    integer signed affine;
    begin
      affine = -golden_pool(w, c);
      if (w > 0) begin
        affine = affine + golden_pool(w - 1, c);
      end
      if (w + 1 < TEST_W) begin
        affine = affine + golden_pool(w + 1, c);
      end
      affine = affine + 65536;
      address = (affine >>> 16) + 128;
      if (address < 0) begin
        address = 0;
      end else if (address > 255) begin
        address = 255;
      end
      lut_value = 32 + ((address * 3) / 4);
      golden_dw_w_silu = sat24((affine * lut_value) >>> 8);
    end
  endfunction

  function automatic integer signed golden_tensor(
    input integer w,
    input integer h,
    input integer c
  );
    integer signed residual;
    begin
      // Descriptor 4 is an identity PW.  Descriptor 5 has no shortcut and
      // adds the broadcast F1 tensor to descriptor 1's ACT_DST result.
      residual = golden_dw_h(w, h, c) + golden_dw_w_silu(w, c);
      if (residual < 0) begin
        residual = 0;
      end
      golden_tensor = sat24(residual);
    end
  endfunction

  function automatic integer signed golden_output(input integer output_id);
    integer spatial;
    integer w;
    integer h;
    integer c;
    begin
      spatial = output_id / TEST_COUT;
      c = output_id % TEST_COUT;
      w = spatial / TEST_H;
      h = spatial % TEST_H;
      golden_output = golden_tensor(w, h, c);
    end
  endfunction

  // input_loader always transfers a 40x1x101 external tensor into ten
  // bank-local rows per external position.  Rows 0..959 hold the complete
  // W12xH20xCin16 fixture.  The remaining 200 transferred elements carry
  // conspicuous nonzero poison and must never be consumed by descriptor 0.
  function automatic logic signed [23:0] input_a24(input integer index);
    integer loader_position;
    integer loader_channel;
    integer physical_row;
    integer bank;
    integer target_position;
    integer target_group;
    integer target_w;
    integer target_h;
    integer target_c;
    integer signed value;
    begin
      loader_position = index / 40;
      loader_channel  = index % 40;
      physical_row    = loader_position*10 + (loader_channel / 4);
      bank            = loader_channel % 4;
      if (physical_row < INPUT_ROWS) begin
        target_position = physical_row / INPUT_CGROUPS;
        target_group    = physical_row % INPUT_CGROUPS;
        target_w        = target_position / TEST_H;
        target_h        = target_position % TEST_H;
        target_c        = target_group*4 + bank;
        value           = tensor_value(target_w, target_h, target_c);
      end else if ((index % 2) == 0) begin
        value = 3_000_001;
      end else begin
        value = -2_000_003;
      end
      input_a24 = value[23:0];
    end
  endfunction

  function automatic logic [31:0] input_word(input integer index);
    logic signed [23:0] value;
    begin
      value = input_a24(index);
      input_word = {{8{value[23]}}, value};
    end
  endfunction

  function automatic logic [63:0] input_memory_beat(
    input logic [63:0] byte_address
  );
    integer element_index;
    begin
      element_index = (byte_address - INPUT_BASE) >> 2;
      input_memory_beat = {input_word(element_index + 1),
                           input_word(element_index)};
    end
  endfunction

  task automatic axil_write(
    input logic [11:0] address,
    input logic [31:0] data,
    input logic [1:0] expected_response
  );
    logic aw_done;
    logic w_done;
    logic aw_now;
    logic w_now;
    integer local_timeout;
    begin
      @(negedge clk);
      s_axil_awaddr  = address;
      s_axil_awprot  = 3'b000;
      s_axil_awvalid = 1'b1;
      s_axil_wdata   = data;
      s_axil_wstrb   = 4'hf;
      s_axil_wvalid  = 1'b1;
      aw_done = 1'b0;
      w_done  = 1'b0;
      local_timeout = 0;
      while (!(aw_done && w_done) && (local_timeout < 40)) begin
        @(posedge clk);
        aw_now = s_axil_awvalid && s_axil_awready;
        w_now  = s_axil_wvalid && s_axil_wready;
        aw_done = aw_done || aw_now;
        w_done  = w_done || w_now;
        @(negedge clk);
        if (aw_now) s_axil_awvalid = 1'b0;
        if (w_now)  s_axil_wvalid  = 1'b0;
        local_timeout = local_timeout + 1;
      end
      check(aw_done && w_done, "AXI-Lite write request timed out");

      local_timeout = 0;
      while (!s_axil_bvalid && (local_timeout < 40)) begin
        @(negedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_bvalid, "AXI-Lite write response timed out");
      check(s_axil_bresp == expected_response,
            "AXI-Lite write returned unexpected BRESP");

      // Exercise response backpressure without changing its payload.
      repeat (2) begin
        @(posedge clk);
        #1;
        check(s_axil_bvalid && (s_axil_bresp == expected_response),
              "AXI-Lite BRESP changed while BREADY was low");
      end
      @(negedge clk);
      s_axil_bready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_bready = 1'b0;
    end
  endtask

  task automatic axil_read(
    input  logic [11:0] address,
    output logic [31:0] data,
    output logic [1:0] response
  );
    integer local_timeout;
    begin
      @(negedge clk);
      s_axil_araddr  = address;
      s_axil_arprot  = 3'b000;
      s_axil_arvalid = 1'b1;
      local_timeout = 0;
      while (!(s_axil_arvalid && s_axil_arready) &&
             (local_timeout < 40)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_arvalid && s_axil_arready,
            "AXI-Lite read address timed out");
      @(negedge clk);
      s_axil_arvalid = 1'b0;

      local_timeout = 0;
      while (!s_axil_rvalid && (local_timeout < 40)) begin
        @(negedge clk);
        local_timeout = local_timeout + 1;
      end
      check(s_axil_rvalid, "AXI-Lite read response timed out");
      data     = s_axil_rdata;
      response = s_axil_rresp;
      repeat (2) begin
        @(posedge clk);
        #1;
        check(s_axil_rvalid && (s_axil_rdata == data) &&
              (s_axil_rresp == response),
              "AXI-Lite read response changed while RREADY was low");
      end
      @(negedge clk);
      s_axil_rready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_rready = 1'b0;
    end
  endtask

  // Random-backpressure AXI read slave.
  always @(posedge clk or negedge rst_n) begin
    integer accepted_element_index;
    if (!rst_n) begin
      m_axi_arready       <= 1'b0;
      m_axi_rvalid        <= 1'b0;
      m_axi_rdata         <= 64'b0;
      m_axi_rlast         <= 1'b0;
      read_burst_active_q <= 1'b0;
      read_burst_addr_q   <= 64'b0;
      read_burst_len_q    <= 8'b0;
      read_beat_index_q   <= 8'b0;
      read_gap_q          <= 3'b0;
      ar_burst_count      <= 0;
      r_beat_count        <= 0;
      tail_poison_elements_accepted <= 0;
    end else begin
      if (!read_burst_active_q && !m_axi_rvalid) begin
        m_axi_arready <= $urandom_range(0, 1);
      end else begin
        m_axi_arready <= 1'b0;
      end

      if (m_axi_arvalid && m_axi_arready) begin
        check(m_axi_arid == 1'b0, "ARID was not zero");
        check((m_axi_arsize == 3'd3) && (m_axi_arburst == 2'b01),
              "input DMA did not issue 64-bit INCR bursts");
        check(m_axi_arlen <= 8'd15, "input DMA exceeded 16-beat burst cap");
        check((m_axi_araddr >= INPUT_BASE) &&
              ((m_axi_araddr + ((m_axi_arlen + 1) << 3)) <=
               (INPUT_BASE + kws_npu_pkg::INPUT_BYTES)),
              "input DMA AR range escaped the fixed input buffer");
        check(({1'b0, m_axi_araddr[11:0]} +
               ((m_axi_arlen + 1) << 3)) <= 13'd4096,
              "input DMA burst crossed a 4-KiB boundary");
        read_burst_active_q <= 1'b1;
        read_burst_addr_q   <= m_axi_araddr;
        read_burst_len_q    <= m_axi_arlen;
        read_beat_index_q   <= 8'b0;
        read_gap_q          <= $urandom_range(0, 3);
        m_axi_arready       <= 1'b0;
        ar_burst_count      <= ar_burst_count + 1;
      end

      if (m_axi_rvalid && m_axi_rready) begin
        accepted_element_index =
            ((read_burst_addr_q - INPUT_BASE) >> 2) +
            (read_beat_index_q * 2);
        tail_poison_elements_accepted <=
            tail_poison_elements_accepted +
            ((accepted_element_index >= VALID_INPUT_ELEMENTS) ? 1 : 0) +
            (((accepted_element_index + 1) >= VALID_INPUT_ELEMENTS) ? 1 : 0);
        m_axi_rvalid <= 1'b0;
        r_beat_count <= r_beat_count + 1;
        if (read_beat_index_q == read_burst_len_q) begin
          read_burst_active_q <= 1'b0;
        end else begin
          read_beat_index_q <= read_beat_index_q + 1'b1;
          read_gap_q        <= $urandom_range(0, 3);
        end
      end

      if (read_burst_active_q && !m_axi_rvalid) begin
        if (read_gap_q != 0) begin
          read_gap_q <= read_gap_q - 1'b1;
        end else if ($urandom_range(0, 3) != 0) begin
          m_axi_rvalid <= 1'b1;
          m_axi_rdata  <= input_memory_beat(
              read_burst_addr_q + ({56'b0, read_beat_index_q} << 3));
          m_axi_rlast  <= (read_beat_index_q == read_burst_len_q);
        end
      end
    end
  end

  // Random-backpressure AXI write slave and output-memory scoreboard capture.
  always @(posedge clk or negedge rst_n) begin
    integer beat_number;
    if (!rst_n) begin
      m_axi_awready            <= 1'b0;
      m_axi_wready             <= 1'b0;
      m_axi_bvalid             <= 1'b0;
      write_burst_active_q     <= 1'b0;
      write_burst_addr_q       <= 64'b0;
      write_burst_len_q        <= 8'b0;
      write_beat_index_q       <= 8'b0;
      write_response_pending_q <= 1'b0;
      write_response_gap_q     <= 3'b0;
      aw_burst_count           <= 0;
      w_beat_count             <= 0;
      b_response_count         <= 0;
      for (beat_number = 0;
           beat_number < kws_npu_pkg::OUTPUT_ELEMENTS;
           beat_number = beat_number + 1) begin
        output_words[beat_number] <= 32'hdead_beef;
      end
    end else begin
      if (!write_burst_active_q && !write_response_pending_q &&
          !m_axi_bvalid) begin
        m_axi_awready <= $urandom_range(0, 1);
      end else begin
        m_axi_awready <= 1'b0;
      end
      if (write_burst_active_q) begin
        m_axi_wready <= ($urandom_range(0, 3) != 0);
      end else begin
        m_axi_wready <= 1'b0;
      end

      if (m_axi_awvalid && m_axi_awready) begin
        check(m_axi_awid == 1'b0, "AWID was not zero");
        check((m_axi_awaddr == OUTPUT_BASE) &&
              (m_axi_awlen == OUTPUT_BEATS - 1),
              "output DMA AW payload did not describe exactly 48 bytes");
        check((m_axi_awsize == 3'd3) && (m_axi_awburst == 2'b01),
              "output DMA did not issue a 64-bit INCR burst");
        write_burst_active_q <= 1'b1;
        write_burst_addr_q   <= m_axi_awaddr;
        write_burst_len_q    <= m_axi_awlen;
        write_beat_index_q   <= 8'b0;
        m_axi_awready        <= 1'b0;
        aw_burst_count       <= aw_burst_count + 1;
      end

      if (m_axi_wvalid && m_axi_wready) begin
        check(write_burst_active_q,
              "write data was accepted without an AW transaction");
        check(m_axi_wstrb == 8'hff, "output DMA emitted partial WSTRB");
        check(m_axi_wlast == (write_beat_index_q == write_burst_len_q),
              "output DMA WLAST position was incorrect");
        beat_number = ((write_burst_addr_q - OUTPUT_BASE) >> 3) +
                      write_beat_index_q;
        check((beat_number >= 0) && (beat_number < OUTPUT_BEATS),
              "output DMA write escaped the 48-byte output buffer");
        if ((beat_number >= 0) && (beat_number < OUTPUT_BEATS)) begin
          output_words[beat_number*2]     <= m_axi_wdata[31:0];
          output_words[beat_number*2 + 1] <= m_axi_wdata[63:32];
        end
        w_beat_count <= w_beat_count + 1;
        if (write_beat_index_q == write_burst_len_q) begin
          write_burst_active_q     <= 1'b0;
          write_response_pending_q <= 1'b1;
          write_response_gap_q     <= $urandom_range(0, 5);
          m_axi_wready             <= 1'b0;
        end else begin
          write_beat_index_q <= write_beat_index_q + 1'b1;
        end
      end

      if (write_response_pending_q && !m_axi_bvalid) begin
        if (write_response_gap_q != 0) begin
          write_response_gap_q <= write_response_gap_q - 1'b1;
        end else begin
          m_axi_bvalid             <= 1'b1;
          write_response_pending_q <= 1'b0;
        end
      end
      if (m_axi_bvalid && m_axi_bready) begin
        m_axi_bvalid     <= 1'b0;
        b_response_count <= b_response_count + 1;
      end
    end
  end

  // Architectural event monitor.  Error payloads are printed immediately so
  // a timeout preserves the first useful diagnostic rather than only a state.
  always @(posedge clk or negedge rst_n) begin
    integer lane;
    integer lanes_this_request;
    integer max_row_this_request;
    if (!rst_n) begin
      completion_count      <= 0;
      irq_rise_count        <= 0;
      role_swap_count       <= 0;
      barrier_entry_count   <= 0;
      barrier_desc_seen     <= '0;
      dispatch_count        <= 0;
      nfu_launch_count      <= 0;
      cim_launch_count      <= 0;
      postop_cfg_count      <= 0;
      commit_cfg_count      <= 0;
      engine_rsp_count      <= 0;
      commit_rsp_count      <= 0;
      sequencer_error_count <= 0;
      runtime_error_count   <= 0;
      d0_input_lane_read_count <= 0;
      d0_max_input_row      <= -1;
      lut_addr_seen         <= '0;
      irq_q                 <= 1'b0;
      barrier_ok_q          <= 1'b0;
      sequencer_state_q     <= CTRL_IDLE;
    end else begin
      irq_q             <= irq;
      barrier_ok_q      <= u_dut.barrier_ok;
      sequencer_state_q <= u_dut.sequencer_state;
      if (u_dut.completion_valid) begin
        completion_count <= completion_count + 1;
        check(b_response_count == 1,
              "completion was raised before the output AXI B handshake");
        if (u_dut.completion_error) begin
          $error("job completed with completion_error=1");
          failures = failures + 1;
        end
      end
      if (irq && !irq_q) begin
        irq_rise_count <= irq_rise_count + 1;
      end
      if (u_dut.role_swap_pulse) begin
        role_swap_count <= role_swap_count + 1;
        case (role_swap_count)
          0: check((u_dut.dispatch_cmd.desc_index == 0) &&
                   (sequencer_state_q == CTRL_BARRIER) && barrier_ok_q,
                   "first role swap was not descriptor 0 barrier_ok");
          1: check((u_dut.dispatch_cmd.desc_index == 5) &&
                   (sequencer_state_q == CTRL_BARRIER) && barrier_ok_q,
                   "second role swap was not descriptor 5 barrier_ok");
          default: check(1'b0, "unexpected extra role swap");
        endcase
      end
      if ((u_dut.sequencer_state == CTRL_BARRIER) &&
          (sequencer_state_q != CTRL_BARRIER)) begin
        case (barrier_entry_count)
          0: check(u_dut.current_desc_index == 0,
                   "first barrier was not descriptor 0");
          1: check(u_dut.current_desc_index == 1,
                   "second barrier was not descriptor 1");
          2: check(u_dut.current_desc_index == 4,
                   "third barrier was not descriptor 4");
          3: check(u_dut.current_desc_index == 5,
                   "fourth barrier was not descriptor 5");
          default: check(1'b0, "unexpected extra barrier entry");
        endcase
        barrier_entry_count <= barrier_entry_count + 1;
        if (u_dut.current_desc_index < 6) begin
          barrier_desc_seen[u_dut.current_desc_index] <= 1'b1;
        end
      end
      if (u_dut.dispatch_valid && u_dut.dispatch_ready) begin
        check(u_dut.dispatch_cmd.desc_index == dispatch_count,
              "descriptor dispatch index was not sequential");
        check(u_dut.dispatch_cmd.desc.engine == ENG_NFU,
              "T-05 descriptor was not routed to the NFU");
        case (dispatch_count)
          0: check((u_dut.dispatch_cmd.desc.opcode == OP_PWCONV) &&
                   u_dut.dispatch_cmd.desc.phase_barrier &&
                   u_dut.dispatch_cmd.desc.swap_on_done &&
                   u_dut.dispatch_cmd.desc.fuse_bn &&
                   u_dut.dispatch_cmd.desc.fuse_relu &&
                   (u_dut.dispatch_cmd.desc.cin == TEST_CIN) &&
                   (u_dut.dispatch_cmd.desc.cout == TEST_COUT),
                   "descriptor 0 was not PW+BN+ReLU/barrier/swap");
          1: check((u_dut.dispatch_cmd.desc.opcode == OP_DWCONV) &&
                   u_dut.dispatch_cmd.desc.phase_barrier &&
                   u_dut.dispatch_cmd.desc.fuse_ssn &&
                   (u_dut.dispatch_cmd.desc.kernel_h == 3) &&
                   (u_dut.dispatch_cmd.desc.kernel_w == 1),
                   "descriptor 1 was not DW3x1+SSN/barrier");
          2: check((u_dut.dispatch_cmd.desc.opcode == OP_AVGPOOL_H) &&
                   !u_dut.dispatch_cmd.desc.phase_barrier,
                   "descriptor 2 was not non-barrier AVGPOOL_H");
          3: check((u_dut.dispatch_cmd.desc.opcode == OP_DWCONV) &&
                   u_dut.dispatch_cmd.desc.fuse_bn &&
                   u_dut.dispatch_cmd.desc.fuse_silu &&
                   (u_dut.dispatch_cmd.desc.kernel_h == 1) &&
                   (u_dut.dispatch_cmd.desc.kernel_w == 3),
                   "descriptor 3 was not DW1x3+BN+SiLU");
          4: check((u_dut.dispatch_cmd.desc.opcode == OP_PWCONV) &&
                   u_dut.dispatch_cmd.desc.phase_barrier,
                   "descriptor 4 was not PW/barrier");
          5: check((u_dut.dispatch_cmd.desc.opcode == OP_RESADD) &&
                   u_dut.dispatch_cmd.desc.last &&
                   u_dut.dispatch_cmd.desc.phase_barrier &&
                   u_dut.dispatch_cmd.desc.swap_on_done &&
                   !u_dut.dispatch_cmd.desc.has_shortcut &&
                   u_dut.dispatch_cmd.desc.fuse_relu,
                   "descriptor 5 was not no-shortcut RESADD+ReLU/barrier/swap");
          default: check(1'b0, "unexpected extra descriptor dispatch");
        endcase
        dispatch_count <= dispatch_count + 1;
      end
      if (u_dut.nfu_cmd_valid && u_dut.nfu_cmd_ready) begin
        nfu_launch_count <= nfu_launch_count + 1;
      end
      if (u_dut.cim_dispatch_valid && u_dut.cim_dispatch_ready) begin
        cim_launch_count <= cim_launch_count + 1;
      end
      if (u_dut.nfu_spad_rd_valid && u_dut.nfu_spad_rd_ready &&
          (u_dut.current_desc_index == 0) &&
          (u_dut.nfu_spad_rd_buffer == BUF_ACT_SRC)) begin
        lanes_this_request = 0;
        max_row_this_request = d0_max_input_row;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (u_dut.nfu_spad_rd_lane_valid[lane]) begin
            lanes_this_request = lanes_this_request + 1;
            check(u_dut.nfu_spad_rd_addr[lane] < INPUT_ROWS,
                  "descriptor 0 consumed a poison-tail SPAD row");
            if ((max_row_this_request < 0) ||
                (int'(u_dut.nfu_spad_rd_addr[lane]) >
                 max_row_this_request)) begin
              max_row_this_request = int'(u_dut.nfu_spad_rd_addr[lane]);
            end
          end
        end
        d0_input_lane_read_count <=
            d0_input_lane_read_count + lanes_this_request;
        d0_max_input_row <= max_row_this_request;
      end
      if (u_dut.lut_req_valid && u_dut.lut_req_ready) begin
        check(u_dut.current_desc_index == 3,
              "LUT request occurred outside DW1x3+BN+SiLU");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (u_dut.lut_req_lane_valid[lane]) begin
            lut_addr_seen[u_dut.lut_req_addr[lane]] <= 1'b1;
          end
        end
      end
      if (u_dut.postop_cfg_valid && u_dut.postop_cfg_ready) begin
        postop_cfg_count <= postop_cfg_count + 1;
      end
      if (u_dut.commit_cfg_valid && u_dut.commit_cfg_ready) begin
        commit_cfg_count <= commit_cfg_count + 1;
      end
      if (u_dut.engine_rsp_valid && u_dut.engine_rsp_ready) begin
        engine_rsp_count <= engine_rsp_count + 1;
      end
      if (u_dut.commit_rsp_valid && u_dut.commit_rsp_ready) begin
        commit_rsp_count <= commit_rsp_count + 1;
      end
      if (u_dut.sequencer_error_valid) begin
        sequencer_error_count <= sequencer_error_count + 1;
        $display("SEQUENCER ERROR code=%02h desc=%0d state=%02h detail=%02h addr=%016h",
                 u_dut.sequencer_error.code,
                 u_dut.sequencer_error.desc_index,
                 u_dut.sequencer_error.controller_state,
                 u_dut.sequencer_error.detail,
                 u_dut.sequencer_error.address);
      end
      if (u_dut.runtime_error_valid) begin
        runtime_error_count <= runtime_error_count + 1;
        $display("RUNTIME ERROR code=%02h desc=%0d state=%02h detail=%02h addr=%016h",
                 u_dut.runtime_error.code,
                 u_dut.runtime_error.desc_index,
                 u_dut.runtime_error.controller_state,
                 u_dut.runtime_error.detail,
                 u_dut.runtime_error.address);
      end
    end
  end

  initial begin
    clk            = 1'b0;
    rst_n          = 1'b0;
    failures       = 0;

    s_axil_awaddr  = '0;
    s_axil_awprot  = '0;
    s_axil_awvalid = 1'b0;
    s_axil_wdata   = '0;
    s_axil_wstrb   = '0;
    s_axil_wvalid  = 1'b0;
    s_axil_bready  = 1'b0;
    s_axil_araddr  = '0;
    s_axil_arprot  = '0;
    s_axil_arvalid = 1'b0;
    s_axil_rready  = 1'b0;

    check(VALID_INPUT_ELEMENTS == 3840,
          "T-05 fixture must contain exactly 3840 valid input elements");
    check(TAIL_POISON_ELEMENTS == 200,
          "fixed 4040-element DMA must leave exactly 200 poison elements");
    check((input_a24(VALID_INPUT_ELEMENTS) != 0) &&
          (input_a24(kws_npu_pkg::INPUT_ELEMENTS - 1) != 0),
          "tail poison values must be conspicuously nonzero");

    // The model SRAMs retain their normal $readmemh initialization.  The TB
    // reads descriptor bytes only as software input; the DUT receives them
    // exclusively through its public AXI-Lite staging window.
    $readmemh("model_image/descriptors.mem", descriptor_program);
    #1;
    repeat (4) @(posedge clk);

    @(negedge clk);
    rst_n = 1'b1;
    wait (u_dut.core_rst_ni === 1'b1);
    repeat (2) @(posedge clk);

    // CPU publishes all six descriptors into the inactive bank.  COMMIT
    // validates byte completeness/model identity/final LAST before flipping
    // the active bank atomically.
    axil_write(12'h700, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(12'h704, 32'd6, AXI_RESP_OKAY);
    axil_write(12'h708, TEST_PROGRAM_ID, AXI_RESP_OKAY);
    axil_write(12'h70c, TEST_MODEL_ID, AXI_RESP_OKAY);
    axil_write(12'h710, {24'b0, TEST_PROFILE}, AXI_RESP_OKAY);
    for (program_desc = 0; program_desc < 6;
         program_desc = program_desc + 1) begin
      axil_write(12'h100 + (program_desc * 16),
                 descriptor_program[program_desc].w0, AXI_RESP_OKAY);
      axil_write(12'h104 + (program_desc * 16),
                 descriptor_program[program_desc].w1, AXI_RESP_OKAY);
      axil_write(12'h108 + (program_desc * 16),
                 descriptor_program[program_desc].w2, AXI_RESP_OKAY);
      axil_write(12'h10c + (program_desc * 16),
                 descriptor_program[program_desc].w3, AXI_RESP_OKAY);
    end
    axil_write(12'h700, 32'h0000_0002, AXI_RESP_OKAY);
    axil_read(12'h714, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[9] && csr_data[8] &&
          (csr_data[6:0] == 7'd6),
          "Transition descriptor program did not publish bank 1/count 6");
    axil_read(12'h718, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'd1),
          "Transition descriptor publication generation was not one");
    axil_read(12'h71c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == TEST_PROGRAM_ID),
          "Transition descriptor program ID did not publish atomically");

    axil_write(12'h010, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(12'h018, INPUT_BASE[31:0], AXI_RESP_OKAY);
    axil_write(12'h01c, INPUT_BASE[63:32], AXI_RESP_OKAY);
    axil_write(12'h020, OUTPUT_BASE[31:0], AXI_RESP_OKAY);
    axil_write(12'h024, OUTPUT_BASE[63:32], AXI_RESP_OKAY);
    axil_write(12'h028, {16'b0, TEST_JOB_ID}, AXI_RESP_OKAY);
    axil_write(12'h02c, MAX_JOB_CYCLES, AXI_RESP_OKAY);

    axil_read(12'h038, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data == 32'h0001_4406),
          "MODEL_INFO did not expose the six-descriptor E2E image");
    axil_write(12'h004, 32'h0000_0001, AXI_RESP_OKAY);

    timeout = 0;
    while ((completion_count == 0) && (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 1, "job did not complete exactly once");

    // Let CSR completion capture, IRQ generation and sequencer COMPLETE->IDLE
    // settle before checking architectural sticky state.
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_IDLE) || !irq) &&
           (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check((u_dut.sequencer_state == CTRL_IDLE) && irq,
          "successful completion did not return IDLE with IRQ asserted");
    // Let the event monitor's nonblocking counters sample the asserted level
    // before comparing their architectural one-shot counts.
    @(posedge clk);
    #1;

    for (output_index = 0;
         output_index < kws_npu_pkg::OUTPUT_ELEMENTS;
         output_index = output_index + 1) begin
      check($signed(output_words[output_index]) ==
            golden_output(output_index),
            $sformatf("DMA output[%0d]=%0d expected=%0d",
                      output_index, $signed(output_words[output_index]),
                      golden_output(output_index)));
    end

    // d0 swaps logical ACT_SRC to physical B; d1 writes physical A; d2-d4 use
    // F1; d5 updates physical A and swaps it back to logical ACT_SRC.  Inspect
    // all 1920 final elements, not just the twelve exported by output_writer.
    observed_checksum = 0;
    observed_nonzero  = 0;
    observed_min      = 8_388_607;
    observed_max      = -8_388_608;
    for (check_w = 0; check_w < TEST_W; check_w = check_w + 1) begin
      for (check_h = 0; check_h < TEST_H; check_h = check_h + 1) begin
        for (check_c = 0; check_c < TEST_COUT; check_c = check_c + 1) begin
          check_row = ((check_w*TEST_H + check_h)*OUTPUT_CGROUPS) +
                      (check_c / 4);
          check_bank = check_c % 4;
          actual_spad_value =
              u_dut.u_activation_spad.act_a_mem[check_bank][check_row];
          observed_checksum = observed_checksum + $signed(actual_spad_value);
          if ($signed(actual_spad_value) != 0) begin
            observed_nonzero = observed_nonzero + 1;
          end
          if ($signed(actual_spad_value) < observed_min) begin
            observed_min = $signed(actual_spad_value);
          end
          if ($signed(actual_spad_value) > observed_max) begin
            observed_max = $signed(actual_spad_value);
          end
          check($signed(actual_spad_value) ==
                golden_tensor(check_w, check_h, check_c),
                $sformatf("physical A mismatch w=%0d h=%0d c=%0d got=%0d expected=%0d",
                          check_w, check_h, check_c,
                          $signed(actual_spad_value),
                          golden_tensor(check_w, check_h, check_c)));
        end
      end
    end
    check((observed_checksum == 884146847) &&
          (observed_nonzero == 1918) &&
          (observed_min == 0) && (observed_max == 1321416),
          "full-tensor checksum/nonzero/min/max did not match frozen golden");

    lut_unique_count = 0;
    for (lut_index = 0; lut_index < 256; lut_index = lut_index + 1) begin
      if (lut_addr_seen[lut_index]) begin
        lut_unique_count = lut_unique_count + 1;
      end
    end

    check(ar_burst_count == 127,
          "fixed 16160-byte input used an unexpected AR burst count");
    check(r_beat_count == INPUT_BEATS,
          "fixed input DMA did not accept exactly 2020 R beats");
    check(tail_poison_elements_accepted == 200,
          "DMA did not transfer exactly the 200-element poison tail");
    check((d0_input_lane_read_count > 0) &&
          (d0_max_input_row >= 0) && (d0_max_input_row < INPUT_ROWS),
          $sformatf("descriptor 0 input reads invalid: lanes=%0d max_row=%0d",
                    d0_input_lane_read_count, d0_max_input_row));
    check(aw_burst_count == 1,
          "fixed 48-byte output did not use exactly one AW burst");
    check(w_beat_count == OUTPUT_BEATS,
          "fixed output DMA did not emit exactly six W beats");
    check(b_response_count == 1,
          "fixed output DMA did not accept exactly one B response");
    check(role_swap_count == 2,
          "descriptors 0 and 5 did not swap roles exactly twice");
    check(!u_dut.src_role_is_b,
          "two role swaps did not return physical A to logical ACT_SRC");
    check((barrier_entry_count == 4) &&
          (barrier_desc_seen == 6'b110011),
          "barriers were not entered exactly for descriptors 0, 1, 4 and 5");
    check((dispatch_count == 6) && (nfu_launch_count == 6) &&
          (cim_launch_count == 0) &&
          (postop_cfg_count == 6) && (commit_cfg_count == 6),
          "six descriptors were not executed once through the NFU-only path");
    check((engine_rsp_count == 6) && (commit_rsp_count == 6),
          "six descriptors did not retire one engine and commit response each");
    check(lut_unique_count > 1,
          "SiLU did not exercise multiple LUT addresses");
    check(completion_count == 1,
          "completion pulse count changed after returning to IDLE");
    check(irq_rise_count == 1,
          "successful job did not produce exactly one IRQ rising edge");
    check(sequencer_error_count == 0,
          "sequencer reported an error during the Transition block");
    check(runtime_error_count == 0,
          "a runtime source reported an error during the Transition block");
    check(!u_dut.error_sticky && !u_dut.sequencer_fatal,
          "successful Transition block left error or fatal state sticky");

    axil_read(8'h08, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_01d2),
          "STATUS did not report model/program-valid+compatible+done+IRQ");
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_0000),
          "ERROR_STATUS was nonzero after successful Transition block");
    axil_read(8'h14, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_0001),
          "IRQ_STATUS did not latch completion");

    // IRQ is level-sensitive to the pending bit and must clear only through
    // the public RW1C register; completion itself remains a single pulse.
    axil_write(8'h14, 32'h0000_0001, AXI_RESP_OKAY);
    repeat (3) @(posedge clk);
    check(!irq, "IRQ remained asserted after IRQ_STATUS.W1C");
    check(completion_count == 1,
          "clearing IRQ caused a duplicate completion event");

    if (failures == 0) begin
      $display("PASS: kws_npu_top six-descriptor Transition BCResBlock end-to-end test");
      $finish;
    end
    $fatal(1, "FAIL: %0d Transition BCResBlock end-to-end checks failed",
           failures);
  end

endmodule
