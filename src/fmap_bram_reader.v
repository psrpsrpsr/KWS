`timescale 1ns / 1ps
// ============================================================================
// fmap_bram_reader.v
// Reads a feature map from BRAM and drives an AXI-Stream output.
// Reads 'count' values starting from addr 0. BRAM read latency = 1.
// ============================================================================

module fmap_bram_reader (
    input  wire        aclk,
    input  wire        aresetn,

    // Control
    input  wire        start,
    input  wire [15:0] count,      // total values to read
    output reg         done,

    // BRAM read port
    output reg  [14:0] bram_addr,
    output reg         bram_en,
    input  wire [23:0] bram_dout,

    // AXI-Stream output
    output reg  [23:0] m_tdata,
    output reg         m_tvalid,
    output reg         m_tlast,
    input  wire        m_tready
);

    localparam S_IDLE    = 2'd0;
    localparam S_ISSUE   = 2'd1;
    localparam S_SEND    = 2'd2;

    reg [1:0]  state;
    reg [15:0] rd_cnt;
    reg [15:0] out_cnt;
    reg        data_ready;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state      <= S_IDLE;
            rd_cnt     <= 0;
            out_cnt    <= 0;
            done       <= 0;
            bram_addr  <= 0;
            bram_en    <= 0;
            data_ready <= 0;
            m_tdata    <= 0;
            m_tvalid   <= 0;
            m_tlast    <= 0;
        end else begin
            bram_en <= 0;

            if (m_tvalid && m_tready) begin
                m_tvalid <= 0;
                m_tlast  <= 0;
            end

            case (state)
                S_IDLE: begin
                    done <= 0;
                    if (start) begin
                        rd_cnt  <= 0;
                        out_cnt <= 0;
                        bram_addr <= 0;
                        bram_en   <= 1;
                        state <= S_ISSUE;
                    end
                end

                S_ISSUE: begin
                    // BRAM data will be valid next cycle
                    data_ready <= 1;
                    rd_cnt <= rd_cnt + 1;
                    if (rd_cnt + 1 < count) begin
                        bram_addr <= rd_cnt + 1;
                        bram_en   <= 1;
                    end
                    state <= S_SEND;
                end

                S_SEND: begin
                    if (!m_tvalid || m_tready) begin
                        m_tdata  <= bram_dout;
                        m_tvalid <= 1;
                        m_tlast  <= (out_cnt == count - 1);
                        out_cnt  <= out_cnt + 1;

                        if (out_cnt == count - 1) begin
                            done  <= 1;
                            state <= S_IDLE;
                        end else if (rd_cnt < count) begin
                            bram_addr <= rd_cnt;
                            bram_en   <= 1;
                            rd_cnt    <= rd_cnt + 1;
                            state <= S_ISSUE;
                        end else begin
                            state <= S_ISSUE;
                        end
                    end
                end
            endcase
        end
    end

endmodule
