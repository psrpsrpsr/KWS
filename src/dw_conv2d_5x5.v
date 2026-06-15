`timescale 1ns / 1ps
// ============================================================================
// dw_conv2d_5x5.v
// Depthwise Conv2d(5,5), groups=C, padding=(0,2). No BN, no activation.
// Input (C, 5, W), output (C, 1, W). Signed 24-bit AXI-Stream.
//
// H_IN=5, kernel=5x5, no H padding -> H collapses to 1.
// W direction: pad_w=2, sliding window of 5 columns.
// Sequential 25-tap MAC per channel pair (2 ROM instances, 25 cycles per pair).
//
// IP: cls_dw5x5_weight_rom - Distributed ROM, 512x8, async (x2)
// ============================================================================

module dw_conv2d_5x5 #(
    parameter C            = 20,
    parameter H_IN         = 5,
    parameter W            = 101,
    parameter KH           = 5,
    parameter KW           = 5,
    parameter PAD_W        = 2,
    parameter OUTPUT_SHIFT = 9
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
    localparam NUM_ROUNDS = C / 2;
    localparam BUF_COLS   = KW;
    localparam KTOTAL     = KH * KW;  // 25

    localparam S_RECV    = 4'd0;
    localparam S_SHIFT   = 4'd1;
    localparam S_ADDR    = 4'd2;   // ROM address setup + latch output
    localparam S_MAC     = 4'd3;   // sequential 25-tap MAC
    localparam S_SAT     = 4'd4;   // saturate result
    localparam S_OUT_E   = 4'd5;
    localparam S_OUT_O   = 4'd6;
    localparam S_NEXT    = 4'd7;
    localparam S_DONE    = 4'd8;

    reg [3:0] state;

    // Column window: 5 cols x 5 rows x C channels (flat: col*5*32 + row*32 + ch)
    reg signed [DATA_W-1:0] col_buf [0:BUF_COLS*H_IN*32-1];
    reg signed [DATA_W-1:0] in_buf  [0:H_IN*32-1];
    reg [$clog2(H_IN)-1:0]  row_cnt;
    reg [$clog2(C)-1:0]     ch_cnt;

    reg [$clog2(W+BUF_COLS)-1:0] total_in;
    reg [$clog2(W)-1:0]          out_col;
    reg [$clog2(NUM_ROUNDS)-1:0] idx_round;
    reg in_last_frame, input_done;
    reg [9:0] w_addr_base_e, w_addr_base_o;  // registered ROM base (eliminates ×25 multiply)

    // MAC state
    reg [4:0] mac_tap;  // 0..24
    reg signed [ACC_W-1:0] acc_e, acc_o;
    reg signed [DATA_W-1:0] result_e, result_o;

    localparam signed [ACC_W-1:0] SAT_POS_W = (1 << (DATA_W - 1)) - 1;
    localparam signed [ACC_W-1:0] SAT_NEG_W = -(1 << (DATA_W - 1));

    wire [$clog2(C)-1:0] ch_e, ch_o;
    assign ch_e = {idx_round, 1'b0};
    assign ch_o = {idx_round, 1'b0} + 1;

    // Weight ROM address: ch * 25 + mac_tap
    reg [9:0] w_addr_e, w_addr_o;
    wire [W_W-1:0] w_data_e, w_data_o;
    reg signed [W_W-1:0] w_data_e_r, w_data_o_r;  // registered ROM output

    // Current tap -> (kw_idx, kh_idx) decomposition
    wire [2:0] tap_kw = mac_tap % KW;
    wire [2:0] tap_kh = mac_tap / KW;

    // Pixel from col_buf for current tap
    wire signed [DATA_W-1:0] pix_e, pix_o;
    reg  signed [DATA_W-1:0] pix_e_r, pix_o_r;  // registered pixel (break MUX→DSP chain)
    assign pix_e = col_buf[tap_kw * H_IN * 32 + tap_kh * 32 + ch_e];
    assign pix_o = col_buf[tap_kw * H_IN * 32 + tap_kh * 32 + ch_o];

    assign s_axis_tready = (state == S_RECV) && !input_done;

    integer i, j, r;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV;
            row_cnt <= 0; ch_cnt <= 0; total_in <= 0; out_col <= 0;
            idx_round <= 0; mac_tap <= 0;
            in_last_frame <= 0; input_done <= 0;
            w_addr_base_e <= 0; w_addr_base_o <= 0;
            acc_e <= 0; acc_o <= 0;
            result_e <= 0; result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (i = 0; i < BUF_COLS*H_IN*32; i = i + 1) col_buf[i] <= 0;
            for (i = 0; i < H_IN*32; i = i + 1) in_buf[i] <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end

            case (state)
                S_RECV: begin
                    if (!input_done && s_axis_tvalid && s_axis_tready) begin
                        in_buf[row_cnt * 32 + ch_cnt] <= $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;

                        if (ch_cnt == C - 1) begin
                            ch_cnt <= 0;
                            if (row_cnt == H_IN - 1) begin
                                row_cnt <= 0;
                                state <= S_SHIFT;
                            end else begin
                                row_cnt <= row_cnt + 1;
                            end
                        end else begin
                            ch_cnt <= ch_cnt + 1;
                        end
                    end else if (input_done && out_col < W) begin
                        for (r = 0; r < H_IN; r = r + 1)
                            for (j = 0; j < C; j = j + 1)
                                in_buf[r*32+j] <= 0;
                        state <= S_SHIFT;
                    end
                end

                S_SHIFT: begin
                    for (i = 0; i < (BUF_COLS-1); i = i + 1)
                        for (r = 0; r < H_IN; r = r + 1)
                            for (j = 0; j < C; j = j + 1)
                                col_buf[i*H_IN*32+r*32+j] <= col_buf[(i+1)*H_IN*32+r*32+j];
                    for (r = 0; r < H_IN; r = r + 1)
                        for (j = 0; j < C; j = j + 1)
                            col_buf[(BUF_COLS-1)*H_IN*32+r*32+j] <= in_buf[r*32+j];

                    total_in <= total_in + 1;
                    if (!input_done && total_in + 1 == W)
                        input_done <= 1;

                    if (total_in >= PAD_W) begin
                        idx_round <= 0;
                        mac_tap   <= 0;
                        acc_e     <= 0;
                        acc_o     <= 0;
                        w_addr_base_e <= 0;
                        w_addr_base_o <= 10'd25;
                        state <= S_ADDR;
                    end else begin
                        state <= S_RECV;
                    end
                end

                S_ADDR: begin
                    // Latch ROM output and pixel readout (break MUX/ROM→DSP chain)
                    w_data_e_r <= $signed(w_data_e);
                    w_data_o_r <= $signed(w_data_o);
                    pix_e_r <= pix_e;
                    pix_o_r <= pix_o;
                    state <= S_MAC;
                end

                S_MAC: begin
                    acc_e <= acc_e + pix_e_r * w_data_e_r;
                    acc_o <= acc_o + pix_o_r * w_data_o_r;

                    if (mac_tap == KTOTAL - 1) begin
                        state <= S_SAT;
                    end else begin
                        mac_tap <= mac_tap + 1;
                        state <= S_ADDR;  // back to ADDR for next tap
                    end
                end

                S_SAT: begin
                    // Right-shift then saturate (for full quantization scale-down)
                    if ((acc_e >>> OUTPUT_SHIFT) > SAT_POS_W)      result_e <= SAT_POS_W[DATA_W-1:0];
                    else if ((acc_e >>> OUTPUT_SHIFT) < SAT_NEG_W) result_e <= SAT_NEG_W[DATA_W-1:0];
                    else                                            result_e <= (acc_e >>> OUTPUT_SHIFT);
                    if ((acc_o >>> OUTPUT_SHIFT) > SAT_POS_W)      result_o <= SAT_POS_W[DATA_W-1:0];
                    else if ((acc_o >>> OUTPUT_SHIFT) < SAT_NEG_W) result_o <= SAT_NEG_W[DATA_W-1:0];
                    else                                            result_o <= (acc_o >>> OUTPUT_SHIFT);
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
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) &&
                                         (out_col == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round <= idx_round + 1;
                        mac_tap   <= 0;
                        acc_e     <= 0;
                        acc_o     <= 0;
                        w_addr_base_e <= w_addr_base_e + 10'd50;
                        w_addr_base_o <= w_addr_base_o + 10'd50;
                        state <= S_ADDR;
                    end else begin
                        out_col <= out_col + 1;
                        if (out_col == W - 1) begin
                            out_col <= 0; total_in <= 0; input_done <= 0;
                            if (in_last_frame) in_last_frame <= 0;
                            for (i = 0; i < BUF_COLS*H_IN*32; i = i + 1)
                                col_buf[i] <= 0;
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

    // Weight ROM: base + mac_tap (base pre-computed as registered counter)
    always @(*) begin
        w_addr_e = w_addr_base_e + {5'b0, mac_tap};
        w_addr_o = w_addr_base_o + {5'b0, mac_tap};
    end

    cls_dw5x5_weight_rom u_wrom_e (.a(w_addr_e), .spo(w_data_e));
    cls_dw5x5_weight_rom u_wrom_o (.a(w_addr_o), .spo(w_data_o));

endmodule
