`timescale 1ns/1ps

// DMA-abort/fault/recovery integration test for the complete KWS NPU top.
//
// Job 0 is soft-aborted in the middle of INPUT_DMA and must drain without
// entering FATAL. Job 1 receives a physical-SPAD bounds outcome on its second
// post-op write.
// One valid physical address is forced out of range only for that request
// handshake; activation_spad itself generates the mutually-exclusive bounds
// response.  The first group remains committed, deliberately leaving a
// partial destination tensor for recovery to supersede.
// After each DRAIN and CSR status clear, job 2 runs the same COPY descriptor with a
// distinct input image and must produce twelve matching logits.
module kws_npu_top_abort_recovery_tb;

  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY = 2'b00;
  localparam logic [63:0] ABORT_INPUT_BASE    = 64'h0000_0000_0004_0000;
  localparam logic [63:0] ABORT_OUTPUT_BASE   = 64'h0000_0000_0005_0000;
  localparam logic [63:0] OUTPUT_ABORT_INPUT_BASE =
      64'h0000_0000_0006_0000;
  localparam logic [63:0] OUTPUT_ABORT_OUTPUT_BASE =
      64'h0000_0000_0007_0000;
  localparam logic [63:0] FAILED_INPUT_BASE   = 64'h0000_0000_0000_1000;
  localparam logic [63:0] FAILED_OUTPUT_BASE  = 64'h0000_0000_0001_0000;
  localparam logic [63:0] RECOVER_INPUT_BASE  = 64'h0000_0000_0002_0000;
  localparam logic [63:0] RECOVER_OUTPUT_BASE = 64'h0000_0000_0003_0000;
  localparam logic [15:0] ABORT_JOB_ID        = 16'hab07;
  localparam logic [15:0] OUTPUT_ABORT_JOB_ID = 16'h0ab7;
  localparam logic [15:0] FAILED_JOB_ID       = 16'hfa17;
  localparam logic [15:0] RECOVER_JOB_ID      = 16'h600d;
  localparam logic [31:0] TEST_MODEL_ID       = 32'h4152_0001;
  localparam logic [31:0] TEST_PROGRAM_ID     = 32'h4152_1001;
  localparam logic [7:0]  TEST_PROFILE        = 8'h01;
  localparam integer INPUT_BEATS              = kws_npu_pkg::INPUT_BYTES / 8;
  localparam integer OUTPUT_BEATS             = kws_npu_pkg::OUTPUT_BYTES / 8;
  localparam integer DRAIN_LIMIT_CYCLES       = 100_000;
  localparam integer MAX_JOB_CYCLES           = 300_000;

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

  logic irq;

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

  npu_desc_raw_t copy_descriptor;
  logic [31:0] recovery_output_words
      [0:kws_npu_pkg::OUTPUT_ELEMENTS-1];

  integer failures;
  integer ar_burst_count;
  integer r_beat_count;
  integer aw_burst_count;
  integer w_beat_count;
  integer b_response_count;
  integer completion_count;
  integer error_completion_count;
  integer success_completion_count;
  integer irq_rise_count;
  integer role_swap_count;
  integer sequencer_error_count;
  integer runtime_error_count;
  integer drain_entry_count;
  integer drain_latency_cycles;
  integer global_cycle_count;
  integer drain_entry_cycle;
  integer postop_physical_write_count;
  integer zero_strobe_write_count;
  logic   irq_q;
  npu_ctrl_state_e sequencer_state_q;
  logic   recovery_started;
  logic   output_abort_started;
  logic   fault_injected;

  logic        read_burst_active_q;
  logic [63:0] read_burst_addr_q;
  logic [7:0]  read_burst_len_q;
  logic [7:0]  read_beat_index_q;
  logic [2:0]  read_gap_q;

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

  function automatic logic signed [23:0] input_a24(
    input integer job_number,
    input integer index
  );
    integer signed generated;
    begin
      if (job_number == 0) begin
        generated = ((index * 37) % 200003) - 100001;
        input_a24 = generated[23:0];
      end else begin
        case (index)
          0:  input_a24 = 24'sh000065;
          1:  input_a24 = -24'sd202;
          2:  input_a24 = 24'sd303;
          3:  input_a24 = 24'sh7fffff;
          4:  input_a24 = 24'sh800000;
          5:  input_a24 = 24'sd123456;
          6:  input_a24 = -24'sd654321;
          7:  input_a24 = 24'sd707;
          8:  input_a24 = -24'sd808;
          9:  input_a24 = 24'sh13579b;
          10: input_a24 = 24'sheca865;
          11: input_a24 = 24'sd1212;
          default: begin
            generated = ((index * 71) % 300007) - 150003;
            input_a24 = generated[23:0];
          end
        endcase
      end
    end
  endfunction

  function automatic logic [31:0] input_word(
    input integer job_number,
    input integer index
  );
    logic signed [23:0] value;
    begin
      value = input_a24(job_number, index);
      input_word = {{8{value[23]}}, value};
    end
  endfunction

  function automatic logic input_address_valid(input logic [63:0] address);
    begin
      input_address_valid =
          ((address >= FAILED_INPUT_BASE) &&
           (address < (FAILED_INPUT_BASE + kws_npu_pkg::INPUT_BYTES))) ||
          ((address >= RECOVER_INPUT_BASE) &&
           (address < (RECOVER_INPUT_BASE + kws_npu_pkg::INPUT_BYTES))) ||
          ((address >= ABORT_INPUT_BASE) &&
           (address < (ABORT_INPUT_BASE + kws_npu_pkg::INPUT_BYTES))) ||
          ((address >= OUTPUT_ABORT_INPUT_BASE) &&
           (address < (OUTPUT_ABORT_INPUT_BASE +
                       kws_npu_pkg::INPUT_BYTES)));
    end
  endfunction

  function automatic logic [63:0] input_memory_beat(
    input logic [63:0] byte_address
  );
    integer job_number;
    integer element_index;
    logic [63:0] selected_base;
    begin
      if (byte_address >= OUTPUT_ABORT_INPUT_BASE) begin
        job_number   = 3;
        selected_base = OUTPUT_ABORT_INPUT_BASE;
      end else if (byte_address >= ABORT_INPUT_BASE) begin
        job_number   = 2;
        selected_base = ABORT_INPUT_BASE;
      end else if (byte_address >= RECOVER_INPUT_BASE) begin
        job_number   = 1;
        selected_base = RECOVER_INPUT_BASE;
      end else begin
        job_number   = 0;
        selected_base = FAILED_INPUT_BASE;
      end
      element_index = (byte_address - selected_base) >> 2;
      input_memory_beat = {input_word(job_number, element_index + 1),
                           input_word(job_number, element_index)};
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

  task automatic configure_and_launch(
    input logic [63:0] input_address,
    input logic [63:0] output_address,
    input logic [15:0] job_id
  );
    begin
      axil_write(8'h18, input_address[31:0], AXI_RESP_OKAY);
      axil_write(8'h1c, input_address[63:32], AXI_RESP_OKAY);
      axil_write(8'h20, output_address[31:0], AXI_RESP_OKAY);
      axil_write(8'h24, output_address[63:32], AXI_RESP_OKAY);
      axil_write(8'h28, {16'b0, job_id}, AXI_RESP_OKAY);
      axil_write(8'h2c, MAX_JOB_CYCLES, AXI_RESP_OKAY);
      axil_write(8'h30, DRAIN_LIMIT_CYCLES, AXI_RESP_OKAY);

      axil_write(12'h004, 32'h0000_0001, AXI_RESP_OKAY);
    end
  endtask

  task automatic configure_and_start(
    input logic [63:0] input_address,
    input logic [63:0] output_address,
    input logic [15:0] job_id
  );
    integer local_timeout;
    begin
      configure_and_launch(input_address, output_address, job_id);

      local_timeout = 0;
      while ((u_dut.sequencer_state != CTRL_DECODE) &&
             (local_timeout < MAX_JOB_CYCLES)) begin
        @(posedge clk);
        local_timeout = local_timeout + 1;
      end
      check(u_dut.sequencer_state == CTRL_DECODE,
            "job never reached descriptor decode");
    end
  endtask

  task automatic check_compute_quiescent;
    begin
      check(!u_dut.issue_busy && !u_dut.ctrl_busy && !u_dut.nfu_busy &&
            !u_dut.cim_param_fetch_busy && !u_dut.cim_engine_busy &&
            !u_dut.cim_spad_line_busy && !u_dut.cim_weight_fetch_busy &&
            !u_dut.adapter_busy && !u_dut.postop_param_busy &&
            !u_dut.shared_postop_busy && !u_dut.commit_busy,
            "compute or post-op busy state survived DRAIN");
      check(!u_dut.weight_router_busy && !u_dut.param_router_busy &&
            !u_dut.spad_router_busy && !u_dut.dma_job_busy &&
            !u_dut.raw_dma_busy && !u_dut.axi_outstanding &&
            !u_dut.input_loader_busy && !u_dut.output_writer_busy,
            "DMA or router busy state survived DRAIN");
      check(!u_dut.u_spad_router.rd_req_pending_q &&
            !u_dut.u_spad_router.rd_outstanding_q &&
            !u_dut.u_spad_router.wr_req_pending_q &&
            !u_dut.u_spad_router.wr_outstanding_q,
            "SPAD router retained a pending/outstanding transaction");
      check(!u_dut.u_weight_router.outstanding_q &&
            !u_dut.u_param_router.outstanding_q,
            "model SRAM router retained an outstanding transaction");
      check(!u_dut.u_nfu.u_agu.running_q &&
            !u_dut.u_nfu.u_alu.group_active_q &&
            !u_dut.u_nfu.u_alu.result_valid_q &&
            !u_dut.u_nfu.u_alu.err_valid_q,
            "NFU AGU/ALU retained stale operation state");
      check(!u_dut.u_shared_postop.cfg_active_q &&
            !u_dut.u_spad_commit.cfg_active_q &&
            !u_dut.u_spad_commit.write_pending_q,
            "post-op or commit retained stale configuration");
      check(!u_dut.macro_prog_inflight_q &&
            !u_dut.macro_compute_inflight_q && u_dut.macro_quiescent,
            "Macro/CIM tracking was not quiescent");
      check(!u_dut.active_owner_valid_q && u_dut.barrier_ok && u_dut.drain_ok,
            "engine owner or drain predicate remained active after recovery");
    end
  endtask

  // Random-backpressure AXI read slave.  All jobs receive the architecturally
  // fixed 16160-byte stream, but at distinct addresses with distinct contents.
  always @(posedge clk or negedge rst_n) begin
    logic [63:0] burst_end;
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
        burst_end = m_axi_araddr + ((m_axi_arlen + 1) << 3);
        check(m_axi_arid == 1'b0, "ARID was not zero");
        check((m_axi_arsize == 3'd3) && (m_axi_arburst == 2'b01),
              "input DMA did not issue 64-bit INCR bursts");
        check(m_axi_arlen <= 8'd15, "input DMA exceeded 16-beat burst cap");
        check(input_address_valid(m_axi_araddr) &&
              input_address_valid(burst_end - 1'b1),
              "input DMA AR range escaped the configured input buffers");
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

  // Only the recovery job is permitted to reach output DMA.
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
      zero_strobe_write_count  <= 0;
      for (beat_number = 0;
           beat_number < kws_npu_pkg::OUTPUT_ELEMENTS;
           beat_number = beat_number + 1) begin
        recovery_output_words[beat_number] <= 32'hdead_beef;
      end
    end else begin
      if (!write_burst_active_q && !write_response_pending_q &&
          !m_axi_bvalid) begin
        m_axi_awready <= $urandom_range(0, 1);
      end else begin
        m_axi_awready <= 1'b0;
      end
      if (write_burst_active_q) begin
        // Freeze the output-abort job after at least two accepted beats.  This
        // leaves a deterministic mid-burst window for the AXI-Lite abort.
        if (output_abort_started && !recovery_started &&
            !u_dut.sequencer_aborting && (w_beat_count >= 2)) begin
          m_axi_wready <= 1'b0;
        end else begin
          m_axi_wready <= ($urandom_range(0, 3) != 0);
        end
      end else begin
        m_axi_wready <= 1'b0;
      end
      if (m_axi_awvalid && m_axi_awready) begin
        check(recovery_started || output_abort_started,
              "unexpected job reached output DMA");
        check(m_axi_awid == 1'b0, "AWID was not zero");
        check((m_axi_awaddr == (recovery_started ? RECOVER_OUTPUT_BASE :
                                                   OUTPUT_ABORT_OUTPUT_BASE)) &&
              (m_axi_awlen == OUTPUT_BEATS - 1),
              "output AW payload was not the expected 48-byte command");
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
        if (write_burst_addr_q == RECOVER_OUTPUT_BASE) begin
          check(m_axi_wstrb == 8'hff,
                "recovery output DMA emitted partial WSTRB");
        end else begin
          check((write_burst_addr_q == OUTPUT_ABORT_OUTPUT_BASE) &&
                ((m_axi_wstrb == 8'hff) || (m_axi_wstrb == 8'h00)),
                "aborted output DMA emitted an illegal WSTRB");
          if (m_axi_wstrb == 8'h00) begin
            zero_strobe_write_count <= zero_strobe_write_count + 1;
          end
        end
        check(m_axi_wlast == (write_beat_index_q == write_burst_len_q),
              "output DMA WLAST position was incorrect");
        if (write_burst_addr_q == RECOVER_OUTPUT_BASE) begin
          beat_number = ((write_burst_addr_q - RECOVER_OUTPUT_BASE) >> 3) +
                        write_beat_index_q;
          check((beat_number >= 0) && (beat_number < OUTPUT_BEATS),
                "recovery output escaped its 48-byte buffer");
          if ((beat_number >= 0) && (beat_number < OUTPUT_BEATS)) begin
            recovery_output_words[beat_number*2]     <= m_axi_wdata[31:0];
            recovery_output_words[beat_number*2 + 1] <= m_axi_wdata[63:32];
          end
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

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      completion_count          <= 0;
      error_completion_count    <= 0;
      success_completion_count  <= 0;
      irq_rise_count            <= 0;
      role_swap_count           <= 0;
      sequencer_error_count     <= 0;
      runtime_error_count       <= 0;
      drain_entry_count         <= 0;
      drain_latency_cycles      <= 0;
      global_cycle_count        <= 0;
      drain_entry_cycle         <= 0;
      postop_physical_write_count <= 0;
      irq_q                     <= 1'b0;
      sequencer_state_q         <= CTRL_IDLE;
    end else begin
      global_cycle_count <= global_cycle_count + 1;
      irq_q              <= irq;
      sequencer_state_q  <= u_dut.sequencer_state;
      if (u_dut.completion_valid) begin
        completion_count <= completion_count + 1;
        if (u_dut.completion_error) begin
          error_completion_count <= error_completion_count + 1;
          drain_latency_cycles <= global_cycle_count - drain_entry_cycle;
        end else begin
          success_completion_count <= success_completion_count + 1;
        end
      end
      if (irq && !irq_q) begin
        irq_rise_count <= irq_rise_count + 1;
      end
      if (u_dut.role_swap_pulse) begin
        role_swap_count <= role_swap_count + 1;
      end
      if ((u_dut.sequencer_state == CTRL_DRAIN) &&
          (sequencer_state_q != CTRL_DRAIN)) begin
        drain_entry_count <= drain_entry_count + 1;
        drain_entry_cycle <= global_cycle_count;
      end
      if (u_dut.physical_spad_wr_valid && u_dut.physical_spad_wr_ready &&
          (u_dut.spad_write_owner == 2'd2)) begin
        postop_physical_write_count <= postop_physical_write_count + 1;
      end
      if (u_dut.sequencer_error_valid) begin
        sequencer_error_count <= sequencer_error_count + 1;
        $display("SEQUENCER ERROR code=%02h state=%02h detail=%02h",
                 u_dut.sequencer_error.code,
                 u_dut.sequencer_error.controller_state,
                 u_dut.sequencer_error.detail);
      end
      if (u_dut.runtime_error_valid) begin
        runtime_error_count <= runtime_error_count + 1;
        $display("RUNTIME ERROR code=%02h state=%02h detail=%02h",
                 u_dut.runtime_error.code,
                 u_dut.runtime_error.controller_state,
                 u_dut.runtime_error.detail);
      end
    end
  end

  initial begin
    clk              = 1'b0;
    rst_n            = 1'b0;
    failures         = 0;
    recovery_started = 1'b0;
    output_abort_started = 1'b0;
    fault_injected   = 1'b0;

    s_axil_awaddr    = '0;
    s_axil_awprot    = '0;
    s_axil_awvalid   = 1'b0;
    s_axil_wdata     = '0;
    s_axil_wstrb     = '0;
    s_axil_wvalid    = 1'b0;
    s_axil_bready    = 1'b0;
    s_axil_araddr    = '0;
    s_axil_arprot    = '0;
    s_axil_arvalid   = 1'b0;
    s_axil_rready    = 1'b0;

    copy_descriptor = '0;
    copy_descriptor.w0[4:0]   = OP_COPY;
    copy_descriptor.w0[6:5]   = ENG_NFU;
    copy_descriptor.w0[7]     = 1'b1;
    copy_descriptor.w0[8]     = 1'b1;
    copy_descriptor.w0[9]     = 1'b1;
    copy_descriptor.w0[23:22] = 2'd0;
    copy_descriptor.w0[25:24] = 2'd0;
    copy_descriptor.w1[5:0]   = 6'd12;
    copy_descriptor.w1[11:6]  = 6'd12;
    copy_descriptor.w1[17:12] = 6'd1;
    copy_descriptor.w1[23:18] = 6'd1;
    copy_descriptor.w1[30:24] = 7'd1;
    copy_descriptor.w2[27:26] = BUF_ACT_SRC;
    copy_descriptor.w2[29:28] = BUF_ACT_DST;
    copy_descriptor.w2[31:30] = BUF_ACT_SRC;

    #1;
    repeat (4) @(posedge clk);
    // post_mult=1, shift=0, no addend is the v1 identity record.
    for (init_row = 0; init_row < 3; init_row = init_row + 1) begin
      for (init_bank = 0; init_bank < 4; init_bank = init_bank + 1) begin
        u_dut.u_model_sram.param_mem[init_bank][init_row] = 128'd1;
      end
    end

    @(negedge clk);
    rst_n = 1'b1;
    wait (u_dut.core_rst_ni === 1'b1);
    repeat (2) @(posedge clk);

    // Publish the COPY program through the same CPU-visible sequence used by
    // software.  Subsequent abort/recovery jobs reuse this immutable snapshot.
    axil_write(12'h700, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(12'h704, 32'd1, AXI_RESP_OKAY);
    axil_write(12'h708, TEST_PROGRAM_ID, AXI_RESP_OKAY);
    axil_write(12'h70c, TEST_MODEL_ID, AXI_RESP_OKAY);
    axil_write(12'h710, {24'b0, TEST_PROFILE}, AXI_RESP_OKAY);
    axil_write(12'h100, copy_descriptor.w0, AXI_RESP_OKAY);
    axil_write(12'h104, copy_descriptor.w1, AXI_RESP_OKAY);
    axil_write(12'h108, copy_descriptor.w2, AXI_RESP_OKAY);
    axil_write(12'h10c, copy_descriptor.w3, AXI_RESP_OKAY);
    axil_write(12'h700, 32'h0000_0002, AXI_RESP_OKAY);
    axil_read(12'h714, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && csr_data[9] && csr_data[8] &&
          (csr_data[6:0] == 7'd1),
          "COPY program did not publish bank 1/count 1");

    axil_write(12'h010, 32'h0000_0001, AXI_RESP_OKAY);

    // Job 0: abort after the input stream is demonstrably in flight.  The
    // remaining accepted DMA command must be discarded through command-last,
    // while the loader/router state is cancelled locally.
    configure_and_launch(ABORT_INPUT_BASE, ABORT_OUTPUT_BASE, ABORT_JOB_ID);
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_INPUT_DMA) ||
            !u_dut.raw_dma_kind_valid_q || (r_beat_count < 24)) &&
           (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check((u_dut.sequencer_state == CTRL_INPUT_DMA) &&
          u_dut.raw_dma_kind_valid_q && (r_beat_count >= 24),
          "INPUT_DMA did not become active before soft abort");
    axil_write(8'h04, 32'h0000_0002, AXI_RESP_OKAY);

    timeout = 0;
    while ((completion_count < 1) && (timeout < DRAIN_LIMIT_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 1,
          "INPUT_DMA soft abort did not produce one completion");
    timeout = 0;
    while ((u_dut.sequencer_state != CTRL_IDLE) && (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    @(posedge clk);
    #1;
    check((error_completion_count == 1) &&
          (success_completion_count == 0) && !u_dut.sequencer_fatal,
          "INPUT_DMA soft abort did not drain as a recoverable error");
    check((drain_entry_count == 1) && (ar_burst_count == 127) &&
          (r_beat_count == INPUT_BEATS),
          "INPUT_DMA abort did not drain exactly one fixed input command");
    check((aw_burst_count == 0) && (w_beat_count == 0) &&
          (b_response_count == 0),
          "INPUT_DMA-aborted job incorrectly launched output DMA");
    check_compute_quiescent();
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data[7:0] == NPU_ERR_ABORTED) &&
          (csr_data[23:16] == CTRL_INPUT_DMA),
          "INPUT_DMA abort lost ABORTED/controller-state context");
    check(irq, "INPUT_DMA abort completion did not assert IRQ");
    axil_write(8'h14, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(8'h04, 32'h0000_0004, AXI_RESP_OKAY);
    repeat (3) @(posedge clk);
    check(!irq && !u_dut.done_sticky && !u_dut.error_sticky,
          "CSR clear did not remove DMA-abort sticky state");

    // Job 1: start normally, allow one post-op group to commit, then make one
    // lane of the second physical request out of bounds for its handshake.
    configure_and_start(FAILED_INPUT_BASE, FAILED_OUTPUT_BASE, FAILED_JOB_ID);
    // Observe the request during its setup half-cycle.  The physical address
    // force is removed immediately after the accepting edge, leaving the
    // router's captured owner intact while activation_spad produces a normal
    // registered bounds outcome on the next cycle.
    timeout = 0;
    while (!(u_dut.physical_spad_wr_valid &&
             u_dut.physical_spad_wr_ready &&
             (u_dut.spad_write_owner == 2'd2) &&
             (postop_physical_write_count == 1)) &&
           (timeout < MAX_JOB_CYCLES)) begin
      @(negedge clk);
      timeout = timeout + 1;
    end
    check(timeout < MAX_JOB_CYCLES,
          "second post-op physical SPAD write request never arrived");
    // ACT buffers occupy the complete 13-bit row space, so select an F1
    // physical target (depth 512) and row 512 for the one handshake.  Force
    // whole variables because Vivado 2019.2 does not permit forcing a packed
    // variable's bit-select.
    force u_dut.physical_spad_wr_buffer = BUF_F1_P0;
    force u_dut.physical_spad_wr_addr   = {4{13'd512}};
    @(posedge clk);
    #1;
    check(!u_dut.physical_spad_wr_commit &&
          u_dut.physical_spad_wr_bounds_error &&
          u_dut.u_spad_router.wr_outstanding_q &&
          (u_dut.u_spad_router.wr_rsp_owner_q == 2'd2),
          "activation SPAD did not return the injected bounds outcome");
    check(postop_physical_write_count == 2,
          "fault was not aligned to the middle COPY commit");
    release u_dut.physical_spad_wr_buffer;
    release u_dut.physical_spad_wr_addr;
    fault_injected = 1'b1;

    timeout = 0;
    while ((u_dut.sequencer_state != CTRL_DRAIN) &&
           (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(u_dut.sequencer_state == CTRL_DRAIN,
          "SPAD fault did not send the sequencer to DRAIN");

    timeout = 0;
    while ((completion_count < 2) && (timeout < DRAIN_LIMIT_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 2,
          "faulted job did not return one error completion");
    timeout = 0;
    while ((u_dut.sequencer_state != CTRL_IDLE) && (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    @(posedge clk);
    #1;
    check(fault_injected && (error_completion_count == 2) &&
          (success_completion_count == 0),
          "second completion was not the injected error completion");
    check(drain_entry_count == 2,
          "faulted job did not enter DRAIN exactly once");
    check((drain_latency_cycles > 0) &&
          (drain_latency_cycles < (DRAIN_LIMIT_CYCLES / 8)),
          "DRAIN latency was not far below the programmed drain limit");
    check(!u_dut.sequencer_fatal,
          "bounded compute fault escalated to FATAL");
    check((ar_burst_count == 254) &&
          (r_beat_count == (2 * INPUT_BEATS)),
          "faulted job did not finish its fixed input DMA cleanly");
    check((aw_burst_count == 0) && (w_beat_count == 0) &&
          (b_response_count == 0),
          "faulted compute job incorrectly launched output DMA");
    check_compute_quiescent();

    axil_read(8'h08, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          ((csr_data & 32'h0000_0047) == 32'h0000_0044),
          "fault STATUS did not report error+IRQ with busy/done clear");
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data[7:0] == NPU_ERR_SPAD_BOUNDS) &&
          (csr_data[23:16] == CTRL_RUN),
          "fault ERROR_STATUS lost SPAD_BOUNDS/CTRL_RUN context");
    check(irq, "fault completion did not assert IRQ");

    // Explicitly clear IRQ and all sticky status before the output-abort job.
    axil_write(8'h14, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(8'h04, 32'h0000_0004, AXI_RESP_OKAY);
    repeat (3) @(posedge clk);
    check(!irq && !u_dut.done_sticky && !u_dut.error_sticky,
          "CSR clear did not remove first-job sticky state");
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 0),
          "ERROR_STATUS did not clear before recovery");

    // Job 2: reach OUTPUT_DMA, accept at least two W beats, then freeze WREADY
    // and abort mid-burst.  The shim must finish the six-beat command with
    // zero-strobe padding and wait for B before DRAIN retires.
    output_abort_started = 1'b1;
    configure_and_start(OUTPUT_ABORT_INPUT_BASE, OUTPUT_ABORT_OUTPUT_BASE,
                        OUTPUT_ABORT_JOB_ID);
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_OUTPUT_DMA) ||
            (aw_burst_count < 1) || (w_beat_count < 2)) &&
           (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check((u_dut.sequencer_state == CTRL_OUTPUT_DMA) &&
          (aw_burst_count == 1) && (w_beat_count >= 2) &&
          (w_beat_count < OUTPUT_BEATS),
          "OUTPUT_DMA did not stall mid-burst before soft abort");
    axil_write(8'h04, 32'h0000_0002, AXI_RESP_OKAY);

    timeout = 0;
    while ((completion_count < 3) && (timeout < DRAIN_LIMIT_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 3,
          "OUTPUT_DMA soft abort did not produce one completion");
    timeout = 0;
    while ((u_dut.sequencer_state != CTRL_IDLE) && (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    @(posedge clk);
    #1;
    check((error_completion_count == 3) &&
          (success_completion_count == 0) && !u_dut.sequencer_fatal,
          "OUTPUT_DMA soft abort did not drain as a recoverable error");
    check((drain_entry_count == 3) && (ar_burst_count == 381) &&
          (r_beat_count == (3 * INPUT_BEATS)),
          "OUTPUT_DMA-aborted job did not finish its input/DRAIN path");
    check((aw_burst_count == 1) && (w_beat_count == OUTPUT_BEATS) &&
          (b_response_count == 1) && (zero_strobe_write_count > 0),
          "OUTPUT_DMA abort did not pad and retire exactly one write command");
    check_compute_quiescent();
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) &&
          (csr_data[7:0] == NPU_ERR_ABORTED) &&
          (csr_data[23:16] == CTRL_OUTPUT_DMA),
          "OUTPUT_DMA abort lost ABORTED/controller-state context");
    check(irq, "OUTPUT_DMA abort completion did not assert IRQ");
    axil_write(8'h14, 32'h0000_0001, AXI_RESP_OKAY);
    axil_write(8'h04, 32'h0000_0004, AXI_RESP_OKAY);
    repeat (3) @(posedge clk);
    check(!irq && !u_dut.done_sticky && !u_dut.error_sticky,
          "CSR clear did not remove output-abort sticky state");
    output_abort_started = 1'b0;

    // Job 3: no internal force remains.  A distinct image makes any stale
    // source, ALU result, parameter response, owner or partial destination
    // visible at the final logit scoreboard.
    recovery_started = 1'b1;
    configure_and_start(RECOVER_INPUT_BASE, RECOVER_OUTPUT_BASE,
                        RECOVER_JOB_ID);
    timeout = 0;
    while ((completion_count < 4) && (timeout < MAX_JOB_CYCLES)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    check(completion_count == 4,
          "recovery COPY did not complete");
    timeout = 0;
    while (((u_dut.sequencer_state != CTRL_IDLE) || !irq) &&
           (timeout < 100)) begin
      @(posedge clk);
      timeout = timeout + 1;
    end
    @(posedge clk);
    #1;
    check((error_completion_count == 3) &&
          (success_completion_count == 1),
          "recovery job did not produce one successful completion");
    check(!u_dut.sequencer_fatal && !u_dut.error_sticky,
          "recovery job left fatal/error sticky state");

    for (output_index = 0;
         output_index < kws_npu_pkg::OUTPUT_ELEMENTS;
         output_index = output_index + 1) begin
      check(recovery_output_words[output_index] ==
            input_word(1, output_index),
            "recovery COPY logit did not match the fresh input image");
    end
    check((ar_burst_count == 508) &&
          (r_beat_count == (4 * INPUT_BEATS)),
          "four jobs did not each execute the fixed 16160-byte input DMA");
    check((aw_burst_count == 2) &&
          (w_beat_count == (2 * OUTPUT_BEATS)) &&
          (b_response_count == 2),
          "abort and recovery jobs did not each retire one output DMA");
    check((completion_count == 4) && (irq_rise_count == 4),
          "completion/IRQ one-shot semantics failed across recovery");
    check(postop_physical_write_count == 8,
          "partial first job or complete recovery write count was wrong");
    check(role_swap_count == 2,
          "only the two completed barriers should have swapped the role");
    check(sequencer_error_count == 3,
          "fault/recovery sequence emitted an unexpected error-event count");
    check(runtime_error_count == 0,
          "response-injected commit fault created an extra runtime error");
    check_compute_quiescent();

    axil_read(8'h08, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 32'h0000_01d2),
          "recovery STATUS did not report model/program-valid+compatible+done+IRQ");
    axil_read(8'h0c, csr_data, csr_resp);
    check((csr_resp == AXI_RESP_OKAY) && (csr_data == 0),
          "recovery ERROR_STATUS was nonzero");

    if (failures == 0) begin
      $display("PASS: kws_npu_top INPUT/OUTPUT-DMA-abort, SPAD-fault DRAIN and COPY recovery test (last drain latency=%0d cycles)",
               drain_latency_cycles);
      $finish;
    end
    $fatal(1, "FAIL: %0d abort/recovery checks failed", failures);
  end

endmodule
