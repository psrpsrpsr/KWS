`timescale 1ns / 1ps
// ============================================================================
// kws_system_top_v3.v
// Full KWS system with power spectrum preprocessor:
//   preprocessor_v3 (power_spectrum_v2 + log2) -> bridge_v3 -> kws_top
//
// Changes from original preprocessor:
//   - CORDIC replaced by power_spectrum_v2 (Re^2+Im^2 via mult IP)
//   - Everything else unchanged (hamming, FFT, mel_filter, axis_log2)
//   - Bridge applies fixed-point offset correction: (log2 - 25) * ln(2) * 4096
// ============================================================================

module kws_system_top_v3 #(
    parameter W = 101
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [15:0] s_axis_audio_tdata,
    input  wire        s_axis_audio_tlast,
    input  wire        s_axis_audio_tvalid,
    output wire        s_axis_audio_tready,

    output wire [23:0] m_axis_logit_tdata,
    output wire        m_axis_logit_tvalid,
    output wire        m_axis_logit_tlast,
    input  wire        m_axis_logit_tready
);

    // FFT Config Auto-Driver
    wire [7:0]  fft_config_tdata;
    wire        fft_config_tvalid;
    wire        fft_config_tready;
    reg         fft_cfg_done;

    assign fft_config_tdata  = 8'b0000_0001;
    assign fft_config_tvalid = !fft_cfg_done;

    always @(posedge aclk) begin
        if (!aresetn)
            fft_cfg_done <= 0;
        else if (fft_config_tvalid && fft_config_tready)
            fft_cfg_done <= 1;
    end

    // Internal wires
    wire [31:0] preproc_tdata;
    wire        preproc_tvalid, preproc_tlast, preproc_tready;
    wire [31:0] bridge_tdata;
    wire        bridge_tvalid, bridge_tlast, bridge_tready;

    // 1. Preprocessor V3
    preprocessor_v3 u_preproc (
        .clk                      (aclk),
        .rst_n                    (aresetn),
        .s_axis_audio_tdata       (s_axis_audio_tdata),
        .s_axis_audio_tlast       (s_axis_audio_tlast),
        .s_axis_audio_tvalid      (s_axis_audio_tvalid),
        .s_axis_audio_tready      (s_axis_audio_tready),
        .s_axis_fft_config_tdata  (fft_config_tdata),
        .s_axis_fft_config_tvalid (fft_config_tvalid),
        .s_axis_fft_config_tready (fft_config_tready),
        .m_axis_result_tdata      (preproc_tdata),
        .m_axis_result_tvalid     (preproc_tvalid),
        .m_axis_result_tlast      (preproc_tlast),
        .m_axis_result_tready     (preproc_tready)
    );

    // 2. Bridge V3: log2 Q16.16 -> ln * 4096, 21-bit signed
    preproc_to_kws_bridge_v3 #(
        .OFFSET_Q16 (1638400),  // 25 * 65536
        .SCALE_K    (2839),     // round(ln(2) * 4096)
        .TOTAL_SAMP (4040)
    ) u_bridge (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (preproc_tdata),
        .s_axis_tvalid (preproc_tvalid),
        .s_axis_tlast  (preproc_tlast),
        .s_axis_tready (preproc_tready),
        .m_axis_tdata  (bridge_tdata),
        .m_axis_tvalid (bridge_tvalid),
        .m_axis_tlast  (bridge_tlast),
        .m_axis_tready (bridge_tready)
    );

    // 3. KWS Model
    kws_top #(.W(W)) u_kws (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (bridge_tdata),
        .s_axis_tvalid (bridge_tvalid),
        .s_axis_tlast  (bridge_tlast),
        .s_axis_tready (bridge_tready),
        .m_axis_tdata  (m_axis_logit_tdata),
        .m_axis_tvalid (m_axis_logit_tvalid),
        .m_axis_tlast  (m_axis_logit_tlast),
        .m_axis_tready (m_axis_logit_tready)
    );

endmodule
