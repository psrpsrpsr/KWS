`timescale 1ns / 1ps
// ============================================================================
// bcresblock_engine_rt.v
// Runtime-configurable BCResBlock engine for dual-engine body scheduler.
// Topology remains compile-time (transition / non-transition), while
// C/H/stride/dilation/div_m/offsets are supplied at runtime.
// ============================================================================

module bcresblock_engine_rt #(
    parameter W              = 101,
    parameter HAS_TRANSITION = 1,
    parameter HAS_SHORTCUT   = 0,
    parameter SSN_GROUPS     = 5,
    parameter FIFO_DEPTH     = 2048
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c_in,
    input  wire [5:0]  active_c_out,
    input  wire [5:0]  active_h_in,
    input  wire [5:0]  active_h_out,
    input  wire [1:0]  active_stride_h,
    input  wire [3:0]  active_dilation,
    input  wire [15:0] active_div_m,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    input  wire [23:0] sc_tdata,
    input  wire        sc_tvalid,
    output wire        sc_tready,

    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready,

    input  wire [15:0] trans_w_offset,
    input  wire [7:0]  trans_bn_offset,
    input  wire [9:0]  dw_w_offset,
    input  wire [9:0]  dw_ssn_offset,
    input  wire [9:0]  dw1d_w_offset,
    input  wire [7:0]  dw1d_bn_offset,
    input  wire [15:0] pw_w_offset,
    input  wire [4:0]  pw_shift
);

    wire [23:0] trans_out_tdata;
    wire        trans_out_tvalid, trans_out_tlast, trans_out_tready;

    wire [23:0] dw_out_tdata;
    wire        dw_out_tvalid, dw_out_tlast, dw_out_tready;

    wire [23:0] fork_a_tdata, fork_b_tdata;
    wire        fork_a_tvalid, fork_a_tlast, fork_a_tready;
    wire        fork_b_tvalid, fork_b_tlast, fork_b_tready;

    wire [23:0] avg_out_tdata;
    wire        avg_out_tvalid, avg_out_tlast, avg_out_tready;

    wire [23:0] fifo_out_tdata;
    wire        fifo_out_tvalid, fifo_out_tlast, fifo_out_tready;

    wire [23:0] dw1d_out_tdata;
    wire        dw1d_out_tvalid, dw1d_out_tlast, dw1d_out_tready;

    wire [23:0] pw_out_tdata;
    wire        pw_out_tvalid, pw_out_tlast, pw_out_tready;

    generate
        if (HAS_TRANSITION) begin : GEN_TRANS
            conv1x1_serial_rt #(
                .MAX_C_IN (20),
                .MAX_C_OUT(20),
                .BN_ENABLE(1)
            ) u_trans_conv (
                .aclk         (aclk),
                .aresetn      (aresetn),
                .active_c_in  (active_c_in),
                .active_c_out (active_c_out),
                .s_axis_tdata (s_axis_tdata),
                .s_axis_tvalid(s_axis_tvalid),
                .s_axis_tlast (s_axis_tlast),
                .s_axis_tready(s_axis_tready),
                .m_axis_tdata (trans_out_tdata),
                .m_axis_tvalid(trans_out_tvalid),
                .m_axis_tlast (trans_out_tlast),
                .m_axis_tready(trans_out_tready),
                .rom_offset   (trans_w_offset),
                .bn_offset    (trans_bn_offset)
            );
        end else begin : GEN_BYP
            assign trans_out_tdata  = s_axis_tdata;
            assign trans_out_tvalid = s_axis_tvalid;
            assign trans_out_tlast  = s_axis_tlast;
            assign s_axis_tready    = trans_out_tready;
        end
    endgenerate

    dw_conv2d_3x1_serial_rt #(
        .MAX_C(20), .W(W), .SSN_GROUPS(SSN_GROUPS)
    ) u_dw_conv (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .active_c      (active_c_out),
        .active_h_in   (active_h_in),
        .active_h_out  (active_h_out),
        .active_stride_h(active_stride_h),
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

    avg_pool_freq_rt #(
        .MAX_C(20), .W(W)
    ) u_avg_pool (
        .aclk         (aclk),
        .aresetn      (aresetn),
        .active_c     (active_c_out),
        .active_h     (active_h_out),
        .div_m        (active_div_m),
        .s_axis_tdata (fork_a_tdata),
        .s_axis_tvalid(fork_a_tvalid),
        .s_axis_tlast (fork_a_tlast),
        .s_axis_tready(fork_a_tready),
        .m_axis_tdata (avg_out_tdata),
        .m_axis_tvalid(avg_out_tvalid),
        .m_axis_tlast (avg_out_tlast),
        .m_axis_tready(avg_out_tready)
    );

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

    dw_conv1d_1x3_silu_rt #(
        .MAX_C(20), .W(W), .MAX_DILATION(8)
    ) u_dw1d (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .active_c      (active_c_out),
        .active_dilation(active_dilation),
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

    pw_conv1x1_core_rt #(
        .MAX_C_IN(20), .MAX_C_OUT(20)
    ) u_pw_conv (
        .aclk         (aclk),
        .aresetn      (aresetn),
        .active_c_in  (active_c_out),
        .active_c_out (active_c_out),
        .s_axis_tdata (dw1d_out_tdata),
        .s_axis_tvalid(dw1d_out_tvalid),
        .s_axis_tlast (dw1d_out_tlast),
        .s_axis_tready(dw1d_out_tready),
        .m_axis_tdata (pw_out_tdata),
        .m_axis_tvalid(pw_out_tvalid),
        .m_axis_tlast (pw_out_tlast),
        .m_axis_tready(pw_out_tready),
        .rom_offset   (pw_w_offset),
        .output_shift (pw_shift)
    );

    residual_add_relu_rt #(
        .MAX_C(20), .W(W), .HAS_SHORTCUT(HAS_SHORTCUT)
    ) u_res_add (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .active_c      (active_c_out),
        .active_h      (active_h_out),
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
