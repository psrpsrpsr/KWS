`timescale 1ns/1ps

module kws_npu_top_smoke_tb;

  import kws_npu_pkg::*;
  import kws_model_meta_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

  logic clk;
  logic rst_n;
  integer failures;
  integer master_valid_cycles;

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

  kws_npu_top u_dut (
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

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  task automatic axil_read(
    input logic [11:0] address,
    input logic [31:0] expected_data
  );
    logic [31:0] held_data;
    logic [1:0] held_resp;
    logic ar_hs;
    integer timeout;
    begin
      @(negedge clk);
      s_axil_araddr  = address;
      s_axil_arprot  = 3'b000;
      s_axil_arvalid = 1'b1;
      ar_hs = 1'b0;
      timeout = 0;
      while (!ar_hs && (timeout < 20)) begin
        @(posedge clk);
        ar_hs = s_axil_arvalid && s_axil_arready;
        timeout = timeout + 1;
      end
      check(ar_hs, "AXI-Lite read address timeout");
      @(negedge clk);
      s_axil_arvalid = 1'b0;

      timeout = 0;
      while (!s_axil_rvalid && (timeout < 20)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(s_axil_rvalid, "AXI-Lite read response timeout");
      held_data = s_axil_rdata;
      held_resp = s_axil_rresp;
      check((held_resp == AXI_RESP_OKAY) && (held_data == expected_data),
            "AXI-Lite read payload mismatch");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(s_axil_rvalid && (s_axil_rdata == held_data) &&
              (s_axil_rresp == held_resp),
              "AXI-Lite read response changed under backpressure");
      end
      @(negedge clk);
      s_axil_rready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_rready = 1'b0;
    end
  endtask

  task automatic axil_write(
    input logic [11:0] address,
    input logic [31:0] data,
    input logic [1:0] expected_resp
  );
    logic aw_hs;
    logic w_hs;
    logic aw_now;
    logic w_now;
    logic [1:0] held_resp;
    integer timeout;
    begin
      @(negedge clk);
      s_axil_awaddr  = address;
      s_axil_awprot  = 3'b000;
      s_axil_awvalid = 1'b1;
      s_axil_wdata   = data;
      s_axil_wstrb   = 4'hf;
      s_axil_wvalid  = 1'b1;
      aw_hs = 1'b0;
      w_hs  = 1'b0;
      timeout = 0;
      while (!(aw_hs && w_hs) && (timeout < 20)) begin
        @(posedge clk);
        aw_now = s_axil_awvalid && s_axil_awready;
        w_now  = s_axil_wvalid && s_axil_wready;
        aw_hs = aw_hs || aw_now;
        w_hs  = w_hs  || w_now;
        @(negedge clk);
        if (aw_now) s_axil_awvalid = 1'b0;
        if (w_now)  s_axil_wvalid  = 1'b0;
        timeout = timeout + 1;
      end
      check(aw_hs && w_hs, "AXI-Lite write request timeout");

      timeout = 0;
      while (!s_axil_bvalid && (timeout < 20)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(s_axil_bvalid, "AXI-Lite write response timeout");
      held_resp = s_axil_bresp;
      check(held_resp == expected_resp, "AXI-Lite BRESP mismatch");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(s_axil_bvalid && (s_axil_bresp == held_resp),
              "AXI-Lite write response changed under backpressure");
      end
      @(negedge clk);
      s_axil_bready = 1'b1;
      @(posedge clk);
      #1;
      s_axil_bready = 1'b0;
    end
  endtask

  // Random ready is deliberately unrelated between channels. No-model START
  // must never make any master valid depend on these values.
  always @(negedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_axi_arready <= 1'b0;
      m_axi_awready <= 1'b0;
      m_axi_wready  <= 1'b0;
    end else begin
      m_axi_arready <= $urandom_range(0, 1);
      m_axi_awready <= $urandom_range(0, 1);
      m_axi_wready  <= $urandom_range(0, 1);
    end
  end

  always @(posedge clk) begin
    if ((m_axi_arvalid !== 1'b0) || (m_axi_awvalid !== 1'b0) ||
        (m_axi_wvalid !== 1'b0)) begin
      master_valid_cycles = master_valid_cycles + 1;
      $error("AXI master became active without a valid model");
      failures = failures + 1;
    end
    if (!rst_n) begin
      if ((s_axil_bvalid !== 1'b0) || (s_axil_rvalid !== 1'b0) ||
          (irq !== 1'b0)) begin
        $error("AXI-Lite valid or IRQ was nonzero during asynchronous reset");
        failures = failures + 1;
      end
    end
  end

  initial begin
    logic [31:0] expected_model_info;

    clk                 = 1'b0;
    rst_n               = 1'b0;
    failures            = 0;
    master_valid_cycles = 0;

    s_axil_awaddr       = '0;
    s_axil_awprot       = '0;
    s_axil_awvalid      = 1'b0;
    s_axil_wdata        = '0;
    s_axil_wstrb        = '0;
    s_axil_wvalid       = 1'b0;
    s_axil_bready       = 1'b0;
    s_axil_araddr       = '0;
    s_axil_arprot       = '0;
    s_axil_arvalid      = 1'b0;
    s_axil_rready       = 1'b0;

    m_axi_rid           = '0;
    m_axi_rdata         = '0;
    m_axi_rresp         = AXI_RESP_OKAY;
    m_axi_rlast         = 1'b0;
    m_axi_rvalid        = 1'b0;
    m_axi_bid           = '0;
    m_axi_bresp         = AXI_RESP_OKAY;
    m_axi_bvalid        = 1'b0;

    // Asynchronous assertion must immediately clear all externally visible
    // valids/IRQ. Hold it across several unrelated clock edges.
    #1;
    check((s_axil_bvalid == 0) && (s_axil_rvalid == 0) &&
          (m_axi_arvalid == 0) && (m_axi_awvalid == 0) &&
          (m_axi_wvalid == 0) && (irq == 0),
          "asynchronous reset did not clear external valids");
    repeat (4) @(posedge clk);

    // Deassertion is synchronized by two flops. The core reset must remain low
    // for the first rising edge and become high only after the second.
    @(negedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    #1;
    check(u_dut.core_rst_ni == 1'b0,
          "core reset released before the first synchronizer stage");
    @(posedge clk);
    #1;
    check(u_dut.core_rst_ni == 1'b1,
          "core reset did not release after two rising edges");
    repeat (2) @(posedge clk);

    expected_model_info = '0;
    expected_model_info[7:0]   = DESC_COUNT;
    expected_model_info[11:8]  = NFU_CLUSTERS;
    expected_model_info[15:12] = NFU_LANES;
    expected_model_info[23:16] = MODEL_PROFILE;
    check(MODEL_IMAGE_VALID == 1'b0,
          "smoke test requires the default invalid model image");

    axil_read(8'h00, NPU_VERSION);
    axil_read(8'h38, expected_model_info);

    // Make all address prerequisites legal so the rejected START is
    // attributable specifically to MODEL_IMAGE_VALID=0.
    axil_write(8'h18, 32'h0000_1000, AXI_RESP_OKAY);
    axil_write(8'h20, 32'h0000_2000, AXI_RESP_OKAY);
    axil_write(8'h04, 32'h0000_0001, AXI_RESP_SLVERR);

    // Rejected START must not pulse the sequencer or launch DMA. Exercise many
    // unrelated ready combinations after the write response.
    repeat (80) begin
      @(posedge clk);
      #1;
      check(!u_dut.start_pulse && !u_dut.sequencer_busy,
            "rejected START reached the sequencer");
      check(!irq, "rejected START raised IRQ");
    end
    check(master_valid_cycles == 0,
          "AXI master issued traffic for an invalid model image");

    if (failures == 0) begin
      $display("PASS: kws_npu_top default-image smoke test");
      $finish;
    end
    $fatal(1, "FAIL: %0d smoke checks failed", failures);
  end

endmodule
