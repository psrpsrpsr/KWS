`timescale 1ns / 1ps
// ============================================================================
// kws_system_top.v
// Full KWS system: Preprocessor -> Bridge -> KWS Model -> 12 logits
//
// Input:  16-bit PCM audio (16000 samples @ 16 kHz), AXI-Stream
// Output: 12 x 24-bit logits (classification scores), AXI-Stream
//
// The preprocessor computes log2(mel_magnitude) in Q16.16 format.
// The bridge converts to ln-scaled integer (ln * ACT_SCALE = ln * 4096).
// NOTE: The preprocessor uses CORDIC magnitude (|X|), while the Python
//       training pipeline uses power spectrum (|X|^2). This may cause
//       feature mismatch. If classification fails, this is the likely cause.
// ============================================================================

module kws_system_top #(
    parameter W = 101
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Audio input (16-bit PCM, 16000 samples)
    input  wire [15:0] s_axis_audio_tdata,
    input  wire        s_axis_audio_tlast,
    input  wire        s_axis_audio_tvalid,
    output wire        s_axis_audio_tready,

    // Classification output (12 x 24-bit logits)
    output wire [23:0] m_axis_logit_tdata,
    output wire        m_axis_logit_tvalid,
    output wire        m_axis_logit_tlast,
    input  wire        m_axis_logit_tready
);

    // ==========================================================
    // Internal wires
    // ==========================================================

    // FFT config — auto-driven internally
    wire [7:0]  fft_config_tdata;
    wire        fft_config_tvalid;
    wire        fft_config_tready;

    // Preprocessor -> Bridge
    wire [31:0] preproc_out_tdata;
    wire        preproc_out_tvalid;
    wire        preproc_out_tlast;
    wire        preproc_out_tready;

    // Bridge -> KWS model
    wire [31:0] bridge_out_tdata;
    wire        bridge_out_tvalid;
    wire        bridge_out_tlast;
    wire        bridge_out_tready;

    // ==========================================================
    // FFT Config Auto-Driver
    // Sends 8'b0000_0001 (forward FFT) once after reset
    // ==========================================================
    reg fft_cfg_done;
    assign fft_config_tdata  = 8'b0000_0001;
    assign fft_config_tvalid = !fft_cfg_done;

    always @(posedge aclk) begin
        if (!aresetn)
            fft_cfg_done <= 0;
        else if (fft_config_tvalid && fft_config_tready)
            fft_cfg_done <= 1;
    end

    // ==========================================================
    // 1. Preprocessor: PCM audio -> log2 mel (Q16.16)
    // ==========================================================
    preprocessor u_preproc (
        .clk                      (aclk),
        .rst_n                    (aresetn),

        // Audio input
        .s_axis_audio_tdata       (s_axis_audio_tdata),
        .s_axis_audio_tlast       (s_axis_audio_tlast),
        .s_axis_audio_tvalid      (s_axis_audio_tvalid),
        .s_axis_audio_tready      (s_axis_audio_tready),

        // FFT config
        .s_axis_fft_config_tdata  (fft_config_tdata),
        .s_axis_fft_config_tvalid (fft_config_tvalid),
        .s_axis_fft_config_tready (fft_config_tready),

        // Output
        .m_axis_result_tdata      (preproc_out_tdata),
        .m_axis_result_tvalid     (preproc_out_tvalid),
        .m_axis_result_tlast      (preproc_out_tlast),
        .m_axis_result_tready     (preproc_out_tready)
    );

    // ==========================================================
    // 2. Bridge: log2 Q16.16 -> ln * 4096, 21-bit signed
    // ==========================================================
    preproc_to_kws_bridge #(
        .SCALE_K    (2839),
        .TOTAL_SAMP (4040)
    ) u_bridge (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (preproc_out_tdata),
        .s_axis_tvalid (preproc_out_tvalid),
        .s_axis_tlast  (preproc_out_tlast),
        .s_axis_tready (preproc_out_tready),
        .m_axis_tdata  (bridge_out_tdata),
        .m_axis_tvalid (bridge_out_tvalid),
        .m_axis_tlast  (bridge_out_tlast),
        .m_axis_tready (bridge_out_tready)
    );

    // ==========================================================
    // 3. KWS Model: header -> body(12 blocks) -> classifier
    // ==========================================================
    kws_top #(.W(W)) u_kws (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (bridge_out_tdata),
        .s_axis_tvalid (bridge_out_tvalid),
        .s_axis_tlast  (bridge_out_tlast),
        .s_axis_tready (bridge_out_tready),
        .m_axis_tdata  (m_axis_logit_tdata),
        .m_axis_tvalid (m_axis_logit_tvalid),
        .m_axis_tlast  (m_axis_logit_tlast),
        .m_axis_tready (m_axis_logit_tready)
    );

endmodule
