`timescale 1ns / 1ps
// ============================================================================
// dw_conv1d_1x3_silu_rt.v
// Runtime-configurable depthwise 1x3 + BN + SiLU.
// Uses max dilation buffer depth (17 for dilation=8).
// ============================================================================

module dw_conv1d_1x3_silu_rt #(
    parameter MAX_C        = 20,
    parameter W            = 101,
    parameter MAX_DILATION = 8
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c,
    input  wire [3:0]  active_dilation,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output reg  [23:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready,

    input  wire [9:0]  w_rom_offset,
    input  wire [7:0]  bn_rom_offset
);

    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam BN_W   = 16;
    localparam BN_FR  = 16;
    localparam BP_W   = ACC_W + BN_W;
    localparam BUF_DEPTH = 2 * MAX_DILATION + 1; // 17

    localparam S_RECV    = 4'd0;
    localparam S_SHIFT   = 4'd1;
    localparam S_ADDR    = 4'd2;  // ROM address setup + latch output
    localparam S_COMPUTE = 4'd3;
    localparam S_BN_WAIT = 4'd4;
    localparam S_SILU    = 4'd5;
    localparam S_OUT_E   = 4'd6;
    localparam S_OUT_O   = 4'd7;
    localparam S_NEXT    = 4'd8;
    localparam S_DONE    = 4'd9;

    reg [3:0] state;

    reg signed [DATA_W-1:0] col_buf [0:BUF_DEPTH*MAX_C-1];
    reg signed [DATA_W-1:0] in_buf [0:MAX_C-1];
    reg [5:0] ch_cnt;
    reg [6:0] total_in, out_col;
    reg [4:0] idx_round;
    reg in_last_frame, input_done;
    reg [9:0] w_base_e_r, w_base_o_r;  // registered ROM base address (eliminates ×3 multiply)

    reg signed [ACC_W-1:0] bn_in_e, bn_in_o;
    reg [5:0] bn_ch_e, bn_ch_o;
    wire [BN_W-1:0] bn_sc_e, bn_sc_o, bn_bi_e, bn_bi_o;
    reg  signed [BN_W-1:0] bn_bi_e_r, bn_bi_o_r;  // registered BN bias (break ROM→add chain)
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;
    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;
    reg [2:0] bn_wait_cnt;
    reg signed [DATA_W-1:0] bn_out_e, bn_out_o;

    reg [7:0] sig_addr_e, sig_addr_o;
    wire [7:0] sig_val_e, sig_val_o;
    reg signed [DATA_W-1:0] silu_result_e, silu_result_o;
    reg signed [31:0] silu_prod_e, silu_prod_o;
    reg signed [DATA_W-1:0] silu_res_e, silu_res_o;
    reg signed [DATA_W-1:0] sig_shifted_e, sig_shifted_o;
    reg signed [8:0] sig_idx_e, sig_idx_o;

    wire [W_W-1:0] w_e0, w_e1, w_e2, w_o0, w_o1, w_o2;
    reg signed [W_W-1:0] w_e0_r, w_e1_r, w_e2_r, w_o0_r, w_o1_r, w_o2_r;  // registered ROM output

    wire [5:0] active_rounds = {1'b0, active_c[5:1]};
    wire [5:0] ch_e = {idx_round, 1'b0};
    wire [5:0] ch_o = {idx_round, 1'b0} + 1;

    // Select tap positions with a small case tree instead of large dynamic indexing.
    reg signed [DATA_W-1:0] tap_e0, tap_e1, tap_e2;
    reg signed [DATA_W-1:0] tap_o0, tap_o1, tap_o2;
    reg signed [DATA_W-1:0] tap_e0_r, tap_e1_r, tap_e2_r;  // registered taps
    reg signed [DATA_W-1:0] tap_o0_r, tap_o1_r, tap_o2_r;

    localparam signed [DATA_W-1:0] SAT_POS = (1 << (DATA_W - 1)) - 1;
    localparam signed [DATA_W-1:0] SAT_NEG = -(1 << (DATA_W - 1));

    assign s_axis_tready = (state == S_RECV) && !input_done;

    integer k, j;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV; ch_cnt <= 0; total_in <= 0; out_col <= 0;
            idx_round <= 0; in_last_frame <= 0; input_done <= 0;
            w_base_e_r <= 0; w_base_o_r <= 0;
            bn_in_e <= 0; bn_in_o <= 0; bn_ch_e <= 0; bn_ch_o <= 0;
            bn_wait_cnt <= 0; bn_out_e <= 0; bn_out_o <= 0;
            bn_bi_e_r <= 0; bn_bi_o_r <= 0;
            silu_result_e <= 0; silu_result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < BUF_DEPTH*MAX_C; k = k + 1) col_buf[k] <= 0;
            for (k = 0; k < MAX_C; k = k + 1) in_buf[k] <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0;
                m_axis_tlast <= 0;
            end

            case (state)
                S_RECV: begin
                    if (!input_done && s_axis_tvalid && s_axis_tready) begin
                        in_buf[ch_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;
                        if (ch_cnt == active_c - 1) begin
                            ch_cnt <= 0;
                            state <= S_SHIFT;
                        end else begin
                            ch_cnt <= ch_cnt + 1;
                        end
                    end else if (input_done && out_col < W) begin
                        for (j = 0; j < MAX_C; j = j + 1)
                            in_buf[j] <= 0;
                        state <= S_SHIFT;
                    end
                end

                S_SHIFT: begin
                    for (k = 0; k < (BUF_DEPTH-1); k = k + 1)
                        for (j = 0; j < MAX_C; j = j + 1)
                            col_buf[k*MAX_C+j] <= col_buf[(k+1)*MAX_C+j];
                    for (j = 0; j < MAX_C; j = j + 1)
                        col_buf[(BUF_DEPTH-1)*MAX_C+j] <= in_buf[j];

                    total_in <= total_in + 1;
                    if (!input_done && total_in + 1 == W)
                        input_done <= 1;

                    if (total_in >= active_dilation) begin
                        idx_round <= 0;
                        w_base_e_r <= w_rom_offset;
                        w_base_o_r <= w_rom_offset + 10'd3;
                        state <= S_ADDR;
                    end else begin
                        state <= S_RECV;
                    end
                end

                S_ADDR: begin
                    // Latch ROM outputs + tap values (break MUX/ROM→DSP chain)
                    w_e0_r <= $signed(w_e0);
                    w_e1_r <= $signed(w_e1);
                    w_e2_r <= $signed(w_e2);
                    w_o0_r <= $signed(w_o0);
                    w_o1_r <= $signed(w_o1);
                    w_o2_r <= $signed(w_o2);
                    tap_e0_r <= tap_e0; tap_e1_r <= tap_e1; tap_e2_r <= tap_e2;
                    tap_o0_r <= tap_o0; tap_o1_r <= tap_o1; tap_o2_r <= tap_o2;
                    // Set BN channel early so ROM addr is ready for capture in S_COMPUTE
                    bn_ch_e <= ch_e;
                    bn_ch_o <= ch_o;
                    state <= S_COMPUTE;
                end

                S_COMPUTE: begin
                    bn_in_e <= tap_e0_r * w_e0_r
                             + tap_e1_r * w_e1_r
                             + tap_e2_r * w_e2_r;
                    bn_in_o <= tap_o0_r * w_o0_r
                             + tap_o1_r * w_o1_r
                             + tap_o2_r * w_o2_r;
                    bn_bi_e_r <= $signed(bn_bi_e);
                    bn_bi_o_r <= $signed(bn_bi_o);
                    bn_wait_cnt <= 0;
                    state <= S_BN_WAIT;
                end

                S_BN_WAIT: begin
                    bn_wait_cnt <= bn_wait_cnt + 1;
                    if (bn_wait_cnt == 5) begin
                        if (bn_sum_e > SAT_POS)       bn_out_e <= SAT_POS;
                        else if (bn_sum_e < SAT_NEG)  bn_out_e <= SAT_NEG;
                        else                          bn_out_e <= bn_sum_e[DATA_W-1:0];

                        if (bn_sum_o > SAT_POS)       bn_out_o <= SAT_POS;
                        else if (bn_sum_o < SAT_NEG)  bn_out_o <= SAT_NEG;
                        else                          bn_out_o <= bn_sum_o[DATA_W-1:0];
                        state <= S_SILU;
                    end
                end

                S_SILU: begin
                    silu_prod_e = bn_out_e * $signed({1'b0, sig_val_e});
                    silu_prod_o = bn_out_o * $signed({1'b0, sig_val_o});
                    silu_res_e = silu_prod_e >>> 8;
                    silu_res_o = silu_prod_o >>> 8;

                    if (silu_res_e > SAT_POS)       silu_result_e <= SAT_POS;
                    else if (silu_res_e < SAT_NEG)  silu_result_e <= SAT_NEG;
                    else                            silu_result_e <= silu_res_e;

                    if (silu_res_o > SAT_POS)       silu_result_o <= SAT_POS;
                    else if (silu_res_o < SAT_NEG)  silu_result_o <= SAT_NEG;
                    else                            silu_result_o <= silu_res_o;
                    state <= S_OUT_E;
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= silu_result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= 0;
                        state <= S_OUT_O;
                    end
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= silu_result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= (idx_round == active_rounds - 1) &&
                                        (out_col == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < active_rounds - 1) begin
                        idx_round <= idx_round + 1;
                        w_base_e_r <= w_base_e_r + 10'd6;
                        w_base_o_r <= w_base_o_r + 10'd6;
                        state <= S_ADDR;
                    end else begin
                        out_col <= out_col + 1;
                        if (out_col == W - 1) begin
                            out_col <= 0; total_in <= 0; input_done <= 0;
                            if (in_last_frame) in_last_frame <= 0;
                            for (k = 0; k < BUF_DEPTH*MAX_C; k = k + 1)
                                col_buf[k] <= 0;
                            state <= S_DONE;
                        end else begin
                            state <= S_RECV;
                        end
                    end
                end

                S_DONE: state <= S_RECV;
            endcase
        end
    end

    dw1d_weight_rom u_w_e0 (.a(w_base_e_r), .spo(w_e0));
    dw1d_weight_rom u_w_e1 (.a(w_base_e_r + 10'd1), .spo(w_e1));
    dw1d_weight_rom u_w_e2 (.a(w_base_e_r + 10'd2), .spo(w_e2));
    dw1d_weight_rom u_w_o0 (.a(w_base_o_r), .spo(w_o0));
    dw1d_weight_rom u_w_o1 (.a(w_base_o_r + 10'd1), .spo(w_o1));
    dw1d_weight_rom u_w_o2 (.a(w_base_o_r + 10'd2), .spo(w_o2));

    wire [7:0] bn_addr_e_d1 = bn_rom_offset + {2'b0, bn_ch_e};
    wire [7:0] bn_addr_o_d1 = bn_rom_offset + {2'b0, bn_ch_o};

    dw1d_bn_scale u_sc_e (.a(bn_addr_e_d1), .spo(bn_sc_e));
    dw1d_bn_scale u_sc_o (.a(bn_addr_o_d1), .spo(bn_sc_o));
    dw1d_bn_bias  u_bi_e (.a(bn_addr_e_d1), .spo(bn_bi_e));
    dw1d_bn_bias  u_bi_o (.a(bn_addr_o_d1), .spo(bn_bi_o));

    bn_mult u_bn_e (.CLK(aclk), .A(bn_in_e), .B(bn_sc_e), .P(bn_mult_p_e));
    bn_mult u_bn_o (.CLK(aclk), .A(bn_in_o), .B(bn_sc_o), .P(bn_mult_p_o));
    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e = bn_scaled_e + {{(BP_W-BN_W){bn_bi_e_r[BN_W-1]}}, bn_bi_e_r};
    assign bn_sum_o = bn_scaled_o + {{(BP_W-BN_W){bn_bi_o_r[BN_W-1]}}, bn_bi_o_r};

    // Fixed tap-position selection for dilation = 1/2/4/8
    always @(*) begin
        case (active_dilation)
            4'd1: begin
                tap_e0 = col_buf[14*MAX_C + ch_e];
                tap_e1 = col_buf[15*MAX_C + ch_e];
                tap_e2 = col_buf[16*MAX_C + ch_e];
                tap_o0 = col_buf[14*MAX_C + ch_o];
                tap_o1 = col_buf[15*MAX_C + ch_o];
                tap_o2 = col_buf[16*MAX_C + ch_o];
            end
            4'd2: begin
                tap_e0 = col_buf[12*MAX_C + ch_e];
                tap_e1 = col_buf[14*MAX_C + ch_e];
                tap_e2 = col_buf[16*MAX_C + ch_e];
                tap_o0 = col_buf[12*MAX_C + ch_o];
                tap_o1 = col_buf[14*MAX_C + ch_o];
                tap_o2 = col_buf[16*MAX_C + ch_o];
            end
            4'd4: begin
                tap_e0 = col_buf[8*MAX_C + ch_e];
                tap_e1 = col_buf[12*MAX_C + ch_e];
                tap_e2 = col_buf[16*MAX_C + ch_e];
                tap_o0 = col_buf[8*MAX_C + ch_o];
                tap_o1 = col_buf[12*MAX_C + ch_o];
                tap_o2 = col_buf[16*MAX_C + ch_o];
            end
            default: begin
                tap_e0 = col_buf[0*MAX_C + ch_e];
                tap_e1 = col_buf[8*MAX_C + ch_e];
                tap_e2 = col_buf[16*MAX_C + ch_e];
                tap_o0 = col_buf[0*MAX_C + ch_o];
                tap_o1 = col_buf[8*MAX_C + ch_o];
                tap_o2 = col_buf[16*MAX_C + ch_o];
            end
        endcase
    end

    always @(*) begin
        sig_shifted_e = bn_out_e >>> 16;
        sig_shifted_o = bn_out_o >>> 16;
        sig_idx_e = sig_shifted_e + 128;
        sig_idx_o = sig_shifted_o + 128;
        if (sig_idx_e < 0) sig_addr_e = 0;
        else if (sig_idx_e > 255) sig_addr_e = 255;
        else sig_addr_e = sig_idx_e[7:0];
        if (sig_idx_o < 0) sig_addr_o = 0;
        else if (sig_idx_o > 255) sig_addr_o = 255;
        else sig_addr_o = sig_idx_o[7:0];
    end

    sigmoid_lut u_sig_e (.a(sig_addr_e), .spo(sig_val_e));
    sigmoid_lut u_sig_o (.a(sig_addr_o), .spo(sig_val_o));

endmodule
