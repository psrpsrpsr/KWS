`timescale 1ns / 1ps
// ============================================================================
// bcresblock_engine.v
// Complete BCResBlock: wires together Steps 1-6 sub-modules.
//
// Data flow (Stage0.Block0 transition example):
//   Input (C_IN,H,W) -> [conv1x1 BN=1] -> (C_OUT,H,W)
//                     -> [dw_conv2d_3x1] -> (C_OUT,H_OUT,W)
//                     -> [stream_fork] --A--> [avg_pool] -> (C_OUT,1,W)
//                                      \-B--> [res_add aux]
//                     -> [dw_conv1d_1x3_silu] -> (C_OUT,1,W)
//                     -> [pw_conv1x1_core BN=0] -> (C_OUT,1,W)
//                     -> [res_add f1]
//                     -> [residual_add_relu] -> Output (C_OUT,H_OUT,W)
//
// All interfaces: 24-bit AXI-Stream, channel-serial, parallelism=2
// ============================================================================

module bcresblock_engine #(
    parameter C_IN          = 16,
    parameter C_OUT         = 8,
    parameter H_IN          = 20,
    parameter H_OUT         = 20,
    parameter W             = 101,
    parameter STRIDE_H      = 1,
    parameter DILATION       = 1,
    parameter HAS_TRANSITION = 1,
    parameter HAS_SHORTCUT   = 0,
    parameter SSN_GROUPS     = 5,
    parameter PAD_H          = 1,
    parameter KERNEL_H       = 3,
    parameter FIFO_DEPTH     = 1024,
    parameter USE_SMALL_BRAM = 0
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Block input
    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    // Shortcut input (only used when HAS_SHORTCUT=1)
    input  wire [23:0] sc_tdata,
    input  wire        sc_tvalid,
    output wire        sc_tready,

    // Block output
    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready,

    // ROM address offsets for unified ROM (default 0 = backward compatible)
    input  wire [15:0] trans_w_offset,
    input  wire [7:0]  trans_bn_offset,
    input  wire [9:0]  dw_w_offset,
    input  wire [9:0]  dw_ssn_offset,
    input  wire [9:0]  dw1d_w_offset,
    input  wire [7:0]  dw1d_bn_offset,
    input  wire [15:0] pw_w_offset,
    input  wire [4:0]  pw_shift
);

    // ===============================================================
    // Internal AXI-Stream buses
    // ===============================================================

    // trans -> dw_conv input (or bypass if no transition)
    wire [23:0] trans_out_tdata;
    wire        trans_out_tvalid, trans_out_tlast, trans_out_tready;

    // dw_conv output
    wire [23:0] dw_out_tdata;
    wire        dw_out_tvalid, dw_out_tlast, dw_out_tready;

    // fork port A -> avg_pool
    wire [23:0] fork_a_tdata;
    wire        fork_a_tvalid, fork_a_tlast, fork_a_tready;

    // fork port B -> residual_add aux
    wire [23:0] fork_b_tdata;
    wire        fork_b_tvalid, fork_b_tlast, fork_b_tready;

    // avg_pool output -> FIFO -> dw1d input
    wire [23:0] avg_out_tdata;
    wire        avg_out_tvalid, avg_out_tlast, avg_out_tready;
    wire [23:0] fifo_out_tdata;
    wire        fifo_out_tvalid, fifo_out_tlast, fifo_out_tready;

    // dw1d output -> pw input
    wire [23:0] dw1d_out_tdata;
    wire        dw1d_out_tvalid, dw1d_out_tlast, dw1d_out_tready;

    // pw output -> residual_add f1
    wire [23:0] pw_out_tdata;
    wire        pw_out_tvalid, pw_out_tlast, pw_out_tready;

    // ===============================================================
    // 1. Transition conv1x1 (only if HAS_TRANSITION=1)
    // ===============================================================
    generate
        if (HAS_TRANSITION) begin : GEN_TRANS
            conv1x1_serial #(
                .C_IN     (C_IN),
                .C_OUT    (C_OUT),
                .BN_ENABLE(1)
            ) u_trans_conv (
                .aclk          (aclk),
                .aresetn       (aresetn),
                .s_axis_tdata  (s_axis_tdata),
                .s_axis_tvalid (s_axis_tvalid),
                .s_axis_tlast  (s_axis_tlast),
                .s_axis_tready (s_axis_tready),
                .m_axis_tdata  (trans_out_tdata),
                .m_axis_tvalid (trans_out_tvalid),
                .m_axis_tlast  (trans_out_tlast),
                .m_axis_tready (trans_out_tready),
                .rom_offset    (trans_w_offset),
                .bn_offset     (trans_bn_offset)
            );
        end else begin : GEN_NO_TRANS
            assign trans_out_tdata  = s_axis_tdata;
            assign trans_out_tvalid = s_axis_tvalid;
            assign trans_out_tlast  = s_axis_tlast;
            assign s_axis_tready    = trans_out_tready;
        end
    endgenerate

    // ===============================================================
    // 2. Depthwise Conv2D (3,1) + SSN
    // ===============================================================
    dw_conv2d_3x1_serial #(
        .C         (C_OUT),
        .H_IN      (HAS_TRANSITION ? H_IN : H_IN),
        .H_OUT     (H_OUT),
        .W         (W),
        .STRIDE_H  (STRIDE_H),
        .PAD_H     (PAD_H),
        .KERNEL_H  (KERNEL_H),
        .SSN_GROUPS(SSN_GROUPS)
    ) u_dw_conv (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (trans_out_tdata),
        .s_axis_tvalid (trans_out_tvalid),
        .s_axis_tlast  (trans_out_tlast),
        .s_axis_tready (trans_out_tready),
        .m_axis_tdata  (dw_out_tdata),
        .m_axis_tvalid (dw_out_tvalid),
        .m_axis_tlast  (dw_out_tlast),
        .m_axis_tready (dw_out_tready),
        .w_rom_offset  (dw_w_offset),
        .ssn_rom_offset(dw_ssn_offset)
    );

    // ===============================================================
    // 3. Stream fork: dw_conv output -> avg_pool (A) + res_add aux (B)
    // ===============================================================
    stream_fork u_fork (
        .aclk     (aclk),
        .aresetn  (aresetn),
        .s_tdata  (dw_out_tdata),
        .s_tvalid (dw_out_tvalid),
        .s_tlast  (dw_out_tlast),
        .s_tready (dw_out_tready),
        .ma_tdata (fork_a_tdata),
        .ma_tvalid(fork_a_tvalid),
        .ma_tlast (fork_a_tlast),
        .ma_tready(fork_a_tready),
        .mb_tdata (fork_b_tdata),
        .mb_tvalid(fork_b_tvalid),
        .mb_tlast (fork_b_tlast),
        .mb_tready(fork_b_tready)
    );

    // ===============================================================
    // 4. Average Pool (frequency dimension)
    // DIV_M = round(2^16 / H_OUT), computed at elaboration time
    // ===============================================================
    localparam AVG_DIV_M = (65536 + H_OUT / 2) / H_OUT;

    avg_pool_freq #(
        .C    (C_OUT),
        .H    (H_OUT),
        .W    (W),
        .DIV_M(AVG_DIV_M)
    ) u_avg_pool (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (fork_a_tdata),
        .s_axis_tvalid (fork_a_tvalid),
        .s_axis_tlast  (fork_a_tlast),
        .s_axis_tready (fork_a_tready),
        .m_axis_tdata  (avg_out_tdata),
        .m_axis_tvalid (avg_out_tvalid),
        .m_axis_tlast  (avg_out_tlast),
        .m_axis_tready (avg_out_tready)
    );

    // ===============================================================
    // 4b. FIFO between avg_pool output and dw1d input
    // Prevents deadlock: avg_pool outputs while res_add is still in S_STORE_AUX
    // Depth = C_OUT * W = 808 for Stage0.Block0, use 1024 (next power of 2)
    // ===============================================================
    axis_fifo_bram #(
        .DEPTH (FIFO_DEPTH),
        .DATA_W(25)
    ) u_f1_fifo (
        .aclk    (aclk),
        .aresetn (aresetn),
        .s_tdata (avg_out_tdata),
        .s_tvalid(avg_out_tvalid),
        .s_tlast (avg_out_tlast),
        .s_tready(avg_out_tready),
        .m_tdata (fifo_out_tdata),
        .m_tvalid(fifo_out_tvalid),
        .m_tlast (fifo_out_tlast),
        .m_tready(fifo_out_tready)
    );

    // ===============================================================
    // 5. DW Conv1D (1,3) + BN + SiLU
    // ===============================================================
    dw_conv1d_1x3_silu #(
        .C       (C_OUT),
        .W       (W),
        .DILATION(DILATION)
    ) u_dw1d (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (fifo_out_tdata),
        .s_axis_tvalid (fifo_out_tvalid),
        .s_axis_tlast  (fifo_out_tlast),
        .s_axis_tready (fifo_out_tready),
        .m_axis_tdata  (dw1d_out_tdata),
        .m_axis_tvalid (dw1d_out_tvalid),
        .m_axis_tlast  (dw1d_out_tlast),
        .m_axis_tready (dw1d_out_tready),
        .w_rom_offset  (dw1d_w_offset),
        .bn_rom_offset (dw1d_bn_offset)
    );

    // ===============================================================
    // 6. Pointwise Conv1x1 (BN_ENABLE=0)
    // ===============================================================
    pw_conv1x1_core #(
        .C_IN (C_OUT),
        .C_OUT(C_OUT)
    ) u_pw_conv (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (dw1d_out_tdata),
        .s_axis_tvalid (dw1d_out_tvalid),
        .s_axis_tlast  (dw1d_out_tlast),
        .s_axis_tready (dw1d_out_tready),
        .m_axis_tdata  (pw_out_tdata),
        .m_axis_tvalid (pw_out_tvalid),
        .m_axis_tlast  (pw_out_tlast),
        .m_axis_tready (pw_out_tready),
        .rom_offset    (pw_w_offset),
        .output_shift  (pw_shift)
    );

    // ===============================================================
    // 7. Residual Add + ReLU
    // ===============================================================
    residual_add_relu #(
        .C            (C_OUT),
        .H            (H_OUT),
        .W            (W),
        .HAS_SHORTCUT (HAS_SHORTCUT),
        .USE_SMALL_BRAM(USE_SMALL_BRAM)
    ) u_res_add (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .aux_tdata     (fork_b_tdata),
        .aux_tvalid    (fork_b_tvalid),
        .aux_tlast     (fork_b_tlast),
        .aux_tready    (fork_b_tready),
        .f1_tdata      (pw_out_tdata),
        .f1_tvalid     (pw_out_tvalid),
        .f1_tlast      (pw_out_tlast),
        .f1_tready     (pw_out_tready),
        .sc_tdata      (sc_tdata),
        .sc_tvalid     (sc_tvalid),
        .sc_tready     (sc_tready),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tready (m_axis_tready)
    );

endmodule
