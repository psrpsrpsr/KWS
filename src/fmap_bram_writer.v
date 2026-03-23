`timescale 1ns / 1ps
// ============================================================================
// fmap_bram_writer.v
// Accepts AXI-Stream input and writes to BRAM sequentially.
// Writes until tlast is received.
// ============================================================================

module fmap_bram_writer (
    input  wire        aclk,
    input  wire        aresetn,

    // Control
    input  wire        enable,
    output reg         done,
    output reg  [15:0] wr_count,

    // AXI-Stream input
    input  wire [23:0] s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,
    output wire        s_tready,

    // BRAM write port
    output reg  [14:0] bram_addr,
    output reg         bram_we,
    output reg  [23:0] bram_din
);

    assign s_tready = enable && !done;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            bram_addr <= 0;
            bram_we   <= 0;
            bram_din  <= 0;
            done      <= 0;
            wr_count  <= 0;
        end else begin
            bram_we <= 0;
            if (enable && !done && s_tvalid && s_tready) begin
                bram_we   <= 1;
                bram_addr <= wr_count[14:0];
                bram_din  <= s_tdata;
                wr_count  <= wr_count + 1;
                if (s_tlast) done <= 1;
            end
        end
    end

endmodule
