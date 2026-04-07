`timescale 1ns / 1ps
// ============================================================================
// preprocessor_v3.v
// Preprocessor with power spectrum (Re^2+Im^2) replacing CORDIC.
// Uses power_spectrum_v2 (mult IP, 4-cycle, POST_SHIFT=5).
// Keeps original: reflect_pad -> hamming -> FFT -> mel_filter -> log2.
// Only CORDIC is replaced. Log2 output is kept (bridge handles conversion).
//
// NOTE: power_spectrum_v2 has 6-stage pipeline (1 reg + 4 mult + 1 output),
// vs CORDIC which has its own latency. The mel_filter sees the same data
// format (32-bit unsigned), so no changes needed downstream.
// ============================================================================

module preprocessor_v3 (
    input wire clk,
    input wire rst_n,

    // Audio input
    input  wire [15:0] s_axis_audio_tdata,
    input  wire        s_axis_audio_tlast,
    input  wire        s_axis_audio_tvalid,
    output wire        s_axis_audio_tready,

    // FFT config
    input  wire [7:0]  s_axis_fft_config_tdata,
    input  wire        s_axis_fft_config_tvalid,
    output wire        s_axis_fft_config_tready,

    // Output: log2(mel_power_out) in Q16.16
    output wire [31:0] m_axis_result_tdata,
    output wire        m_axis_result_tvalid,
    output wire        m_axis_result_tlast,
    input  wire        m_axis_result_tready
);

    // ========================================================
    // Internal signals
    // ========================================================

    // FFT output -> Power Spectrum
    wire [63:0] w_fft_tdata;
    wire [15:0] w_fft_tuser;
    wire        w_fft_tvalid;
    wire        w_fft_tlast;

    // Power Spectrum -> Mel Filter
    wire [31:0] w_power_tdata;
    wire        w_power_tvalid;
    wire        w_power_tlast;
    wire        w_power_tready;

    // Mel Filter -> Log Transform
    wire [31:0] w_mel_tdata;
    wire [5:0]  w_mel_tid;
    wire        w_mel_tvalid;
    wire        w_mel_tlast;
    wire        w_mel_tready;

    // ========================================================
    // Module 1: Padding -> Window -> FFT (reuse existing)
    // ========================================================
    until_fft_top u_until_fft_top (
        .clk                      (clk),
        .rst_n                    (rst_n),
        .s_axis_input_tdata       (s_axis_audio_tdata),
        .s_axis_input_tlast       (s_axis_audio_tlast),
        .s_axis_input_tvalid      (s_axis_audio_tvalid),
        .s_axis_input_tready      (s_axis_audio_tready),
        .s_axis_fft_config_tdata  (s_axis_fft_config_tdata),
        .s_axis_fft_config_tvalid (s_axis_fft_config_tvalid),
        .s_axis_fft_config_tready (s_axis_fft_config_tready),
        .m_axis_fft_tdata         (w_fft_tdata),
        .m_axis_fft_tuser         (w_fft_tuser),
        .m_axis_fft_tlast         (w_fft_tlast),
        .m_axis_fft_tvalid        (w_fft_tvalid),
        .m_axis_fft_tready        (1'b1)
    );

    // ========================================================
    // Module 2: Power Spectrum (replaces CORDIC)
    // 26x26 mult IP, 6-cycle pipeline, POST_SHIFT=5
    // ========================================================
    power_spectrum_v2 #(.POST_SHIFT(5)) u_power (
        .aclk          (clk),
        .aresetn       (rst_n),
        .s_axis_tdata  (w_fft_tdata),
        .s_axis_tvalid (w_fft_tvalid),
        .s_axis_tlast  (w_fft_tlast),
        .m_axis_tdata  (w_power_tdata),
        .m_axis_tvalid (w_power_tvalid),
        .m_axis_tlast  (w_power_tlast)
    );

    // ========================================================
    // Module 3: Mel Filter Bank (reuse existing, unchanged)
    // ========================================================
    mel_filter_bank_top u_mel_filter (
        .clk                  (clk),
        .rst_n                (rst_n),
        .s_axis_power_tdata   (w_power_tdata),
        .s_axis_power_tvalid  (w_power_tvalid),
        .s_axis_power_tlast   (w_power_tlast),
        .s_axis_power_tready  (w_power_tready),
        .m_axis_mel_tdata     (w_mel_tdata),
        .m_axis_mel_tid       (w_mel_tid),
        .m_axis_mel_tvalid    (w_mel_tvalid),
        .m_axis_mel_tlast     (w_mel_tlast),
        .m_axis_mel_tready    (w_mel_tready)
    );

    // ========================================================
    // Module 4: Log2 (reuse existing axis_log2, unchanged)
    // Output: log2(mel_out) in Q16.16
    // ========================================================
    axis_log2 u_log_transform (
        .aclk          (clk),
        .aresetn       (rst_n),
        .s_axis_tdata  (w_mel_tdata),
        .s_axis_tvalid (w_mel_tvalid),
        .s_axis_tlast  (w_mel_tlast),
        .s_axis_tready (w_mel_tready),
        .m_axis_tdata  (m_axis_result_tdata),
        .m_axis_tvalid (m_axis_result_tvalid),
        .m_axis_tlast  (m_axis_result_tlast),
        .m_axis_tready (m_axis_result_tready)
    );

endmodule
