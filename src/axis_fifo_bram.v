`timescale 1ns / 1ps
// ============================================================================
// axis_fifo_bram.v
// AXI-Stream FIFO with BRAM-inferred storage (FWFT output).
// Drop-in replacement for axis_fifo_simple.
//
// Architecture:
//   - mem[] with (* ram_style = "block" *) for BRAM inference
//   - Synchronous read (1-cycle latency): bram_dout valid 1 cycle after rd_addr set
//   - 1-deep output register for FWFT behavior
//   - Separate count register tracks occupancy (avoids pointer comparison issues)
// ============================================================================

module axis_fifo_bram #(
    parameter DEPTH  = 1024,
    parameter DATA_W = 25
)(
    input  wire                aclk,
    input  wire                aresetn,

    input  wire [DATA_W-2:0]  s_tdata,
    input  wire                s_tvalid,
    input  wire                s_tlast,
    output wire                s_tready,

    output wire [DATA_W-2:0]  m_tdata,
    output wire                m_tvalid,
    output wire                m_tlast,
    input  wire                m_tready
);

    localparam AW = $clog2(DEPTH);

    (* ram_style = "block" *) reg [DATA_W-1:0] mem [0:DEPTH-1];

    reg [AW:0] wr_ptr, rd_ptr;

    wire [AW:0] used = wr_ptr - rd_ptr;
    wire w_full  = (used == DEPTH);

    assign s_tready = !w_full;

    // ---------------------------------------------------------------
    // Write side
    // ---------------------------------------------------------------
    wire do_wr = s_tvalid && !w_full;

    always @(posedge aclk) begin
        if (do_wr)
            mem[wr_ptr[AW-1:0]] <= {s_tlast, s_tdata};
    end

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn)
            wr_ptr <= 0;
        else if (do_wr)
            wr_ptr <= wr_ptr + 1;
    end

    // ---------------------------------------------------------------
    // Read side with FWFT output register
    // ---------------------------------------------------------------
    // State encoding:
    //   S_EMPTY   : out_reg invalid, no read in flight
    //   S_READING : read issued, waiting 1 cycle for BRAM output
    //   S_VALID   : out_reg holds valid data, presented to consumer
    localparam S_EMPTY   = 2'd0,
               S_READING = 2'd1,
               S_VALID   = 2'd2;

    reg [1:0] rd_state;
    reg [DATA_W-1:0] out_reg;

    assign m_tvalid = (rd_state == S_VALID);
    assign {m_tlast, m_tdata} = out_reg;

    // BRAM synchronous read output (1-cycle latency)
    reg [DATA_W-1:0] bram_dout;
    always @(posedge aclk) begin
        bram_dout <= mem[rd_ptr[AW-1:0]];
    end

    // The FIFO has unread data when rd_ptr != wr_ptr
    // But we must be careful: wr_ptr updates on do_wr in the same cycle,
    // so "unread data available" = (rd_ptr != wr_ptr) BEFORE this cycle's write.
    // This is correct since wr_ptr hasn't been updated yet (non-blocking).
    wire has_unread = (rd_ptr != wr_ptr);

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            rd_state <= S_EMPTY;
            rd_ptr   <= 0;
        end else begin
            case (rd_state)
                S_EMPTY: begin
                    if (has_unread) begin
                        rd_ptr   <= rd_ptr + 1;
                        rd_state <= S_READING;
                    end
                end

                S_READING: begin
                    out_reg  <= bram_dout;
                    rd_state <= S_VALID;
                end

                S_VALID: begin
                    if (m_tready) begin
                        if (has_unread) begin
                            rd_ptr   <= rd_ptr + 1;
                            rd_state <= S_READING;
                        end else begin
                            rd_state <= S_EMPTY;
                        end
                    end
                end

                default: rd_state <= S_EMPTY;
            endcase
        end
    end

endmodule
