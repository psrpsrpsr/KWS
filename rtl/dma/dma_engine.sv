`timescale 1ns/1ps

module dma_engine (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  logic                           cmd_valid_i,
  output logic                           cmd_ready_o,
  input  npu_types_pkg::dma_cmd_t        cmd_i,

  output logic                           read_valid_o,
  input  logic                           read_ready_i,
  output npu_types_pkg::dma_read_beat_t  read_beat_o,

  output logic                           busy_o,
  output logic                           done_o,
  output logic                           error_o,
  output logic                           protocol_error_o,
  output logic [7:0]                     rsp_tag_o,

  // AXI4-compatible, ID-0, single-outstanding 32-bit memory master.  v0.1
  // deliberately issues one narrow byte transfer at a time; this favors a
  // small, easily verified baseline over bandwidth optimization.
  output logic [0:0]                     m_axi_arid_o,
  output logic [63:0]                    m_axi_araddr_o,
  output logic [7:0]                     m_axi_arlen_o,
  output logic [2:0]                     m_axi_arsize_o,
  output logic [1:0]                     m_axi_arburst_o,
  output logic                           m_axi_arvalid_o,
  input  logic                           m_axi_arready_i,
  input  logic [0:0]                     m_axi_rid_i,
  input  logic [31:0]                    m_axi_rdata_i,
  input  logic [1:0]                     m_axi_rresp_i,
  input  logic                           m_axi_rlast_i,
  input  logic                           m_axi_rvalid_i,
  output logic                           m_axi_rready_o,

  output logic [0:0]                     m_axi_awid_o,
  output logic [63:0]                    m_axi_awaddr_o,
  output logic [7:0]                     m_axi_awlen_o,
  output logic [2:0]                     m_axi_awsize_o,
  output logic [1:0]                     m_axi_awburst_o,
  output logic                           m_axi_awvalid_o,
  input  logic                           m_axi_awready_i,
  output logic [31:0]                    m_axi_wdata_o,
  output logic [3:0]                     m_axi_wstrb_o,
  output logic                           m_axi_wlast_o,
  output logic                           m_axi_wvalid_o,
  input  logic                           m_axi_wready_i,
  input  logic [0:0]                     m_axi_bid_i,
  input  logic [1:0]                     m_axi_bresp_i,
  input  logic                           m_axi_bvalid_i,
  output logic                           m_axi_bready_o,

  // A committed write observation pulse.  Completion is reported only after
  // the AXI B response has been accepted successfully.
  output logic                           writeback_valid_o,
  output logic [63:0]                    writeback_addr_o,
  output logic signed [7:0]              writeback_data_o,
  output logic [7:0]                     writeback_tag_o
);
  import npu_types_pkg::*;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_REJECT,
    ST_READ_ADDR,
    ST_READ_DATA,
    ST_WRITE_DATA,
    ST_WRITE_RESP
  } state_e;

  state_e state_q;
  dma_cmd_t cmd_q;
  logic [15:0] byte_index_q;
  logic aw_done_q;
  logic w_done_q;
  logic aw_fire;
  logic w_fire;
  logic read_response_bus_bad;
  logic read_response_protocol_bad;
  logic read_response_bad;
  logic [63:0] current_read_addr;

  assign cmd_ready_o       = (state_q == ST_IDLE);
  assign busy_o            = (state_q != ST_IDLE);
  assign current_read_addr = cmd_q.addr + byte_index_q;

  assign m_axi_arid_o      = '0;
  assign m_axi_araddr_o    = current_read_addr;
  assign m_axi_arlen_o     = 8'd0;
  assign m_axi_arsize_o    = 3'd0;
  assign m_axi_arburst_o   = 2'b01;
  assign m_axi_arvalid_o   = (state_q == ST_READ_ADDR);

  assign read_response_bus_bad      = (m_axi_rresp_i != 2'b00);
  assign read_response_protocol_bad = !m_axi_rlast_i ||
                                      (m_axi_rid_i != 1'b0);
  assign read_response_bad          = read_response_bus_bad ||
                                      read_response_protocol_bad;
  assign read_valid_o      = (state_q == ST_READ_DATA) &&
                             m_axi_rvalid_i && !read_response_bad;
  assign m_axi_rready_o    = (state_q == ST_READ_DATA) &&
                             (read_ready_i ||
                              (m_axi_rvalid_i && read_response_bad));

  always_comb begin
    read_beat_o           = '0;
    read_beat_o.is_weight = (cmd_q.opcode == DMA_READ_WEIGHT);
    read_beat_o.index     = byte_index_q;
    read_beat_o.last      = (byte_index_q + 1'b1 == cmd_q.length);
    read_beat_o.tag       = cmd_q.tag;
    unique case (current_read_addr[1:0])
      2'd0: read_beat_o.data = m_axi_rdata_i[7:0];
      2'd1: read_beat_o.data = m_axi_rdata_i[15:8];
      2'd2: read_beat_o.data = m_axi_rdata_i[23:16];
      default: read_beat_o.data = m_axi_rdata_i[31:24];
    endcase
  end

  assign m_axi_awid_o     = '0;
  assign m_axi_awaddr_o   = cmd_q.addr;
  assign m_axi_awlen_o    = 8'd0;
  assign m_axi_awsize_o   = 3'd0;
  assign m_axi_awburst_o  = 2'b01;
  assign m_axi_awvalid_o  = (state_q == ST_WRITE_DATA) && !aw_done_q;
  assign m_axi_wlast_o    = 1'b1;
  assign m_axi_wvalid_o   = (state_q == ST_WRITE_DATA) && !w_done_q;
  assign m_axi_bready_o   = (state_q == ST_WRITE_RESP);
  assign aw_fire          = m_axi_awvalid_o && m_axi_awready_i;
  assign w_fire           = m_axi_wvalid_o && m_axi_wready_i;

  always_comb begin
    m_axi_wdata_o = '0;
    m_axi_wstrb_o = '0;
    unique case (cmd_q.addr[1:0])
      2'd0: begin
        m_axi_wdata_o[7:0] = cmd_q.write_data;
        m_axi_wstrb_o      = 4'b0001;
      end
      2'd1: begin
        m_axi_wdata_o[15:8] = cmd_q.write_data;
        m_axi_wstrb_o       = 4'b0010;
      end
      2'd2: begin
        m_axi_wdata_o[23:16] = cmd_q.write_data;
        m_axi_wstrb_o        = 4'b0100;
      end
      default: begin
        m_axi_wdata_o[31:24] = cmd_q.write_data;
        m_axi_wstrb_o        = 4'b1000;
      end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q             <= ST_IDLE;
      cmd_q               <= '0;
      byte_index_q        <= '0;
      aw_done_q           <= 1'b0;
      w_done_q            <= 1'b0;
      done_o              <= 1'b0;
      error_o             <= 1'b0;
      protocol_error_o    <= 1'b0;
      rsp_tag_o           <= '0;
      writeback_valid_o   <= 1'b0;
      writeback_addr_o    <= '0;
      writeback_data_o    <= '0;
      writeback_tag_o     <= '0;
    end else begin
      done_o            <= 1'b0;
      error_o           <= 1'b0;
      protocol_error_o  <= 1'b0;
      writeback_valid_o <= 1'b0;

      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            cmd_q        <= cmd_i;
            byte_index_q <= '0;
            aw_done_q    <= 1'b0;
            w_done_q     <= 1'b0;
            if ((cmd_i.length == 0) ||
                ((cmd_i.opcode == DMA_WRITE_OUTPUT) &&
                 (cmd_i.length != 1))) begin
              state_q <= ST_REJECT;
            end else if (cmd_i.opcode == DMA_WRITE_OUTPUT) begin
              state_q <= ST_WRITE_DATA;
            end else begin
              state_q <= ST_READ_ADDR;
            end
          end
        end

        ST_REJECT: begin
          error_o   <= 1'b1;
          rsp_tag_o <= cmd_q.tag;
          state_q   <= ST_IDLE;
        end

        ST_READ_ADDR: begin
          if (m_axi_arvalid_o && m_axi_arready_i) begin
            state_q <= ST_READ_DATA;
          end
        end

        ST_READ_DATA: begin
          if (m_axi_rvalid_i && m_axi_rready_o) begin
            rsp_tag_o <= cmd_q.tag;
            if (read_response_bad) begin
              if (read_response_protocol_bad) begin
                protocol_error_o <= 1'b1;
              end else begin
                error_o <= 1'b1;
              end
              state_q <= ST_IDLE;
            end else if (byte_index_q + 1'b1 == cmd_q.length) begin
              done_o  <= 1'b1;
              state_q <= ST_IDLE;
            end else begin
              byte_index_q <= byte_index_q + 1'b1;
              state_q      <= ST_READ_ADDR;
            end
          end
        end

        ST_WRITE_DATA: begin
          if (aw_fire) begin
            aw_done_q <= 1'b1;
          end
          if (w_fire) begin
            w_done_q <= 1'b1;
          end
          if ((aw_done_q || aw_fire) && (w_done_q || w_fire)) begin
            state_q <= ST_WRITE_RESP;
          end
        end

        ST_WRITE_RESP: begin
          if (m_axi_bvalid_i && m_axi_bready_o) begin
            rsp_tag_o <= cmd_q.tag;
            if (m_axi_bid_i != 1'b0) begin
              protocol_error_o <= 1'b1;
            end else if (m_axi_bresp_i != 2'b00) begin
              error_o <= 1'b1;
            end else begin
              done_o            <= 1'b1;
              writeback_valid_o <= 1'b1;
              writeback_addr_o  <= cmd_q.addr;
              writeback_data_o  <= cmd_q.write_data;
              writeback_tag_o   <= cmd_q.tag;
            end
            state_q <= ST_IDLE;
          end
        end

        default: begin
          protocol_error_o <= 1'b1;
          rsp_tag_o        <= cmd_q.tag;
          state_q          <= ST_IDLE;
        end
      endcase
    end
  end

endmodule
