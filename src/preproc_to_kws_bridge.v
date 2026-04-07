`timescale 1ns / 1ps
// ============================================================================
// preproc_to_kws_bridge.v
// Bridge between preprocessor (log2 Q16.16) and kws_top (ln*ACT_SCALE 21-bit)
//
// Conversion:
//   preprocessor output P = log2(mel_energy) in Q16.16
//   kws_top expects      q = round(ln(mel_energy) * ACT_SCALE)
//
//   ln(x) = log2(x) * ln(2) = log2(x) * 0.693147...
//   q = (P / 2^16) * 0.693147 * 4096 = P * 2838.55 / 65536
//   Hardware: q = (P * SCALE_K + ROUND) >> 16
//     where SCALE_K = 2839, ROUND = 32768 (0.5 in Q16)
//
// Also handles tlast: preprocessor asserts tlast every 40 mel bins (per frame),
// but kws_top header_conv2d_v2 uses count-based input, so tlast is passed as-is.
// An optional FRAME_TOTAL counter generates a "real" final tlast for bookkeeping.
// ============================================================================

module preproc_to_kws_bridge #(
    parameter SCALE_K    = 2839,  // ln(2) * ACT_SCALE / 65536 * 65536
    parameter TOTAL_SAMP = 4040   // 40 mel bins * 101 frames
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Slave: from preprocessor (32-bit Q16.16 log2)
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

    // ---------- Stage 1: multiply by SCALE_K ----------
    reg        s1_valid, s1_last;
    reg [43:0] s1_product;  // 32 * 12 = 44 bits max
    reg [12:0] s1_count;

    always @(posedge aclk) begin
        if (!aresetn) begin
            s1_valid   <= 0;
            s1_last    <= 0;
            s1_product <= 0;
            s1_count   <= 0;
        end else if (pipe_ready) begin
            s1_valid <= s_axis_tvalid;
            if (s_axis_tvalid) begin
                s1_product <= s_axis_tdata * SCALE_K;
                s1_count   <= (s1_count == TOTAL_SAMP - 1) ? 13'd0 : s1_count + 1;
                s1_last    <= (s1_count == TOTAL_SAMP - 1);
            end else begin
                s1_last <= 0;
            end
        end
    end

    // ---------- Stage 2: shift, round, saturate, output ----------
    localparam signed [20:0] SAT_POS = 21'sd1048575;  // 2^20 - 1
    localparam signed [20:0] SAT_NEG = -21'sd1048576; // -2^20

    wire [27:0] shifted = s1_product[43:16];  // >> 16
    wire        round_bit = s1_product[15];
    wire signed [28:0] rounded = $signed({1'b0, shifted}) + $signed({28'd0, round_bit});

    // Saturate to 21-bit signed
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
                m_axis_tdata <= {{11{saturated[20]}}, saturated};  // sign-extend to 32-bit
            else
                m_axis_tdata <= 0;
        end
    end

endmodule
