`timescale 1ns / 1ps
// ============================================================================
// axis_ln.v
// Natural logarithm (ln) of unsigned 32-bit input, output in Q16.16.
// Replaces axis_log2 for accurate preprocessing.
//
// Algorithm: ln(x) = n*ln(2) + ln(m), where x = 2^n * m, 1 <= m < 2
//   n = MSB position (0..31)
//   m normalized: extract 5 bits below MSB as LUT index
//   n_ln2_lut[n] = round(n * ln(2) * 65536)   -- 32 entries
//   frac_lut[k]  = round(ln(1 + k/32) * 65536) -- 32 entries
//   result = n_ln2_lut[n] + frac_lut[k]
//
// Output format: Q16.16 signed (always >= 0 for input >= 1, =0 for input=0)
// Pipeline: 3 stages (same as axis_log2)
// ============================================================================

module axis_ln (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready
);

    // Pipeline stall control
    wire pipe_ready;
    assign pipe_ready = m_axis_tready || !m_axis_tvalid;
    assign s_axis_tready = pipe_ready;

    // ==========================================================
    // Stage 1: Find MSB (priority encoder)
    // ==========================================================
    reg [4:0]  s1_msb_idx;
    reg [31:0] s1_data;
    reg        s1_valid, s1_last;

    reg [4:0] msb_temp;
    always @(*) begin
        if      (s_axis_tdata[31]) msb_temp = 31;
        else if (s_axis_tdata[30]) msb_temp = 30;
        else if (s_axis_tdata[29]) msb_temp = 29;
        else if (s_axis_tdata[28]) msb_temp = 28;
        else if (s_axis_tdata[27]) msb_temp = 27;
        else if (s_axis_tdata[26]) msb_temp = 26;
        else if (s_axis_tdata[25]) msb_temp = 25;
        else if (s_axis_tdata[24]) msb_temp = 24;
        else if (s_axis_tdata[23]) msb_temp = 23;
        else if (s_axis_tdata[22]) msb_temp = 22;
        else if (s_axis_tdata[21]) msb_temp = 21;
        else if (s_axis_tdata[20]) msb_temp = 20;
        else if (s_axis_tdata[19]) msb_temp = 19;
        else if (s_axis_tdata[18]) msb_temp = 18;
        else if (s_axis_tdata[17]) msb_temp = 17;
        else if (s_axis_tdata[16]) msb_temp = 16;
        else if (s_axis_tdata[15]) msb_temp = 15;
        else if (s_axis_tdata[14]) msb_temp = 14;
        else if (s_axis_tdata[13]) msb_temp = 13;
        else if (s_axis_tdata[12]) msb_temp = 12;
        else if (s_axis_tdata[11]) msb_temp = 11;
        else if (s_axis_tdata[10]) msb_temp = 10;
        else if (s_axis_tdata[9])  msb_temp = 9;
        else if (s_axis_tdata[8])  msb_temp = 8;
        else if (s_axis_tdata[7])  msb_temp = 7;
        else if (s_axis_tdata[6])  msb_temp = 6;
        else if (s_axis_tdata[5])  msb_temp = 5;
        else if (s_axis_tdata[4])  msb_temp = 4;
        else if (s_axis_tdata[3])  msb_temp = 3;
        else if (s_axis_tdata[2])  msb_temp = 2;
        else if (s_axis_tdata[1])  msb_temp = 1;
        else                       msb_temp = 0;
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            s1_valid <= 0; s1_last <= 0;
            s1_data <= 0; s1_msb_idx <= 0;
        end else if (pipe_ready) begin
            s1_valid   <= s_axis_tvalid;
            s1_last    <= s_axis_tlast;
            s1_data    <= s_axis_tdata;
            s1_msb_idx <= msb_temp;
        end
    end

    // ==========================================================
    // Stage 2: Normalize + LUT address
    // ==========================================================
    reg [4:0]  s2_lut_addr;
    reg [4:0]  s2_msb_idx;
    reg        s2_valid, s2_last;

    wire [31:0] norm_data;
    assign norm_data = s1_data << (31 - s1_msb_idx);

    always @(posedge aclk) begin
        if (!aresetn) begin
            s2_valid <= 0; s2_last <= 0;
            s2_lut_addr <= 0; s2_msb_idx <= 0;
        end else if (pipe_ready) begin
            s2_valid    <= s1_valid;
            s2_last     <= s1_last;
            s2_msb_idx  <= s1_msb_idx;
            s2_lut_addr <= norm_data[30:26];  // 5 bits below MSB
        end
    end

    // ==========================================================
    // Stage 3: LUT lookup + combine + output
    // ==========================================================

    // LUT 1: n * ln(2) * 65536 = n * 45426
    reg [20:0] n_ln2_val;
    always @(*) begin
        case (s2_msb_idx)
            5'd0:  n_ln2_val = 21'd0;
            5'd1:  n_ln2_val = 21'd45426;
            5'd2:  n_ln2_val = 21'd90852;
            5'd3:  n_ln2_val = 21'd136278;
            5'd4:  n_ln2_val = 21'd181704;
            5'd5:  n_ln2_val = 21'd227130;
            5'd6:  n_ln2_val = 21'd272557;
            5'd7:  n_ln2_val = 21'd317983;
            5'd8:  n_ln2_val = 21'd363409;
            5'd9:  n_ln2_val = 21'd408835;
            5'd10: n_ln2_val = 21'd454261;
            5'd11: n_ln2_val = 21'd499687;
            5'd12: n_ln2_val = 21'd545113;
            5'd13: n_ln2_val = 21'd590539;
            5'd14: n_ln2_val = 21'd635965;
            5'd15: n_ln2_val = 21'd681391;
            5'd16: n_ln2_val = 21'd726817;
            5'd17: n_ln2_val = 21'd772244;
            5'd18: n_ln2_val = 21'd817670;
            5'd19: n_ln2_val = 21'd863096;
            5'd20: n_ln2_val = 21'd908522;
            5'd21: n_ln2_val = 21'd953948;
            5'd22: n_ln2_val = 21'd999374;
            5'd23: n_ln2_val = 21'd1044800;
            5'd24: n_ln2_val = 21'd1090226;
            5'd25: n_ln2_val = 21'd1135652;
            5'd26: n_ln2_val = 21'd1181078;
            5'd27: n_ln2_val = 21'd1226505;
            5'd28: n_ln2_val = 21'd1271931;
            5'd29: n_ln2_val = 21'd1317357;
            5'd30: n_ln2_val = 21'd1362783;
            5'd31: n_ln2_val = 21'd1408210;
            default: n_ln2_val = 21'd0;
        endcase
    end

    // LUT 2: ln(1 + k/32) * 65536
    reg [15:0] frac_ln_val;
    always @(*) begin
        case (s2_lut_addr)
            5'd0:  frac_ln_val = 16'd0;
            5'd1:  frac_ln_val = 16'd2035;
            5'd2:  frac_ln_val = 16'd3973;
            5'd3:  frac_ln_val = 16'd5873;
            5'd4:  frac_ln_val = 16'd7719;
            5'd5:  frac_ln_val = 16'd9515;
            5'd6:  frac_ln_val = 16'd11262;
            5'd7:  frac_ln_val = 16'd12965;
            5'd8:  frac_ln_val = 16'd14457;
            5'd9:  frac_ln_val = 16'd16016;
            5'd10: frac_ln_val = 16'd17821;
            5'd11: frac_ln_val = 16'd19364;
            5'd12: frac_ln_val = 16'd20870;
            5'd13: frac_ln_val = 16'd22343;
            5'd14: frac_ln_val = 16'd23783;
            5'd15: frac_ln_val = 16'd25193;
            5'd16: frac_ln_val = 16'd26573;
            5'd17: frac_ln_val = 16'd27924;
            5'd18: frac_ln_val = 16'd29248;
            5'd19: frac_ln_val = 16'd30546;
            5'd20: frac_ln_val = 16'd31818;
            5'd21: frac_ln_val = 16'd33067;
            5'd22: frac_ln_val = 16'd34292;
            5'd23: frac_ln_val = 16'd35494;
            5'd24: frac_ln_val = 16'd36675;
            5'd25: frac_ln_val = 16'd37835;
            5'd26: frac_ln_val = 16'd38975;
            5'd27: frac_ln_val = 16'd40095;
            5'd28: frac_ln_val = 16'd41196;
            5'd29: frac_ln_val = 16'd42280;
            5'd30: frac_ln_val = 16'd43345;
            5'd31: frac_ln_val = 16'd44394;
            default: frac_ln_val = 16'd0;
        endcase
    end

    // Combine: result = n*ln(2) + ln(1+frac)
    wire [21:0] ln_result;
    assign ln_result = {1'b0, n_ln2_val} + {6'd0, frac_ln_val};

    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
            m_axis_tdata  <= 0;
        end else if (pipe_ready) begin
            m_axis_tvalid <= s2_valid;
            m_axis_tlast  <= s2_last;
            if (s2_valid)
                m_axis_tdata <= {10'd0, ln_result};  // Q16.16 (fits in 22 bits)
            else
                m_axis_tdata <= 0;
        end
    end

endmodule
