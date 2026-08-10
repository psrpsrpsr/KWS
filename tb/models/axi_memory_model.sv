`timescale 1ns/1ps

module axi_memory_model #(
  parameter int unsigned MEM_BYTES = 65536,
  parameter int unsigned READ_LATENCY = 2,
  parameter int unsigned WRITE_LATENCY = 2,
  parameter bit ENABLE_BACKPRESSURE = 1'b1
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,

  input  logic [0:0]           s_axi_arid_i,
  input  logic [63:0]          s_axi_araddr_i,
  input  logic [7:0]           s_axi_arlen_i,
  input  logic [2:0]           s_axi_arsize_i,
  input  logic [1:0]           s_axi_arburst_i,
  input  logic                 s_axi_arvalid_i,
  output logic                 s_axi_arready_o,
  output logic [0:0]           s_axi_rid_o,
  output logic [31:0]          s_axi_rdata_o,
  output logic [1:0]           s_axi_rresp_o,
  output logic                 s_axi_rlast_o,
  output logic                 s_axi_rvalid_o,
  input  logic                 s_axi_rready_i,

  input  logic [0:0]           s_axi_awid_i,
  input  logic [63:0]          s_axi_awaddr_i,
  input  logic [7:0]           s_axi_awlen_i,
  input  logic [2:0]           s_axi_awsize_i,
  input  logic [1:0]           s_axi_awburst_i,
  input  logic                 s_axi_awvalid_i,
  output logic                 s_axi_awready_o,
  input  logic [31:0]          s_axi_wdata_i,
  input  logic [3:0]           s_axi_wstrb_i,
  input  logic                 s_axi_wlast_i,
  input  logic                 s_axi_wvalid_i,
  output logic                 s_axi_wready_o,
  output logic [0:0]           s_axi_bid_o,
  output logic [1:0]           s_axi_bresp_o,
  output logic                 s_axi_bvalid_o,
  input  logic                 s_axi_bready_i,

  output logic [31:0]          read_count_o,
  output logic [31:0]          write_count_o,
  output logic                 protocol_error_o
);
  localparam logic [1:0] AXI_OKAY   = 2'b00;
  localparam logic [1:0] AXI_SLVERR = 2'b10;
  localparam logic [1:0] AXI_DECERR = 2'b11;

  logic [7:0] memory [0:MEM_BYTES-1];
  logic [31:0] cycle_q;

  logic read_pending_q;
  logic [15:0] read_delay_q;
  logic [63:0] read_addr_q;
  logic [1:0] read_response_q;
  logic rvalid_q;
  logic [31:0] rdata_q;

  logic aw_captured_q;
  logic [63:0] awaddr_q;
  logic aw_protocol_bad_q;
  logic w_captured_q;
  logic [31:0] wdata_q;
  logic [3:0] wstrb_q;
  logic w_protocol_bad_q;
  logic write_pending_q;
  logic [15:0] write_delay_q;
  logic [1:0] write_response_q;
  logic bvalid_q;

  integer initialize_index;
  integer lane_index;
  integer write_byte_index;

  initial begin
    if (MEM_BYTES < 1 || MEM_BYTES > 65536) begin
      $fatal(1, "axi_memory_model MEM_BYTES must be in 1..65536");
    end
    for (initialize_index = 0;
         initialize_index < MEM_BYTES;
         initialize_index = initialize_index + 1) begin
      memory[initialize_index] = 8'h00;
    end
  end

  task automatic write_byte(
    input logic [63:0] address,
    input logic [7:0] data
  );
    begin
      if (address >= MEM_BYTES) begin
        $fatal(1, "memory preload address out of range: 0x%016h", address);
      end
      memory[address[15:0]] = data;
    end
  endtask

  function automatic logic [7:0] read_byte(
    input logic [63:0] address
  );
    begin
      if (address >= MEM_BYTES) begin
        read_byte = 8'hxx;
      end else begin
        read_byte = memory[address[15:0]];
      end
    end
  endfunction

  assign s_axi_arready_o = !read_pending_q && !rvalid_q &&
                           (!ENABLE_BACKPRESSURE || (cycle_q[1:0] != 2'b01));
  assign s_axi_rid_o     = '0;
  assign s_axi_rdata_o   = rdata_q;
  assign s_axi_rresp_o   = read_response_q;
  assign s_axi_rlast_o   = 1'b1;
  assign s_axi_rvalid_o  = rvalid_q;

  assign s_axi_awready_o = !aw_captured_q && !write_pending_q && !bvalid_q &&
                           (!ENABLE_BACKPRESSURE || (cycle_q[1:0] != 2'b00));
  assign s_axi_wready_o  = !w_captured_q && !write_pending_q && !bvalid_q &&
                           (!ENABLE_BACKPRESSURE || (cycle_q[2:0] != 3'b011));
  assign s_axi_bid_o     = '0;
  assign s_axi_bresp_o   = write_response_q;
  assign s_axi_bvalid_o  = bvalid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cycle_q             <= '0;
      read_pending_q      <= 1'b0;
      read_delay_q        <= '0;
      read_addr_q         <= '0;
      read_response_q     <= AXI_OKAY;
      rvalid_q            <= 1'b0;
      rdata_q             <= '0;
      aw_captured_q       <= 1'b0;
      awaddr_q            <= '0;
      aw_protocol_bad_q   <= 1'b0;
      w_captured_q        <= 1'b0;
      wdata_q             <= '0;
      wstrb_q             <= '0;
      w_protocol_bad_q    <= 1'b0;
      write_pending_q     <= 1'b0;
      write_delay_q       <= '0;
      write_response_q    <= AXI_OKAY;
      bvalid_q            <= 1'b0;
      read_count_o        <= '0;
      write_count_o       <= '0;
      protocol_error_o    <= 1'b0;
    end else begin
      cycle_q <= cycle_q + 1'b1;

      if (s_axi_arvalid_i && s_axi_arready_o) begin
        read_addr_q     <= s_axi_araddr_i;
        read_pending_q  <= 1'b1;
        read_delay_q    <= (READ_LATENCY == 0) ? 16'd1 : READ_LATENCY;
        if ((s_axi_arid_i != 1'b0) || (s_axi_arlen_i != 0) ||
            (s_axi_arsize_i != 0) || (s_axi_arburst_i != 2'b01)) begin
          read_response_q  <= AXI_SLVERR;
          protocol_error_o <= 1'b1;
        end else if (s_axi_araddr_i >= MEM_BYTES) begin
          read_response_q <= AXI_DECERR;
        end else begin
          read_response_q <= AXI_OKAY;
        end
      end

      if (read_pending_q) begin
        if (read_delay_q > 1) begin
          read_delay_q <= read_delay_q - 1'b1;
        end else begin
          read_pending_q <= 1'b0;
          rvalid_q       <= 1'b1;
          rdata_q        <= '0;
          if (read_response_q == AXI_OKAY) begin
            unique case (read_addr_q[1:0])
              2'd0: rdata_q[7:0]   <= memory[read_addr_q[15:0]];
              2'd1: rdata_q[15:8]  <= memory[read_addr_q[15:0]];
              2'd2: rdata_q[23:16] <= memory[read_addr_q[15:0]];
              default: rdata_q[31:24] <= memory[read_addr_q[15:0]];
            endcase
          end
        end
      end

      if (rvalid_q && s_axi_rready_i) begin
        rvalid_q <= 1'b0;
        if (read_response_q == AXI_OKAY) begin
          read_count_o <= read_count_o + 1'b1;
        end
      end

      if (s_axi_awvalid_i && s_axi_awready_o) begin
        aw_captured_q <= 1'b1;
        awaddr_q      <= s_axi_awaddr_i;
        aw_protocol_bad_q <=
          (s_axi_awid_i != 1'b0) || (s_axi_awlen_i != 0) ||
          (s_axi_awsize_i != 0) || (s_axi_awburst_i != 2'b01);
      end

      if (s_axi_wvalid_i && s_axi_wready_o) begin
        w_captured_q     <= 1'b1;
        wdata_q          <= s_axi_wdata_i;
        wstrb_q          <= s_axi_wstrb_i;
        w_protocol_bad_q <= !s_axi_wlast_i ||
                            (s_axi_wstrb_i == 4'b0000) ||
                            ((s_axi_wstrb_i & (s_axi_wstrb_i - 1'b1)) != 0);
      end

      if (aw_captured_q && w_captured_q && !write_pending_q && !bvalid_q) begin
        aw_captured_q   <= 1'b0;
        w_captured_q    <= 1'b0;
        write_pending_q <= 1'b1;
        write_delay_q   <= (WRITE_LATENCY == 0) ? 16'd1 : WRITE_LATENCY;
        if (aw_protocol_bad_q || w_protocol_bad_q) begin
          write_response_q <= AXI_SLVERR;
          protocol_error_o <= 1'b1;
        end else if (awaddr_q >= MEM_BYTES) begin
          write_response_q <= AXI_DECERR;
        end else begin
          write_response_q <= AXI_OKAY;
          for (lane_index = 0; lane_index < 4; lane_index = lane_index + 1) begin
            write_byte_index = {awaddr_q[15:2], 2'b00} + lane_index;
            if (wstrb_q[lane_index] && (write_byte_index < MEM_BYTES)) begin
              memory[write_byte_index] <= wdata_q[lane_index*8 +: 8];
            end
          end
        end
      end

      if (write_pending_q) begin
        if (write_delay_q > 1) begin
          write_delay_q <= write_delay_q - 1'b1;
        end else begin
          write_pending_q <= 1'b0;
          bvalid_q        <= 1'b1;
        end
      end

      if (bvalid_q && s_axi_bready_i) begin
        bvalid_q <= 1'b0;
        if (write_response_q == AXI_OKAY) begin
          write_count_o <= write_count_o + 1'b1;
        end
      end
    end
  end

endmodule
