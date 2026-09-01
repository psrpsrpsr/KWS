`timescale 1ns/1ps

// AXI4-Lite slave to the protocol-neutral KWS-NPU configuration channel.
//
// The adapter deliberately owns every AXI-specific rule (independent AW/W
// arrival, B/R response holding and SLVERR encoding).  The configuration core
// sees one request and one response channel and therefore can be reused behind
// an APB adapter without duplicating the architectural register semantics.
module npu_axil_adapter #(
  parameter int unsigned ADDR_W = 12
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic [ADDR_W-1:0]      s_axil_awaddr,
  input  logic [2:0]             s_axil_awprot,
  input  logic                   s_axil_awvalid,
  output logic                   s_axil_awready,
  input  logic [31:0]            s_axil_wdata,
  input  logic [3:0]             s_axil_wstrb,
  input  logic                   s_axil_wvalid,
  output logic                   s_axil_wready,
  output logic [1:0]             s_axil_bresp,
  output logic                   s_axil_bvalid,
  input  logic                   s_axil_bready,

  input  logic [ADDR_W-1:0]      s_axil_araddr,
  input  logic [2:0]             s_axil_arprot,
  input  logic                   s_axil_arvalid,
  output logic                   s_axil_arready,
  output logic [31:0]            s_axil_rdata,
  output logic [1:0]             s_axil_rresp,
  output logic                   s_axil_rvalid,
  input  logic                   s_axil_rready,

  output logic                   cfg_req_valid_o,
  input  logic                   cfg_req_ready_i,
  output logic                   cfg_req_write_o,
  output logic [ADDR_W-1:0]      cfg_req_addr_o,
  output logic [31:0]            cfg_req_wdata_o,
  output logic [3:0]             cfg_req_wstrb_o,

  input  logic                   cfg_rsp_valid_i,
  output logic                   cfg_rsp_ready_o,
  input  logic [31:0]            cfg_rsp_rdata_i,
  input  logic                   cfg_rsp_error_i
);
  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

  logic                  aw_pending_q;
  logic [ADDR_W-1:0]     awaddr_q;
  logic                  w_pending_q;
  logic [31:0]           wdata_q;
  logic [3:0]            wstrb_q;
  logic                  ar_pending_q;
  logic [ADDR_W-1:0]     araddr_q;

  logic                  req_inflight_q;
  logic                  req_inflight_write_q;
  logic                  choose_write;
  logic                  choose_read;

  // PROT is intentionally not interpreted by this NPU-local adapter.  System
  // security/firewall policy belongs to the SoC interconnect around the IP.
  logic [2:0] unused_prot;
  assign unused_prot = s_axil_awprot ^ s_axil_arprot;

  initial begin
    if (ADDR_W < 12) begin
      $fatal(1, "npu_axil_adapter requires at least a 4-KiB (12-bit) aperture");
    end
  end

  // Once a neutral request is being presented, freeze all AXI capture slots
  // until that request handshakes.  Otherwise a late W beat could turn a
  // stalled read request into a write and violate VALID/payload stability.
  assign s_axil_awready = rst_ni && !aw_pending_q && !req_inflight_q &&
                          !s_axil_bvalid && !cfg_req_valid_o;
  assign s_axil_wready  = rst_ni && !w_pending_q && !req_inflight_q &&
                          !s_axil_bvalid && !cfg_req_valid_o;
  assign s_axil_arready = rst_ni && !ar_pending_q && !req_inflight_q &&
                          !s_axil_rvalid && !cfg_req_valid_o;

  // A complete write receives priority over a buffered read.  Once VALID is
  // asserted, all payload fields derive only from holding registers and remain
  // stable until the configuration core accepts them.
  assign choose_write   = aw_pending_q && w_pending_q;
  assign choose_read    = ar_pending_q && !choose_write;
  assign cfg_req_valid_o = !req_inflight_q && !s_axil_bvalid &&
                           !s_axil_rvalid && (choose_write || choose_read);
  assign cfg_req_write_o = choose_write;
  assign cfg_req_addr_o  = choose_write ? awaddr_q : araddr_q;
  assign cfg_req_wdata_o = choose_write ? wdata_q : 32'b0;
  assign cfg_req_wstrb_o = choose_write ? wstrb_q : 4'b0;

  // Only the response type belonging to the outstanding request may consume
  // the neutral response.  There is one outstanding neutral transaction.
  assign cfg_rsp_ready_o = req_inflight_q &&
                           (req_inflight_write_q ? !s_axil_bvalid :
                                                   !s_axil_rvalid);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      aw_pending_q        <= 1'b0;
      awaddr_q            <= '0;
      w_pending_q         <= 1'b0;
      wdata_q             <= '0;
      wstrb_q             <= '0;
      ar_pending_q        <= 1'b0;
      araddr_q            <= '0;
      req_inflight_q      <= 1'b0;
      req_inflight_write_q <= 1'b0;
      s_axil_bresp        <= AXI_RESP_OKAY;
      s_axil_bvalid       <= 1'b0;
      s_axil_rdata        <= '0;
      s_axil_rresp        <= AXI_RESP_OKAY;
      s_axil_rvalid       <= 1'b0;
    end else begin
      if (s_axil_awvalid && s_axil_awready) begin
        aw_pending_q <= 1'b1;
        awaddr_q     <= s_axil_awaddr;
      end
      if (s_axil_wvalid && s_axil_wready) begin
        w_pending_q <= 1'b1;
        wdata_q     <= s_axil_wdata;
        wstrb_q     <= s_axil_wstrb;
      end
      if (s_axil_arvalid && s_axil_arready) begin
        ar_pending_q <= 1'b1;
        araddr_q     <= s_axil_araddr;
      end

      if (cfg_req_valid_o && cfg_req_ready_i) begin
        req_inflight_q       <= 1'b1;
        req_inflight_write_q <= cfg_req_write_o;
        if (cfg_req_write_o) begin
          aw_pending_q <= 1'b0;
          w_pending_q  <= 1'b0;
        end else begin
          ar_pending_q <= 1'b0;
        end
      end

      if (s_axil_bvalid && s_axil_bready) begin
        s_axil_bvalid <= 1'b0;
      end
      if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid <= 1'b0;
      end

      if (cfg_rsp_valid_i && cfg_rsp_ready_o) begin
        req_inflight_q <= 1'b0;
        if (req_inflight_write_q) begin
          s_axil_bresp  <= cfg_rsp_error_i ? AXI_RESP_SLVERR : AXI_RESP_OKAY;
          s_axil_bvalid <= 1'b1;
        end else begin
          s_axil_rdata  <= cfg_rsp_rdata_i;
          s_axil_rresp  <= cfg_rsp_error_i ? AXI_RESP_SLVERR : AXI_RESP_OKAY;
          s_axil_rvalid <= 1'b1;
        end
      end
    end
  end

endmodule
