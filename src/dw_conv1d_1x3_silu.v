`timescale 1ns / 1ps
// ============================================================================
// dw_conv1d_1x3_silu.v
// 1D Depthwise Conv(1,3) + BN + SiLU, channel-serial 24-bit AXI-Stream
// Input (C, 1, W), output (C, 1, W). Supports dilation.
// ============================================================================

module dw_conv1d_1x3_silu #(
    parameter C        = 8,
    parameter W        = 101,
    parameter DILATION = 1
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
    input  wire [7:0]  bn_rom_offset
);

    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam BN_W   = 16;
    localparam BN_FR  = 16;
    localparam BP_W   = ACC_W + BN_W;
    localparam NUM_ROUNDS = C / 2;
    localparam BUF_DEPTH  = 2 * DILATION + 1;

    localparam S_RECV    = 4'd0;
    localparam S_SHIFT   = 4'd1;  // shift col_buf after in_buf is fully updated
    localparam S_COMPUTE = 4'd2;
    localparam S_BN_WAIT = 4'd3;
    localparam S_SILU    = 4'd4;
    localparam S_OUT_E   = 4'd5;
    localparam S_OUT_O   = 4'd6;
    localparam S_NEXT    = 4'd7;
    localparam S_DONE    = 4'd8;

    reg [3:0] state;

    // ===============================================================
    // Signal Declarations
    // ===============================================================
    // Column buffer: stores BUF_DEPTH columns x C channels
    reg signed [DATA_W-1:0] col_buf [0:BUF_DEPTH*32-1]; // flat: [col*32+ch]

    // Receive buffer
    reg signed [DATA_W-1:0] in_buf [0:31];
    reg [$clog2(C)-1:0] ch_cnt;

    // Counters
    reg [$clog2(W+BUF_DEPTH)-1:0] total_in;  // total columns shifted in (including padding)
    reg [$clog2(W)-1:0]           out_col;
    reg [$clog2(NUM_ROUNDS)-1:0]  idx_round;
    reg in_last_frame;
    reg input_done;  // all W real columns received

    // Conv
    reg signed [ACC_W-1:0] conv_acc_e, conv_acc_o;

    // BN
    reg signed [ACC_W-1:0] bn_in_e, bn_in_o;
    reg [$clog2(C)-1:0] bn_ch_e, bn_ch_o;
    wire [BN_W-1:0] bn_sc_e, bn_sc_o, bn_bi_e, bn_bi_o;
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;
    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;
    reg [2:0] bn_wait_cnt;
    reg signed [DATA_W-1:0] bn_out_e, bn_out_o;

    // SiLU
    reg [7:0] sig_addr_e, sig_addr_o;
    wire [7:0] sig_val_e, sig_val_o;
    reg signed [DATA_W-1:0] silu_result_e, silu_result_o;
    reg signed [31:0] silu_prod_e, silu_prod_o;
    reg signed [DATA_W-1:0] silu_res_e, silu_res_o;

    // Sigmoid address computation
    reg signed [DATA_W-1:0] sig_shifted_e, sig_shifted_o;
    reg signed [8:0] sig_idx_e, sig_idx_o;

    // Weight ROM
    wire [W_W-1:0] w_e0, w_e1, w_e2, w_o0, w_o1, w_o2;

    localparam signed [DATA_W-1:0] SAT_POS = (1 << (DATA_W - 1)) - 1;
    localparam signed [DATA_W-1:0] SAT_NEG = -(1 << (DATA_W - 1));

    // Channel indices: combinational from idx_round
    wire [$clog2(C)-1:0] ch_e, ch_o;
    assign ch_e = {idx_round, 1'b0};
    assign ch_o = {idx_round, 1'b0} + 1;

    // ===============================================================
    // FSM
    // ===============================================================
    // Strategy: receive W columns one by one. After each column, shift buffer.
    // Once buffer has BUF_DEPTH columns (after receiving DILATION+1 real columns),
    // start computing outputs. After all W real columns received, push DILATION
    // zero-padded columns to flush remaining outputs.

    assign s_axis_tready = (state == S_RECV) && !input_done;

    integer k, j;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV; ch_cnt <= 0; total_in <= 0; out_col <= 0;
            idx_round <= 0; in_last_frame <= 0; input_done <= 0;
            conv_acc_e <= 0; conv_acc_o <= 0;
            bn_in_e <= 0; bn_in_o <= 0; bn_ch_e <= 0; bn_ch_o <= 0;
            bn_wait_cnt <= 0; bn_out_e <= 0; bn_out_o <= 0;
            silu_result_e <= 0; silu_result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < BUF_DEPTH*32; k = k + 1) col_buf[k] <= 0;
            for (k = 0; k < 32; k = k + 1) in_buf[k] <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end

            case (state)
                S_RECV: begin
                    if (!input_done && s_axis_tvalid && s_axis_tready) begin
                        in_buf[ch_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;

                        if (ch_cnt == C - 1) begin
                            ch_cnt <= 0;
                            // Go to S_SHIFT to copy in_buf into col_buf
                            // (in_buf[C-1] needs 1 cycle to settle via non-blocking)
                            state <= S_SHIFT;
                        end else begin
                            ch_cnt <= ch_cnt + 1;
                        end
                    end else if (input_done && out_col < W) begin
                        // Push zero column for right padding
                        for (j = 0; j < C; j = j + 1)
                            in_buf[j] <= 0;
                        state <= S_SHIFT;
                    end
                end

                S_SHIFT: begin
                    // Now in_buf is fully updated. Shift col_buf and append in_buf.
                    for (k = 0; k < (BUF_DEPTH-1); k = k + 1)
                        for (j = 0; j < C; j = j + 1)
                            col_buf[k*32+j] <= col_buf[(k+1)*32+j];
                    for (j = 0; j < C; j = j + 1)
                        col_buf[(BUF_DEPTH-1)*32+j] <= in_buf[j];

                    total_in <= total_in + 1;

                    if (!input_done && total_in + 1 == W)
                        input_done <= 1;

                    if (total_in >= DILATION) begin
                        idx_round <= 0;
                        state <= S_COMPUTE;
                    end else begin
                        state <= S_RECV;
                    end
                end

                S_COMPUTE: begin
                    // ch_e, ch_o are combinational wires from idx_round
                    // 3-tap: col_buf[0]=left, col_buf[DILATION]=center, col_buf[2*DILATION]=right
                    bn_in_e <= col_buf[0*32+ch_e] * $signed(w_e0)
                             + col_buf[DILATION*32+ch_e] * $signed(w_e1)
                             + col_buf[2*DILATION*32+ch_e] * $signed(w_e2);
                    bn_in_o <= col_buf[0*32+ch_o] * $signed(w_o0)
                             + col_buf[DILATION*32+ch_o] * $signed(w_o1)
                             + col_buf[2*DILATION*32+ch_o] * $signed(w_o2);

                    bn_ch_e <= ch_e;
                    bn_ch_o <= ch_o;
                    bn_wait_cnt <= 0;
                    state <= S_BN_WAIT;
                end

                S_BN_WAIT: begin
                    bn_wait_cnt <= bn_wait_cnt + 1;
                    if (bn_wait_cnt == 5) begin
                        if (bn_sum_e > SAT_POS)       bn_out_e <= SAT_POS;
                        else if (bn_sum_e < SAT_NEG)   bn_out_e <= SAT_NEG;
                        else                            bn_out_e <= bn_sum_e[DATA_W-1:0];
                        if (bn_sum_o > SAT_POS)       bn_out_o <= SAT_POS;
                        else if (bn_sum_o < SAT_NEG)   bn_out_o <= SAT_NEG;
                        else                            bn_out_o <= bn_sum_o[DATA_W-1:0];
                        state <= S_SILU;
                    end
                end

                S_SILU: begin
                    silu_prod_e = bn_out_e * $signed({1'b0, sig_val_e});
                    silu_prod_o = bn_out_o * $signed({1'b0, sig_val_o});
                    silu_res_e = silu_prod_e >>> 8;
                    silu_res_o = silu_prod_o >>> 8;

                    if (silu_res_e > SAT_POS)      silu_result_e <= SAT_POS;
                    else if (silu_res_e < SAT_NEG)  silu_result_e <= SAT_NEG;
                    else                             silu_result_e <= silu_res_e;
                    if (silu_res_o > SAT_POS)      silu_result_o <= SAT_POS;
                    else if (silu_res_o < SAT_NEG)  silu_result_o <= SAT_NEG;
                    else                             silu_result_o <= silu_res_o;
                    state <= S_OUT_E;
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= silu_result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= 0;
                        state <= S_OUT_O;
                    end
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= silu_result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) &&
                                         (out_col == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round <= idx_round + 1;
                        state <= S_COMPUTE;
                    end else begin
                        out_col <= out_col + 1;
                        if (out_col == W - 1) begin
                            out_col <= 0; total_in <= 0; input_done <= 0;
                            if (in_last_frame) in_last_frame <= 0;
                            for (k = 0; k < BUF_DEPTH*32; k = k + 1)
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

    // ===============================================================
    // Weight ROM (Distributed ROM, async, x6)
    // ===============================================================
    // Weight ROM addresses: ch * 3 + tap. Must use 5-bit arithmetic to avoid truncation.
    wire [9:0] w_base_e, w_base_o;
    assign w_base_e = w_rom_offset + {5'b0, idx_round, 1'b0} * 10'd3;
    assign w_base_o = w_rom_offset + ({5'b0, idx_round, 1'b0} + 10'd1) * 10'd3;

    dw1d_weight_rom u_w_e0 (.a(w_base_e),        .spo(w_e0));
    dw1d_weight_rom u_w_e1 (.a(w_base_e + 10'd1), .spo(w_e1));
    dw1d_weight_rom u_w_e2 (.a(w_base_e + 10'd2), .spo(w_e2));
    dw1d_weight_rom u_w_o0 (.a(w_base_o),        .spo(w_o0));
    dw1d_weight_rom u_w_o1 (.a(w_base_o + 10'd1), .spo(w_o1));
    dw1d_weight_rom u_w_o2 (.a(w_base_o + 10'd2), .spo(w_o2));

    // ===============================================================
    // BN Scale/Bias ROM (Distributed ROM, async)
    // ===============================================================
    wire [7:0] bn_addr_e_d1, bn_addr_o_d1;
    assign bn_addr_e_d1 = bn_rom_offset + {1'b0, bn_ch_e};
    assign bn_addr_o_d1 = bn_rom_offset + {1'b0, bn_ch_o};

    dw1d_bn_scale u_sc_e (.a(bn_addr_e_d1), .spo(bn_sc_e));
    dw1d_bn_scale u_sc_o (.a(bn_addr_o_d1), .spo(bn_sc_o));
    dw1d_bn_bias  u_bi_e (.a(bn_addr_e_d1), .spo(bn_bi_e));
    dw1d_bn_bias  u_bi_o (.a(bn_addr_o_d1), .spo(bn_bi_o));

    // ===============================================================
    // BN Multiplier IP (34x16 signed, 4cc LUT pipeline)
    // ===============================================================
    bn_mult u_bn_e (.CLK(aclk), .A(bn_in_e), .B(bn_sc_e), .P(bn_mult_p_e));
    bn_mult u_bn_o (.CLK(aclk), .A(bn_in_o), .B(bn_sc_o), .P(bn_mult_p_o));

    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e = bn_scaled_e + {{(BP_W-BN_W){bn_bi_e[BN_W-1]}}, $signed(bn_bi_e)};
    assign bn_sum_o = bn_scaled_o + {{(BP_W-BN_W){bn_bi_o[BN_W-1]}}, $signed(bn_bi_o)};

    // ===============================================================
    // Sigmoid LUT (Distributed ROM, 256x8, async)
    // ===============================================================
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
