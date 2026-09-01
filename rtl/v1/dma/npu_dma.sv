`timescale 1ns/1ps

module npu_dma (
  input  logic                          clk_i,
  input  logic                          rst_ni,

  input  logic                          dma_cmd_valid_i,
  output logic                          dma_cmd_ready_o,
  input  kws_npu_pkg::npu_dma_cmd_t     dma_cmd_i,
  output logic                          dma_rsp_valid_o,
  input  logic                          dma_rsp_ready_i,
  output kws_npu_pkg::npu_dma_rsp_t     dma_rsp_o,
  output logic                          busy_o,
  output logic                          axi_outstanding_o,

  output logic                          read_stream_valid_o,
  input  logic                          read_stream_ready_i,
  output logic [63:0]                   read_stream_data_o,
  output logic                          read_stream_last_o,

  input  logic                          write_stream_valid_i,
  output logic                          write_stream_ready_o,
  input  logic [63:0]                   write_stream_data_i,
  input  logic [7:0]                    write_stream_strb_i,
  input  logic                          write_stream_last_i,

  output logic [0:0]                    m_axi_arid,
  output logic [63:0]                   m_axi_araddr,
  output logic [7:0]                    m_axi_arlen,
  output logic [2:0]                    m_axi_arsize,
  output logic [1:0]                    m_axi_arburst,
  output logic                          m_axi_arlock,
  output logic [3:0]                    m_axi_arcache,
  output logic [2:0]                    m_axi_arprot,
  output logic [3:0]                    m_axi_arqos,
  output logic                          m_axi_arvalid,
  input  logic                          m_axi_arready,
  input  logic [0:0]                    m_axi_rid,
  input  logic [63:0]                   m_axi_rdata,
  input  logic [1:0]                    m_axi_rresp,
  input  logic                          m_axi_rlast,
  input  logic                          m_axi_rvalid,
  output logic                          m_axi_rready,

  output logic [0:0]                    m_axi_awid,
  output logic [63:0]                   m_axi_awaddr,
  output logic [7:0]                    m_axi_awlen,
  output logic [2:0]                    m_axi_awsize,
  output logic [1:0]                    m_axi_awburst,
  output logic                          m_axi_awlock,
  output logic [3:0]                    m_axi_awcache,
  output logic [2:0]                    m_axi_awprot,
  output logic [3:0]                    m_axi_awqos,
  output logic                          m_axi_awvalid,
  input  logic                          m_axi_awready,
  output logic [63:0]                   m_axi_wdata,
  output logic [7:0]                    m_axi_wstrb,
  output logic                          m_axi_wlast,
  output logic                          m_axi_wvalid,
  input  logic                          m_axi_wready,
  input  logic [0:0]                    m_axi_bid,
  input  logic [1:0]                    m_axi_bresp,
  input  logic                          m_axi_bvalid,
  output logic                          m_axi_bready
);
  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY = 2'b00;

  localparam logic [7:0] DETAIL_BAD_BYTE_COUNT = 8'h01;
  localparam logic [7:0] DETAIL_BAD_ALIGNMENT  = 8'h02;
  localparam logic [7:0] DETAIL_RID            = 8'h11;
  localparam logic [7:0] DETAIL_RLAST          = 8'h12;
  localparam logic [7:0] DETAIL_RRESP          = 8'h13;
  localparam logic [7:0] DETAIL_WRITE_LAST     = 8'h21;
  localparam logic [7:0] DETAIL_BID            = 8'h22;
  localparam logic [7:0] DETAIL_BRESP          = 8'h23;

  typedef enum logic [2:0] {
    DMA_IDLE,
    DMA_READ_ADDR,
    DMA_READ_DATA,
    DMA_READ_WAIT_STREAM,
    DMA_WRITE_TRANSFER,
    DMA_WRITE_RESP,
    DMA_RETURN_RESP
  } dma_state_e;

  dma_state_e state_q;
  npu_dma_rsp_t rsp_q;

  logic [63:0] current_addr_q;
  logic [31:0] remaining_beats_q;
  logic [4:0]  burst_beats_q;
  logic [4:0]  read_beat_index_q;

  npu_error_e  error_status_q;
  logic [7:0]  error_detail_q;
  logic [63:0] error_address_q;

  logic [63:0] read_fifo_data0_q;
  logic [63:0] read_fifo_data1_q;
  logic        read_fifo_last0_q;
  logic        read_fifo_last1_q;
  logic [1:0]  read_fifo_count_q;

  logic [63:0] write_fifo_data0_q;
  logic [63:0] write_fifo_data1_q;
  logic [7:0]  write_fifo_strb0_q;
  logic [7:0]  write_fifo_strb1_q;
  logic [1:0]  write_fifo_count_q;
  logic [5:0]  write_accept_count_q;
  logic [5:0]  write_send_count_q;
  logic        write_aw_done_q;
  logic        write_data_done_q;

  logic read_push;
  logic read_pop;
  logic write_push;
  logic write_pop;
  logic read_expected_burst_last;
  logic read_expected_command_last;
  logic read_protocol_fault;
  logic read_endpoint_fault;
  logic write_expected_command_last;

  wire dma_cmd_fire = dma_cmd_valid_i && dma_cmd_ready_o;
  wire dma_rsp_fire = dma_rsp_valid_o && dma_rsp_ready_i;
  wire ar_fire      = m_axi_arvalid && m_axi_arready;
  wire r_fire       = m_axi_rvalid && m_axi_rready;
  wire aw_fire      = m_axi_awvalid && m_axi_awready;
  wire w_fire       = m_axi_wvalid && m_axi_wready;
  wire b_fire       = m_axi_bvalid && m_axi_bready;

  function automatic logic [4:0] select_burst_beats(
    input logic [63:0] address,
    input logic [31:0] remaining_beats
  );
    logic [9:0] beats_to_boundary;
    logic [31:0] selected;
    begin
      // address[11:3] is the current 64-bit beat within a 4 KiB page.
      beats_to_boundary = 10'd512 - {1'b0, address[11:3]};
      selected = (remaining_beats < 32'd16) ? remaining_beats : 32'd16;
      if (beats_to_boundary < selected) begin
        selected = beats_to_boundary;
      end
      return selected[4:0];
    end
  endfunction

  function automatic logic [63:0] beat_address(
    input logic [63:0] base,
    input logic [5:0]  beat_index
  );
    return base + {{55{1'b0}}, beat_index, 3'b000};
  endfunction

  assign dma_cmd_ready_o = rst_ni && (state_q == DMA_IDLE);
  assign dma_rsp_valid_o = rst_ni && (state_q == DMA_RETURN_RESP);
  assign dma_rsp_o       = rsp_q;
  assign busy_o          = rst_ni && (state_q != DMA_IDLE);
  assign axi_outstanding_o = rst_ni &&
      ((state_q == DMA_READ_DATA) ||
       ((state_q == DMA_WRITE_TRANSFER) &&
        (write_aw_done_q || write_data_done_q)) ||
       (state_q == DMA_WRITE_RESP));

  assign read_stream_valid_o = rst_ni && (read_fifo_count_q != 0);
  assign read_stream_data_o  = read_fifo_data0_q;
  assign read_stream_last_o  = read_fifo_last0_q;
  assign read_pop             = read_stream_valid_o && read_stream_ready_i;

  assign read_expected_burst_last =
      (read_beat_index_q == (burst_beats_q - 1'b1));
  assign read_expected_command_last =
      read_expected_burst_last && (remaining_beats_q == burst_beats_q);
  assign read_protocol_fault = (m_axi_rid != 1'b0) ||
                               (m_axi_rlast != read_expected_burst_last);
  assign read_endpoint_fault = (m_axi_rresp != AXI_RESP_OKAY);
  assign m_axi_rready = rst_ni && (state_q == DMA_READ_DATA) &&
                        ((error_status_q != NPU_ERR_NONE) ||
                         (read_fifo_count_q < 2));
  assign read_push = r_fire && (error_status_q == NPU_ERR_NONE) &&
                     !read_protocol_fault && !read_endpoint_fault;

  assign write_stream_ready_o = rst_ni &&
      (state_q == DMA_WRITE_TRANSFER) &&
      (write_accept_count_q < burst_beats_q) &&
      (write_fifo_count_q < 2);
  assign write_push = write_stream_valid_i && write_stream_ready_o;
  assign write_expected_command_last =
      (remaining_beats_q == burst_beats_q) &&
      (write_accept_count_q == (burst_beats_q - 1'b1));

  assign m_axi_arid    = 1'b0;
  assign m_axi_araddr  = rst_ni ? current_addr_q : 64'b0;
  assign m_axi_arlen   = rst_ni ? {3'b0, (burst_beats_q - 1'b1)} : 8'b0;
  assign m_axi_arsize  = rst_ni ? 3'd3 : 3'b0;
  assign m_axi_arburst = rst_ni ? 2'b01 : 2'b00;
  assign m_axi_arlock  = 1'b0;
  assign m_axi_arcache = rst_ni ? 4'b0011 : 4'b0000;
  assign m_axi_arprot  = 3'b000;
  assign m_axi_arqos   = 4'b0000;
  assign m_axi_arvalid = rst_ni && (state_q == DMA_READ_ADDR);

  assign m_axi_awid    = 1'b0;
  assign m_axi_awaddr  = rst_ni ? current_addr_q : 64'b0;
  assign m_axi_awlen   = rst_ni ? {3'b0, (burst_beats_q - 1'b1)} : 8'b0;
  assign m_axi_awsize  = rst_ni ? 3'd3 : 3'b0;
  assign m_axi_awburst = rst_ni ? 2'b01 : 2'b00;
  assign m_axi_awlock  = 1'b0;
  assign m_axi_awcache = rst_ni ? 4'b0011 : 4'b0000;
  assign m_axi_awprot  = 3'b000;
  assign m_axi_awqos   = 4'b0000;
  assign m_axi_awvalid = rst_ni && (state_q == DMA_WRITE_TRANSFER) &&
                         !write_aw_done_q;

  assign m_axi_wdata   = write_fifo_data0_q;
  assign m_axi_wstrb   = write_fifo_strb0_q;
  assign m_axi_wvalid  = rst_ni && (state_q == DMA_WRITE_TRANSFER) &&
                         (write_fifo_count_q != 0);
  assign m_axi_wlast   = m_axi_wvalid &&
                         (write_send_count_q == (burst_beats_q - 1'b1));
  assign write_pop     = w_fire;
  assign m_axi_bready  = rst_ni && (state_q == DMA_WRITE_RESP);

  // Two-entry read skid buffer.  Data and command-level last metadata remain
  // stable for the complete duration of downstream backpressure.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      read_fifo_data0_q  <= 64'b0;
      read_fifo_data1_q  <= 64'b0;
      read_fifo_last0_q  <= 1'b0;
      read_fifo_last1_q  <= 1'b0;
      read_fifo_count_q  <= 2'b0;
    end else begin
      unique case ({read_push, read_pop})
        2'b10: begin
          if (read_fifo_count_q == 0) begin
            read_fifo_data0_q <= m_axi_rdata;
            read_fifo_last0_q <= read_expected_command_last;
          end else begin
            read_fifo_data1_q <= m_axi_rdata;
            read_fifo_last1_q <= read_expected_command_last;
          end
          read_fifo_count_q <= read_fifo_count_q + 1'b1;
        end
        2'b01: begin
          if (read_fifo_count_q == 2) begin
            read_fifo_data0_q <= read_fifo_data1_q;
            read_fifo_last0_q <= read_fifo_last1_q;
          end
          read_fifo_count_q <= read_fifo_count_q - 1'b1;
        end
        2'b11: begin
          if (read_fifo_count_q == 1) begin
            read_fifo_data0_q <= m_axi_rdata;
            read_fifo_last0_q <= read_expected_command_last;
          end else begin
            read_fifo_data0_q <= read_fifo_data1_q;
            read_fifo_last0_q <= read_fifo_last1_q;
            read_fifo_data1_q <= m_axi_rdata;
            read_fifo_last1_q <= read_expected_command_last;
          end
        end
        default: begin
        end
      endcase
    end
  end

  // Two-entry write FIFO decouples the internal producer from AXI WREADY and
  // allows AW and W to handshake in either order.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      write_fifo_data0_q <= 64'b0;
      write_fifo_data1_q <= 64'b0;
      write_fifo_strb0_q <= 8'b0;
      write_fifo_strb1_q <= 8'b0;
      write_fifo_count_q <= 2'b0;
    end else begin
      unique case ({write_push, write_pop})
        2'b10: begin
          if (write_fifo_count_q == 0) begin
            write_fifo_data0_q <= write_stream_data_i;
            write_fifo_strb0_q <= write_stream_strb_i;
          end else begin
            write_fifo_data1_q <= write_stream_data_i;
            write_fifo_strb1_q <= write_stream_strb_i;
          end
          write_fifo_count_q <= write_fifo_count_q + 1'b1;
        end
        2'b01: begin
          if (write_fifo_count_q == 2) begin
            write_fifo_data0_q <= write_fifo_data1_q;
            write_fifo_strb0_q <= write_fifo_strb1_q;
          end
          write_fifo_count_q <= write_fifo_count_q - 1'b1;
        end
        2'b11: begin
          if (write_fifo_count_q == 1) begin
            write_fifo_data0_q <= write_stream_data_i;
            write_fifo_strb0_q <= write_stream_strb_i;
          end else begin
            write_fifo_data0_q <= write_fifo_data1_q;
            write_fifo_strb0_q <= write_fifo_strb1_q;
            write_fifo_data1_q <= write_stream_data_i;
            write_fifo_strb1_q <= write_stream_strb_i;
          end
        end
        default: begin
        end
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                <= DMA_IDLE;
      rsp_q                  <= '0;
      current_addr_q         <= 64'b0;
      remaining_beats_q      <= 32'b0;
      burst_beats_q          <= 5'b0;
      read_beat_index_q      <= 5'b0;
      error_status_q         <= NPU_ERR_NONE;
      error_detail_q         <= 8'b0;
      error_address_q        <= 64'b0;
      write_accept_count_q   <= 6'b0;
      write_send_count_q     <= 6'b0;
      write_aw_done_q        <= 1'b0;
      write_data_done_q      <= 1'b0;
    end else begin
      unique case (state_q)
        DMA_IDLE: begin
          if (dma_cmd_fire) begin
            rsp_q.job_id          <= dma_cmd_i.job_id;
            rsp_q.kind            <= dma_cmd_i.kind;
            rsp_q.status          <= NPU_ERR_NONE;
            rsp_q.detail          <= 8'b0;
            rsp_q.error_address   <= 64'b0;
            current_addr_q        <= dma_cmd_i.address;
            remaining_beats_q     <= {3'b0, dma_cmd_i.byte_count[31:3]};
            burst_beats_q         <= select_burst_beats(
                                        dma_cmd_i.address,
                                        {3'b0, dma_cmd_i.byte_count[31:3]});
            error_status_q        <= NPU_ERR_NONE;
            error_detail_q        <= 8'b0;
            error_address_q       <= 64'b0;
            read_beat_index_q     <= 5'b0;
            write_accept_count_q <= 6'b0;
            write_send_count_q   <= 6'b0;
            write_aw_done_q      <= 1'b0;
            write_data_done_q    <= 1'b0;

            if ((dma_cmd_i.byte_count == 0) ||
                (dma_cmd_i.byte_count[2:0] != 3'b000)) begin
              rsp_q.status        <= NPU_ERR_BAD_JOB_CFG;
              rsp_q.detail        <= DETAIL_BAD_BYTE_COUNT;
              rsp_q.error_address <= dma_cmd_i.address;
              state_q             <= DMA_RETURN_RESP;
            end else if (dma_cmd_i.address[2:0] != 3'b000) begin
              rsp_q.status        <= NPU_ERR_BAD_JOB_CFG;
              rsp_q.detail        <= DETAIL_BAD_ALIGNMENT;
              rsp_q.error_address <= dma_cmd_i.address;
              state_q             <= DMA_RETURN_RESP;
            end else if (dma_cmd_i.kind == DMA_JOB_INPUT) begin
              state_q <= DMA_READ_ADDR;
            end else begin
              state_q <= DMA_WRITE_TRANSFER;
            end
          end
        end

        DMA_READ_ADDR: begin
          if (ar_fire) begin
            read_beat_index_q <= 5'b0;
            state_q           <= DMA_READ_DATA;
          end
        end

        DMA_READ_DATA: begin
          if (r_fire) begin
            if (read_protocol_fault &&
                (error_status_q != NPU_ERR_AXI_PROTOCOL)) begin
              error_status_q  <= NPU_ERR_AXI_PROTOCOL;
              error_detail_q  <= (m_axi_rid != 1'b0) ? DETAIL_RID :
                                                        DETAIL_RLAST;
              error_address_q <= beat_address(current_addr_q,
                                               {1'b0, read_beat_index_q});
            end else if (read_endpoint_fault &&
                         (error_status_q == NPU_ERR_NONE)) begin
              error_status_q  <= NPU_ERR_AXI_READ;
              error_detail_q  <= DETAIL_RRESP;
              error_address_q <= beat_address(current_addr_q,
                                               {1'b0, read_beat_index_q});
            end

            // Both an early RLAST and a missing expected RLAST terminate the
            // local burst with AXI_PROTOCOL; no further beat is consumed.
            if (read_expected_burst_last || m_axi_rlast) begin
              state_q <= DMA_READ_WAIT_STREAM;
            end else begin
              read_beat_index_q <= read_beat_index_q + 1'b1;
            end
          end
        end

        DMA_READ_WAIT_STREAM: begin
          if (read_fifo_count_q == 0) begin
            if (error_status_q != NPU_ERR_NONE) begin
              rsp_q.status        <= error_status_q;
              rsp_q.detail        <= error_detail_q;
              rsp_q.error_address <= error_address_q;
              state_q             <= DMA_RETURN_RESP;
            end else if (remaining_beats_q == burst_beats_q) begin
              rsp_q.status        <= NPU_ERR_NONE;
              rsp_q.detail        <= 8'b0;
              rsp_q.error_address <= 64'b0;
              state_q             <= DMA_RETURN_RESP;
            end else begin
              current_addr_q    <= current_addr_q +
                                   {{56{1'b0}}, burst_beats_q, 3'b000};
              remaining_beats_q <= remaining_beats_q - burst_beats_q;
              burst_beats_q     <= select_burst_beats(
                  current_addr_q + {{56{1'b0}}, burst_beats_q, 3'b000},
                  remaining_beats_q - burst_beats_q);
              read_beat_index_q <= 5'b0;
              state_q           <= DMA_READ_ADDR;
            end
          end
        end

        DMA_WRITE_TRANSFER: begin
          if (aw_fire) begin
            write_aw_done_q <= 1'b1;
          end

          if (write_push) begin
            write_accept_count_q <= write_accept_count_q + 1'b1;
            if (write_stream_last_i != write_expected_command_last) begin
              if (error_status_q != NPU_ERR_AXI_PROTOCOL) begin
                error_status_q  <= NPU_ERR_AXI_PROTOCOL;
                error_detail_q  <= DETAIL_WRITE_LAST;
                error_address_q <= beat_address(current_addr_q,
                                                 write_accept_count_q);
              end
            end
          end

          if (w_fire) begin
            write_send_count_q <= write_send_count_q + 1'b1;
            if (write_send_count_q == (burst_beats_q - 1'b1)) begin
              write_data_done_q <= 1'b1;
            end
          end

          if ((write_aw_done_q || aw_fire) &&
              (write_data_done_q ||
               (w_fire &&
                (write_send_count_q == (burst_beats_q - 1'b1))))) begin
            state_q <= DMA_WRITE_RESP;
          end
        end

        DMA_WRITE_RESP: begin
          if (b_fire) begin
            if (m_axi_bid != 1'b0) begin
              rsp_q.status        <= NPU_ERR_AXI_PROTOCOL;
              rsp_q.detail        <= DETAIL_BID;
              rsp_q.error_address <= current_addr_q;
              state_q             <= DMA_RETURN_RESP;
            end else if (error_status_q == NPU_ERR_AXI_PROTOCOL) begin
              rsp_q.status        <= error_status_q;
              rsp_q.detail        <= error_detail_q;
              rsp_q.error_address <= error_address_q;
              state_q             <= DMA_RETURN_RESP;
            end else if (m_axi_bresp != AXI_RESP_OKAY) begin
              rsp_q.status        <= NPU_ERR_AXI_WRITE;
              rsp_q.detail        <= DETAIL_BRESP;
              rsp_q.error_address <= current_addr_q;
              state_q             <= DMA_RETURN_RESP;
            end else if (error_status_q != NPU_ERR_NONE) begin
              rsp_q.status        <= error_status_q;
              rsp_q.detail        <= error_detail_q;
              rsp_q.error_address <= error_address_q;
              state_q             <= DMA_RETURN_RESP;
            end else if (remaining_beats_q == burst_beats_q) begin
              rsp_q.status        <= NPU_ERR_NONE;
              rsp_q.detail        <= 8'b0;
              rsp_q.error_address <= 64'b0;
              state_q             <= DMA_RETURN_RESP;
            end else begin
              current_addr_q         <= current_addr_q +
                                        {{56{1'b0}}, burst_beats_q, 3'b000};
              remaining_beats_q      <= remaining_beats_q - burst_beats_q;
              burst_beats_q          <= select_burst_beats(
                  current_addr_q + {{56{1'b0}}, burst_beats_q, 3'b000},
                  remaining_beats_q - burst_beats_q);
              write_accept_count_q  <= 6'b0;
              write_send_count_q    <= 6'b0;
              write_aw_done_q       <= 1'b0;
              write_data_done_q     <= 1'b0;
              state_q               <= DMA_WRITE_TRANSFER;
            end
          end
        end

        DMA_RETURN_RESP: begin
          if (dma_rsp_fire) begin
            state_q <= DMA_IDLE;
          end
        end

        default: begin
          rsp_q.status        <= NPU_ERR_INTERNAL;
          rsp_q.detail        <= 8'hff;
          rsp_q.error_address <= current_addr_q;
          state_q             <= DMA_RETURN_RESP;
        end
      endcase
    end
  end

endmodule
