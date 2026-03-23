`timescale 1ns / 1ps
// ============================================================================
// stream_fork.v
// AXI-Stream 1-to-2 fork: replicates one input stream to two output ports.
// Both outputs see identical data. Handshake: upstream ready only when
// both downstream ports are ready (or have already accepted current beat).
// ============================================================================

module stream_fork (
    input  wire        aclk,
    input  wire        aresetn,

    // Slave (input)
    input  wire [23:0] s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,
    output wire        s_tready,

    // Master A
    output wire [23:0] ma_tdata,
    output wire        ma_tvalid,
    output wire        ma_tlast,
    input  wire        ma_tready,

    // Master B
    output wire [23:0] mb_tdata,
    output wire        mb_tvalid,
    output wire        mb_tlast,
    input  wire        mb_tready
);

    reg a_sent, b_sent;

    wire a_done = a_sent || (ma_tvalid && ma_tready);
    wire b_done = b_sent || (mb_tvalid && mb_tready);

    assign ma_tdata  = s_tdata;
    assign ma_tvalid = s_tvalid && !a_sent;
    assign ma_tlast  = s_tlast;

    assign mb_tdata  = s_tdata;
    assign mb_tvalid = s_tvalid && !b_sent;
    assign mb_tlast  = s_tlast;

    assign s_tready  = a_done && b_done;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            a_sent <= 0;
            b_sent <= 0;
        end else begin
            if (s_tvalid && s_tready) begin
                a_sent <= 0;
                b_sent <= 0;
            end else begin
                if (ma_tvalid && ma_tready) a_sent <= 1;
                if (mb_tvalid && mb_tready) b_sent <= 1;
            end
        end
    end

endmodule
