`timescale 1ns / 1ps
// ============================================================================
// residual_add_relu_rt.v
// Runtime-configurable residual add + optional shortcut + ReLU.
// Uses a single 16384x24 BRAM; runtime active sizes must satisfy
// active_c * active_h * W <= 16384.
// ============================================================================

module residual_add_relu_rt #(
    parameter MAX_C        = 20,
    parameter W            = 101,
    parameter HAS_SHORTCUT = 0
)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [5:0]  active_c,
    input  wire [5:0]  active_h,

    input  wire [23:0] aux_tdata,
    input  wire        aux_tvalid,
    input  wire        aux_tlast,
    output wire        aux_tready,

    input  wire [23:0] f1_tdata,
    input  wire        f1_tvalid,
    input  wire        f1_tlast,
    output wire        f1_tready,

    input  wire [23:0] sc_tdata,
    input  wire        sc_tvalid,
    output wire        sc_tready,

    output reg  [23:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready
);

    localparam DATA_W = 24;
    localparam ADDR_W = 14;

    localparam S_STORE_AUX = 4'd0;
    localparam S_RECV_F1   = 4'd1;
    localparam S_WAIT_E    = 4'd2;
    localparam S_CALC_E    = 4'd3;
    localparam S_OUT_E     = 4'd4;
    localparam S_CALC_O    = 4'd5;
    localparam S_OUT_O     = 4'd6;
    localparam S_NEXT      = 4'd7;
    localparam S_DONE      = 4'd8;

    reg [3:0] state;

    reg              bram_wea;
    reg [ADDR_W-1:0] bram_wr_addr;
    reg [DATA_W-1:0] bram_wr_data;
    reg [ADDR_W-1:0] bram_rd_addr;
    wire [DATA_W-1:0] bram_rd_data;

    reg [ADDR_W-1:0] aux_cnt;
    reg [5:0] f1_ch_cnt;
    reg [6:0] col_cnt;
    reg [5:0] row_cnt;
    reg [4:0] idx_round;

    reg signed [DATA_W-1:0] f1_buf [0:31];
    reg f1_last_seen;

    wire [5:0] active_rounds = {1'b0, active_c[5:1]};
    wire [5:0] ch_e = {idx_round, 1'b0};
    wire [5:0] ch_o = {idx_round, 1'b0} + 1;

    // Registered configuration products (break combinational multiply chain)
    reg [15:0] plane_stride;
    reg [15:0] row_stride;
    reg [ADDR_W-1:0] total_aux;
    always @(posedge aclk) begin
        plane_stride <= active_h * active_c;
        row_stride   <= active_c;
        total_aux    <= active_h * active_c * W;
    end
    wire [ADDR_W-1:0] rd_base = col_cnt * plane_stride + row_cnt * row_stride;

    reg [DATA_W-1:0] result_e, result_o;

    localparam [DATA_W-1:0] SAT_POS_24 = {1'b0, {(DATA_W-1){1'b1}}};

    function [DATA_W-1:0] add_relu;
        input signed [DATA_W-1:0] a;
        input signed [DATA_W-1:0] b;
        input signed [DATA_W-1:0] c;
        reg signed [DATA_W+1:0] s;
        begin
            s = {{2{a[DATA_W-1]}}, a} + {{2{b[DATA_W-1]}}, b} + {{2{c[DATA_W-1]}}, c};
            if (s[DATA_W+1])
                add_relu = {DATA_W{1'b0}};
            else if (s[DATA_W:0] > {1'b0, SAT_POS_24})
                add_relu = SAT_POS_24;
            else
                add_relu = s[DATA_W-1:0];
        end
    endfunction

    assign aux_tready = (state == S_STORE_AUX);
    assign f1_tready  = (state == S_RECV_F1);
    generate
        if (HAS_SHORTCUT) begin : gen_sc_yes
            assign sc_tready = (state == S_CALC_E) || (state == S_CALC_O);
        end else begin : gen_sc_no
            assign sc_tready = 1'b0;
        end
    endgenerate

    integer k;
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_STORE_AUX;
            aux_cnt <= 0; f1_ch_cnt <= 0; col_cnt <= 0; row_cnt <= 0; idx_round <= 0;
            f1_last_seen <= 0;
            bram_wea <= 0; bram_wr_addr <= 0; bram_wr_data <= 0; bram_rd_addr <= 0;
            result_e <= 0; result_o <= 0;
            m_axis_tdata <= 0; m_axis_tvalid <= 0; m_axis_tlast <= 0;
            for (k = 0; k < 32; k = k + 1) f1_buf[k] <= 0;
        end else begin
            bram_wea <= 0;
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 0;
                m_axis_tlast  <= 0;
            end

            case (state)
                S_STORE_AUX: begin
                    if (aux_tvalid && aux_tready) begin
                        bram_wea <= 1;
                        bram_wr_addr <= aux_cnt;
                        bram_wr_data <= aux_tdata;
                        if (aux_cnt == total_aux - 1) begin
                            aux_cnt <= 0;
                            col_cnt <= 0;
                            f1_ch_cnt <= 0;
                            state <= S_RECV_F1;
                        end else begin
                            aux_cnt <= aux_cnt + 1;
                        end
                    end
                end

                S_RECV_F1: begin
                    if (f1_tvalid && f1_tready) begin
                        f1_buf[f1_ch_cnt] <= $signed(f1_tdata);
                        if (f1_tlast) f1_last_seen <= 1;
                        if (f1_ch_cnt == active_c - 1) begin
                            f1_ch_cnt <= 0;
                            row_cnt   <= 0;
                            idx_round <= 0;
                            bram_rd_addr <= col_cnt * plane_stride;
                            state <= S_WAIT_E;
                        end else begin
                            f1_ch_cnt <= f1_ch_cnt + 1;
                        end
                    end
                end

                S_WAIT_E: begin
                    state <= S_CALC_E;
                end

                S_CALC_E: begin
                    result_e <= add_relu(
                        $signed(bram_rd_data),
                        f1_buf[ch_e],
                        (HAS_SHORTCUT && sc_tvalid) ? $signed(sc_tdata) : {DATA_W{1'b0}}
                    );
                    bram_rd_addr <= rd_base + ch_o;
                    state <= S_OUT_E;
                end

                S_OUT_E: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= result_e;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= 0;
                        state <= S_CALC_O;
                    end
                end

                S_CALC_O: begin
                    result_o <= add_relu(
                        $signed(bram_rd_data),
                        f1_buf[ch_o],
                        (HAS_SHORTCUT && sc_tvalid) ? $signed(sc_tdata) : {DATA_W{1'b0}}
                    );
                    state <= S_OUT_O;
                end

                S_OUT_O: begin
                    if (!m_axis_tvalid || m_axis_tready) begin
                        m_axis_tdata <= result_o;
                        m_axis_tvalid <= 1;
                        m_axis_tlast <= (idx_round == active_rounds - 1) &&
                                        (row_cnt == active_h - 1) &&
                                        (col_cnt == W - 1) && f1_last_seen;
                        state <= S_NEXT;
                    end
                end

                S_NEXT: begin
                    if (idx_round < active_rounds - 1) begin
                        idx_round <= idx_round + 1;
                        bram_rd_addr <= rd_base + ((idx_round + 1) << 1);
                        state <= S_WAIT_E;
                    end else if (row_cnt < active_h - 1) begin
                        row_cnt <= row_cnt + 1;
                        idx_round <= 0;
                        bram_rd_addr <= col_cnt * plane_stride + (row_cnt + 1) * row_stride;
                        state <= S_WAIT_E;
                    end else begin
                        if (col_cnt == W - 1) begin
                            col_cnt <= 0;
                            row_cnt <= 0;
                            idx_round <= 0;
                            f1_last_seen <= 0;
                            state <= S_DONE;
                        end else begin
                            col_cnt <= col_cnt + 1;
                            row_cnt <= 0;
                            idx_round <= 0;
                            f1_ch_cnt <= 0;
                            state <= S_RECV_F1;
                        end
                    end
                end

                S_DONE: begin
                    state <= S_STORE_AUX;
                end
            endcase
        end
    end

    res_aux_bram u_aux_bram (
        .clka  (aclk),
        .ena   (1'b1),
        .wea   ({1{bram_wea}}),
        .addra (bram_wr_addr),
        .dina  (bram_wr_data),
        .clkb  (aclk),
        .enb   (state != S_STORE_AUX),
        .addrb (bram_rd_addr),
        .doutb (bram_rd_data)
    );

endmodule
