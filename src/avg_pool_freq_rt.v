`timescale 1ns / 1ps
// ============================================================================
// avg_pool_freq_rt.v
// Runtime-configurable frequency average pooling.
// W is fixed for the KWS body (101); C/H and DIV_M vary by block.
// ============================================================================

module avg_pool_freq_rt #(
    parameter MAX_C = 20,
    parameter W     = 101,
    parameter DIV_N = 16
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c,
    input  wire [5:0]  active_h,
    input  wire [15:0] div_m,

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
    localparam ACC_W  = 32;

    localparam S_RECV     = 3'd0;
    localparam S_DIV_PREP = 3'd1;  // register acc[ch] (break MUX→DSP chain)
    localparam S_DIV      = 3'd2;
    localparam S_OUT_E    = 3'd3;
    localparam S_OUT_O    = 3'd4;
    localparam S_NEXT     = 3'd5;
    localparam S_DONE     = 3'd6;

    reg [2:0] state;

    reg signed [ACC_W-1:0] acc [0:31];
    reg [5:0] ch_cnt, row_cnt;
    reg [6:0] col_cnt;
    reg [4:0] idx_round;
    reg in_last_frame;

    reg signed [ACC_W-1:0] div_acc_e, div_acc_o;  // registered acc readout
    reg signed [DATA_W-1:0] div_result_e, div_result_o;
    reg signed [ACC_W+DIV_N-1:0] div_prod_e, div_prod_o;
    reg signed [ACC_W-1:0] div_shifted_e, div_shifted_o;

    wire [5:0] active_rounds = {1'b0, active_c[5:1]};

    localparam signed [ACC_W-1:0] SAT_POS = (1 << (DATA_W - 1)) - 1;
    localparam signed [ACC_W-1:0] SAT_NEG = -(1 << (DATA_W - 1));

    reg [5:0] ch_e, ch_o;
    integer k;

    assign s_axis_tready = (state == S_RECV);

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
                m_axis_tvalid <= 0;
                m_axis_tlast  <= 0;
            end

            case (state)
                S_RECV: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        acc[ch_cnt] <= acc[ch_cnt] + $signed(s_axis_tdata);
                        if (s_axis_tlast) in_last_frame <= 1;

                        if (ch_cnt == active_c - 1) begin
                            ch_cnt <= 0;
                            if (row_cnt == active_h - 1) begin
                                row_cnt <= 0;
                                idx_round <= 0;
                                state <= S_DIV_PREP;
                            end else begin
                                row_cnt <= row_cnt + 1;
                            end
                        end else begin
                            ch_cnt <= ch_cnt + 1;
                        end
                    end
                end

                S_DIV_PREP: begin
                    ch_e = {idx_round, 1'b0};
                    ch_o = {idx_round, 1'b0} + 1;
                    div_acc_e <= acc[ch_e];
                    div_acc_o <= acc[ch_o];
                    state <= S_DIV;
                end

                S_DIV: begin
                    div_prod_e = div_acc_e * $signed(div_m);
                    div_prod_o = div_acc_o * $signed(div_m);
                    div_shifted_e = div_prod_e >>> DIV_N;
                    div_shifted_o = div_prod_o >>> DIV_N;

                    if (div_shifted_e > SAT_POS)      div_result_e <= SAT_POS[DATA_W-1:0];
                    else if (div_shifted_e < SAT_NEG) div_result_e <= SAT_NEG[DATA_W-1:0];
                    else                              div_result_e <= div_shifted_e[DATA_W-1:0];

                    if (div_shifted_o > SAT_POS)      div_result_o <= SAT_POS[DATA_W-1:0];
                    else if (div_shifted_o < SAT_NEG) div_result_o <= SAT_NEG[DATA_W-1:0];
                    else                              div_result_o <= div_shifted_o[DATA_W-1:0];

                    state <= S_OUT_E;
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= div_result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= 0;
                        state <= S_OUT_O;
                    end
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata  <= div_result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast  <= (idx_round == active_rounds - 1) &&
                                         (col_cnt == W - 1) && in_last_frame;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < active_rounds - 1) begin
                        idx_round <= idx_round + 1;
                        state <= S_DIV_PREP;
                    end else begin
                        for (k = 0; k < 32; k = k + 1)
                            if (k < active_c) acc[k] <= 0;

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

                S_DONE: begin
                    state <= S_RECV;
                end
            endcase
        end
    end

endmodule
