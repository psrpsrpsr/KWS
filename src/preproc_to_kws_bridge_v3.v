`timescale 1ns / 1ps
// ============================================================================
// preproc_to_kws_bridge_v3.v
// Bridge between preprocessor_v3 (log2 Q16.16) and kws_top (ln*ACT_SCALE 21-bit)
//
// preprocessor_v3 outputs: log2(mel_out) in Q16.16
//   where mel_out = sum(power_out * coeff) >> 15
//   and power_out = (Re^2 + Im^2) >> POST_SHIFT
//
// To recover the true float mel value:
//   mel_float = mel_out / 2^(30 - POST_SHIFT)
//   ln(mel_float) = (log2(mel_out) - OFFSET_LOG2) * ln(2)
//   where OFFSET_LOG2 = 30 - POST_SHIFT = 25 (for POST_SHIFT=5)
//
// kws_top expects: q = round(ln(mel_float) * ACT_SCALE)
//   q = (log2_Q16.16 - OFFSET_Q16) * SCALE_K >> 16
//
// Pipeline: 2 stages (subtract + multiply, then shift + saturate)
// ============================================================================

module preproc_to_kws_bridge_v3 #(
    parameter OFFSET_Q16 = 1638400,  // 25 * 65536 (for POST_SHIFT=5)
    parameter SCALE_K    = 2839,     // round(ln(2) * 4096)
    parameter TOTAL_SAMP = 4040      // 40 mel bins * 101 frames
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Slave: from preprocessor_v3 (32-bit Q16.16 log2)
    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    // Master: to kws_top (32-bit, lower 21 bits = signed ln*4096)
    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready
);

    // Pipeline control
    wire pipe_ready;
    assign pipe_ready = m_axis_tready || !m_axis_tvalid;
    assign s_axis_tready = pipe_ready;

    // ---------- Stage 1: subtract offset, then multiply by SCALE_K ----------
    reg        s1_valid, s1_last;
    reg signed [43:0] s1_product;  // (signed 32-bit) * 12-bit = 44-bit max
    reg [12:0] s1_count;

    // Subtract offset: the result is signed (can be negative since log2 < 25 for small mel)
    wire signed [31:0] corrected;
    assign corrected = $signed(s_axis_tdata) - $signed(OFFSET_Q16);

    always @(posedge aclk) begin
        if (!aresetn) begin
            s1_valid   <= 0;
            s1_last    <= 0;
            s1_product <= 0;
            s1_count   <= 0;
        end else if (pipe_ready) begin
            s1_valid <= s_axis_tvalid;
            if (s_axis_tvalid) begin
                s1_product <= corrected * $signed({1'b0, SCALE_K[11:0]});
                s1_count   <= (s1_count == TOTAL_SAMP - 1) ? 13'd0 : s1_count + 1;
                s1_last    <= (s1_count == TOTAL_SAMP - 1);
            end else begin
                s1_last <= 0;
            end
        end
    end

    // ---------- Stage 2: shift, round, saturate, output ----------
    localparam signed [20:0] SAT_POS = 21'sd1048575;
    localparam signed [20:0] SAT_NEG = -21'sd1048576;

    wire signed [27:0] shifted;
    assign shifted = s1_product[43:16];  // >> 16
    wire round_bit = s1_product[15];
    wire signed [28:0] rounded = shifted + $signed({28'd0, round_bit});

    wire signed [20:0] saturated;
    assign saturated = (rounded > $signed({{8{1'b0}}, SAT_POS})) ? SAT_POS :
                       (rounded < $signed({{8{SAT_NEG[20]}}, SAT_NEG})) ? SAT_NEG :
                       rounded[20:0];

    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
            m_axis_tdata  <= 0;
        end else if (pipe_ready) begin
            m_axis_tvalid <= s1_valid;
            m_axis_tlast  <= s1_last;
            if (s1_valid)
                m_axis_tdata <= {{11{saturated[20]}}, saturated};
            else
                m_axis_tdata <= 0;
        end
    end

endmodule
