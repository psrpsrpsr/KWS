`timescale 1ns / 1ps
// ============================================================================
// dw_conv2d_3x1_serial_rt.v
// Runtime-configurable depthwise 3x1 + SSN.
// Valid for current KWS body config space:
//   active_c    in {8,12,16,20}
//   active_h_in in {20,10,5}
//   active_h_out in {20,10,5}
//   active_stride_h in {1,2}
//   SSN_GROUPS fixed at 5
// ============================================================================

module dw_conv2d_3x1_serial_rt #(
    parameter MAX_C      = 20,
    parameter W          = 101,
    parameter SSN_GROUPS = 5
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c,
    input  wire [5:0]  active_h_in,
    input  wire [5:0]  active_h_out,
    input  wire [1:0]  active_stride_h,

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

    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam BN_W   = 16;
    localparam BN_FR  = 16;
    localparam OUT_W  = 24;
    localparam BP_W   = ACC_W + BN_W;

    localparam S_RECV_CH = 4'd0;
    localparam S_ADDR    = 4'd1;  // ROM address setup + latch ROM output
    localparam S_CONV    = 4'd2;
    localparam S_BN_WAIT = 4'd3;
    localparam S_OUT_E   = 4'd4;
    localparam S_OUT_O   = 4'd5;
    localparam S_NEXT    = 4'd6;
    localparam S_SHIFT   = 4'd7;
    localparam S_DONE    = 4'd8;

    reg [3:0] state;

    reg signed [DATA_W-1:0] in_buf   [0:MAX_C-1];
    reg signed [DATA_W-1:0] row_prev [0:MAX_C-1];
    reg signed [DATA_W-1:0] row_cur  [0:MAX_C-1];

    reg [5:0] recv_cnt;
    reg [6:0] col_cnt;
    reg [5:0] in_row, out_row;
    reg in_last_frame;
    reg [4:0] idx_round;
    reg [9:0] dw_w_base_e_r, dw_w_base_o_r;  // registered ROM base (eliminates ×3 multiply)

    reg signed [ACC_W-1:0] bn_in_e, bn_in_o;
    wire [W_W-1:0] w_data_e_0, w_data_e_1, w_data_e_2;
    wire [W_W-1:0] w_data_o_0, w_data_o_1, w_data_o_2;
    reg signed [W_W-1:0] w_e0_r, w_e1_r, w_e2_r, w_o0_r, w_o1_r, w_o2_r;  // registered ROM output
    reg signed [DATA_W-1:0] tap_e0_r, tap_e1_r, tap_e2_r;  // registered row readouts
    reg signed [DATA_W-1:0] tap_o0_r, tap_o1_r, tap_o2_r;

    reg [9:0] ssn_addr_e, ssn_addr_o;
    wire [BN_W-1:0] ssn_sc_e, ssn_sc_o, ssn_bi_e, ssn_bi_o;
    reg  signed [BN_W-1:0] ssn_bi_e_r, ssn_bi_o_r;  // registered SSN bias (break ROM→add chain)
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;
    reg [2:0] bn_wait_cnt;
    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;
    reg signed [OUT_W-1:0] result_e, result_o;

    wire [4:0] active_rounds = {1'b0, active_c[5:1]};
    wire [5:0] ch_e = {idx_round, 1'b0};
    wire [5:0] ch_o = {idx_round, 1'b0} + 1;

    // For this network:
    // stride=1 -> every row after the first produces output and needs bottom pad
    // stride=2 -> odd input rows produce output and no extra bottom-pad row
    wire produce_output = (in_row >= 1) &&
                          ((active_stride_h == 1) || in_row[0]);
    wire need_bot_pad = (active_stride_h == 1);
    reg [2:0] grp_idx;

    localparam signed [BP_W-1:0] SAT_POS = (1 << (OUT_W - 1)) - 1;
    localparam signed [BP_W-1:0] SAT_NEG = -(1 << (OUT_W - 1));

    assign s_axis_tready = (state == S_RECV_CH);

    integer k;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV_CH;
            recv_cnt <= 0; col_cnt <= 0; in_row <= 0; out_row <= 0;
            idx_round <= 0; in_last_frame <= 0; bn_wait_cnt <= 0;
            dw_w_base_e_r <= 0; dw_w_base_o_r <= 0;
            ssn_bi_e_r <= 0; ssn_bi_o_r <= 0;
            bn_in_e <= 0; bn_in_o <= 0;
            result_e <= 0; result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < MAX_C; k = k + 1) begin
                in_buf[k] <= 0; row_prev[k] <= 0; row_cur[k] <= 0;
            end
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0;
                m_axis_tlast  <= 0;
            end

            case (state)
                S_RECV_CH: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        in_buf[recv_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;
                        if (recv_cnt == active_c - 1) begin
                            recv_cnt <= 0;
                            if (in_row == 0)
                                state <= S_SHIFT;
                            else if (produce_output) begin
                                idx_round <= 0;
                                dw_w_base_e_r <= w_rom_offset;
                                dw_w_base_o_r <= w_rom_offset + 10'd3;
                                state <= S_ADDR;
                            end else
                                state <= S_SHIFT;
                        end else begin
                            recv_cnt <= recv_cnt + 1;
                        end
                    end
                end

                S_ADDR: begin
                    // Latch ROM outputs + row readouts (break MUX/ROM→DSP chain)
                    w_e0_r <= $signed(w_data_e_0);
                    w_e1_r <= $signed(w_data_e_1);
                    w_e2_r <= $signed(w_data_e_2);
                    w_o0_r <= $signed(w_data_o_0);
                    w_o1_r <= $signed(w_data_o_1);
                    w_o2_r <= $signed(w_data_o_2);
                    tap_e0_r <= row_prev[ch_e]; tap_e1_r <= row_cur[ch_e]; tap_e2_r <= in_buf[ch_e];
                    tap_o0_r <= row_prev[ch_o]; tap_o1_r <= row_cur[ch_o]; tap_o2_r <= in_buf[ch_o];
                    state <= S_CONV;
                end

                S_CONV: begin
                    bn_in_e <= tap_e0_r * w_e0_r
                             + tap_e1_r * w_e1_r
                             + tap_e2_r * w_e2_r;
                    bn_in_o <= tap_o0_r * w_o0_r
                             + tap_o1_r * w_o1_r
                             + tap_o2_r * w_o2_r;
                    ssn_bi_e_r <= $signed(ssn_bi_e);
                    ssn_bi_o_r <= $signed(ssn_bi_o);
                    bn_wait_cnt <= 0;
                    state <= S_BN_WAIT;
                end

                S_BN_WAIT: begin
                    bn_wait_cnt <= bn_wait_cnt + 1;
                    if (bn_wait_cnt == 4) begin
                        if (bn_sum_e > SAT_POS)      result_e <= SAT_POS[OUT_W-1:0];
                        else if (bn_sum_e < SAT_NEG) result_e <= SAT_NEG[OUT_W-1:0];
                        else                         result_e <= bn_sum_e[OUT_W-1:0];

                        if (bn_sum_o > SAT_POS)      result_o <= SAT_POS[OUT_W-1:0];
                        else if (bn_sum_o < SAT_NEG) result_o <= SAT_NEG[OUT_W-1:0];
                        else                         result_o <= bn_sum_o[OUT_W-1:0];
                        state <= S_OUT_E;
                    end
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= 0;
                        state <= S_OUT_O;
                    end
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= (idx_round == active_rounds - 1) &&
                                        (out_row == active_h_out - 1) &&
                                        (col_cnt == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < active_rounds - 1) begin
                        idx_round <= idx_round + 1;
                        dw_w_base_e_r <= dw_w_base_e_r + 10'd6;
                        dw_w_base_o_r <= dw_w_base_o_r + 10'd6;
                        state <= S_ADDR;
                    end else begin
                        out_row <= out_row + 1;
                        if (need_bot_pad && in_row == active_h_in - 1 && out_row == active_h_out - 2) begin
                            for (k = 0; k < MAX_C; k = k + 1) begin
                                row_prev[k] <= row_cur[k];
                                row_cur[k]  <= in_buf[k];
                            end
                            for (k = 0; k < MAX_C; k = k + 1)
                                in_buf[k] <= 0;
                            idx_round <= 0;
                            dw_w_base_e_r <= w_rom_offset;
                            dw_w_base_o_r <= w_rom_offset + 10'd3;
                            state <= S_ADDR;
                        end else if (in_row == active_h_in - 1) begin
                            in_row <= 0;
                            out_row <= 0;
                            for (k = 0; k < MAX_C; k = k + 1) begin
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
                            state <= S_SHIFT;
                        end
                    end
                end

                S_SHIFT: begin
                    for (k = 0; k < MAX_C; k = k + 1) begin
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

    dw_weight_rom u_w_e0 (.a(dw_w_base_e_r),        .spo(w_data_e_0));
    dw_weight_rom u_w_e1 (.a(dw_w_base_e_r + 10'd1), .spo(w_data_e_1));
    dw_weight_rom u_w_e2 (.a(dw_w_base_e_r + 10'd2), .spo(w_data_e_2));
    dw_weight_rom u_w_o0 (.a(dw_w_base_o_r),        .spo(w_data_o_0));
    dw_weight_rom u_w_o1 (.a(dw_w_base_o_r + 10'd1), .spo(w_data_o_1));
    dw_weight_rom u_w_o2 (.a(dw_w_base_o_r + 10'd2), .spo(w_data_o_2));

    always @(*) begin
        case (active_h_out)
            20: grp_idx = out_row[5:2];
            10: grp_idx = out_row[5:1];
            default: grp_idx = out_row[2:0];
        endcase
        ssn_addr_e = ssn_rom_offset + {idx_round, 1'b0} * SSN_GROUPS + grp_idx;
        ssn_addr_o = ssn_rom_offset + ({idx_round, 1'b0} + 1) * SSN_GROUPS + grp_idx;
    end

    dw_ssn_scale u_sc_e (.a(ssn_addr_e), .spo(ssn_sc_e));
    dw_ssn_scale u_sc_o (.a(ssn_addr_o), .spo(ssn_sc_o));
    dw_ssn_bias  u_bi_e (.a(ssn_addr_e), .spo(ssn_bi_e));
    dw_ssn_bias  u_bi_o (.a(ssn_addr_o), .spo(ssn_bi_o));

    bn_mult u_bn_e (.CLK(aclk), .A(bn_in_e), .B(ssn_sc_e), .P(bn_mult_p_e));
    bn_mult u_bn_o (.CLK(aclk), .A(bn_in_o), .B(ssn_sc_o), .P(bn_mult_p_o));

    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e = bn_scaled_e + {{(BP_W-BN_W){ssn_bi_e_r[BN_W-1]}}, ssn_bi_e_r};
    assign bn_sum_o = bn_scaled_o + {{(BP_W-BN_W){ssn_bi_o_r[BN_W-1]}}, ssn_bi_o_r};

endmodule
