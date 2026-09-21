`timescale 1ns/1ps

module abi2_axi_dma_tb;
  import abi2_runtime_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

  logic clk_i;
  logic rst_ni;
  logic flush_i;

  logic        job_valid_i;
  logic        job_ready_o;
  logic [63:0] job_input_addr_i;
  logic [63:0] job_output_addr_i;
  logic        abort_i;
  logic        core_completion_valid_i;
  logic        core_completion_success_i;

  logic        input_valid_o;
  logic        input_ready_i;
  logic [63:0] input_data_o;
  logic [7:0]  input_keep_o;
  logic        input_last_o;

  logic        output_valid_i;
  logic        output_ready_o;
  logic [63:0] output_data_i;
  logic [7:0]  output_keep_i;
  logic        output_last_i;

  logic                  result_valid_o;
  logic                  result_ready_i;
  abi2_runtime_error_t   result_error_o;
  logic [63:0]           result_error_address_o;
  logic                  transport_abort_o;
  logic                  busy_o;
  logic                  axi_outstanding_o;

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

  int unsigned checks;
  int unsigned input_beats_seen;
  int unsigned write_beats_seen;

  abi2_axi_dma #(
    .INPUT_BYTES_P  (24),
    .OUTPUT_BYTES_P (16)
  ) dut (
    .clk_i,
    .rst_ni,
    .flush_i,
    .job_valid_i,
    .job_ready_o,
    .job_input_addr_i,
    .job_output_addr_i,
    .abort_i,
    .core_completion_valid_i,
    .core_completion_success_i,
    .input_valid_o,
    .input_ready_i,
    .input_data_o,
    .input_keep_o,
    .input_last_o,
    .output_valid_i,
    .output_ready_o,
    .output_data_i,
    .output_keep_i,
    .output_last_i,
    .result_valid_o,
    .result_ready_i,
    .result_error_o,
    .result_error_address_o,
    .transport_abort_o,
    .busy_o,
    .axi_outstanding_o,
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

  task automatic check(input logic condition, input string message);
    begin
      checks = checks + 1;
      if (condition !== 1'b1)
        $fatal(1, "abi2_axi_dma_tb check %0d failed: %s", checks, message);
    end
  endtask

  task automatic wait_cycles(input int unsigned count);
    int unsigned index;
    begin
      for (index = 0; index < count; index = index + 1)
        @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_job_ready;
    int unsigned timeout;
    begin
      timeout = 0;
      while (!job_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for job_ready_o");
      end
    end
  endtask

  task automatic launch_job(
    input logic [63:0] input_address,
    input logic [63:0] output_address
  );
    begin
      wait_for_job_ready();
      job_input_addr_i  = input_address;
      job_output_addr_i = output_address;
      job_valid_i       = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      job_valid_i = 1'b0;
      check(busy_o, "DMA did not become busy after accepting a job");
    end
  endtask

  task automatic expect_ar(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_arvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for ARVALID");
      end
      check(m_axi_araddr == expected_address, "unexpected AXI read address");
      check(m_axi_arlen == expected_len, "unexpected AXI read burst length");
      check(m_axi_arid == 1'b0, "read ID must be zero");
      check(m_axi_arsize == 3'd3, "read beat size must be 64 bits");
      check(m_axi_arburst == 2'b01, "read burst must be INCR");
      check(!m_axi_arlock, "read LOCK must be low");
      check(m_axi_arcache == 4'b0011, "read CACHE attributes changed");
      check(m_axi_arprot == 3'b000, "read PROT attributes changed");
      check(m_axi_arqos == 4'b0000, "read QOS attributes changed");
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_stalled_ar;
    int unsigned timeout;
    begin
      check(!m_axi_arready,
            "AR stability helper requires ARREADY backpressure");
      timeout = 0;
      while (!m_axi_arvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for stalled ARVALID");
      end
    end
  endtask

  task automatic check_ar_held(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    begin
      check(m_axi_arvalid, "ARVALID was withdrawn under backpressure");
      check(m_axi_araddr == expected_address,
            "ARADDR changed under backpressure");
      check(m_axi_arlen == expected_len, "ARLEN changed under backpressure");
      check(m_axi_arid == 1'b0 && m_axi_arsize == 3'd3 &&
            m_axi_arburst == 2'b01 && !m_axi_arlock &&
            m_axi_arcache == 4'b0011 && m_axi_arprot == 3'b000 &&
            m_axi_arqos == 4'b0000,
            "AR sideband payload changed under backpressure");
    end
  endtask

  task automatic send_r_beat(
    input logic [63:0] data,
    input logic [1:0] response,
    input logic last,
    input logic expect_forward,
    input logic expect_command_last
  );
    int unsigned timeout;
    begin
      m_axi_rid    = 1'b0;
      m_axi_rdata  = data;
      m_axi_rresp  = response;
      m_axi_rlast  = last;
      m_axi_rvalid = 1'b1;
      #1;
      timeout = 0;
      while (!m_axi_rready) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for RREADY");
      end
      check(input_valid_o == expect_forward,
            "read beat forwarding decision was incorrect");
      if (expect_forward) begin
        check(input_data_o == data, "forwarded input data changed");
        check(input_keep_o == 8'hff, "forwarded input keep was not full-width");
        check(input_last_o == expect_command_last,
              "forwarded input command LAST was incorrect");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      m_axi_rvalid = 1'b0;
      m_axi_rlast  = 1'b0;
      if (expect_forward)
        input_beats_seen = input_beats_seen + 1;
    end
  endtask

  task automatic expect_aw(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_awvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for AWVALID");
      end
      check(m_axi_awaddr == expected_address, "unexpected AXI write address");
      check(m_axi_awlen == expected_len, "unexpected AXI write burst length");
      check(m_axi_awid == 1'b0, "write ID must be zero");
      check(m_axi_awsize == 3'd3, "write beat size must be 64 bits");
      check(m_axi_awburst == 2'b01, "write burst must be INCR");
      check(!m_axi_awlock, "write LOCK must be low");
      check(m_axi_awcache == 4'b0011, "write CACHE attributes changed");
      check(m_axi_awprot == 3'b000, "write PROT attributes changed");
      check(m_axi_awqos == 4'b0000, "write QOS attributes changed");
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic wait_for_stalled_aw;
    int unsigned timeout;
    begin
      check(!m_axi_awready,
            "AW stability helper requires AWREADY backpressure");
      timeout = 0;
      while (!m_axi_awvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for stalled AWVALID");
      end
    end
  endtask

  task automatic check_aw_held(
    input logic [63:0] expected_address,
    input logic [7:0] expected_len
  );
    begin
      check(m_axi_awvalid, "AWVALID was withdrawn under backpressure");
      check(m_axi_awaddr == expected_address,
            "AWADDR changed under backpressure");
      check(m_axi_awlen == expected_len, "AWLEN changed under backpressure");
      check(m_axi_awid == 1'b0 && m_axi_awsize == 3'd3 &&
            m_axi_awburst == 2'b01 && !m_axi_awlock &&
            m_axi_awcache == 4'b0011 && m_axi_awprot == 3'b000 &&
            m_axi_awqos == 4'b0000,
            "AW sideband payload changed under backpressure");
    end
  endtask

  task automatic check_w_held(
    input logic [63:0] expected_data,
    input logic [7:0] expected_strb,
    input logic expected_last
  );
    begin
      check(m_axi_wvalid, "WVALID was withdrawn under backpressure");
      check(m_axi_wdata == expected_data, "WDATA changed under backpressure");
      check(m_axi_wstrb == expected_strb,
            "WSTRB changed under backpressure");
      check(m_axi_wlast == expected_last,
            "WLAST changed under backpressure");
    end
  endtask

  task automatic expect_padding_w(input logic expected_last);
    int unsigned timeout;
    begin
      timeout = 0;
      while (!m_axi_wvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for cancel padding W");
      end
      check_w_held(64'b0, 8'b0, expected_last);
      @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  task automatic drop_output_beat(
    input logic [63:0] data,
    input logic command_last
  );
    int unsigned timeout;
    begin
      output_data_i  = data;
      output_keep_i  = 8'hff;
      output_last_i  = command_last;
      output_valid_i = 1'b1;
      #1;
      timeout = 0;
      while (!output_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out draining core output");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      output_valid_i = 1'b0;
      output_last_i  = 1'b0;
    end
  endtask

  task automatic send_output_beat(
    input logic [63:0] data,
    input logic command_last,
    input logic burst_last
  );
    int unsigned timeout;
    begin
      output_data_i  = data;
      output_keep_i  = 8'hff;
      output_last_i  = command_last;
      output_valid_i = 1'b1;
      #1;
      timeout = 0;
      while (!output_ready_o) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for output_ready_o");
      end
      // The bridge first accepts the core beat into a holding register, then
      // presents a stable AXI W payload independently of WREADY.
      @(posedge clk_i);
      @(negedge clk_i);
      output_valid_i = 1'b0;
      output_last_i  = 1'b0;
      timeout = 0;
      while (!m_axi_wvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for WVALID");
      end
      check(m_axi_wdata == data, "AXI WDATA changed core output data");
      check(m_axi_wstrb == 8'hff, "AXI WSTRB must cover a full 64-bit beat");
      check(m_axi_wlast == burst_last, "AXI WLAST did not match burst boundary");
      @(posedge clk_i);
      @(negedge clk_i);
      write_beats_seen = write_beats_seen + 1;
    end
  endtask

  task automatic send_b(input logic [1:0] response);
    int unsigned timeout;
    begin
      m_axi_bid    = 1'b0;
      m_axi_bresp  = response;
      m_axi_bvalid = 1'b1;
      timeout = 0;
      while (!m_axi_bready) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 50)
          $fatal(1, "abi2_axi_dma_tb timed out waiting for BREADY");
      end
      @(posedge clk_i);
      @(negedge clk_i);
      m_axi_bvalid = 1'b0;
    end
  endtask

  task automatic consume_result;
    begin
      result_ready_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      result_ready_i = 1'b0;
      check(!result_valid_o, "result did not retire after ready handshake");
    end
  endtask

  initial begin
    clk_i                    = 1'b0;
    rst_ni                   = 1'b0;
    flush_i                  = 1'b0;
    job_valid_i              = 1'b0;
    job_input_addr_i         = 64'b0;
    job_output_addr_i        = 64'b0;
    abort_i                  = 1'b0;
    core_completion_valid_i  = 1'b0;
    core_completion_success_i = 1'b1;
    input_ready_i            = 1'b1;
    output_valid_i           = 1'b0;
    output_data_i            = 64'b0;
    output_keep_i            = 8'hff;
    output_last_i            = 1'b0;
    result_ready_i           = 1'b0;
    m_axi_arready            = 1'b1;
    m_axi_rid                = 1'b0;
    m_axi_rdata              = 64'b0;
    m_axi_rresp              = AXI_RESP_OKAY;
    m_axi_rlast              = 1'b0;
    m_axi_rvalid             = 1'b0;
    m_axi_awready            = 1'b1;
    m_axi_wready             = 1'b1;
    m_axi_bid                = 1'b0;
    m_axi_bresp              = AXI_RESP_OKAY;
    m_axi_bvalid             = 1'b0;
    checks                   = 0;
    input_beats_seen         = 0;
    write_beats_seen         = 0;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    check(!job_ready_o, "job_ready_o asserted while reset was active");
    rst_ni = 1'b1;
    wait_cycles(2);
    check(job_ready_o, "job_ready_o did not assert after reset");
    check(!busy_o && !axi_outstanding_o && !result_valid_o,
          "DMA was not quiescent after reset");

    // Three input beats at ...0ff8 must split into a one-beat burst followed
    // by a two-beat burst.  Two output beats at ...1ff8 split 1+1 as well.
    launch_job(64'h0000_0000_0000_0ff8, 64'h0000_0000_0000_1ff8);
    expect_ar(64'h0000_0000_0000_0ff8, 8'd0);
    send_r_beat(64'h1111_1111_1111_1111, AXI_RESP_OKAY,
                1'b1, 1'b1, 1'b0);
    expect_ar(64'h0000_0000_0000_1000, 8'd1);
    send_r_beat(64'h2222_2222_2222_2222, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'h3333_3333_3333_3333, AXI_RESP_OKAY,
                1'b1, 1'b1, 1'b1);
    check(input_beats_seen == 3, "not all input beats reached the core stream");

    output_data_i  = 64'h0123_4567_89ab_cdef;
    output_keep_i  = 8'hff;
    output_last_i  = 1'b0;
    output_valid_i = 1'b1;
    expect_aw(64'h0000_0000_0000_1ff8, 8'd0);
    send_output_beat(64'h0123_4567_89ab_cdef, 1'b0, 1'b1);
    send_b(AXI_RESP_OKAY);

    output_data_i  = 64'h0000_0000_7654_3210;
    output_keep_i  = 8'hff;
    output_last_i  = 1'b1;
    output_valid_i = 1'b1;
    expect_aw(64'h0000_0000_0000_2000, 8'd0);
    send_output_beat(64'h0000_0000_7654_3210, 1'b1, 1'b1);
    core_completion_valid_i = 1'b1;

    // No architectural result may be visible while the final write response
    // remains outstanding, even though the core has completed its last beat.
    wait_cycles(3);
    check(!result_valid_o, "result appeared before the final AXI B response");
    check(axi_outstanding_o, "final write response was not tracked outstanding");
    send_b(AXI_RESP_OKAY);
    check(result_valid_o, "successful result did not follow the final B response");
    check(result_error_o.error_class == ABI2_RUNTIME_ERROR_NONE,
          "successful transfer reported a runtime error");
    check(result_error_address_o == 64'b0,
          "successful transfer reported a nonzero error address");
    check(!transport_abort_o, "successful transfer requested transport abort");
    check(write_beats_seen == 2, "output stream did not write exactly two beats");
    core_completion_valid_i = 1'b0;
    consume_result();

    // Inject an RRESP error.  The first bad beat is not forwarded, the rest
    // of the already accepted burst is drained, and the held result reports
    // both a protocol class and the failing byte address.
    input_beats_seen = 0;
    launch_job(64'h0000_0000_0000_3000, 64'h0000_0000_0000_4000);
    expect_ar(64'h0000_0000_0000_3000, 8'd2);
    send_r_beat(64'hdead_beef_dead_beef, AXI_RESP_SLVERR,
                1'b0, 1'b0, 1'b0);
    send_r_beat(64'haaaa_bbbb_cccc_dddd, AXI_RESP_OKAY,
                1'b0, 1'b0, 1'b0);
    input_ready_i = 1'b0;
    send_r_beat(64'h0123_0123_0123_0123, AXI_RESP_OKAY,
                1'b1, 1'b0, 1'b0);
    #1;
    check(input_valid_o && input_last_o && (input_keep_o == 8'b0) &&
          (input_data_o == 64'b0),
          "RRESP cancellation did not emit an in-band empty LAST beat");
    // Model the real core abort path: child_flush resets the input loader,
    // input_ready_i never comes back, and the core instead publishes a held
    // ABORTED completion.  DMA must use that completion to leave the synthetic
    // empty-LAST state or the top-level core/DMA result join deadlocks.
    core_completion_success_i = 1'b0;
    core_completion_valid_i   = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(result_valid_o,
          "RRESP error deadlocked after the core input loader stopped ready");
    check(result_error_o.error_class == ABI2_RUNTIME_ERROR_PROTOCOL,
          "RRESP error used the wrong runtime error class");
    check(result_error_o.detail == 8'h13,
          "RRESP error used the wrong diagnostic detail");
    check(result_error_address_o == 64'h0000_0000_0000_3000,
          "RRESP error address did not identify the bad beat");
    check(transport_abort_o, "RRESP error did not request core transport abort");
    check(input_beats_seen == 0, "bad/drained read data leaked to the core stream");
    check(!m_axi_awvalid && !m_axi_wvalid,
          "RRESP failure unexpectedly launched output traffic");

    // Verify that result payload remains stable under backpressure.
    wait_cycles(3);
    check(result_valid_o, "error result was not held under backpressure");
    check(result_error_o.detail == 8'h13 &&
          result_error_address_o == 64'h0000_0000_0000_3000,
          "error result payload changed under backpressure");
    consume_result();
    core_completion_valid_i   = 1'b0;
    core_completion_success_i = 1'b1;
    input_ready_i             = 1'b1;
    check(job_ready_o, "DMA did not return to idle after error result retirement");

    // AR must remain asserted with an invariant command once presented.  A
    // one-cycle abort while ARREADY is low may mark the command cancelled,
    // but it cannot revoke or mutate the already visible AXI request.
    m_axi_arready = 1'b0;
    launch_job(64'h0000_0000_0000_5000, 64'h0000_0000_0000_6000);
    wait_for_stalled_ar();
    check_ar_held(64'h0000_0000_0000_5000, 8'd2);
    wait_cycles(2);
    check_ar_held(64'h0000_0000_0000_5000, 8'd2);
    abort_i = 1'b1;
    wait_cycles(1);
    check_ar_held(64'h0000_0000_0000_5000, 8'd2);
    abort_i = 1'b0;
    wait_cycles(2);
    check_ar_held(64'h0000_0000_0000_5000, 8'd2);
    m_axi_arready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(!m_axi_arvalid, "ARVALID did not retire after its delayed handshake");

    send_r_beat(64'h5000_0000_0000_0001, AXI_RESP_OKAY,
                1'b0, 1'b0, 1'b0);
    send_r_beat(64'h5000_0000_0000_0002, AXI_RESP_OKAY,
                1'b0, 1'b0, 1'b0);
    input_ready_i = 1'b0;
    send_r_beat(64'h5000_0000_0000_0003, AXI_RESP_OKAY,
                1'b1, 1'b0, 1'b0);
    #1;
    check(input_valid_o && input_last_o && (input_keep_o == 8'b0),
          "AR-aborted read did not close the core input frame");
    input_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(result_valid_o, "AR-aborted transfer did not terminate");
    check(result_error_o.error_class == ABI2_RUNTIME_ERROR_NONE,
          "software abort was incorrectly reported as an AXI error");
    consume_result();

    // Exercise the equivalent rule on AW.  Abort is sampled only after the
    // address has been presented and held through multiple stalled cycles.
    launch_job(64'h0000_0000_0000_7000, 64'h0000_0000_0000_8000);
    expect_ar(64'h0000_0000_0000_7000, 8'd2);
    send_r_beat(64'h7000_0000_0000_0001, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'h7000_0000_0000_0002, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'h7000_0000_0000_0003, AXI_RESP_OKAY,
                1'b1, 1'b1, 1'b1);
    m_axi_awready = 1'b0;
    output_data_i  = 64'h8000_1111_2222_3333;
    output_keep_i  = 8'hff;
    output_last_i  = 1'b0;
    output_valid_i = 1'b1;
    wait_for_stalled_aw();
    check_aw_held(64'h0000_0000_0000_8000, 8'd1);
    wait_cycles(2);
    check_aw_held(64'h0000_0000_0000_8000, 8'd1);
    abort_i = 1'b1;
    wait_cycles(1);
    check_aw_held(64'h0000_0000_0000_8000, 8'd1);
    abort_i = 1'b0;
    wait_cycles(2);
    check_aw_held(64'h0000_0000_0000_8000, 8'd1);
    m_axi_awready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(!m_axi_awvalid, "AWVALID did not retire after its delayed handshake");

    // The accepted address burst is closed with two zero-strobe padding beats;
    // the unconsumed core frame is then drained locally.
    expect_padding_w(1'b0);
    expect_padding_w(1'b1);
    send_b(AXI_RESP_OKAY);
    drop_output_beat(64'h8000_1111_2222_3333, 1'b0);
    drop_output_beat(64'h0000_0000_8000_4444, 1'b1);
    check(result_valid_o, "AW-aborted transfer did not terminate");
    check(result_error_o.error_class == ABI2_RUNTIME_ERROR_NONE,
          "AW abort without a bus fault reported an AXI error");
    consume_result();

    // Finally capture a real core beat, stall WREADY, then abort.  The bridge
    // must hold the original data/strobes/last rather than changing the live
    // W payload to its cancellation padding.  BRESP then supplies the actual
    // architectural transport error for this job.
    launch_job(64'h0000_0000_0000_9000, 64'h0000_0000_0000_a000);
    expect_ar(64'h0000_0000_0000_9000, 8'd2);
    send_r_beat(64'h9000_0000_0000_0001, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'h9000_0000_0000_0002, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'h9000_0000_0000_0003, AXI_RESP_OKAY,
                1'b1, 1'b1, 1'b1);
    m_axi_wready  = 1'b0;
    output_data_i  = 64'ha5a5_5a5a_1234_5678;
    output_keep_i  = 8'hff;
    output_last_i  = 1'b0;
    output_valid_i = 1'b1;
    expect_aw(64'h0000_0000_0000_a000, 8'd1);
    check(output_ready_o, "core output was not ready for W holding register");
    @(posedge clk_i);
    @(negedge clk_i);
    output_valid_i = 1'b0;
    output_last_i  = 1'b0;
    #1;
    check_w_held(64'ha5a5_5a5a_1234_5678, 8'hff, 1'b0);
    wait_cycles(2);
    check_w_held(64'ha5a5_5a5a_1234_5678, 8'hff, 1'b0);
    abort_i = 1'b1;
    wait_cycles(1);
    check_w_held(64'ha5a5_5a5a_1234_5678, 8'hff, 1'b0);
    abort_i = 1'b0;
    wait_cycles(2);
    check_w_held(64'ha5a5_5a5a_1234_5678, 8'hff, 1'b0);
    m_axi_wready = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(!m_axi_wvalid,
          "held W beat did not retire after its delayed handshake");
    expect_padding_w(1'b1);
    send_b(AXI_RESP_SLVERR);
    drop_output_beat(64'h0000_0000_a000_2222, 1'b1);

    check(result_valid_o, "BRESP error did not produce a held result");
    check(result_error_o.error_class == ABI2_RUNTIME_ERROR_PROTOCOL,
          "BRESP error used the wrong runtime error class");
    check(result_error_o.detail == 8'h25,
          "BRESP error used the wrong diagnostic detail");
    check(result_error_address_o == 64'h0000_0000_0000_a000,
          "BRESP error address did not identify the failed AW command");
    check(transport_abort_o,
          "BRESP error did not request core transport abort");
    wait_cycles(3);
    check(result_valid_o &&
          (result_error_o.error_class == ABI2_RUNTIME_ERROR_PROTOCOL) &&
          (result_error_o.detail == 8'h25) &&
          (result_error_address_o == 64'h0000_0000_0000_a000),
          "BRESP result payload changed under backpressure");
    consume_result();
    check(job_ready_o,
          "DMA did not return to idle after BRESP result retirement");

    // A missing RLAST on the programmed final beat poisons the read channel.
    // The error may be reported once, but no new job is accepted until a
    // late boundary (or common-domain hard flush) resolves the old transfer.
    input_beats_seen = 0;
    launch_job(64'h0000_0000_0000_b000, 64'h0000_0000_0000_c000);
    expect_ar(64'h0000_0000_0000_b000, 8'd2);
    send_r_beat(64'hb000_0000_0000_0001, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    send_r_beat(64'hb000_0000_0000_0002, AXI_RESP_OKAY,
                1'b0, 1'b1, 1'b0);
    input_ready_i = 1'b0;
    send_r_beat(64'hb000_0000_0000_0003, AXI_RESP_OKAY,
                1'b0, 1'b0, 1'b0);
    #1;
    check(input_valid_o && input_last_o && (input_keep_o == 8'b0),
          "missing RLAST did not terminate the core input frame");
    input_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    check(result_valid_o && busy_o && axi_outstanding_o && !job_ready_o,
          "missing RLAST did not enter reportable poisoned drain");
    check((result_error_o.error_class == ABI2_RUNTIME_ERROR_PROTOCOL) &&
          (result_error_o.detail == 8'h12) &&
          (result_error_address_o == 64'h0000_0000_0000_b010),
          "missing RLAST reported the wrong held error payload");
    result_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    result_ready_i = 1'b0;
    check(!result_valid_o && busy_o && axi_outstanding_o && !job_ready_o &&
          m_axi_rready,
          "poisoned read allowed restart after reporting its result");

    m_axi_rdata  = 64'hb000_0000_0000_0004;
    m_axi_rresp  = AXI_RESP_OKAY;
    m_axi_rlast  = 1'b1;
    m_axi_rvalid = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    m_axi_rvalid = 1'b0;
    m_axi_rlast  = 1'b0;
    check(job_ready_o && !busy_o && !axi_outstanding_o &&
          !result_valid_o && !transport_abort_o,
          "late RLAST did not release the poisoned read channel");
    check(input_beats_seen == 2,
          "missing/late RLAST data leaked into the core input stream");

    $display("abi2_axi_dma_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
