`timescale 1ns/1ps

module npu_dma_tb;
  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_OKAY   = 2'b00;
  localparam logic [1:0] AXI_SLVERR = 2'b10;
  localparam logic [63:0] READ_PATTERN_BASE  = 64'h1000_0000_0000_0000;
  localparam logic [63:0] WRITE_PATTERN_BASE = 64'h2000_0000_0000_0000;

  localparam int RFAULT_NONE         = 0;
  localparam int RFAULT_RRESP        = 1;
  localparam int RFAULT_RID_AND_RESP = 2;
  localparam int RFAULT_EARLY_LAST   = 3;
  localparam int RFAULT_MISSING_LAST = 4;

  localparam int WLAST_GOOD    = 0;
  localparam int WLAST_EARLY   = 1;
  localparam int WLAST_MISSING = 2;

  localparam int BFAULT_NONE         = 0;
  localparam int BFAULT_BRESP        = 1;
  localparam int BFAULT_BID_AND_RESP = 2;

  logic clk_i;
  logic rst_ni;

  logic         dma_cmd_valid_i;
  logic         dma_cmd_ready_o;
  npu_dma_cmd_t dma_cmd_i;
  logic         dma_rsp_valid_o;
  logic         dma_rsp_ready_i;
  npu_dma_rsp_t dma_rsp_o;

  logic        read_stream_valid_o;
  logic        read_stream_ready_i;
  logic [63:0] read_stream_data_o;
  logic        read_stream_last_o;
  logic        write_stream_valid_i;
  logic        write_stream_ready_o;
  logic [63:0] write_stream_data_i;
  logic [7:0]  write_stream_strb_i;
  logic        write_stream_last_i;

  logic [0:0]  m_axi_arid;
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
  logic [0:0]  m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0]  m_axi_rresp;
  logic        m_axi_rlast;
  logic        m_axi_rvalid;
  logic        m_axi_rready;

  logic [0:0]  m_axi_awid;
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
  logic [0:0]  m_axi_bid;
  logic [1:0]  m_axi_bresp;
  logic        m_axi_bvalid;
  logic        m_axi_bready;

  logic        ar_stalled_q;
  logic [63:0] araddr_stalled_q;
  logic [7:0]  arlen_stalled_q;
  logic        aw_stalled_q;
  logic [63:0] awaddr_stalled_q;
  logic [7:0]  awlen_stalled_q;
  logic        w_stalled_q;
  logic [63:0] wdata_stalled_q;
  logic [7:0]  wstrb_stalled_q;
  logic        wlast_stalled_q;
  logic        read_stalled_q;
  logic [63:0] read_data_stalled_q;
  logic        read_last_stalled_q;
  logic        rsp_stalled_q;
  npu_dma_rsp_t rsp_payload_stalled_q;

  npu_dma dut (
    .clk_i,
    .rst_ni,
    .dma_cmd_valid_i,
    .dma_cmd_ready_o,
    .dma_cmd_i,
    .dma_rsp_valid_o,
    .dma_rsp_ready_i,
    .dma_rsp_o,
    .read_stream_valid_o,
    .read_stream_ready_i,
    .read_stream_data_o,
    .read_stream_last_o,
    .write_stream_valid_i,
    .write_stream_ready_o,
    .write_stream_data_i,
    .write_stream_strb_i,
    .write_stream_last_i,
    .m_axi_arid,
    .m_axi_araddr,
    .m_axi_arlen,
    .m_axi_arsize,
    .m_axi_arburst,
    .m_axi_arlock,
    .m_axi_arcache,
    .m_axi_arprot,
    .m_axi_arqos,
    .m_axi_arvalid,
    .m_axi_arready,
    .m_axi_rid,
    .m_axi_rdata,
    .m_axi_rresp,
    .m_axi_rlast,
    .m_axi_rvalid,
    .m_axi_rready,
    .m_axi_awid,
    .m_axi_awaddr,
    .m_axi_awlen,
    .m_axi_awsize,
    .m_axi_awburst,
    .m_axi_awlock,
    .m_axi_awcache,
    .m_axi_awprot,
    .m_axi_awqos,
    .m_axi_awvalid,
    .m_axi_awready,
    .m_axi_wdata,
    .m_axi_wstrb,
    .m_axi_wlast,
    .m_axi_wvalid,
    .m_axi_wready,
    .m_axi_bid,
    .m_axi_bresp,
    .m_axi_bvalid,
    .m_axi_bready
  );

  always #5 clk_i = ~clk_i;

  task automatic fail(input string message);
    $error("npu_dma_tb failure: %s", message);
    $fatal(1);
  endtask

  function automatic int unsigned burst_beats_for(
    input logic [63:0] address,
    input int unsigned remaining
  );
    int unsigned to_boundary;
    int unsigned selected;
    begin
      to_boundary = 512 - address[11:3];
      selected = (remaining < 16) ? remaining : 16;
      if (to_boundary < selected) selected = to_boundary;
      return selected;
    end
  endfunction

  function automatic logic [7:0] pattern_strb(input int unsigned index);
    return index[0] ? 8'h0f : 8'hff;
  endfunction

  // Pin-level ready/valid stability and fixed AXI subset checks.
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      ar_stalled_q   <= 1'b0;
      aw_stalled_q   <= 1'b0;
      w_stalled_q    <= 1'b0;
      read_stalled_q <= 1'b0;
      rsp_stalled_q  <= 1'b0;
    end else begin
      if (m_axi_arvalid) begin
        if ((m_axi_arid !== 0) || (m_axi_arsize !== 3) ||
            (m_axi_arburst !== 2'b01) || m_axi_arlock ||
            (m_axi_arcache !== 4'b0011) ||
            (m_axi_arprot !== 0) || (m_axi_arqos !== 0))
          fail("read address sideband mismatch");
        if (({1'b0, m_axi_araddr[11:0]} +
             (({5'b0, m_axi_arlen} + 1'b1) << 3)) > 13'd4096)
          fail("read burst crosses 4 KiB");
      end
      if (m_axi_awvalid) begin
        if ((m_axi_awid !== 0) || (m_axi_awsize !== 3) ||
            (m_axi_awburst !== 2'b01) || m_axi_awlock ||
            (m_axi_awcache !== 4'b0011) ||
            (m_axi_awprot !== 0) || (m_axi_awqos !== 0))
          fail("write address sideband mismatch");
        if (({1'b0, m_axi_awaddr[11:0]} +
             (({5'b0, m_axi_awlen} + 1'b1) << 3)) > 13'd4096)
          fail("write burst crosses 4 KiB");
      end
      if (m_axi_arvalid && m_axi_awvalid)
        fail("read and write address requests overlap");

      if (ar_stalled_q &&
          ((!m_axi_arvalid) || (m_axi_araddr !== araddr_stalled_q) ||
           (m_axi_arlen !== arlen_stalled_q)))
        fail("AR payload changed while stalled");
      if (aw_stalled_q &&
          ((!m_axi_awvalid) || (m_axi_awaddr !== awaddr_stalled_q) ||
           (m_axi_awlen !== awlen_stalled_q)))
        fail("AW payload changed while stalled");
      if (w_stalled_q &&
          ((!m_axi_wvalid) || (m_axi_wdata !== wdata_stalled_q) ||
           (m_axi_wstrb !== wstrb_stalled_q) ||
           (m_axi_wlast !== wlast_stalled_q)))
        fail("W payload changed while stalled");
      if (read_stalled_q &&
          ((!read_stream_valid_o) ||
           (read_stream_data_o !== read_data_stalled_q) ||
           (read_stream_last_o !== read_last_stalled_q)))
        fail("read stream payload changed while stalled");
      if (rsp_stalled_q &&
          ((!dma_rsp_valid_o) || (dma_rsp_o !== rsp_payload_stalled_q)))
        fail("DMA response changed while stalled");

      ar_stalled_q <= m_axi_arvalid && !m_axi_arready;
      if (m_axi_arvalid && !m_axi_arready) begin
        araddr_stalled_q <= m_axi_araddr;
        arlen_stalled_q  <= m_axi_arlen;
      end
      aw_stalled_q <= m_axi_awvalid && !m_axi_awready;
      if (m_axi_awvalid && !m_axi_awready) begin
        awaddr_stalled_q <= m_axi_awaddr;
        awlen_stalled_q  <= m_axi_awlen;
      end
      w_stalled_q <= m_axi_wvalid && !m_axi_wready;
      if (m_axi_wvalid && !m_axi_wready) begin
        wdata_stalled_q <= m_axi_wdata;
        wstrb_stalled_q <= m_axi_wstrb;
        wlast_stalled_q <= m_axi_wlast;
      end
      read_stalled_q <= read_stream_valid_o && !read_stream_ready_i;
      if (read_stream_valid_o && !read_stream_ready_i) begin
        read_data_stalled_q <= read_stream_data_o;
        read_last_stalled_q <= read_stream_last_o;
      end
      rsp_stalled_q <= dma_rsp_valid_o && !dma_rsp_ready_i;
      if (dma_rsp_valid_o && !dma_rsp_ready_i)
        rsp_payload_stalled_q <= dma_rsp_o;
    end
  end

  task automatic send_command(
    input npu_dma_kind_e kind,
    input logic [63:0] address,
    input logic [31:0] byte_count,
    input logic [15:0] job_id
  );
    @(negedge clk_i);
    dma_cmd_i.job_id    = job_id;
    dma_cmd_i.kind      = kind;
    dma_cmd_i.address   = address;
    dma_cmd_i.byte_count = byte_count;
    dma_cmd_valid_i     = 1'b1;
    while (!dma_cmd_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    dma_cmd_valid_i = 1'b0;
  endtask

  task automatic collect_response(
    input npu_dma_kind_e expected_kind,
    input npu_error_e expected_status,
    input logic [15:0] expected_job_id
  );
    npu_dma_rsp_t held;
    while (!dma_rsp_valid_o) @(negedge clk_i);
    held = dma_rsp_o;
    if (held.job_id !== expected_job_id) fail("response job ID mismatch");
    if (held.kind !== expected_kind) fail("response kind mismatch");
    if (held.status !== expected_status)
      fail($sformatf("response status got 0x%02x expected 0x%02x",
                     held.status, expected_status));

    // Exercise response backpressure and the payload-stability contract.
    repeat (2) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!dma_rsp_valid_o || (dma_rsp_o !== held))
        fail("response did not remain stable under backpressure");
    end
    dma_rsp_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    dma_rsp_ready_i = 1'b0;
  endtask

  task automatic accept_read_address(
    input logic [63:0] expected_address,
    input int unsigned expected_beats,
    input int unsigned stall_cycles
  );
    while (!m_axi_arvalid) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!m_axi_arvalid) fail("ARVALID dropped during slave stall");
    end
    if (m_axi_araddr !== expected_address) fail("ARADDR mismatch");
    if (m_axi_arlen !== (expected_beats - 1)) fail("ARLEN mismatch");
    m_axi_arready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    m_axi_arready = 1'b0;
  endtask

  task automatic drive_read_beat(
    input logic [63:0] data,
    input logic rid,
    input logic [1:0] resp,
    input logic last
  );
    @(negedge clk_i);
    m_axi_rdata  = data;
    m_axi_rid    = rid;
    m_axi_rresp  = resp;
    m_axi_rlast  = last;
    m_axi_rvalid = 1'b1;
    while (!m_axi_rready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    m_axi_rvalid = 1'b0;
  endtask

  task automatic service_read_command(
    input logic [63:0] start_address,
    input int unsigned total_beats,
    input int fault_kind,
    input int unsigned address_stall_cycles,
    output int unsigned burst_count
  );
    logic [63:0] address;
    int unsigned remaining;
    int unsigned burst_beats;
    int unsigned global_index;
    int unsigned beat_index;
    logic rid;
    logic [1:0] resp;
    logic last;
    begin
      address = start_address;
      remaining = total_beats;
      global_index = 0;
      burst_count = 0;
      while (remaining != 0) begin
        burst_beats = burst_beats_for(address, remaining);
        accept_read_address(address, burst_beats,
                            (burst_count == 0) ? address_stall_cycles : 0);
        burst_count++;
        for (beat_index = 0; beat_index < burst_beats; beat_index++) begin
          rid  = 1'b0;
          resp = AXI_OKAY;
          last = (beat_index == (burst_beats - 1));
          if ((fault_kind != RFAULT_NONE) && (global_index == 0)) begin
            case (fault_kind)
              RFAULT_RRESP:        resp = AXI_SLVERR;
              RFAULT_RID_AND_RESP: begin rid = 1'b1; resp = AXI_SLVERR; end
              RFAULT_EARLY_LAST:   last = 1'b1;
              RFAULT_MISSING_LAST: last = 1'b0;
              default: begin end
            endcase
          end
          drive_read_beat(READ_PATTERN_BASE + global_index,
                          rid, resp, last);
          global_index++;
          if ((fault_kind == RFAULT_EARLY_LAST) && (beat_index == 0)) begin
            remaining = 0;
            beat_index = burst_beats;
          end
        end
        if (remaining != 0) begin
          address = address + burst_beats * 8;
          remaining = remaining - burst_beats;
        end
        if (fault_kind != RFAULT_NONE) remaining = 0;
      end
    end
  endtask

  task automatic consume_read_stream(
    input int unsigned total_beats,
    input logic use_backpressure
  );
    int unsigned index;
    int unsigned cycle_count;
    begin
      index = 0;
      cycle_count = 0;
      while (index < total_beats) begin
        @(negedge clk_i);
        read_stream_ready_i = !use_backpressure ||
                              ((cycle_count % 3) != 1);
        @(posedge clk_i);
        if (read_stream_valid_o && read_stream_ready_i) begin
          if (read_stream_data_o !== (READ_PATTERN_BASE + index))
            fail("read stream data/order mismatch");
          if (read_stream_last_o !== (index == (total_beats - 1)))
            fail("read stream command-level last mismatch");
          index++;
        end
        cycle_count++;
      end
      @(negedge clk_i);
      read_stream_ready_i = 1'b0;
    end
  endtask

  task automatic run_read_success(
    input logic [63:0] address,
    input int unsigned beats,
    input int unsigned expected_bursts,
    input logic use_backpressure,
    input logic [15:0] job_id
  );
    int unsigned observed_bursts;
    begin
      send_command(DMA_JOB_INPUT, address, beats * 8, job_id);
      fork
        service_read_command(address, beats, RFAULT_NONE,
                             use_backpressure ? 3 : 0, observed_bursts);
        consume_read_stream(beats, use_backpressure);
      join
      if (observed_bursts != expected_bursts)
        fail("unexpected read burst count");
      collect_response(DMA_JOB_INPUT, NPU_ERR_NONE, job_id);
    end
  endtask

  task automatic run_read_error(
    input logic [63:0] address,
    input int unsigned beats,
    input int fault_kind,
    input npu_error_e expected_status,
    input logic [15:0] job_id
  );
    int unsigned ignored_bursts;
    begin
      read_stream_ready_i = 1'b1;
      send_command(DMA_JOB_INPUT, address, beats * 8, job_id);
      service_read_command(address, beats, fault_kind, 1, ignored_bursts);
      collect_response(DMA_JOB_INPUT, expected_status, job_id);
      read_stream_ready_i = 1'b0;
    end
  endtask

  task automatic produce_write_stream(
    input int unsigned total_beats,
    input int last_mode
  );
    int unsigned index;
    logic last;
    begin
      for (index = 0; index < total_beats; index++) begin
        if ((index % 4) == 2) begin
          @(posedge clk_i);
          @(negedge clk_i);
        end
        last = (index == (total_beats - 1));
        if ((last_mode == WLAST_EARLY) && (index == 0)) last = 1'b1;
        if ((last_mode == WLAST_MISSING) &&
            (index == (total_beats - 1))) last = 1'b0;
        @(negedge clk_i);
        write_stream_data_i  = WRITE_PATTERN_BASE + index;
        write_stream_strb_i  = pattern_strb(index);
        write_stream_last_i  = last;
        write_stream_valid_i = 1'b1;
        while (!write_stream_ready_o) @(negedge clk_i);
        @(posedge clk_i);
        @(negedge clk_i);
        write_stream_valid_i = 1'b0;
      end
    end
  endtask

  task automatic accept_write_address(
    input logic [63:0] expected_address,
    input int unsigned expected_beats,
    input int unsigned stall_cycles
  );
    while (!m_axi_awvalid) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!m_axi_awvalid) fail("AWVALID dropped during slave stall");
    end
    if (m_axi_awaddr !== expected_address) fail("AWADDR mismatch");
    if (m_axi_awlen !== (expected_beats - 1)) fail("AWLEN mismatch");
    m_axi_awready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    m_axi_awready = 1'b0;
  endtask

  task automatic consume_write_burst(
    input int unsigned start_index,
    input int unsigned burst_beats,
    input logic use_backpressure
  );
    int unsigned index;
    int unsigned cycle_count;
    begin
      index = 0;
      cycle_count = 0;
      while (index < burst_beats) begin
        @(negedge clk_i);
        m_axi_wready = !use_backpressure || ((cycle_count % 4) != 1);
        @(posedge clk_i);
        if (m_axi_wvalid && m_axi_wready) begin
          if (m_axi_wdata !== (WRITE_PATTERN_BASE + start_index + index))
            fail("AXI W data/order mismatch");
          if (m_axi_wstrb !== pattern_strb(start_index + index))
            fail("AXI WSTRB mismatch");
          if (m_axi_wlast !== (index == (burst_beats - 1)))
            fail("AXI WLAST does not match AWLEN");
          index++;
        end
        cycle_count++;
      end
      @(negedge clk_i);
      m_axi_wready = 1'b0;
    end
  endtask

  task automatic drive_write_response(
    input logic bid,
    input logic [1:0] resp,
    input int unsigned delay_cycles
  );
    repeat (delay_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (dma_rsp_valid_o)
        fail("DMA response appeared before final AXI B handshake");
    end
    m_axi_bid    = bid;
    m_axi_bresp  = resp;
    m_axi_bvalid = 1'b1;
    while (!m_axi_bready) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    m_axi_bvalid = 1'b0;
  endtask

  task automatic service_write_command(
    input logic [63:0] start_address,
    input int unsigned total_beats,
    input int b_fault_kind,
    input logic use_backpressure,
    output int unsigned burst_count
  );
    logic [63:0] address;
    int unsigned remaining;
    int unsigned burst_beats;
    int unsigned global_index;
    logic bid;
    logic [1:0] resp;
    begin
      address = start_address;
      remaining = total_beats;
      global_index = 0;
      burst_count = 0;
      while (remaining != 0) begin
        burst_beats = burst_beats_for(address, remaining);
        fork
          accept_write_address(address, burst_beats,
                               (burst_count == 0) ? 4 : 0);
          consume_write_burst(global_index, burst_beats,
                              use_backpressure);
        join

        bid = 1'b0;
        resp = AXI_OKAY;
        if ((remaining == burst_beats) && (b_fault_kind != BFAULT_NONE)) begin
          if (b_fault_kind == BFAULT_BRESP) resp = AXI_SLVERR;
          if (b_fault_kind == BFAULT_BID_AND_RESP) begin
            bid = 1'b1;
            resp = AXI_SLVERR;
          end
        end
        drive_write_response(bid, resp,
                             (remaining == burst_beats) ? 3 : 1);
        burst_count++;
        address = address + burst_beats * 8;
        remaining = remaining - burst_beats;
        global_index = global_index + burst_beats;
      end
    end
  endtask

  task automatic run_write_case(
    input logic [63:0] address,
    input int unsigned beats,
    input int unsigned expected_bursts,
    input int last_mode,
    input int b_fault_kind,
    input npu_error_e expected_status,
    input logic use_backpressure,
    input logic [15:0] job_id
  );
    int unsigned observed_bursts;
    begin
      send_command(DMA_JOB_OUTPUT, address, beats * 8, job_id);
      fork
        produce_write_stream(beats, last_mode);
        service_write_command(address, beats, b_fault_kind,
                              use_backpressure, observed_bursts);
      join
      if (observed_bursts != expected_bursts)
        fail("unexpected write burst count");
      collect_response(DMA_JOB_OUTPUT, expected_status, job_id);
    end
  endtask

  initial begin
    clk_i                  = 1'b0;
    rst_ni                 = 1'b0;
    dma_cmd_valid_i        = 1'b0;
    dma_cmd_i              = '0;
    dma_rsp_ready_i        = 1'b0;
    read_stream_ready_i    = 1'b0;
    write_stream_valid_i   = 1'b0;
    write_stream_data_i    = 64'b0;
    write_stream_strb_i    = 8'b0;
    write_stream_last_i    = 1'b0;
    m_axi_arready          = 1'b0;
    m_axi_rid              = 1'b0;
    m_axi_rdata            = 64'b0;
    m_axi_rresp            = AXI_OKAY;
    m_axi_rlast            = 1'b0;
    m_axi_rvalid           = 1'b0;
    m_axi_awready          = 1'b0;
    m_axi_wready           = 1'b0;
    m_axi_bid              = 1'b0;
    m_axi_bresp            = AXI_OKAY;
    m_axi_bvalid           = 1'b0;

    repeat (5) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;

    // Invalid byte counts are rejected without issuing any AXI address.
    send_command(DMA_JOB_INPUT, 64'h1000, 32'd0, 16'h0001);
    collect_response(DMA_JOB_INPUT, NPU_ERR_BAD_JOB_CFG, 16'h0001);
    send_command(DMA_JOB_OUTPUT, 64'h1000, 32'd12, 16'h0002);
    collect_response(DMA_JOB_OUTPUT, NPU_ERR_BAD_JOB_CFG, 16'h0002);

    // Successful reads: 1, 16 and 17 beats; then a 4 KiB 1+2 split.
    run_read_success(64'h0000_0000_0000_1000, 1, 1, 1'b0, 16'h0101);
    run_read_success(64'h0000_0000_0000_2000, 16, 1, 1'b1, 16'h0110);
    run_read_success(64'h0000_0000_0000_3000, 17, 2, 1'b1, 16'h0111);
    run_read_success(64'h0000_0000_0000_0ff8, 3, 2, 1'b1, 16'h0140);

    // Read endpoint and protocol faults.  RID+RRESP proves protocol priority.
    run_read_error(64'h4000, 1, RFAULT_RRESP,
                   NPU_ERR_AXI_READ, 16'h0201);
    run_read_error(64'h5000, 1, RFAULT_RID_AND_RESP,
                   NPU_ERR_AXI_PROTOCOL, 16'h0202);
    run_read_error(64'h6000, 2, RFAULT_EARLY_LAST,
                   NPU_ERR_AXI_PROTOCOL, 16'h0203);
    run_read_error(64'h7000, 1, RFAULT_MISSING_LAST,
                   NPU_ERR_AXI_PROTOCOL, 16'h0204);

    // Successful writes cover the same burst corners and independent AW/W
    // stalls.  The B driver explicitly checks no response exists before B.
    run_write_case(64'h8000, 1, 1, WLAST_GOOD, BFAULT_NONE,
                   NPU_ERR_NONE, 1'b0, 16'h0301);
    run_write_case(64'h9000, 16, 1, WLAST_GOOD, BFAULT_NONE,
                   NPU_ERR_NONE, 1'b1, 16'h0310);
    run_write_case(64'ha000, 17, 2, WLAST_GOOD, BFAULT_NONE,
                   NPU_ERR_NONE, 1'b1, 16'h0311);
    run_write_case(64'h0000_0000_0000_0ff8, 3, 2,
                   WLAST_GOOD, BFAULT_NONE, NPU_ERR_NONE,
                   1'b1, 16'h0340);

    // Internal command-level last, BRESP and BID error handling.
    run_write_case(64'hb000, 2, 1, WLAST_EARLY, BFAULT_NONE,
                   NPU_ERR_AXI_PROTOCOL, 1'b1, 16'h0401);
    run_write_case(64'hc000, 1, 1, WLAST_MISSING, BFAULT_NONE,
                   NPU_ERR_AXI_PROTOCOL, 1'b0, 16'h0402);
    run_write_case(64'hd000, 1, 1, WLAST_GOOD, BFAULT_BRESP,
                   NPU_ERR_AXI_WRITE, 1'b0, 16'h0403);
    run_write_case(64'he000, 1, 1, WLAST_GOOD, BFAULT_BID_AND_RESP,
                   NPU_ERR_AXI_PROTOCOL, 1'b0, 16'h0404);

    $display("npu_dma_tb PASS");
    $finish;
  end

endmodule
