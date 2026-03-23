`timescale 1ns / 1ps
// ============================================================================
// dw_conv2d_3x1_serial.v
// Depthwise Conv2d(3,1) + SubSpectralNorm, channel-serial 24-bit AXI-Stream
// No activation (signed output). Parallelism=2.
// Supports STRIDE_H=1 or 2.
//
// Processing order: for col=0..W-1: for row=0..H_IN-1: for ch=0..C-1
// Output order:     for col=0..W-1: for row=0..H_OUT-1: for ch=0..C-1
// ============================================================================

module dw_conv2d_3x1_serial #(
    parameter C          = 8,
    parameter H_IN       = 20,
    parameter H_OUT      = 20,
    parameter W          = 101,
    parameter STRIDE_H   = 1,
    parameter PAD_H      = 1,
    parameter KERNEL_H   = 3,
    parameter SSN_GROUPS = 5
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output reg  [23:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready,

    input  wire [9:0]  w_rom_offset,
    input  wire [9:0]  ssn_rom_offset
);

    localparam DATA_W   = 24;
    localparam W_W      = 8;
    localparam ACC_W    = 34;
    localparam BN_W     = 16;
    localparam BN_FR    = 16;
    localparam OUT_W    = 24;
    localparam BP_W     = ACC_W + BN_W;

    localparam NUM_ROUNDS    = C / 2;
    localparam TOTAL_WEIGHTS = C * KERNEL_H;
    localparam TOTAL_SSN     = C * SSN_GROUPS;
    localparam ROWS_PER_GRP  = H_OUT / SSN_GROUPS;

    localparam S_RECV_CH = 3'd0;
    localparam S_CONV    = 3'd1;
    localparam S_BN_WAIT = 3'd2;
    localparam S_OUT_E   = 3'd3;
    localparam S_OUT_O   = 3'd4;
    localparam S_NEXT    = 3'd5;
    localparam S_SHIFT   = 3'd6;
    localparam S_DONE    = 3'd7;

    reg [2:0] state;

    reg signed [DATA_W-1:0] in_buf   [0:31];
    reg signed [DATA_W-1:0] row_prev [0:31];
    reg signed [DATA_W-1:0] row_cur  [0:31];

    reg [$clog2(C+1)-1:0]    recv_cnt;
    reg [$clog2(W+1)-1:0]    col_cnt;
    reg [$clog2(H_IN+1)-1:0] in_row;
    reg [$clog2(H_OUT+1)-1:0] out_row;
    reg in_last_frame;

    reg [$clog2(NUM_ROUNDS)-1:0] idx_round;
    reg signed [ACC_W-1:0] conv_acc_e, conv_acc_o;

    wire [W_W-1:0] w_data_e_0, w_data_e_1, w_data_e_2;
    wire [W_W-1:0] w_data_o_0, w_data_o_1, w_data_o_2;

    reg [9:0] ssn_addr_e, ssn_addr_o;
    wire [BN_W-1:0] ssn_sc_e, ssn_sc_o, ssn_bi_e, ssn_bi_o;

    reg signed [ACC_W-1:0] bn_in_e, bn_in_o;
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;
    reg [2:0] bn_wait_cnt;

    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;

    reg signed [OUT_W-1:0] result_e, result_o;

    localparam signed [BP_W-1:0] SAT_POS = (1 << (OUT_W - 1)) - 1;
    localparam signed [BP_W-1:0] SAT_NEG = -(1 << (OUT_W - 1));

    reg [$clog2(C)-1:0] ch_e, ch_o;

    // Stride logic: determine whether current in_row produces an output
    // With pad=1, kernel=3: output at conv center = in_row-1 (after shift).
    // Conv center ih for out_row r is: ih = r * STRIDE_H.
    // We produce output when in_row >= 1 and (in_row-1) is a multiple of STRIDE_H.
    // Also need bottom-pad: when the last output row uses padding at the bottom.
    wire produce_output = (in_row >= 1) && ((in_row - 1) % STRIDE_H == 0);

    // Need bottom-pad output if last output row center + 1 = H_IN (uses bottom pad row)
    // Last output center = (H_OUT-1)*STRIDE_H. If that center+1 == H_IN-1 (last real row),
    // then in_buf holds the last row and we need a pad-extended extra conv.
    // For stride=1, H_OUT=20: center=19, needs row 20 (pad) → yes
    // For stride=2, H_OUT=10: center=18, needs row 19 (last real) → no extra pad needed
    localparam NEED_BOT_PAD = ((H_OUT - 1) * STRIDE_H + PAD_H >= H_IN) ? 1 : 0;

    assign s_axis_tready = (state == S_RECV_CH);

    integer k;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV_CH;
            recv_cnt <= 0; col_cnt <= 0; in_row <= 0; out_row <= 0;
            idx_round <= 0; in_last_frame <= 0;
            conv_acc_e <= 0; conv_acc_o <= 0;
            bn_in_e <= 0; bn_in_o <= 0; bn_wait_cnt <= 0;
            result_e <= 0; result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < 32; k = k + 1) begin
                in_buf[k] <= 0; row_prev[k] <= 0; row_cur[k] <= 0;
            end
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end

            case (state)
                S_RECV_CH: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        in_buf[recv_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;

                        if (recv_cnt == C - 1) begin
                            recv_cnt <= 0;
                            if (in_row == 0) begin
                                // First row: just shift, no output possible
                                state <= S_SHIFT;
                            end else if (produce_output) begin
                                // This row triggers an output
                                idx_round <= 0;
                                state <= S_CONV;
                            end else begin
                                // Stride skip: shift but don't produce output
                                state <= S_SHIFT;
                            end
                        end else begin
                            recv_cnt <= recv_cnt + 1;
                        end
                    end
                end

                S_CONV: begin
                    ch_e = {idx_round, 1'b0};
                    ch_o = {idx_round, 1'b0} + 1;

                    bn_in_e <= row_prev[ch_e] * $signed(w_data_e_0)
                             + row_cur[ch_e]  * $signed(w_data_e_1)
                             + in_buf[ch_e]   * $signed(w_data_e_2);
                    bn_in_o <= row_prev[ch_o] * $signed(w_data_o_0)
                             + row_cur[ch_o]  * $signed(w_data_o_1)
                             + in_buf[ch_o]   * $signed(w_data_o_2);

                    bn_wait_cnt <= 0;
                    state <= S_BN_WAIT;
                end

                S_BN_WAIT: begin
                    bn_wait_cnt <= bn_wait_cnt + 1;
                    if (bn_wait_cnt == 4) begin
                        if (bn_sum_e > SAT_POS)      result_e <= SAT_POS[OUT_W-1:0];
                        else if (bn_sum_e < SAT_NEG)  result_e <= SAT_NEG[OUT_W-1:0];
                        else                           result_e <= bn_sum_e[OUT_W-1:0];
                        if (bn_sum_o > SAT_POS)      result_o <= SAT_POS[OUT_W-1:0];
                        else if (bn_sum_o < SAT_NEG)  result_o <= SAT_NEG[OUT_W-1:0];
                        else                           result_o <= bn_sum_o[OUT_W-1:0];
                        state <= S_OUT_E;
                    end
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= 0;
                        state <= S_OUT_O;
                    end
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) &&
                                         (out_row == H_OUT - 1) &&
                                         (col_cnt == W - 1) &&
                                         in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round <= idx_round + 1;
                        state <= S_CONV;
                    end else begin
                        out_row <= out_row + 1;

                        if (NEED_BOT_PAD && in_row == H_IN - 1 && out_row == H_OUT - 2) begin
                            // Need bottom-pad output: shift and zero-fill in_buf
                            for (k = 0; k < C; k = k + 1) begin
                                row_prev[k] <= row_cur[k];
                                row_cur[k]  <= in_buf[k];
                            end
                            for (k = 0; k < C; k = k + 1)
                                in_buf[k] <= 0;
                            idx_round <= 0;
                            state <= S_CONV;
                        end else if (in_row == H_IN - 1) begin
                            // Column done
                            in_row  <= 0;
                            out_row <= 0;
                            for (k = 0; k < C; k = k + 1) begin
                                row_prev[k] <= 0;
                                row_cur[k]  <= 0;
                            end
                            if (col_cnt == W - 1)
                                state <= S_DONE;
                            else begin
                                col_cnt <= col_cnt + 1;
                                state <= S_RECV_CH;
                            end
                        end else begin
                            // Shift and receive next row
                            state <= S_SHIFT;
                        end
                    end
                end

                S_SHIFT: begin
                    for (k = 0; k < C; k = k + 1) begin
                        row_prev[k] <= row_cur[k];
                        row_cur[k]  <= in_buf[k];
                    end
                    in_row <= in_row + 1;
                    state <= S_RECV_CH;
                end

                S_DONE: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        if (in_last_frame) in_last_frame <= 0;
                        col_cnt <= 0;
                        state <= S_RECV_CH;
                    end
                end
            endcase
        end
    end

    // ===============================================================
    // Weight ROM
    // ===============================================================
    wire [9:0] dw_w_base_e, dw_w_base_o;
    assign dw_w_base_e = w_rom_offset + {5'b0, idx_round, 1'b0} * 10'd3;
    assign dw_w_base_o = w_rom_offset + ({5'b0, idx_round, 1'b0} + 10'd1) * 10'd3;

    dw_weight_rom u_w_e0 (.a(dw_w_base_e),        .spo(w_data_e_0));
    dw_weight_rom u_w_e1 (.a(dw_w_base_e + 10'd1), .spo(w_data_e_1));
    dw_weight_rom u_w_e2 (.a(dw_w_base_e + 10'd2), .spo(w_data_e_2));
    dw_weight_rom u_w_o0 (.a(dw_w_base_o),        .spo(w_data_o_0));
    dw_weight_rom u_w_o1 (.a(dw_w_base_o + 10'd1), .spo(w_data_o_1));
    dw_weight_rom u_w_o2 (.a(dw_w_base_o + 10'd2), .spo(w_data_o_2));

    // ===============================================================
    // SSN Scale/Bias ROM
    // ===============================================================
    always @(*) begin
        ssn_addr_e = ssn_rom_offset + {idx_round, 1'b0} * SSN_GROUPS + out_row / ROWS_PER_GRP;
        ssn_addr_o = ssn_rom_offset + ({idx_round, 1'b0} + 1) * SSN_GROUPS + out_row / ROWS_PER_GRP;
    end

    dw_ssn_scale u_sc_e (.a(ssn_addr_e), .spo(ssn_sc_e));
    dw_ssn_scale u_sc_o (.a(ssn_addr_o), .spo(ssn_sc_o));
    dw_ssn_bias  u_bi_e (.a(ssn_addr_e), .spo(ssn_bi_e));
    dw_ssn_bias  u_bi_o (.a(ssn_addr_o), .spo(ssn_bi_o));

    // ===============================================================
    // BN Multiplier
    // ===============================================================
    bn_mult u_bn_e (.CLK(aclk), .A(bn_in_e), .B(ssn_sc_e), .P(bn_mult_p_e));
    bn_mult u_bn_o (.CLK(aclk), .A(bn_in_o), .B(ssn_sc_o), .P(bn_mult_p_o));

    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e = bn_scaled_e + {{(BP_W-BN_W){ssn_bi_e[BN_W-1]}}, $signed(ssn_bi_e)};
    assign bn_sum_o = bn_scaled_o + {{(BP_W-BN_W){ssn_bi_o[BN_W-1]}}, $signed(ssn_bi_o)};

endmodule
