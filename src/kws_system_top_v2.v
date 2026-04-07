`timescale 1ns / 1ps
// ============================================================================
// kws_system_top_v2.v
// Full KWS system with improved preprocessor:
//   preprocessor_v2 (power spectrum + ln) -> simple bridge -> kws_top
//
// The bridge is trivial: ln(mel_power) in Q16.16 -> (val * ACT_SCALE) / 65536
//   = val >> 4 (since ACT_SCALE=4096, 4096/65536 = 1/16)
//
// This version eliminates:
//   - CORDIC IP (replaced by 2x DSP multipliers for Re^2+Im^2)
//   - log2-to-ln bridge multiplication (replaced by simple right-shift)
// ============================================================================

module kws_system_top_v2 #(
    parameter W = 101
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Audio input
    input  wire [15:0] s_axis_audio_tdata,
    input  wire        s_axis_audio_tlast,
    input  wire        s_axis_audio_tvalid,
    output wire        s_axis_audio_tready,

    // Classification output
    output wire [23:0] m_axis_logit_tdata,
    output wire        m_axis_logit_tvalid,
    output wire        m_axis_logit_tlast,
    input  wire        m_axis_logit_tready
);

    // ==========================================================
    // FFT Config Auto-Driver
    // ==========================================================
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

    // ==========================================================
    // 1. Preprocessor V2: power spectrum + ln
    // ==========================================================
    wire [31:0] preproc_tdata;
    wire        preproc_tvalid, preproc_tlast, preproc_tready;

    preprocessor_v2 u_preproc (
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

    // ==========================================================
    // 2. Simple Bridge: Q16.16 -> ACT_SCALE (right shift 4)
    //    ln_Q16.16 / 65536 * 4096 = ln_Q16.16 >> 4
    //    Then saturate to 21-bit signed
    // ==========================================================
    localparam TOTAL_SAMP = 4040;
    localparam signed [20:0] SAT_POS_21 = 21'sd1048575;
    localparam signed [20:0] SAT_NEG_21 = -21'sd1048576;

    wire [31:0] bridge_out_tdata;
    wire        bridge_out_tvalid, bridge_out_tlast, bridge_out_tready;

    // Pipeline stage for bridge
    reg [31:0] br_tdata;
    reg        br_tvalid, br_tlast;
    reg [12:0] br_count;

    wire br_pipe_ready;
    assign br_pipe_ready = bridge_out_tready || !br_tvalid;
    assign preproc_tready = br_pipe_ready;

    // Shift and saturate
    wire signed [27:0] shifted_val;
    assign shifted_val = $signed({1'b0, preproc_tdata[31:4]});  // >> 4, treat as positive

    wire signed [20:0] sat_val;
    assign sat_val = (shifted_val > $signed({{7{1'b0}}, SAT_POS_21})) ? SAT_POS_21 :
                     shifted_val[20:0];

    always @(posedge aclk) begin
        if (!aresetn) begin
            br_tvalid <= 0;
            br_tlast  <= 0;
            br_tdata  <= 0;
            br_count  <= 0;
        end else if (br_pipe_ready) begin
            br_tvalid <= preproc_tvalid;
            if (preproc_tvalid) begin
                br_tdata  <= {{11{sat_val[20]}}, sat_val};  // sign-extend to 32-bit
                br_count  <= (br_count == TOTAL_SAMP - 1) ? 13'd0 : br_count + 1;
                br_tlast  <= (br_count == TOTAL_SAMP - 1);
            end else begin
                br_tlast <= 0;
            end
        end
    end

    assign bridge_out_tdata  = br_tdata;
    assign bridge_out_tvalid = br_tvalid;
    assign bridge_out_tlast  = br_tlast;

    // ==========================================================
    // 3. KWS Model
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
