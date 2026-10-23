// SOC_CHANGE BEGIN F020_B001 | source lines 1-183 | annotated lines 3-185 | base insertion anchor after line 0
// SOC_CHANGE NOTE F020_B001 | Validate native 64-bit DMA addresses and drain rejected AXI bursts locally.
`timescale 1ns/1ps
// Native-address DMA boundary protection; rejected AXI bursts retire locally.
// 原始64位地址保护，错误读返回完整突发，错误写接收并排空W后返回B。
module soc_npu_dma_guard (
  input logic clk_i,
  input logic rst_ni,
  input logic quiesce_req_i,
  output logic idle_o,
  output logic fault_o,
  output logic [63:0] fault_addr_o,
  input logic [63:0] s_araddr_i,
  input logic [7:0] s_arlen_i,
  input logic [2:0] s_arsize_i,
  input logic [1:0] s_arburst_i,
  input logic s_arvalid_i,
  output logic s_arready_o,
  output logic [63:0] s_rdata_o,
  output logic s_rid_o,
  output logic [1:0] s_rresp_o,
  output logic s_rlast_o,
  output logic s_rvalid_o,
  input logic s_rready_i,
  input logic [63:0] s_awaddr_i,
  input logic [7:0] s_awlen_i,
  input logic [2:0] s_awsize_i,
  input logic [1:0] s_awburst_i,
  input logic s_awvalid_i,
  output logic s_awready_o,
  input logic [63:0] s_wdata_i,
  input logic [7:0] s_wstrb_i,
  input logic s_wlast_i,
  input logic s_wvalid_i,
  output logic s_wready_o,
  output logic [1:0] s_bresp_o,
  output logic s_bid_o,
  output logic s_bvalid_o,
  input logic s_bready_i,
  output logic [31:0] m_araddr_o,
  output logic m_arvalid_o,
  input logic m_arready_i,
  input logic [63:0] m_rdata_i,
  input logic m_rid_i,
  input logic [1:0] m_rresp_i,
  input logic m_rlast_i,
  input logic m_rvalid_i,
  output logic m_rready_o,
  output logic [31:0] m_awaddr_o,
  output logic m_awvalid_o,
  input logic m_awready_i,
  output logic [63:0] m_wdata_o,
  output logic [7:0] m_wstrb_o,
  output logic m_wlast_o,
  output logic m_wvalid_o,
  input logic m_wready_i,
  input logic [1:0] m_bresp_i,
  input logic m_bid_i,
  input logic m_bvalid_i,
  output logic m_bready_o
);
  logic read_busy_q, read_reject_q;
  logic write_busy_q, write_reject_q, local_b_q;
  logic write_data_done_q;
  logic read_issue_q, write_issue_q;
  logic [7:0] read_remaining_q, write_remaining_q;
  logic fault_q;
  logic [63:0] fault_addr_q;
  logic [63:0] read_addr_q, write_addr_q;
  logic [64:0] read_end_c, write_end_c;
  logic read_allowed_c, write_allowed_c;
  logic read_accept_c, write_accept_c, read_return_c, write_data_c, write_return_c;

  function automatic logic burst_allowed(
    input logic [63:0] base,
    input logic [64:0] last,
    input logic [2:0] size,
    input logic [1:0] burst
  );
    logic mapped;
    logic page;
    begin
      mapped = ((base >= 64'h1c000000) && (last <= 65'h1c008000)) ||
               ((base >= 64'h1c008000) && (last <= 65'h1c010000)) ||
               ((base >= 64'h1c010000) && (last <= 65'h1c090000));
      // last is exclusive; equality at the next page boundary is permitted.
      page = last <= ({1'b0, base[63:12], 12'b0} + 65'd4096);
      burst_allowed = (base[63:32] == 0) && !last[64] &&
                      (base[2:0] == 0) && (size == 3) && (burst == 2'b01) && mapped && page;
    end
  endfunction

  assign read_end_c = {1'b0, s_araddr_i} + (({56'b0, s_arlen_i} + 65'd1) << 3);
  assign write_end_c = {1'b0, s_awaddr_i} + (({56'b0, s_awlen_i} + 65'd1) << 3);
  assign read_allowed_c = burst_allowed(s_araddr_i, read_end_c, s_arsize_i, s_arburst_i);
  assign write_allowed_c = burst_allowed(s_awaddr_i, write_end_c, s_awsize_i, s_awburst_i);
  assign idle_o = !read_busy_q && !write_busy_q && !read_issue_q && !write_issue_q;
  assign fault_o = fault_q;
  assign fault_addr_o = fault_addr_q;
  assign m_araddr_o = s_araddr_i[31:0];
  assign m_awaddr_o = s_awaddr_i[31:0];
  // Once VALID has been presented, quiesce cannot withdraw it. Native source
  // retains the entire AXI payload until the shared source/downstream handshake.
  assign m_arvalid_o = s_arvalid_i && !read_busy_q &&
                       (!quiesce_req_i || read_issue_q) && read_allowed_c;
  assign s_arready_o = !read_busy_q && (!quiesce_req_i || read_issue_q) &&
                       (read_allowed_c ? m_arready_i : 1'b1);
  assign m_awvalid_o = s_awvalid_i && !write_busy_q &&
                       (!quiesce_req_i || write_issue_q) && write_allowed_c;
  assign s_awready_o = !write_busy_q && (!quiesce_req_i || write_issue_q) &&
                       (write_allowed_c ? m_awready_i : 1'b1);
  assign s_rvalid_o = read_busy_q && (read_reject_q || m_rvalid_i);
  assign s_rdata_o = read_reject_q ? 64'b0 : m_rdata_i;
  assign s_rid_o = read_reject_q ? 1'b0 : m_rid_i;
  assign s_rresp_o = read_reject_q ? 2'b11 : m_rresp_i;
  assign s_rlast_o = read_reject_q ? (read_remaining_q == 0) : m_rlast_i;
  assign m_rready_o = read_busy_q && !read_reject_q && s_rready_i;
  assign m_wdata_o = s_wdata_i;
  assign m_wstrb_o = s_wstrb_i;
  assign m_wlast_o = s_wlast_i;
  // AW qualification precedes W. Already accepted writes finish through quiesce.
  assign m_wvalid_o = s_wvalid_i && write_busy_q && !write_reject_q && !write_data_done_q;
  assign s_wready_o = write_busy_q && !write_data_done_q &&
                      (write_reject_q ? !local_b_q : m_wready_i);
  assign s_bvalid_o = write_busy_q && write_data_done_q &&
                      (write_reject_q ? local_b_q : m_bvalid_i);
  assign s_bresp_o = write_reject_q ? 2'b11 : m_bresp_i;
  assign s_bid_o = write_reject_q ? 1'b0 : m_bid_i;
  assign m_bready_o = write_busy_q && write_data_done_q && !write_reject_q && s_bready_i;
  assign read_accept_c = s_arvalid_i && s_arready_o;
  assign write_accept_c = s_awvalid_i && s_awready_o;
  assign read_return_c = s_rvalid_o && s_rready_i;
  assign write_data_c = s_wvalid_i && s_wready_o;
  assign write_return_c = s_bvalid_o && s_bready_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      read_busy_q <= 0; read_reject_q <= 0; read_remaining_q <= 0;
      write_busy_q <= 0; write_reject_q <= 0; write_remaining_q <= 0;
      write_data_done_q <= 0;
      read_issue_q <= 0; write_issue_q <= 0;
      local_b_q <= 0; fault_q <= 0; fault_addr_q <= 0;
      read_addr_q <= 0; write_addr_q <= 0;
    end else begin
      fault_q <= 0;
      if (m_arvalid_o && !m_arready_i) read_issue_q <= 1;
      if (m_awvalid_o && !m_awready_i) write_issue_q <= 1;
      if (read_accept_c) begin
        read_issue_q <= 0;
        read_busy_q <= 1; read_reject_q <= !read_allowed_c;
        read_remaining_q <= s_arlen_i;
        read_addr_q <= s_araddr_i;
        if (!read_allowed_c) begin fault_q <= 1; fault_addr_q <= s_araddr_i; end
      end
      if (read_return_c) begin
        if (s_rlast_o != (read_remaining_q == 0)) begin
          fault_q <= 1; fault_addr_q <= read_addr_q;
        end
        if (s_rlast_o) begin read_busy_q <= 0; read_reject_q <= 0; end
        else if (read_remaining_q != 0) read_remaining_q <= read_remaining_q - 8'd1;
      end
      if (write_accept_c) begin
        write_issue_q <= 0;
        write_busy_q <= 1; write_reject_q <= !write_allowed_c;
        write_remaining_q <= s_awlen_i; local_b_q <= 0;
        write_data_done_q <= 0;
        write_addr_q <= s_awaddr_i;
        if (!write_allowed_c) begin fault_q <= 1; fault_addr_q <= s_awaddr_i; end
      end
      if (write_data_c) begin
        if (s_wlast_i) write_data_done_q <= 1;
        if (s_wlast_i != (write_remaining_q == 0)) begin
          fault_q <= 1; fault_addr_q <= write_addr_q;
        end
        // A missing LAST retains isolation; no fabricated completion is returned.
        if (s_wlast_i && write_reject_q) local_b_q <= 1;
        else if (write_remaining_q != 0) write_remaining_q <= write_remaining_q - 8'd1;
      end
      if (write_return_c) begin
        write_busy_q <= 0; write_reject_q <= 0; local_b_q <= 0;
        write_data_done_q <= 0;
      end
    end
  end
endmodule
// SOC_CHANGE END F020_B001 | annotated lines 3-185
