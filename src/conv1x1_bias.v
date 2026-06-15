`timescale 1ns / 1ps
// ============================================================================
// conv1x1_bias.v
// 1x1 Conv + bias, no BN, no ReLU. For classifier final FC layer.
// Input: C_IN channels (one pixel). Output: C_OUT channels.
// out[co] = sum(in[ci] * w[co][ci]) + bias[co], saturate to 24-bit signed.
//
// IP: cls_fc_weight_rom - Distributed ROM, depth x 8-bit, async (x2)
//     cls_fc_bias_rom   - Distributed ROM, C_OUT x 24-bit, async (x2)
// ============================================================================

module conv1x1_bias #(
    parameter C_IN         = 32,
    parameter C_OUT        = 12,
    parameter OUTPUT_SHIFT = 6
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
    input  wire        m_axis_tready
);

    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam NUM_ROUNDS    = C_OUT / 2;
    localparam TOTAL_WEIGHTS = C_OUT * C_IN;

    localparam S_RECV  = 3'd0;
    localparam S_ADDR  = 3'd1;  // register ROM output + in_buf read
    localparam S_MAC   = 3'd2;
    localparam S_BIAS  = 3'd3;
    localparam S_OUT_E = 3'd4;
    localparam S_OUT_O = 3'd5;
    localparam S_NEXT  = 3'd6;

    reg [2:0] state;

    reg signed [DATA_W-1:0] in_buf [0:63];
    reg [$clog2(C_IN+1)-1:0] recv_cnt;
    reg in_last_reg;

    reg [$clog2(NUM_ROUNDS)-1:0] idx_round;
    reg [$clog2(C_IN+1)-1:0]    mac_cnt;

    reg [15:0] w_addr_e, w_addr_o;
    reg [15:0] w_base_e_r, w_base_o_r;  // registered ROM base (eliminates ×C_IN multiply)
    wire [W_W-1:0] w_data_e, w_data_o;
    reg signed [W_W-1:0] w_data_e_r, w_data_o_r;  // registered ROM output
    reg signed [DATA_W-1:0] in_val_r;              // registered in_buf read

    reg signed [ACC_W-1:0] acc_e, acc_o;

    // Bias
    wire [DATA_W-1:0] bias_e, bias_o;
    reg [3:0] bias_addr_e, bias_addr_o;
    reg signed [ACC_W-1:0] biased_e, biased_o;

    reg [DATA_W-1:0] result_e, result_o;

    localparam signed [ACC_W-1:0] SAT_MAX = (1 << (DATA_W - 1)) - 1;
    localparam signed [ACC_W-1:0] SAT_MIN = -(1 << (DATA_W - 1));

    assign s_axis_tready = (state == S_RECV);

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV;
            recv_cnt <= 0; in_last_reg <= 0;
            idx_round <= 0; mac_cnt <= 0;
            acc_e <= 0; acc_o <= 0;
            bias_addr_e <= 0; bias_addr_o <= 0;
            biased_e <= 0; biased_o <= 0;
            result_e <= 0; result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end

            case (state)
                S_RECV: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        in_buf[recv_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_reg <= 1;
                        if (recv_cnt == C_IN - 1) begin
                            recv_cnt  <= 0;
                            idx_round <= 0;
                            mac_cnt   <= 0;
                            acc_e     <= 0;
                            acc_o     <= 0;
                            w_base_e_r <= 0;
                            w_base_o_r <= C_IN;
                            state     <= S_ADDR;
                        end else begin
                            recv_cnt <= recv_cnt + 1;
                        end
                    end
                end

                S_ADDR: begin
                    w_data_e_r <= $signed(w_data_e);
                    w_data_o_r <= $signed(w_data_o);
                    in_val_r   <= in_buf[mac_cnt];
                    state <= S_MAC;
                end

                S_MAC: begin
                    acc_e <= acc_e + in_val_r * w_data_e_r;
                    acc_o <= acc_o + in_val_r * w_data_o_r;
                    if (mac_cnt == C_IN - 1) begin
                        bias_addr_e <= {idx_round, 1'b0};
                        bias_addr_o <= {idx_round, 1'b0} + 4'd1;
                        state <= S_BIAS;
                    end else begin
                        mac_cnt <= mac_cnt + 1;
                        state <= S_ADDR;
                    end
                end

                S_BIAS: begin
                    // Right-shift acc first, then add bias (bias already scaled to output)
                    biased_e = (acc_e >>> OUTPUT_SHIFT) + $signed({{(ACC_W-DATA_W){bias_e[DATA_W-1]}}, bias_e});
                    biased_o = (acc_o >>> OUTPUT_SHIFT) + $signed({{(ACC_W-DATA_W){bias_o[DATA_W-1]}}, bias_o});

                    if (biased_e > SAT_MAX)      result_e <= SAT_MAX[DATA_W-1:0];
                    else if (biased_e < SAT_MIN) result_e <= SAT_MIN[DATA_W-1:0];
                    else                          result_e <= biased_e[DATA_W-1:0];
                    if (biased_o > SAT_MAX)      result_o <= SAT_MAX[DATA_W-1:0];
                    else if (biased_o < SAT_MIN) result_o <= SAT_MIN[DATA_W-1:0];
                    else                          result_o <= biased_o[DATA_W-1:0];
                    state <= S_OUT_E;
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
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) && in_last_reg;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round <= idx_round + 1;
                        mac_cnt   <= 0;
                        acc_e     <= 0;
                        acc_o     <= 0;
                        w_base_e_r <= w_base_e_r + 2 * C_IN;
                        w_base_o_r <= w_base_o_r + 2 * C_IN;
                        state     <= S_ADDR;
                    end else begin
                        if (in_last_reg) in_last_reg <= 0;
                        recv_cnt <= 0;
                        state    <= S_RECV;
                    end
                end
            endcase
        end
    end

    // Weight ROM
    always @(*) begin
        w_addr_e = w_base_e_r + mac_cnt;
        w_addr_o = w_base_o_r + mac_cnt;
    end

    cls_fc_weight_rom u_wrom_e (.a(w_addr_e[$clog2(TOTAL_WEIGHTS)-1:0]), .spo(w_data_e));
    cls_fc_weight_rom u_wrom_o (.a(w_addr_o[$clog2(TOTAL_WEIGHTS)-1:0]), .spo(w_data_o));

    // Bias ROM
    cls_fc_bias_rom u_bi_e (.a(bias_addr_e), .spo(bias_e));
    cls_fc_bias_rom u_bi_o (.a(bias_addr_o), .spo(bias_o));

endmodule
