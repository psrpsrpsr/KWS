`timescale 1ns / 1ps
// ============================================================================
// conv1x1_serial.v
// 1x1 Pointwise Convolution + optional fused BN + ReLU
// Channel-serial 24-bit AXI-Stream, parallelism=2 output channels
//
// For each pixel:
//   1. Receive C_IN channels serially, buffer in registers
//   2. For each round (2 output channels): MAC over C_IN, then BN+ReLU
//   3. Output 2 channels serially (even then odd)
//
// IP cores:
//   conv1x1_weight_rom  - Distributed ROM, depth x 8-bit, async
//   bn_mult             - Signed 34x16->50, PipeStages=4 (LUT)
//   conv1x1_bn_scale/bias - Distributed ROM, C_OUT x 16-bit, async
//
// Timing fix (2026-06-15): the original packed
//   idx_round*2*C_IN (combinational MUL) -> async ROM -> DSP mult -> 34b acc
// into a SINGLE cycle, giving WNS -0.288ns / 48 failing setup endpoints on
// the deployed bit (all in classifier u_conv1x1). Ported the proven
// conv1x1_serial_rt.v pipeline:
//   (1) registered ROM base (w_base_*_r) -> removes the combinational ×C_IN
//   (2) S_ADDR stage registers ROM output (w_data_*_r) -> breaks ROM→DSP→acc
//   (3) registered BN bias (bn_bi_*_r)
// Functionally identical (same results); only adds 1 pipeline cycle per MAC tap.
// ============================================================================

module conv1x1_serial #(
    parameter C_IN      = 16,
    parameter C_OUT     = 8,
    parameter BN_ENABLE = 1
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

    // ROM address offsets for unified ROM in body_engine (default 0 = backward compatible)
    input  wire [15:0] rom_offset,
    input  wire [7:0]  bn_offset
);

    // ===============================================================
    // Parameters
    // ===============================================================
    localparam DATA_W = 24;
    localparam W_W    = 8;
    localparam ACC_W  = 34;
    localparam BN_W   = 16;
    localparam BN_FR  = 16;
    localparam OUT_W  = 24;
    localparam BP_W   = ACC_W + BN_W;

    localparam NUM_ROUNDS    = C_OUT / 2;
    localparam TOTAL_WEIGHTS = C_OUT * C_IN;

    // Registered-base helpers (explicit 16-bit width to prevent truncation)
    localparam [15:0] CIN_16    = C_IN;
    localparam [15:0] TWOCIN_16 = 2 * C_IN;

    // FSM
    localparam S_RECV   = 4'd0;  // receive C_IN input channels
    localparam S_ADDR   = 4'd1;  // latch ROM output (break ROM->DSP path)
    localparam S_MAC    = 4'd2;  // MAC iteration over C_IN
    localparam S_BN_CAP = 4'd3;  // capture acc into BN input regs
    localparam S_BN_W1  = 4'd4;  // wait for bn_mult pipeline (4cc) + latch bias
    localparam S_BN_W2  = 4'd5;  // continued wait
    localparam S_OUT_E  = 4'd6;  // output even channel
    localparam S_OUT_O  = 4'd7;  // output odd channel
    localparam S_NEXT   = 4'd8;  // advance to next round or pixel

    reg [3:0] state;

    // ===============================================================
    // Signal Declarations
    // ===============================================================
    // Input buffer
    reg signed [DATA_W-1:0] in_buf [0:31];
    reg [$clog2(C_IN+1)-1:0] recv_cnt;
    reg in_last_reg;

    // MAC control
    reg [$clog2(NUM_ROUNDS)-1:0] idx_round;
    reg [$clog2(C_IN+1)-1:0]    mac_cnt;

    // Weight ROM addresses (combinational, add-only) + registered base
    reg [15:0] w_addr_e, w_addr_o;
    reg [15:0] w_base_e_r, w_base_o_r;        // registered base (no combinational ×C_IN)
    wire [W_W-1:0] w_data_e, w_data_o;
    reg signed [W_W-1:0] w_data_e_r, w_data_o_r;  // registered ROM output

    // Accumulators (sequential MAC)
    reg signed [ACC_W-1:0] acc_e, acc_o;

    // BN input capture
    reg signed [ACC_W-1:0] bn_in_e, bn_in_o;
    reg [7:0] bn_addr_e, bn_addr_o;

    // BN ROMs (async)
    wire [BN_W-1:0] bn_sc_e, bn_sc_o, bn_bi_e, bn_bi_o;
    reg  signed [BN_W-1:0] bn_bi_e_r, bn_bi_o_r;  // registered BN bias

    // BN mult outputs
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;

    // BN post-mult (combinational)
    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;

    // BN wait counter
    reg [2:0] bn_wait_cnt;

    // BN results
    reg [OUT_W-1:0] result_e, result_o;

    localparam signed [BP_W-1:0] SAT_MAX = (1 << (OUT_W - 1)) - 1;
    localparam signed [BP_W-1:0] SAT_MIN = -(1 << (OUT_W - 1));

    // ===============================================================
    // 1. FSM
    // ===============================================================
    assign s_axis_tready = (state == S_RECV);

    integer k;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state       <= S_RECV;
            recv_cnt    <= 0;
            in_last_reg <= 0;
            idx_round   <= 0;
            mac_cnt     <= 0;
            acc_e       <= 0;
            acc_o       <= 0;
            w_base_e_r  <= 0;
            w_base_o_r  <= 0;
            w_data_e_r  <= 0;
            w_data_o_r  <= 0;
            bn_in_e     <= 0;
            bn_in_o     <= 0;
            bn_addr_e   <= 0;
            bn_addr_o   <= 0;
            bn_bi_e_r   <= 0;
            bn_bi_o_r   <= 0;
            bn_wait_cnt <= 0;
            result_e    <= 0;
            result_o    <= 0;
            m_axis_tdata  <= 0;
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
            for (k = 0; k < 32; k = k + 1) in_buf[k] <= 0;
        end else begin
            // Default: clear tvalid after handshake
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0;
                m_axis_tlast  <= 0;
            end

            case (state)
                // -------------------------------------------------
                S_RECV: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        in_buf[recv_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_reg <= 1;

                        if (recv_cnt == C_IN - 1) begin
                            recv_cnt   <= 0;
                            idx_round  <= 0;
                            mac_cnt    <= 0;
                            acc_e      <= 0;
                            acc_o      <= 0;
                            w_base_e_r <= rom_offset;
                            w_base_o_r <= rom_offset + CIN_16;
                            state      <= S_ADDR;
                        end else begin
                            recv_cnt <= recv_cnt + 1;
                        end
                    end
                end

                // -------------------------------------------------
                // S_ADDR: ROM address (w_addr_*) is valid combinationally from
                // the registered base; latch the async ROM output here so the
                // multiply/accumulate in S_MAC starts from a register, breaking
                // the long  base->ROM->DSP->acc  combinational path.
                S_ADDR: begin
                    w_data_e_r <= $signed(w_data_e);
                    w_data_o_r <= $signed(w_data_o);
                    state <= S_MAC;
                end

                // -------------------------------------------------
                // Sequential MAC using the REGISTERED weight (w_data_*_r).
                // C_IN taps; each tap is S_ADDR (latch) -> S_MAC (accumulate).
                S_MAC: begin
                    acc_e <= acc_e + in_buf[mac_cnt] * w_data_e_r;
                    acc_o <= acc_o + in_buf[mac_cnt] * w_data_o_r;

                    if (mac_cnt == C_IN - 1) begin
                        state <= S_BN_CAP;
                    end else begin
                        mac_cnt <= mac_cnt + 1;
                        state   <= S_ADDR;
                    end
                end

                // -------------------------------------------------
                S_BN_CAP: begin
                    // acc now holds complete sum. Capture for BN.
                    bn_in_e   <= acc_e;
                    bn_in_o   <= acc_o;
                    bn_addr_e <= bn_offset + {idx_round, 1'b0};
                    bn_addr_o <= bn_offset + {idx_round, 1'b0} + 8'd1;
                    bn_wait_cnt <= 0;
                    state <= S_BN_W1;
                end

                // -------------------------------------------------
                // Wait for bn_mult pipeline (4cc latency); latch BN bias.
                S_BN_W1: begin
                    bn_bi_e_r <= $signed(bn_bi_e);
                    bn_bi_o_r <= $signed(bn_bi_o);
                    bn_wait_cnt <= bn_wait_cnt + 1;
                    if (bn_wait_cnt == 3) state <= S_BN_W2;
                end

                // -------------------------------------------------
                S_BN_W2: begin
                    // bn_mult output now valid. Compute shift+bias+ReLU.
                    if (BN_ENABLE) begin
                        // Even channel
                        if (bn_sum_e > SAT_MAX)       result_e <= SAT_MAX[OUT_W-1:0];
                        else if (bn_sum_e[BP_W-1])    result_e <= {OUT_W{1'b0}};
                        else if (bn_sum_e[OUT_W-1])   result_e <= {OUT_W{1'b0}};
                        else                           result_e <= bn_sum_e[OUT_W-1:0];
                        // Odd channel
                        if (bn_sum_o > SAT_MAX)       result_o <= SAT_MAX[OUT_W-1:0];
                        else if (bn_sum_o[BP_W-1])    result_o <= {OUT_W{1'b0}};
                        else if (bn_sum_o[OUT_W-1])   result_o <= {OUT_W{1'b0}};
                        else                           result_o <= bn_sum_o[OUT_W-1:0];
                    end else begin
                        // Signed saturation (no ReLU) for BN_ENABLE=0
                        if ($signed(bn_sum_e) > SAT_MAX)      result_e <= SAT_MAX[OUT_W-1:0];
                        else if ($signed(bn_sum_e) < SAT_MIN) result_e <= SAT_MIN[OUT_W-1:0];
                        else                                   result_e <= bn_sum_e[OUT_W-1:0];
                        if ($signed(bn_sum_o) > SAT_MAX)      result_o <= SAT_MAX[OUT_W-1:0];
                        else if ($signed(bn_sum_o) < SAT_MIN) result_o <= SAT_MIN[OUT_W-1:0];
                        else                                   result_o <= bn_sum_o[OUT_W-1:0];
                    end
                    state <= S_OUT_E;
                end

                // -------------------------------------------------
                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= 0;
                        state <= S_OUT_O;
                    end
                end

                // -------------------------------------------------
                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) && in_last_reg;
                        state <= S_NEXT;
                    end
                end

                // -------------------------------------------------
                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round  <= idx_round + 1;
                        mac_cnt    <= 0;
                        acc_e      <= 0;
                        acc_o      <= 0;
                        w_base_e_r <= w_base_e_r + TWOCIN_16;  // += 2*C_IN
                        w_base_o_r <= w_base_o_r + TWOCIN_16;
                        state      <= S_ADDR;
                    end else begin
                        // Pixel done
                        if (in_last_reg) begin
                            in_last_reg <= 0;
                        end
                        recv_cnt <= 0;
                        state    <= S_RECV;
                    end
                end
            endcase
        end
    end

    // ===============================================================
    // 2. Weight ROM (Distributed ROM, async) — add-only address from base
    // ===============================================================
    always @(*) begin
        w_addr_e = w_base_e_r + mac_cnt;
        w_addr_o = w_base_o_r + mac_cnt;
    end

    conv1x1_weight_rom u_wrom_e (
        .a   (w_addr_e),
        .spo (w_data_e)
    );
    conv1x1_weight_rom u_wrom_o (
        .a   (w_addr_o),
        .spo (w_data_o)
    );

    // ===============================================================
    // 3. BN Scale/Bias ROMs (Distributed ROM, async)
    // ===============================================================
    generate
        if (BN_ENABLE) begin : BN_ROM_GEN
            conv1x1_bn_scale u_sc_e (.a(bn_addr_e), .spo(bn_sc_e));
            conv1x1_bn_scale u_sc_o (.a(bn_addr_o), .spo(bn_sc_o));
            conv1x1_bn_bias  u_bi_e (.a(bn_addr_e), .spo(bn_bi_e));
            conv1x1_bn_bias  u_bi_o (.a(bn_addr_o), .spo(bn_bi_o));
        end else begin : NO_BN
            assign bn_sc_e = 16'd256;
            assign bn_sc_o = 16'd256;
            assign bn_bi_e = 16'd0;
            assign bn_bi_o = 16'd0;
        end
    endgenerate

    // ===============================================================
    // 4. BN Multiplier IP (34x16 signed, 4cc LUT pipeline)
    // ===============================================================
    bn_mult u_bn_e (.CLK(aclk), .A(bn_in_e), .B(bn_sc_e), .P(bn_mult_p_e));
    bn_mult u_bn_o (.CLK(aclk), .A(bn_in_o), .B(bn_sc_o), .P(bn_mult_p_o));

    // ===============================================================
    // 5. BN Post-Mult: (P >>> BN_FR) + bias (combinational, registered bias)
    // ===============================================================
    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e = bn_scaled_e + {{(BP_W-BN_W){bn_bi_e_r[BN_W-1]}}, bn_bi_e_r};
    assign bn_sum_o = bn_scaled_o + {{(BP_W-BN_W){bn_bi_o_r[BN_W-1]}}, bn_bi_o_r};

endmodule
