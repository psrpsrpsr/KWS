`timescale 1ns/1ps

// Public-AXI-Lite integration test for runtime double-bank program switching.
// Program A executes from bank1 while software fills bank0 with program B.
// A busy-time COMMIT is rejected without disturbing A; after A completes,
// committing B flips the active bank and the second job proves B was executed.
module kws_npu_top_dual_bank_swap_e2e_tb;

  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;
  localparam logic [63:0] INPUT_BASE   = 64'h0000_0000_0000_1000;
  localparam logic [63:0] OUTPUT_BASE  = 64'h0000_0000_0001_0000;
  localparam logic [15:0] TEST_JOB_ID_A = 16'ha001;
  localparam logic [15:0] TEST_JOB_ID_B = 16'hb002;
  localparam logic [31:0] TEST_MODEL_ID = 32'h4350_0001;
  localparam logic [31:0] PROGRAM_ID_A = 32'h4350_a001;
  localparam logic [31:0] PROGRAM_ID_B = 32'h4350_b002;
  localparam logic [7:0]  TEST_PROFILE = 8'h01;
  localparam integer INPUT_BEATS       = kws_npu_pkg::INPUT_BYTES / 8;
  localparam integer OUTPUT_BEATS      = kws_npu_pkg::OUTPUT_BYTES / 8;
  localparam integer MAX_JOB_CYCLES    = 300_000;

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

  npu_desc_raw_t program_a_descriptor;
  npu_desc_raw_t program_b_descriptor;
  logic [31:0] output_words [0:kws_npu_pkg::OUTPUT_ELEMENTS-1];

  integer failures;
  integer ar_burst_count;
  integer r_beat_count;
  integer aw_burst_count;
  integer w_beat_count;
  integer b_response_count;
  integer completion_count;
  integer irq_rise_count;
  integer role_swap_count;
  integer sequencer_error_count;
  integer runtime_error_count;
  logic   irq_q;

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

  integer init_bank;
  integer init_row;
  integer output_index;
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
    .DESC_INIT_FILE_P    ("")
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

  // A mix of signed corner cases and ordinary feature values.  All remaining
  // input elements are also legal sign-extended A24 values so the fixed-size
  // input loader is exercised for its complete 16160-byte contract.
  function automatic logic signed [23:0] input_a24(input integer index);
    integer signed generated;
    begin
      case (index)
        0:  input_a24 = 24'sh000011;
        1:  input_a24 = 24'shffffdf;
        2:  input_a24 = 24'sh000000;
        3:  input_a24 = 24'sh7fffff;
        4:  input_a24 = 24'sh800000;
        5:  input_a24 = 24'sh01e240;
        6:  input_a24 = -24'sd654321;
        7:  input_a24 = 24'sh000001;
        8:  input_a24 = 24'shffffff;
        9:  input_a24 = 24'sh123456;
        10: input_a24 = 24'shedcbaa;
        11: input_a24 = 24'sh00002a;
        default: begin
          generated = ((index * 37) % 100003) - 50001;
          input_a24 = generated[23:0];
        end
      endcase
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

  task automatic stage_program(
    input npu_desc_raw_t descriptor,
    input logic [31:0]   program_id
  );
    begin
      // CLEAR and every descriptor byte travel through the public staging
      // aperture.  No descriptor RAM is touched hierarchically by this TB.
      axil_write(12'h700, 32'h0000_0001, AXI_RESP_OKAY);
      axil_write(12'h704, 32'd1, AXI_RESP_OKAY);
      axil_write(12'h708, program_id, AXI_RESP_OKAY);
      axil_write(12'h70c, TEST_MODEL_ID, AXI_RESP_OKAY);
      axil_write(12'h710, {24'b0, TEST_PROFILE}, AXI_RESP_OKAY);
      axil_write(12'h100, descriptor.w0, AXI_RESP_OKAY);
      axil_write(12'h104, descriptor.w1, AXI_RESP_OKAY);
      axil_write(12'h108, descriptor.w2, AXI_RESP_OKAY);
      axil_write(12'h10c, descriptor.w3, AXI_RESP_OKAY);
    end
  endtask

  task automatic check_active_program(
    input logic        expected_bank,
    input logic [31:0] expected_generation,
    input logic [31:0] expected_program_id,
    input string       case_name
  );
    begin
      axil_read(12'h714, csr_data, csr_resp);
      check((csr_resp == AXI_RESP_OKAY) && csr_data[9] &&
            (csr_data[8] == expected_bank) &&
            (csr_data[6:0] == 7'd1) &&
            (csr_data[23:16] == TEST_PROFILE),
            {case_name, ": ACTIVE_INFO mismatch"});
      axil_read(12'h718, csr_data, csr_resp);
      check((csr_resp == AXI_RESP_OKAY) &&
            (csr_data == expected_generation),
            {case_name, ": ACTIVE_GENERATION mismatch"});
      axil_read(12'h71c, csr_data, csr_resp);
      check((csr_resp == AXI_RESP_OKAY) &&
            (csr_data == expected_program_id),
            {case_name, ": ACTIVE_PROGRAM_ID mismatch"});
    end
  endtask

  task automatic configure_job(input logic [15:0] job_id);
    begin
      axil_write(12'h018, INPUT_BASE[31:0], AXI_RESP_OKAY);
      axil_write(12'h01c, INPUT_BASE[63:32], AXI_RESP_OKAY);
      axil_write(12'h020, OUTPUT_BASE[31:0], AXI_RESP_OKAY);
      axil_write(12'h024, OUTPUT_BASE[63:32], AXI_RESP_OKAY);
      axil_write(12'h028, {16'b0, job_id}, AXI_RESP_OKAY);
      axil_write(12'h02c, MAX_JOB_CYCLES, AXI_RESP_OKAY);
    end
  endtask

  task automatic wait_for_completion(
    input integer expected_count,
    input string  case_name
  );
    integer local_timeout;
    begin
      local_timeout = 0;
      while ((completion_count < expected_count) &&
             (local_timeout < MAX_JOB_CYCLES)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(completion_count == expected_count,
            {case_name, ": completion timeout/count mismatch"});

      local_timeout = 0;
      while (((u_dut.sequencer_state != CTRL_IDLE) || !irq) &&
             (local_timeout < 100)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check((u_dut.sequencer_state == CTRL_IDLE) && irq,
            {case_name, ": did not return IDLE with IRQ asserted"});
      @(posedge clk);
      #1;
    end
  endtask

  task automatic check_copy_output(
    input integer source_element_offset,
    input string  case_name
  );
    integer local_index;
    begin
      for (local_index = 0;
           local_index < kws_npu_pkg::OUTPUT_ELEMENTS;
           local_index = local_index + 1) begin
        check(output_words[local_index] ==
              input_word(source_element_offset + local_index),
              {case_name, ": COPY output mismatch"});
      end
    end
  endtask

  // Random-backpressure AXI read slave.
  always @(posedge clk or negedge rst_n) begin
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
    if (!rst_n) begin
      completion_count      <= 0;
      irq_rise_count        <= 0;
      role_swap_count       <= 0;
      sequencer_error_count <= 0;
      runtime_error_count   <= 0;
      irq_q                 <= 1'b0;
    end else begin
      irq_q <= irq;
      if (u_dut.completion_valid) begin
        completion_count <= completion_count + 1;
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

    program_a_descriptor = '0;
    program_a_descriptor.w0[4:0]   = OP_COPY;
    program_a_descriptor.w0[6:5]   = ENG_NFU;
    program_a_descriptor.w0[7]     = 1'b1; // last
    program_a_descriptor.w0[8]     = 1'b1; // phase barrier
    program_a_descriptor.w0[9]     = 1'b1; // role swap after barrier
    program_a_descriptor.w0[23:22] = 2'd0; // kernel H=1
    program_a_descriptor.w0[25:24] = 2'd0; // kernel W=1
    program_a_descriptor.w1[5:0]   = 6'd12;
    program_a_descriptor.w1[11:6]  = 6'd12;
    program_a_descriptor.w1[17:12] = 6'd1;
    program_a_descriptor.w1[23:18] = 6'd1;
    program_a_descriptor.w1[30:24] = 7'd1;
    program_a_descriptor.w2[12:0]  = 13'd0;
    program_a_descriptor.w2[25:13] = 13'd0;
    program_a_descriptor.w2[27:26] = BUF_ACT_SRC;
    program_a_descriptor.w2[29:28] = BUF_ACT_DST;
    program_a_descriptor.w2[31:30] = BUF_ACT_SRC;
    program_a_descriptor.w3[12:0]  = 13'd0;
    program_a_descriptor.w3[23:13] = 11'd0;

    // B copies bank-local rows 3..5 instead of 0..2.  Those rows contain
    // input elements 12..23, so the two programs are numerically distinct.
    program_b_descriptor = program_a_descriptor;
    program_b_descriptor.w2[12:0] = 13'd3;

    // Allow all design initial blocks to run, then deposit only the tiny model
    // parameter fixture while reset is held.  Descriptor storage is exercised
    // exclusively through the public configuration aperture below.
    #1;
    repeat (4) @(posedge clk);
    for (init_row = 0; init_row < 3; init_row = init_row + 1) begin
      for (init_bank = 0; init_bank < 4; init_bank = init_bank + 1) begin
        u_dut.u_model_sram.param_mem[init_bank][init_row] = 128'd1;
      end
    end

    @(negedge clk);
    rst_n = 1'b1;
    wait (u_dut.core_rst_ni === 1'b1);
    repeat (2) @(posedge clk);

    // Publish program A into reset-time staging bank1.
    stage_program(program_a_descriptor, PROGRAM_ID_A);
    axil_write(12'h700, 32'h0000_0002, AXI_RESP_OKAY);
    check_active_program(1'b1, 32'd1, PROGRAM_ID_A,
                         "program A publication");

    // Start A, then use the still-live AXI-Lite slave to fill inactive bank0.
    axil_write(12'h010, 32'h0000_0001, AXI_RESP_OKAY);
    configure_job(TEST_JOB_ID_A);
    axil_write(12'h004, 32'h0000_0001, AXI_RESP_OKAY);

    axil_read(12'h008, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[0],
          "program A did not enter BUSY before staging B");

    stage_program(program_b_descriptor, PROGRAM_ID_B);
    axil_read(12'h008, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[0],
          "program A left BUSY before the busy-COMMIT check");

    // The request is consumed and reported as SLVERR, but it must not publish
    // bank0 or perturb the A snapshot that the running sequencer is using.
    axil_write(12'h700, 32'h0000_0002, AXI_RESP_SLVERR);
    check_active_program(1'b1, 32'd1, PROGRAM_ID_A,
                         "busy COMMIT preserved A");
    axil_read(12'h724, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[8] &&
          (csr_data[3:0] == 4'h1),
          "busy COMMIT did not report NOT_ALLOW in DESC_ERROR");

    wait_for_completion(1, "program A");
    check_copy_output(0, "program A");
    check((ar_burst_count == 127) && (r_beat_count == INPUT_BEATS) &&
          (aw_burst_count == 1) && (w_beat_count == OUTPUT_BEATS) &&
          (b_response_count == 1),
          "program A DMA transaction counts mismatch");

    // Retire A's IRQ/sticky status, then publish the already-complete B image
    // without rewriting it.  This proves the failed busy COMMIT preserved
    // staging data and metadata as well as preserving the active program.
    axil_write(12'h014, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(12'h004, 32'h0000_0004, AXI_RESP_OKAY);
    check(!irq, "program A IRQ did not clear before publishing B");
    axil_write(12'h700, 32'h0000_0002, AXI_RESP_OKAY);
    check_active_program(1'b0, 32'd2, PROGRAM_ID_B,
                         "program B publication");
    axil_read(12'h724, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'b0),
          "successful B COMMIT did not clear descriptor error state");

    configure_job(TEST_JOB_ID_B);
    axil_write(12'h004, 32'h0000_0001, AXI_RESP_OKAY);
    wait_for_completion(2, "program B");
    check_copy_output(12, "program B");

    check(ar_burst_count == 254,
          "two fixed inputs used an unexpected AXI AR burst count");
    check(r_beat_count == (2 * INPUT_BEATS),
          "two input DMAs accepted an unexpected R beat count");
    check(aw_burst_count == 2,
          "two fixed outputs did not use exactly two AW bursts");
    check(w_beat_count == (2 * OUTPUT_BEATS),
          "two fixed outputs emitted an unexpected W beat count");
    check(b_response_count == 2,
          "two output DMAs accepted an unexpected B response count");
    check(role_swap_count == 2,
          "the two barrier+swap descriptors did not swap exactly twice");
    check(completion_count == 2,
          "the two jobs did not generate exactly two completions");
    check(irq_rise_count == 2,
          "the two jobs did not generate two distinct IRQ assertions");
    check((sequencer_error_count == 0) && (runtime_error_count == 0),
          "double-bank jobs produced a sequencer/runtime error");
    check(!u_dut.error_sticky && !u_dut.sequencer_fatal,
          "double-bank jobs left global error/fatal state sticky");

    axil_read(12'h008, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_01d2),
          "final STATUS did not report compatible+done+IRQ");
    axil_read(12'h00c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_0000),
          "final ERROR_STATUS was nonzero");
    axil_write(12'h014, 32'h0000_0001, AXI_RESP_OKAY);
    repeat (3) @(posedge clk);
    check(!irq && (completion_count == 2),
          "final IRQ clear changed completion state");

    if (failures == 0) begin
      $display("PASS: kws_npu_top dual-bank COPY program swap end-to-end test");
      $finish;
    end
    $fatal(1, "FAIL: %0d dual-bank COPY swap checks failed", failures);
  end

endmodule
