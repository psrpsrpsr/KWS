`timescale 1ns / 1ps

module header_conv2d_v2 (
    input wire aclk,
    input wire aresetn,

    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output reg  [23:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready
);

    // ===============================================================
    // Parameters
    // ===============================================================
    localparam INPUT_H  = 40;
    localparam INPUT_W  = 101;
    localparam TOTAL_INPUT = 4040;
    localparam OUTPUT_H = 20;
    localparam OUTPUT_W = 101;
    localparam OUT_CH   = 16;
    localparam K_SIZE   = 5;
    localparam K_TOTAL  = 25;
    localparam STRIDE_H = 2;
    localparam PAD_H    = 2;
    localparam PAD_W    = 2;
    localparam NUM_ROUNDS = 8;

    localparam IN_W  = 21;
    localparam W_W   = 8;
    localparam ACC_W = 34;
    localparam BN_W  = 16;
    localparam BN_FR = 16;
    localparam OUT_W = 24;
    localparam BP_W  = ACC_W + BN_W; // 50

    localparam S_IDLE  = 3'd0;
    localparam S_INPUT = 3'd1;
    localparam S_CALC  = 3'd2;
    localparam S_FLUSH = 3'd3;
    localparam S_DONE  = 3'd4;

    reg [2:0] state;

    // ===============================================================
    // Signal Declarations
    // ===============================================================
    // Input Logic
    reg [11:0] in_ram_addr_wr;
    wire       in_ram_we;
    wire [IN_W-1:0] in_ram_dout_a, in_ram_dout_b;

    // Calc Indices
    reg [6:0]  idx_ow;
    reg [4:0]  idx_oh;
    reg [2:0]  idx_round;
    reg [4:0]  idx_k;
    reg        calc_done;
    reg [2:0]  flush_cnt;

    // Address Gen (combinational, reg for always @(*))
    wire [2:0] k_row_a, k_col_a, k_row_b, k_col_b;
    reg signed [15:0] virtual_row_a, virtual_col_a;
    reg signed [15:0] virtual_row_b, virtual_col_b;
    reg        is_pad_a, is_pad_b;
    reg  [7:0] rom_addr_a, rom_addr_b;
    wire [11:0] in_ram_addr_a, in_ram_addr_b;

    // Weight ROM outputs
    wire [W_W-1:0] w_rom_a_dout_a, w_rom_a_dout_b;
    wire [W_W-1:0] w_rom_b_dout_a, w_rom_b_dout_b;

    // Conv pipeline (5 stages: BRAM lat=1, pad mux, conv_mult lat=2, ACC)
    reg [4:0]  pipe_valid, pipe_is_pad_a, pipe_is_pad_b, pipe_last_k;
    reg [4:0]  pipe_last_round, pipe_last_pixel;
    reg [2:0]  pipe_round [0:4];

    // Conv mult input mux (combinational)
    reg [IN_W-1:0] mult_in_data_a, mult_in_data_b;

    // Conv mult outputs
    wire [28:0] mp_a0, mp_a1, mp_b0, mp_b1;
    wire signed [28:0] signed_a0, signed_a1, signed_b0, signed_b1;

    // Accumulator
    reg signed [ACC_W-1:0] acc_e, acc_o;

    // BN input capture registers (registered when pipe_last_k[4]=1)
    reg signed [ACC_W-1:0] bn_in_acc_e, bn_in_acc_o;
    reg  [3:0] bn_in_addr_e, bn_in_addr_o;
    reg        bn_in_valid;
    reg        bn_in_last_round, bn_in_last_pixel;

    // BN scale/bias ROM outputs (async distributed ROM)
    wire [BN_W-1:0] bn_sc_e_data, bn_sc_o_data;
    wire [BN_W-1:0] bn_bi_e_data, bn_bi_o_data;

    // BN mult IP outputs (bn_mult: 34x16 signed, 4cc pipeline, Use LUTs)
    wire [BP_W-1:0] bn_mult_p_e, bn_mult_p_o;

    // BN post-mult combinational signals
    wire signed [BP_W-1:0] bn_sum_e, bn_sum_o;
    wire signed [BP_W-1:0] bn_scaled_e, bn_scaled_o;

    // BN mult valid pipeline (4 stages for mult latency)
    reg [3:0]  bn_pipe_valid;
    reg [3:0]  bn_pipe_last_round, bn_pipe_last_pixel;
    reg [3:0]  bn_pipe_addr_e, bn_pipe_addr_o; // for bias lookup at mult output

    // BN result capture (registered: ReLU + clamp)
    reg [OUT_W-1:0] bn_buf_e, bn_buf_o;
    reg             bn_buf_valid;
    reg             bn_buf_last_round, bn_buf_last_pixel;

    // Output serialization
    reg [OUT_W-1:0] obuf_e, obuf_o;
    reg             out_valid, out_phase;
    reg             out_last_round, out_last_pixel;

    // ===============================================================
    // 1. Input Logic
    // ===============================================================
    assign s_axis_tready = (state == S_IDLE) || (state == S_INPUT);
    assign in_ram_we = s_axis_tvalid && s_axis_tready;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_IDLE; in_ram_addr_wr <= 0; flush_cnt <= 0;
        end else begin
            case (state)
                S_IDLE: begin
                    flush_cnt <= 0;
                    if (s_axis_tvalid) begin
                        state <= S_INPUT; in_ram_addr_wr <= 1;
                    end else
                        in_ram_addr_wr <= 0;
                end
                S_INPUT: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        if (in_ram_addr_wr == TOTAL_INPUT - 1) begin
                            state <= S_CALC; in_ram_addr_wr <= 0;
                        end else
                            in_ram_addr_wr <= in_ram_addr_wr + 1;
                    end
                end
                S_CALC: if (calc_done) begin state <= S_FLUSH; flush_cnt <= 0; end
                S_FLUSH: if (flush_cnt == 6) state <= S_DONE; else flush_cnt <= flush_cnt + 1;
                S_DONE: if (!bn_buf_valid && !bn_in_valid && !out_valid && !bn_pipe_valid[3])
                            state <= S_IDLE;
            endcase
        end
    end

    header_v2_input_ram u_input_ram (
        .clka(aclk), .ena(1'b1), .wea(in_ram_we),
        .addra((state == S_CALC) ? in_ram_addr_a : in_ram_addr_wr),
        .dina(s_axis_tdata[IN_W-1:0]), .douta(in_ram_dout_a),
        .clkb(aclk), .enb(1'b1), .web(1'b0),
        .addrb(in_ram_addr_b), .dinb({IN_W{1'b0}}), .doutb(in_ram_dout_b)
    );

    // ===============================================================
    // 2. Address Gen
    // ===============================================================
    assign k_row_a = idx_k / 5;       assign k_col_a = idx_k % 5;
    assign k_row_b = (idx_k+1) / 5;   assign k_col_b = (idx_k+1) % 5;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            idx_ow<=0; idx_oh<=0; idx_round<=0; idx_k<=0; calc_done<=0;
        end else if (state == S_IDLE) begin
            idx_ow<=0; idx_oh<=0; idx_round<=0; idx_k<=0; calc_done<=0;
        end else if (state == S_CALC) begin
            if (idx_k < 24) idx_k <= idx_k + 2;
            else if (idx_k == 24) idx_k <= 25;
            else begin
                idx_k <= 0;
                if (idx_round < NUM_ROUNDS-1) idx_round <= idx_round + 1;
                else begin
                    idx_round <= 0;
                    if (idx_oh < OUTPUT_H-1) idx_oh <= idx_oh + 1;
                    else begin
                        idx_oh <= 0;
                        if (idx_ow < OUTPUT_W-1) idx_ow <= idx_ow + 1;
                        else calc_done <= 1;
                    end
                end
            end
        end else calc_done <= 0;
    end

    always @(*) begin
        virtual_row_a = $signed({8'd0, idx_oh, 1'b0}) + $signed({13'd0, k_row_a}) - $signed(PAD_H);
        virtual_col_a = $signed({9'd0, idx_ow})        + $signed({13'd0, k_col_a}) - $signed(PAD_W);
        virtual_row_b = $signed({8'd0, idx_oh, 1'b0}) + $signed({13'd0, k_row_b}) - $signed(PAD_H);
        virtual_col_b = $signed({9'd0, idx_ow})        + $signed({13'd0, k_col_b}) - $signed(PAD_W);
        rom_addr_a = idx_round * K_TOTAL + idx_k;
        rom_addr_b = (idx_k == 24) ? (idx_round * K_TOTAL + 8'd24) : (idx_round * K_TOTAL + idx_k + 1);
        is_pad_a = (idx_k >= 25) || (virtual_row_a < 0 || virtual_row_a >= INPUT_H || virtual_col_a < 0 || virtual_col_a >= INPUT_W);
        if (idx_k >= 24 || virtual_row_b < 0 || virtual_row_b >= INPUT_H || virtual_col_b < 0 || virtual_col_b >= INPUT_W)
            is_pad_b = 1;
        else is_pad_b = 0;
    end

    assign in_ram_addr_a = is_pad_a ? 12'd0 : (virtual_col_a * INPUT_H + virtual_row_a);
    assign in_ram_addr_b = is_pad_b ? 12'd0 : (virtual_col_b * INPUT_H + virtual_row_b);

    header_v2_wrom_a u_wrom_a (
        .clka(aclk), .ena(1'b1), .addra(rom_addr_a), .douta(w_rom_a_dout_a),
        .clkb(aclk), .enb(1'b1), .addrb(rom_addr_b), .doutb(w_rom_a_dout_b));
    header_v2_wrom_b u_wrom_b (
        .clka(aclk), .ena(1'b1), .addra(rom_addr_a), .douta(w_rom_b_dout_a),
        .clkb(aclk), .enb(1'b1), .addrb(rom_addr_b), .doutb(w_rom_b_dout_b));

    // ===============================================================
    // 3. Conv Pipeline (5 stages)
    // ===============================================================
    wire curr_valid  = (state == S_CALC);
    wire curr_last_k = (idx_k == 24);

    integer i;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            pipe_valid<=0; pipe_is_pad_a<=0; pipe_is_pad_b<=0;
            pipe_last_k<=0; pipe_last_round<=0; pipe_last_pixel<=0;
            for(i=0;i<5;i=i+1) pipe_round[i]<=0;
        end else begin
            pipe_valid    <= {pipe_valid[3:0],    curr_valid};
            pipe_is_pad_a <= {pipe_is_pad_a[3:0], is_pad_a};
            pipe_is_pad_b <= {pipe_is_pad_b[3:0], is_pad_b};
            pipe_last_k   <= {pipe_last_k[3:0],   curr_last_k};
            pipe_last_round<= {pipe_last_round[3:0], curr_valid && curr_last_k && (idx_round==NUM_ROUNDS-1)};
            pipe_last_pixel<= {pipe_last_pixel[3:0], curr_valid && curr_last_k && (idx_round==NUM_ROUNDS-1) && (idx_oh==OUTPUT_H-1) && (idx_ow==OUTPUT_W-1)};
            pipe_round[0] <= idx_round;
            for(i=1;i<5;i=i+1) pipe_round[i] <= pipe_round[i-1];
        end
    end

    always @(*) begin
        mult_in_data_a = pipe_is_pad_a[1] ? {IN_W{1'b0}} : in_ram_dout_a;
        mult_in_data_b = pipe_is_pad_b[1] ? {IN_W{1'b0}} : in_ram_dout_b;
    end

    // Conv multipliers (21x8 signed, PipeStages=2)
    header_v2_mult u_ma0 (.CLK(aclk), .A(mult_in_data_a), .B(w_rom_a_dout_a), .P(mp_a0));
    header_v2_mult u_ma1 (.CLK(aclk), .A(mult_in_data_b), .B(w_rom_a_dout_b), .P(mp_a1));
    header_v2_mult u_mb0 (.CLK(aclk), .A(mult_in_data_a), .B(w_rom_b_dout_a), .P(mp_b0));
    header_v2_mult u_mb1 (.CLK(aclk), .A(mult_in_data_b), .B(w_rom_b_dout_b), .P(mp_b1));

    assign signed_a0 = $signed(mp_a0);
    assign signed_a1 = $signed(mp_a1);
    assign signed_b0 = $signed(mp_b0);
    assign signed_b1 = $signed(mp_b1);

    // ===============================================================
    // 4. Accumulator at pipe[4]
    // ===============================================================
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            acc_e <= 0; acc_o <= 0;
        end else if (pipe_valid[4]) begin
            if (pipe_last_k[4]) begin
                acc_e <= 0;
                acc_o <= 0;
            end else begin
                acc_e <= acc_e + signed_a0 + signed_a1;
                acc_o <= acc_o + signed_b0 + signed_b1;
            end
        end
    end

    // ===============================================================
    // 5. BN Input Capture (register acc + scale addr when pipe_last_k[4])
    //    acc_e at this moment holds the complete convolution sum.
    //    BN ROM addr derived from pipe_round[4] (combinational).
    // ===============================================================
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            bn_in_acc_e <= 0; bn_in_acc_o <= 0;
            bn_in_addr_e <= 0; bn_in_addr_o <= 0;
            bn_in_valid <= 0;
            bn_in_last_round <= 0; bn_in_last_pixel <= 0;
        end else begin
            bn_in_valid <= 0;
            if (pipe_valid[4] && pipe_last_k[4]) begin
                bn_in_acc_e     <= acc_e;
                bn_in_acc_o     <= acc_o;
                bn_in_addr_e    <= {pipe_round[4], 1'b0};
                bn_in_addr_o    <= {pipe_round[4], 1'b0} + 4'd1;
                bn_in_valid     <= 1;
                bn_in_last_round <= pipe_last_round[4];
                bn_in_last_pixel <= pipe_last_pixel[4];
            end
        end
    end

    // ===============================================================
    // 6. BN Scale/Bias ROMs (async distributed ROM, latency=0)
    //    Address from bn_in_addr (registered), so ROM output is stable
    //    in the same cycle as bn_in_valid.
    // ===============================================================
    header_v2_bn_scale u_bns_e (.a(bn_in_addr_e), .spo(bn_sc_e_data));
    header_v2_bn_scale u_bns_o (.a(bn_in_addr_o), .spo(bn_sc_o_data));
    header_v2_bn_bias  u_bnb_e (.a(bn_in_addr_e), .spo(bn_bi_e_data));
    header_v2_bn_bias  u_bnb_o (.a(bn_in_addr_o), .spo(bn_bi_o_data));

    // ===============================================================
    // 7. BN Multiplier IP (34x16 signed, 4-stage LUT pipeline, no CE)
    //    Input: bn_in_acc_e/o (registered) and bn_sc_e/o_data (async ROM)
    //    Output: bn_mult_p_e/o after 4 clock cycles
    // ===============================================================
    bn_mult u_bn_mult_e (
        .CLK (aclk),
        .A   (bn_in_acc_e),
        .B   (bn_sc_e_data),
        .P   (bn_mult_p_e)
    );

    bn_mult u_bn_mult_o (
        .CLK (aclk),
        .A   (bn_in_acc_o),
        .B   (bn_sc_o_data),
        .P   (bn_mult_p_o)
    );

    // BN valid pipeline: track when mult output is ready (4cc latency)
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            bn_pipe_valid      <= 0;
            bn_pipe_last_round <= 0;
            bn_pipe_last_pixel <= 0;
            bn_pipe_addr_e     <= 0;
            bn_pipe_addr_o     <= 0;
        end else begin
            bn_pipe_valid      <= {bn_pipe_valid[2:0],      bn_in_valid};
            bn_pipe_last_round <= {bn_pipe_last_round[2:0], bn_in_last_round};
            bn_pipe_last_pixel <= {bn_pipe_last_pixel[2:0], bn_in_last_pixel};
            bn_pipe_addr_e     <= bn_in_addr_e;
            bn_pipe_addr_o     <= bn_in_addr_o;
        end
    end

    // ===============================================================
    // 8. BN Post-Mult: shift + bias + ReLU + clamp (combo + 1cc reg)
    //    Pattern from BatchNorm_Relu_fused.v: mult_P -> +bias -> >>>8 -> ReLU reg
    //    Bias ROM addressed by bn_pipe_addr (stable throughout pipeline)
    // ===============================================================
    // Order must match Python reference: (acc * scale) >>> 8 + bias
    assign bn_scaled_e = $signed(bn_mult_p_e) >>> BN_FR;
    assign bn_scaled_o = $signed(bn_mult_p_o) >>> BN_FR;
    assign bn_sum_e    = bn_scaled_e + {{(BP_W-BN_W){bn_bi_e_data[BN_W-1]}}, $signed(bn_bi_e_data)};
    assign bn_sum_o    = bn_scaled_o + {{(BP_W-BN_W){bn_bi_o_data[BN_W-1]}}, $signed(bn_bi_o_data)};

    localparam signed [BP_W-1:0] SAT_MAX = (1 << (OUT_W - 1)) - 1;

    // ReLU + clamp + capture (registered, 1cc)
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            bn_buf_e <= 0; bn_buf_o <= 0; bn_buf_valid <= 0;
            bn_buf_last_round <= 0; bn_buf_last_pixel <= 0;
        end else begin
            bn_buf_valid <= 0;
            if (bn_pipe_valid[3]) begin
                // Even channel ReLU + clamp
                if (bn_sum_e > SAT_MAX)
                    bn_buf_e <= SAT_MAX[OUT_W-1:0];
                else if (bn_sum_e[BP_W-1])
                    bn_buf_e <= {OUT_W{1'b0}};
                else if (bn_sum_e[OUT_W-1])
                    bn_buf_e <= {OUT_W{1'b0}};
                else
                    bn_buf_e <= bn_sum_e[OUT_W-1:0];

                // Odd channel ReLU + clamp
                if (bn_sum_o > SAT_MAX)
                    bn_buf_o <= SAT_MAX[OUT_W-1:0];
                else if (bn_sum_o[BP_W-1])
                    bn_buf_o <= {OUT_W{1'b0}};
                else if (bn_sum_o[OUT_W-1])
                    bn_buf_o <= {OUT_W{1'b0}};
                else
                    bn_buf_o <= bn_sum_o[OUT_W-1:0];

                bn_buf_valid      <= 1;
                bn_buf_last_round <= bn_pipe_last_round[3];
                bn_buf_last_pixel <= bn_pipe_last_pixel[3];
            end
        end
    end

    // ===============================================================
    // 9. Output Serialization (2 beats: even ch then odd ch)
    // ===============================================================
    wire pipe_free = !m_axis_tvalid || m_axis_tready;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            obuf_e<=0; obuf_o<=0; out_valid<=0; out_phase<=0;
            out_last_round<=0; out_last_pixel<=0;
            m_axis_tdata<=0; m_axis_tvalid<=0; m_axis_tlast<=0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end
            if (bn_buf_valid && !out_valid) begin
                obuf_e<=bn_buf_e; obuf_o<=bn_buf_o; out_valid<=1; out_phase<=0;
                out_last_round<=bn_buf_last_round; out_last_pixel<=bn_buf_last_pixel;
            end
            if (out_valid && pipe_free) begin
                if (!out_phase) begin
                    m_axis_tdata<=obuf_e; m_axis_tvalid<=1; m_axis_tlast<=0; out_phase<=1;
                end else begin
                    m_axis_tdata<=obuf_o; m_axis_tvalid<=1;
                    m_axis_tlast<=out_last_round && out_last_pixel;
                    out_valid<=0; out_phase<=0;
                end
            end
        end
    end

endmodule
