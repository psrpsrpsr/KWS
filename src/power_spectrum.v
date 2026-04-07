`timescale 1ns / 1ps
// ============================================================================
// power_spectrum.v
// Replaces CORDIC: computes |X|^2 = Re^2 + Im^2 from FFT complex output.
//
// Uses full signed 32-bit Re and Im from FFT. Squares each using two
// registered multiply stages (DSP48 infers 32x32 as partial products).
// Output: configurable right-shift to fit in 32 bits.
//
// Pipeline: 3 stages (register inputs → multiply → sum + shift)
// ============================================================================

module power_spectrum #(
    parameter OUT_SHIFT = 0   // right-shift applied to 64-bit power before output
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Slave: from FFT (64-bit complex: {Im[31:0], Re[31:0]})
    input  wire [63:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,

    // Master: power spectrum (32-bit unsigned)
    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast
);

    // Full 32-bit signed components
    wire signed [31:0] re_full;
    wire signed [31:0] im_full;
    assign re_full = s_axis_tdata[31:0];
    assign im_full = s_axis_tdata[63:32];

    // ---------- Stage 1: Register inputs ----------
    reg signed [31:0] re_r, im_r;
    reg s1_valid, s1_last;

    always @(posedge aclk) begin
        if (!aresetn) begin
            re_r <= 0; im_r <= 0;
            s1_valid <= 0; s1_last <= 0;
        end else begin
            re_r     <= re_full;
            im_r     <= im_full;
            s1_valid <= s_axis_tvalid;
            s1_last  <= s_axis_tlast;
        end
    end

    // ---------- Stage 2: Multiply (DSP48 infers) ----------
    reg [63:0] re_sq, im_sq;
    reg s2_valid, s2_last;

    always @(posedge aclk) begin
        if (!aresetn) begin
            re_sq <= 0; im_sq <= 0;
            s2_valid <= 0; s2_last <= 0;
        end else begin
            // Signed multiply then take absolute (result always positive)
            re_sq    <= re_r * re_r;
            im_sq    <= im_r * im_r;
            s2_valid <= s1_valid;
            s2_last  <= s1_last;
        end
    end

    // ---------- Stage 3: Sum + shift + output ----------
    wire [64:0] power_sum;
    assign power_sum = {1'b0, re_sq} + {1'b0, im_sq};

    // Apply right-shift and saturate to 32 bits
    wire [64:0] shifted;
    assign shifted = power_sum >> OUT_SHIFT;

    // Saturate: if any bit above bit 31 is set, output max
    wire overflow;
    assign overflow = |shifted[64:32];

    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tdata  <= 0;
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
        end else begin
            m_axis_tvalid <= s2_valid;
            m_axis_tlast  <= s2_last;
            m_axis_tdata  <= overflow ? 32'hFFFFFFFF : shifted[31:0];
        end
    end

endmodule
