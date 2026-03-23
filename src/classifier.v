`timescale 1ns / 1ps
// ============================================================================
// classifier.v
// BCResNet classifier: DWConv5x5 -> Conv1x1+BN+ReLU -> GlobalAvgPool -> FC+bias
// Input: (20, 5, 101) = 10100 values. Output: (12, 1, 1) = 12 logits.
// ============================================================================

module classifier #(
    parameter C_IN  = 20,
    parameter C_MID = 32,
    parameter C_OUT = 12,
    parameter H_IN  = 5,
    parameter W     = 101
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready,

    // ROM offsets for shared ROMs in kws_top (default 0 for standalone use)
    input  wire [15:0] conv1x1_rom_offset,
    input  wire [7:0]  conv1x1_bn_offset
);

    // ===============================================================
    // Internal buses
    // ===============================================================
    wire [23:0] dw_out_tdata;
    wire        dw_out_tvalid, dw_out_tlast, dw_out_tready;

    wire [23:0] c1_out_tdata;
    wire        c1_out_tvalid, c1_out_tlast, c1_out_tready;

    wire [23:0] gap_out_tdata;
    wire        gap_out_tvalid, gap_out_tlast, gap_out_tready;

    // ===============================================================
    // 1. DW Conv 5x5
    // ===============================================================
    dw_conv2d_5x5 #(
        .C(C_IN), .H_IN(H_IN), .W(W), .KH(5), .KW(5), .PAD_W(2)
    ) u_dw5x5 (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(dw_out_tdata), .m_axis_tvalid(dw_out_tvalid),
        .m_axis_tlast(dw_out_tlast), .m_axis_tready(dw_out_tready)
    );

    // ===============================================================
    // 2. Conv1x1 (20->32) + BN + ReLU
    // ===============================================================
    conv1x1_serial #(
        .C_IN(C_IN), .C_OUT(C_MID), .BN_ENABLE(1)
    ) u_conv1x1 (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(dw_out_tdata), .s_axis_tvalid(dw_out_tvalid),
        .s_axis_tlast(dw_out_tlast), .s_axis_tready(dw_out_tready),
        .m_axis_tdata(c1_out_tdata), .m_axis_tvalid(c1_out_tvalid),
        .m_axis_tlast(c1_out_tlast), .m_axis_tready(c1_out_tready),
        .rom_offset(conv1x1_rom_offset), .bn_offset(conv1x1_bn_offset)
    );

    // ===============================================================
    // 3. Global Avg Pool (along W)
    // ===============================================================
    global_avg_pool_w #(
        .C(C_MID), .W(W)
    ) u_gap (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(c1_out_tdata), .s_axis_tvalid(c1_out_tvalid),
        .s_axis_tlast(c1_out_tlast), .s_axis_tready(c1_out_tready),
        .m_axis_tdata(gap_out_tdata), .m_axis_tvalid(gap_out_tvalid),
        .m_axis_tlast(gap_out_tlast), .m_axis_tready(gap_out_tready)
    );

    // ===============================================================
    // 4. FC: Conv1x1 (32->12) + bias
    // ===============================================================
    conv1x1_bias #(
        .C_IN(C_MID), .C_OUT(C_OUT)
    ) u_fc (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(gap_out_tdata), .s_axis_tvalid(gap_out_tvalid),
        .s_axis_tlast(gap_out_tlast), .s_axis_tready(gap_out_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );

endmodule
