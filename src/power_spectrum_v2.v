`timescale 1ns / 1ps
// ============================================================================
// power_spectrum_v2.v
// Replaces CORDIC: computes power = Re^2 + Im^2 from FFT complex output.
//
// Fixed-point format:
//   FFT output: fix26_15 per component in 32-bit container (sign-extended)
//   Power: Re^2 + Im^2, up to 52-bit unsigned
//   Output: (power >> POST_SHIFT), saturated to 32-bit unsigned
//
// Uses two multiplier IPs (power_sq_mult): 26x26 signed -> 52-bit, 6-cycle.
// Pipeline: reg(1cc) + mult(6cc) + sum+shift+sat(1cc) = 8 stages total
// ============================================================================

module power_spectrum_v2 #(
    parameter POST_SHIFT = 5
)(
    input  wire        aclk,
    input  wire        aresetn,

    // Slave: from FFT (64-bit: {Im[31:0], Re[31:0]}, each fix26_15)
    input  wire [63:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,

    // Master: power spectrum (32-bit unsigned, saturated)
    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast
);

    // ---- Stage 0: Register FFT inputs (extract 26-bit signed) ----
    wire signed [25:0] re_raw = s_axis_tdata[25:0];
    wire signed [25:0] im_raw = s_axis_tdata[57:32];

    reg signed [25:0] re_r, im_r;
    reg s0_valid, s0_last;

    always @(posedge aclk) begin
        if (!aresetn) begin
            re_r <= 0; im_r <= 0;
            s0_valid <= 0; s0_last <= 0;
        end else begin
            re_r     <= re_raw;
            im_r     <= im_raw;
            s0_valid <= s_axis_tvalid;
            s0_last  <= s_axis_tlast;
        end
    end

    // ---- Stage 1-6: Multiplier IPs (PipeStages=6) ----
    wire [51:0] re_sq_raw, im_sq_raw;

    power_sq_mult u_sq_re (
        .CLK (aclk),
        .A   (re_r),
        .B   (re_r),
        .P   (re_sq_raw)
    );

    power_sq_mult u_sq_im (
        .CLK (aclk),
        .A   (im_r),
        .B   (im_r),
        .P   (im_sq_raw)
    );

    // Valid/last pipeline: 6 stages matching mult_gen PipeStages=6
    reg [5:0] pipe_valid, pipe_last;
    always @(posedge aclk) begin
        if (!aresetn) begin
            pipe_valid <= 0;
            pipe_last  <= 0;
        end else begin
            pipe_valid <= {pipe_valid[4:0], s0_valid};
            pipe_last  <= {pipe_last[4:0],  s0_last};
        end
    end

    // ---- Stage 7: Sum + shift + saturate + output ----
    wire [50:0] re_sq = re_sq_raw[50:0];
    wire [50:0] im_sq = im_sq_raw[50:0];
    wire [51:0] power_sum = {1'b0, re_sq} + {1'b0, im_sq};
    wire [51:0] shifted = power_sum >> POST_SHIFT;
    wire overflow = |shifted[51:32];

    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tdata  <= 0;
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
        end else begin
            m_axis_tvalid <= pipe_valid[5];
            m_axis_tlast  <= pipe_last[5];
            m_axis_tdata  <= overflow ? 32'hFFFFFFFF : shifted[31:0];
        end
    end

endmodule
