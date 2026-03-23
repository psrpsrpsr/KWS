`timescale 1ns / 1ps
// ============================================================================
// kws_top.v
// Top-level KWS system: Header -> Body (12 blocks) -> Classifier -> 12 logits
// Input:  (1, 40, 101) = 4040 x 32-bit (log-mel spectrogram from preprocessor)
// Output: 12 x 24-bit logits
// ============================================================================

module kws_top #(parameter W = 101)(
    input  wire        aclk,
    input  wire        aresetn,

    // Input from preprocessor (32-bit log-mel)
    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    // Output: 12 logits
    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready
);

    // Header -> Body wires
    wire [23:0] hdr_out_tdata;
    wire        hdr_out_tvalid, hdr_out_tlast, hdr_out_tready;

    // Body -> Classifier wires
    wire [23:0] body_out_tdata;
    wire        body_out_tvalid, body_out_tlast, body_out_tready;

    // ===============================================================
    // 1. Header Conv2D: (1,40,101) -> (16,20,101)
    // ===============================================================
    header_conv2d_v2 u_header (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tready (s_axis_tready),
        .m_axis_tdata  (hdr_out_tdata),
        .m_axis_tvalid (hdr_out_tvalid),
        .m_axis_tlast  (hdr_out_tlast),
        .m_axis_tready (hdr_out_tready)
    );

    // ===============================================================
    // 2. Body: (16,20,101) -> (20,5,101) via 12 BCResBlocks
    // ===============================================================
    body_engine_full #(.W(W)) u_body (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (hdr_out_tdata),
        .s_axis_tvalid (hdr_out_tvalid),
        .s_axis_tlast  (hdr_out_tlast),
        .s_axis_tready (hdr_out_tready),
        .m_axis_tdata  (body_out_tdata),
        .m_axis_tvalid (body_out_tvalid),
        .m_axis_tlast  (body_out_tlast),
        .m_axis_tready (body_out_tready)
    );

    // ===============================================================
    // 3. Classifier: (20,5,101) -> (12,1,1)
    // ===============================================================
    // Classifier conv1x1 shares conv1x1_weight_rom with body.
    // Body uses addresses 0..735 (trans weights for 4 transition blocks).
    // Classifier conv1x1 weights start at offset 1024 (next power of 2 after 736).
    // BN scale/bias: body uses 0..55, classifier starts at 64.
    localparam CLS_ROM_OFF = 16'd1024;
    localparam CLS_BN_OFF  = 8'd64;

    classifier #(.C_IN(20), .C_MID(32), .C_OUT(12), .H_IN(5), .W(W)) u_cls (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (body_out_tdata),
        .s_axis_tvalid (body_out_tvalid),
        .s_axis_tlast  (body_out_tlast),
        .s_axis_tready (body_out_tready),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tready (m_axis_tready),
        .conv1x1_rom_offset(CLS_ROM_OFF),
        .conv1x1_bn_offset (CLS_BN_OFF)
    );

endmodule
