`timescale 1ns / 1ps
// ============================================================================
// pw_conv1x1_core_rt.v
// Runtime-configurable pointwise conv (no BN, no activation).
// ============================================================================

module pw_conv1x1_core_rt #(
    parameter MAX_C_IN  = 20,
    parameter MAX_C_OUT = 20
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c_in,
    input  wire [5:0]  active_c_out,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output reg  [23:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready,

    input  wire [15:0] rom_offset,
    input  wire [4:0]  output_shift
);

    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam OUT_W  = 24;

    localparam S_RECV  = 3'd0;
    localparam S_ADDR  = 3'd1;  // ROM address setup (1cc for ROM read)
    localparam S_MAC   = 3'd2;  // multiply-accumulate (ROM data now stable)
    localparam S_SHIFT = 3'd3;
    localparam S_OUT_E = 3'd4;
    localparam S_OUT_O = 3'd5;
    localparam S_NEXT  = 3'd6;

    reg [2:0] state;
    reg signed [DATA_W-1:0] in_buf [0:31];
    reg [5:0] recv_cnt, mac_cnt;
    reg [3:0] idx_round;
    reg in_last_reg;

    reg [15:0] w_addr_e, w_addr_o;
    reg [15:0] w_base_e_r, w_base_o_r;  // registered ROM base (eliminates ×active_c_in multiply)
    wire [W_W-1:0] w_data_e, w_data_o;
    reg signed [W_W-1:0] w_data_e_r, w_data_o_r;  // registered ROM output

    reg signed [ACC_W-1:0] acc_e, acc_o;
    reg [OUT_W-1:0] result_e, result_o;

    wire [5:0] active_rounds = {1'b0, active_c_out[5:1]};

    localparam signed [ACC_W-1:0] SAT_MAX = (1 << (OUT_W - 1)) - 1;
    localparam signed [ACC_W-1:0] SAT_MIN = -(1 << (OUT_W - 1));

    assign s_axis_tready = (state == S_RECV);

    wire signed [ACC_W-1:0] shifted_e = acc_e >>> output_shift;
    wire signed [ACC_W-1:0] shifted_o = acc_o >>> output_shift;

    integer k;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV;
            recv_cnt <= 0; mac_cnt <= 0; idx_round <= 0; in_last_reg <= 0;
            acc_e <= 0; acc_o <= 0; result_e <= 0; result_o <= 0;
            w_base_e_r <= 0; w_base_o_r <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < 32; k = k + 1) in_buf[k] <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0;
                m_axis_tlast <= 0;
            end

            case (state)
                S_RECV: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        in_buf[recv_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_reg <= 1;
                        if (recv_cnt == active_c_in - 1) begin
                            recv_cnt <= 0;
                            idx_round <= 0;
                            mac_cnt <= 0;
                            acc_e <= 0;
                            acc_o <= 0;
                            w_base_e_r <= rom_offset;
                            w_base_o_r <= rom_offset + {10'b0, active_c_in};
                            state <= S_ADDR;
                        end else begin
                            recv_cnt <= recv_cnt + 1;
                        end
                    end
                end

                S_ADDR: begin
                    // Latch ROM output (breaks ROM→mult→acc combinational chain)
                    w_data_e_r <= $signed(w_data_e);
                    w_data_o_r <= $signed(w_data_o);
                    state <= S_MAC;
                end

                S_MAC: begin
                    acc_e <= acc_e + in_buf[mac_cnt] * w_data_e_r;
                    acc_o <= acc_o + in_buf[mac_cnt] * w_data_o_r;
                    if (mac_cnt == active_c_in - 1)
                        state <= S_SHIFT;
                    else begin
                        mac_cnt <= mac_cnt + 1;
                        state <= S_ADDR;  // go back to ADDR for next ROM read
                    end
                end

                S_SHIFT: begin
                    if (shifted_e > SAT_MAX)      result_e <= SAT_MAX[OUT_W-1:0];
                    else if (shifted_e < SAT_MIN) result_e <= SAT_MIN[OUT_W-1:0];
                    else                          result_e <= shifted_e[OUT_W-1:0];

                    if (shifted_o > SAT_MAX)      result_o <= SAT_MAX[OUT_W-1:0];
                    else if (shifted_o < SAT_MIN) result_o <= SAT_MIN[OUT_W-1:0];
                    else                          result_o <= shifted_o[OUT_W-1:0];
                    state <= S_OUT_E;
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
                        m_axis_tlast <= (idx_round == active_rounds - 1) && in_last_reg;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < active_rounds - 1) begin
                        idx_round <= idx_round + 1;
                        mac_cnt <= 0;
                        acc_e <= 0;
                        acc_o <= 0;
                        w_base_e_r <= w_base_e_r + {9'b0, active_c_in, 1'b0};
                        w_base_o_r <= w_base_o_r + {9'b0, active_c_in, 1'b0};
                        state <= S_ADDR;
                    end else begin
                        if (in_last_reg) in_last_reg <= 0;
                        recv_cnt <= 0;
                        state <= S_RECV;
                    end
                end
            endcase
        end
    end

    always @(*) begin
        w_addr_e = w_base_e_r + {10'b0, mac_cnt};
        w_addr_o = w_base_o_r + {10'b0, mac_cnt};
    end

    pw_weight_rom u_wrom_e (.a(w_addr_e), .spo(w_data_e));
    pw_weight_rom u_wrom_o (.a(w_addr_o), .spo(w_data_o));

endmodule
