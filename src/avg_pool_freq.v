`timescale 1ns / 1ps
// ============================================================================
// avg_pool_freq.v
// Frequency-dimension Global Average Pooling: (C, H, W) -> (C, 1, W)
// Channel-serial 24-bit AXI-Stream interface, parallelism=2 output channels
//
// For each column: accumulate H rows per channel, then divide by H.
// Division via integer approximation: (acc * DIV_M) >>> DIV_N
//
// No IP cores needed — pure registers + combinational logic.
// ============================================================================

module avg_pool_freq #(
    parameter C     = 8,
    parameter H     = 20,
    parameter W     = 101,
    parameter DIV_M = 3277,   // round(2^16 / H)
    parameter DIV_N = 16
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

    // ===============================================================
    // Parameters
    // ===============================================================
    localparam DATA_W    = 24;
    localparam ACC_W     = 32;
    localparam NUM_ROUNDS = C / 2;

    // FSM
    localparam S_RECV   = 3'd0;  // receive and accumulate
    localparam S_DIV    = 3'd1;  // compute division for current round
    localparam S_OUT_E  = 3'd2;  // output even channel
    localparam S_OUT_O  = 3'd3;  // output odd channel
    localparam S_NEXT   = 3'd4;  // next round or reset for next column
    localparam S_DONE   = 3'd5;

    reg [2:0] state;

    // ===============================================================
    // Signal Declarations
    // ===============================================================
    // Accumulators (C channels, 32-bit signed)
    reg signed [ACC_W-1:0] acc [0:31];

    // Counters
    reg [$clog2(C)-1:0]    ch_cnt;     // 0..C-1 within a row
    reg [$clog2(H+1)-1:0]  row_cnt;    // 0..H-1 rows received
    reg [$clog2(W+1)-1:0]  col_cnt;    // 0..W-1 columns
    reg [$clog2(NUM_ROUNDS)-1:0] idx_round;

    reg in_last_frame;

    // Division result registers
    reg signed [DATA_W-1:0] div_result_e, div_result_o;

    // Division intermediate (combinational)
    reg signed [ACC_W+DIV_N-1:0] div_prod_e, div_prod_o;
    reg signed [ACC_W-1:0]       div_shifted_e, div_shifted_o;

    // Saturation constants
    localparam signed [ACC_W-1:0] SAT_POS = (1 << (DATA_W - 1)) - 1;
    localparam signed [ACC_W-1:0] SAT_NEG = -(1 << (DATA_W - 1));

    // Channel indices for current round (combinational)
    reg [$clog2(C)-1:0] ch_e, ch_o;

    // ===============================================================
    // 1. FSM
    // ===============================================================
    assign s_axis_tready = (state == S_RECV);

    integer k;

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_RECV;
            ch_cnt <= 0; row_cnt <= 0; col_cnt <= 0; idx_round <= 0;
            in_last_frame <= 0;
            div_result_e <= 0; div_result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < 32; k = k + 1) acc[k] <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0; m_axis_tlast <= 0;
            end

            case (state)
                // -------------------------------------------------
                S_RECV: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        // Accumulate into channel's accumulator
                        acc[ch_cnt] <= acc[ch_cnt] + $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;

                        if (ch_cnt == C - 1) begin
                            ch_cnt <= 0;
                            if (row_cnt == H - 1) begin
                                // All H rows received for this column
                                row_cnt <= 0;
                                idx_round <= 0;
                                state <= S_DIV;
                            end else begin
                                row_cnt <= row_cnt + 1;
                            end
                        end else begin
                            ch_cnt <= ch_cnt + 1;
                        end
                    end
                end

                // -------------------------------------------------
                S_DIV: begin
                    // Compute division for even and odd channels of current round
                    ch_e = {idx_round, 1'b0};
                    ch_o = {idx_round, 1'b0} + 1;

                    // Division: (acc * DIV_M) >>> DIV_N
                    div_prod_e = acc[ch_e] * $signed(DIV_M);
                    div_prod_o = acc[ch_o] * $signed(DIV_M);
                    div_shifted_e = div_prod_e >>> DIV_N;
                    div_shifted_o = div_prod_o >>> DIV_N;

                    // Saturate to DATA_W signed
                    if (div_shifted_e > SAT_POS)      div_result_e <= SAT_POS[DATA_W-1:0];
                    else if (div_shifted_e < SAT_NEG)  div_result_e <= SAT_NEG[DATA_W-1:0];
                    else                                div_result_e <= div_shifted_e[DATA_W-1:0];

                    if (div_shifted_o > SAT_POS)      div_result_o <= SAT_POS[DATA_W-1:0];
                    else if (div_shifted_o < SAT_NEG)  div_result_o <= SAT_NEG[DATA_W-1:0];
                    else                                div_result_o <= div_shifted_o[DATA_W-1:0];

                    state <= S_OUT_E;
                end

                // -------------------------------------------------
                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= div_result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= 0;
                        state <= S_OUT_O;
                    end
                end

                // -------------------------------------------------
                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= div_result_o;
                        m_axis_tvalid <= 1;
                        // tlast on very last output
                        m_axis_tlast  <= (idx_round == NUM_ROUNDS - 1) &&
                                         (col_cnt == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                // -------------------------------------------------
                S_NEXT: begin
                    if (idx_round < NUM_ROUNDS - 1) begin
                        idx_round <= idx_round + 1;
                        state <= S_DIV;
                    end else begin
                        // Column done. Clear accumulators, advance column.
                        for (k = 0; k < C; k = k + 1)
                            acc[k] <= 0;

                        if (col_cnt == W - 1) begin
                            col_cnt <= 0;
                            if (in_last_frame) in_last_frame <= 0;
                            state <= S_DONE;
                        end else begin
                            col_cnt <= col_cnt + 1;
                            state <= S_RECV;
                        end
                    end
                end

                // -------------------------------------------------
                S_DONE: begin
                    state <= S_RECV;
                end
            endcase
        end
    end

endmodule
