`timescale 1ns/1ps

module abi2_kws_axi_top_smoke_tb;
  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

  logic clk_i;
  logic rst_ni;
  logic flush_i;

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

  logic irq_o;
  logic busy_o;
  logic [3:0] phase_o;

  logic        m_axi_arvalid;
  logic        m_axi_arready;
  logic [0:0]  m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0]  m_axi_rresp;
  logic        m_axi_rlast;
  logic        m_axi_rvalid;
  logic        m_axi_rready;
  logic        m_axi_awvalid;
  logic        m_axi_awready;
  logic        m_axi_wvalid;
  logic        m_axi_wready;
  logic [0:0]  m_axi_bid;
  logic [1:0]  m_axi_bresp;
  logic        m_axi_bvalid;
  logic        m_axi_bready;

  logic         macro_compute_ready_i;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i;
  logic         macro_acc_valid_i;
  logic         macro_global_ready_i;
  logic         macro_global_done_i;
  logic         macro_err_valid_i;
  logic [3:0]   macro_err_code_i;

  int unsigned checks;
  int unsigned payload_valid_cycles;

  abi2_kws_axi_top dut (
    .clk_i,
    .rst_ni,
    .flush_i,
    .s_axil_awaddr,
    .s_axil_awprot,
    .s_axil_awvalid,
    .s_axil_awready,
    .s_axil_wdata,
    .s_axil_wstrb,
    .s_axil_wvalid,
    .s_axil_wready,
    .s_axil_bresp,
    .s_axil_bvalid,
    .s_axil_bready,
    .s_axil_araddr,
    .s_axil_arprot,
    .s_axil_arvalid,
    .s_axil_arready,
    .s_axil_rdata,
    .s_axil_rresp,
    .s_axil_rvalid,
    .s_axil_rready,
    .irq_o,
    .busy_o,
    .phase_o,
    .m_axi_arid(),
    .m_axi_araddr(),
    .m_axi_arlen(),
    .m_axi_arsize(),
    .m_axi_arburst(),
    .m_axi_arlock(),
    .m_axi_arcache(),
    .m_axi_arprot(),
    .m_axi_arqos(),
    .m_axi_arvalid,
    .m_axi_arready,
    .m_axi_rid,
    .m_axi_rdata,
    .m_axi_rresp,
    .m_axi_rlast,
    .m_axi_rvalid,
    .m_axi_rready,
    .m_axi_awid(),
    .m_axi_awaddr(),
    .m_axi_awlen(),
    .m_axi_awsize(),
    .m_axi_awburst(),
    .m_axi_awlock(),
    .m_axi_awcache(),
    .m_axi_awprot(),
    .m_axi_awqos(),
    .m_axi_awvalid,
    .m_axi_awready,
    .m_axi_wdata(),
    .m_axi_wstrb(),
    .m_axi_wlast(),
    .m_axi_wvalid,
    .m_axi_wready,
    .m_axi_bid,
    .m_axi_bresp,
    .m_axi_bvalid,
    .m_axi_bready,
    .trace_exec_write_valid_o(),
    .trace_descriptor_index_o(),
    .trace_buffer_o(),
    .trace_lane_valid_o(),
    .trace_addr_o(),
    .trace_data_o(),
    .macro_cim_en_o(),
    .macro_cim_row_addr_o(),
    .macro_xin_o(),
    .macro_wsignd_cfg_o(),
    .macro_reuse_count_cfg_o(),
    .macro_compute_ready_i,
    .macro_acc_out_i,
    .macro_acc_valid_i,
    .macro_global_rw_en_o(),
    .macro_global_rw_mode_o(),
    .macro_global_row_addr_o(),
    .macro_global_wdata_o(),
    .macro_global_bwen_o(),
    .macro_global_ready_i,
    .macro_global_done_i,
    .macro_err_valid_i,
    .macro_err_code_i
  );

  always #5 clk_i = ~clk_i;

  always @(posedge clk_i) begin
    if (rst_ni && (m_axi_arvalid || m_axi_awvalid || m_axi_wvalid))
      payload_valid_cycles <= payload_valid_cycles + 1;
  end

  task automatic check(input logic condition, input string message);
    begin
      checks = checks + 1;
      if (condition !== 1'b1)
        $fatal(1, "abi2_kws_axi_top_smoke_tb check %0d failed: %s",
               checks, message);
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

  task automatic send_aw(input logic [11:0] address);
    int unsigned timeout;
    begin
      s_axil_awaddr  = address;
      s_axil_awprot  = 3'b000;
      s_axil_awvalid = 1'b1;
      timeout = 0;
      do begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 100)
          $fatal(1, "abi2_kws_axi_top_smoke_tb timed out on AXI-Lite AW");
      end while (!s_axil_awready);
      @(negedge clk_i);
      s_axil_awvalid = 1'b0;
    end
  endtask

  task automatic send_w(
    input logic [31:0] data,
    input logic [3:0] byte_enable
  );
    int unsigned timeout;
    begin
      s_axil_wdata  = data;
      s_axil_wstrb  = byte_enable;
      s_axil_wvalid = 1'b1;
      timeout = 0;
      do begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 100)
          $fatal(1, "abi2_kws_axi_top_smoke_tb timed out on AXI-Lite W");
      end while (!s_axil_wready);
      @(negedge clk_i);
      s_axil_wvalid = 1'b0;
    end
  endtask

  task automatic expect_b(input logic [1:0] expected_response);
    int unsigned timeout;
    begin
      timeout = 0;
      while (!s_axil_bvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 100)
          $fatal(1, "abi2_kws_axi_top_smoke_tb timed out on AXI-Lite B");
      end
      check(s_axil_bresp == expected_response,
            "AXI-Lite write returned an unexpected response");
      s_axil_bready = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      s_axil_bready = 1'b0;
    end
  endtask

  task automatic axil_write_aw_first(
    input logic [11:0] address,
    input logic [31:0] data,
    input logic [3:0] byte_enable,
    input logic [1:0] expected_response
  );
    begin
      send_aw(address);
      wait_cycles(2);
      check(!s_axil_bvalid, "write response preceded the independent W beat");
      check(s_axil_wready, "W channel was not independently ready after AW");
      send_w(data, byte_enable);
      expect_b(expected_response);
    end
  endtask

  task automatic axil_write_w_first(
    input logic [11:0] address,
    input logic [31:0] data,
    input logic [3:0] byte_enable,
    input logic [1:0] expected_response
  );
    begin
      send_w(data, byte_enable);
      wait_cycles(2);
      check(!s_axil_bvalid, "write response preceded the independent AW beat");
      check(s_axil_awready, "AW channel was not independently ready after W");
      send_aw(address);
      expect_b(expected_response);
    end
  endtask

  task automatic axil_read(
    input logic [11:0] address,
    input logic [31:0] expected_data,
    input logic [1:0] expected_response,
    input logic compare_data
  );
    int unsigned timeout;
    begin
      s_axil_araddr  = address;
      s_axil_arprot  = 3'b000;
      s_axil_arvalid = 1'b1;
      timeout = 0;
      do begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 100)
          $fatal(1, "abi2_kws_axi_top_smoke_tb timed out on AXI-Lite AR");
      end while (!s_axil_arready);
      @(negedge clk_i);
      s_axil_arvalid = 1'b0;

      timeout = 0;
      while (!s_axil_rvalid) begin
        @(negedge clk_i);
        timeout = timeout + 1;
        if (timeout > 100)
          $fatal(1, "abi2_kws_axi_top_smoke_tb timed out on AXI-Lite R");
      end
      check(s_axil_rresp == expected_response,
            "AXI-Lite read returned an unexpected response");
      if (compare_data)
        check(s_axil_rdata == expected_data,
              "AXI-Lite read returned unexpected data");
      s_axil_rready = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      s_axil_rready = 1'b0;
    end
  endtask

  initial begin
    clk_i                  = 1'b0;
    rst_ni                 = 1'b0;
    flush_i                = 1'b0;
    s_axil_awaddr          = 12'b0;
    s_axil_awprot          = 3'b0;
    s_axil_awvalid         = 1'b0;
    s_axil_wdata           = 32'b0;
    s_axil_wstrb           = 4'b0;
    s_axil_wvalid          = 1'b0;
    s_axil_bready          = 1'b0;
    s_axil_araddr          = 12'b0;
    s_axil_arprot          = 3'b0;
    s_axil_arvalid         = 1'b0;
    s_axil_rready          = 1'b0;
    m_axi_arready          = 1'b1;
    m_axi_rid              = 1'b0;
    m_axi_rdata            = 64'b0;
    m_axi_rresp            = AXI_RESP_OKAY;
    m_axi_rlast            = 1'b0;
    m_axi_rvalid           = 1'b0;
    m_axi_awready          = 1'b1;
    m_axi_wready           = 1'b1;
    m_axi_bid              = 1'b0;
    m_axi_bresp            = AXI_RESP_OKAY;
    m_axi_bvalid           = 1'b0;
    macro_compute_ready_i  = 1'b1;
    macro_acc_out_i        = 192'b0;
    macro_acc_valid_i      = 1'b0;
    macro_global_ready_i   = 1'b1;
    macro_global_done_i    = 1'b0;
    macro_err_valid_i      = 1'b0;
    macro_err_code_i       = 4'b0;
    checks                 = 0;
    payload_valid_cycles   = 0;

    repeat (4) @(posedge clk_i);
    @(negedge clk_i);
    check(!s_axil_awready && !s_axil_wready && !s_axil_arready,
          "AXI-Lite accepted traffic while reset was active");
    check(!s_axil_bvalid && !s_axil_rvalid,
          "AXI-Lite response was active during reset");
    check(!m_axi_arvalid && !m_axi_awvalid && !m_axi_wvalid,
          "payload AXI traffic was active during reset");
    check(!irq_o && !busy_o, "wrapper status was not quiescent during reset");

    rst_ni = 1'b1;
    wait_cycles(3);
    check(s_axil_awready && s_axil_wready && s_axil_arready,
          "AXI-Lite channels did not become ready after reset");
    check(!irq_o && !busy_o && (phase_o == 4'b0),
          "wrapper did not leave reset in its idle state");

    axil_read(12'h000, 32'h0200_0000, AXI_RESP_OKAY, 1'b1);

    // AW first proves the adapter can hold an address while waiting for W.
    axil_write_aw_first(12'h018, 32'h1122_3344, 4'b1111,
                        AXI_RESP_OKAY);
    axil_read(12'h018, 32'h1122_3344, AXI_RESP_OKAY, 1'b1);

    // W first plus a sparse byte enable covers independent capture and WSTRB.
    axil_write_w_first(12'h018, 32'haabb_ccdd, 4'b0101,
                       AXI_RESP_OKAY);
    axil_read(12'h018, 32'h11bb_33dd, AXI_RESP_OKAY, 1'b1);

    // Alignment, mapping, and register access policy each produce SLVERR.
    axil_read(12'h001, 32'b0, AXI_RESP_SLVERR, 1'b0);
    axil_read(12'h078, 32'b0, AXI_RESP_SLVERR, 1'b0);
    axil_write_aw_first(12'h000, 32'hffff_ffff, 4'b1111,
                        AXI_RESP_SLVERR);
    axil_read(12'h000, 32'h0200_0000, AXI_RESP_OKAY, 1'b1);
    axil_write_aw_first(12'h010, 32'h0000_0002, 4'b0001,
                        AXI_RESP_SLVERR);
    axil_write_w_first(12'h064, 32'h0000_0004, 4'b0001,
                       AXI_RESP_SLVERR);
    axil_read(12'h010, 32'b0, AXI_RESP_OKAY, 1'b1);
    axil_read(12'h064, 32'b0, AXI_RESP_OKAY, 1'b1);

    // START is a semantic write: without a published model and committed
    // 69-descriptor program it must fail locally and launch no payload AXI.
    axil_write_w_first(12'h004, 32'h0000_0001, 4'b0001,
                       AXI_RESP_SLVERR);
    wait_cycles(5);
    check(payload_valid_cycles == 0,
          "rejected START generated AXI payload traffic");
    check(!m_axi_arvalid && !m_axi_awvalid && !m_axi_wvalid,
          "AXI payload VALID remained active after rejected START");
    check(!irq_o && !busy_o,
          "rejected START changed interrupt or busy state");

    $display("abi2_kws_axi_top_smoke_tb PASS checks=%0d", checks);
    $finish;
  end

endmodule
