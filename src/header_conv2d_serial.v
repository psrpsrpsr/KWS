`timescale 1ns / 1ps
// ============================================================================
// header_conv2d_serial.v
// Header: Conv2d(1, 16, 5x5, stride=(2,1), pad=2) + fused BN + ReLU
// Channel-serial output: 24-bit, one channel per clock
//
// Resources: ~4 DSP, ~4000 LUT (verified)
// Throughput: 32320 outputs * 26 cycles/output ~ 840K cycles ~ 8.4ms @100MHz
// ============================================================================

module header_conv2d_serial #(
    parameter INPUT_H      = 40,
    parameter INPUT_W      = 101,
    parameter OUTPUT_H     = 20,
    parameter OUTPUT_W     = 101,
    parameter OUT_CH       = 16,
    parameter K_SIZE       = 5,
    parameter STRIDE_H     = 2,
    parameter STRIDE_W     = 1,
    parameter PAD_H        = 2,
    parameter PAD_W        = 2,
    parameter IN_WIDTH     = 21,
    parameter OUT_WIDTH    = 24,
    parameter WEIGHT_WIDTH = 8,
    parameter BN_WIDTH     = 16,
    parameter ACC_WIDTH    = 40,
    parameter MULT_WIDTH   = 56,
    parameter BN_FRAC_BITS = 8
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,
    output reg  [OUT_WIDTH-1:0] m_axis_tdata,
    output reg                  m_axis_tvalid,
    output reg                  m_axis_tlast,
    input  wire                 m_axis_tready,
    output reg  [8:0]              weight_rom_addr,
    input  wire [WEIGHT_WIDTH-1:0] weight_rom_data,
    input  wire [OUT_CH*BN_WIDTH-1:0] bn_scale_in,
    input  wire [OUT_CH*BN_WIDTH-1:0] bn_bias_in
);
    localparam TOTAL_INPUT   = INPUT_H * INPUT_W;
    localparam K_TOTAL       = K_SIZE * K_SIZE;
    localparam TOTAL_WEIGHTS = OUT_CH * K_TOTAL;

    // Unpack BN
    wire signed [BN_WIDTH-1:0] bn_scale [0:OUT_CH-1];
    wire signed [BN_WIDTH-1:0] bn_bias  [0:OUT_CH-1];
    genvar gi;
    generate
        for (gi = 0; gi < OUT_CH; gi = gi + 1) begin : UBN
            assign bn_scale[gi] = $signed(bn_scale_in[gi*BN_WIDTH +: BN_WIDTH]);
            assign bn_bias[gi]  = $signed(bn_bias_in [gi*BN_WIDTH +: BN_WIDTH]);
        end
    endgenerate

    // Input RAM
    reg signed [IN_WIDTH-1:0] input_ram [0:TOTAL_INPUT-1];
    reg [11:0] in_wr_addr;
    wire       in_ram_we;
    always @(posedge clk) begin
        if (in_ram_we)
            input_ram[in_wr_addr] <= $signed(s_axis_tdata[IN_WIDTH-1:0]);
    end

    // Weights
    reg signed [WEIGHT_WIDTH-1:0] w_mem [0:TOTAL_WEIGHTS-1];
    reg [9:0]  wload_cnt;
    reg        weights_loaded, w_loading;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wload_cnt <= 0; weights_loaded <= 0; w_loading <= 1; weight_rom_addr <= 0;
        end else if (w_loading) begin
            if (wload_cnt > 0)
                w_mem[wload_cnt - 1] <= $signed(weight_rom_data);
            if (wload_cnt == TOTAL_WEIGHTS) begin
                w_loading <= 0; weights_loaded <= 1;
            end else begin
                weight_rom_addr <= wload_cnt[8:0];
                wload_cnt <= wload_cnt + 1;
            end
        end
    end

    // FSM
    localparam S_INPUT  = 2'd0,
               S_CALC   = 2'd1,
               S_BN_OUT = 2'd2,
               S_DONE   = 2'd3;
    reg [1:0] state;
    reg [6:0] idx_ow;
    reg [4:0] idx_oh;
    reg [3:0] idx_co;
    reg [4:0] idx_k;
    reg signed [ACC_WIDTH-1:0] acc;

    wire pipe_free = !m_axis_tvalid || m_axis_tready;
    assign s_axis_tready = weights_loaded && (state == S_INPUT);
    assign in_ram_we = s_axis_tvalid && s_axis_tready;

    // Address computation
    wire [2:0] k_row = idx_k / K_SIZE;
    wire [2:0] k_col = idx_k % K_SIZE;
    wire signed [7:0] virt_row = $signed({3'd0, idx_oh}) * STRIDE_H
                                + $signed({5'd0, k_row}) - $signed(PAD_H);
    wire signed [8:0] virt_col = $signed({2'd0, idx_ow})
                                + $signed({6'd0, k_col}) - $signed(PAD_W);
    wire is_pad = (virt_row < 0) || (virt_row >= INPUT_H) ||
                  (virt_col < 0) || (virt_col >= INPUT_W);
    wire [11:0] ram_rd_addr = is_pad ? 12'd0 : (virt_col * INPUT_H + virt_row);
    wire signed [IN_WIDTH-1:0] pixel_data = is_pad ? {IN_WIDTH{1'b0}} : input_ram[ram_rd_addr];
    wire signed [WEIGHT_WIDTH-1:0] cur_weight = w_mem[idx_co * K_TOTAL + idx_k];

    // BN (combinational)
    wire signed [MULT_WIDTH-1:0] bn_product = acc * bn_scale[idx_co];
    wire signed [MULT_WIDTH-1:0] bn_shifted = bn_product >>> BN_FRAC_BITS;
    wire signed [MULT_WIDTH-1:0] bn_biased  = bn_shifted +
        {{(MULT_WIDTH-BN_WIDTH){bn_bias[idx_co][BN_WIDTH-1]}}, bn_bias[idx_co]};
    localparam signed [MULT_WIDTH-1:0] SAT_POS =
        {{(MULT_WIDTH-OUT_WIDTH+1){1'b0}}, {(OUT_WIDTH-1){1'b1}}};
    wire [OUT_WIDTH-1:0] bn_result =
        bn_biased[MULT_WIDTH-1] ? {OUT_WIDTH{1'b0}} :
        (bn_biased > SAT_POS)   ? {1'b0, {(OUT_WIDTH-1){1'b1}}} :
                                   bn_biased[OUT_WIDTH-1:0];

    // Main FSM
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_INPUT;
            in_wr_addr <= 0;
            idx_ow <= 0; idx_oh <= 0; idx_co <= 0; idx_k <= 0;
            acc <= 0;
            m_axis_tvalid <= 0; m_axis_tlast <= 0; m_axis_tdata <= 0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 1'b0;
                m_axis_tlast  <= 1'b0;
            end

            case (state)
                S_INPUT: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        if (in_wr_addr == TOTAL_INPUT - 1) begin
                            state <= S_CALC;
                            idx_ow <= 0; idx_oh <= 0; idx_co <= 0; idx_k <= 0;
                            acc <= 0;
                        end else
                            in_wr_addr <= in_wr_addr + 1;
                    end
                end

                S_CALC: begin
                    if (idx_k == 0)
                        acc <= pixel_data * cur_weight;
                    else
                        acc <= acc + pixel_data * cur_weight;
                    if (idx_k == K_TOTAL - 1)
                        state <= S_BN_OUT;
                    else
                        idx_k <= idx_k + 1;
                end

                S_BN_OUT: begin
                    if (pipe_free) begin
                        m_axis_tdata  <= bn_result;
                        m_axis_tvalid <= 1'b1;
                        m_axis_tlast  <= (idx_ow == OUTPUT_W-1) &&
                                         (idx_oh == OUTPUT_H-1) &&
                                         (idx_co == OUT_CH-1);
                        idx_k <= 0;
                        if (idx_co == OUT_CH - 1) begin
                            idx_co <= 0;
                            if (idx_oh == OUTPUT_H - 1) begin
                                idx_oh <= 0;
                                if (idx_ow == OUTPUT_W - 1)
                                    state <= S_DONE;
                                else begin
                                    idx_ow <= idx_ow + 1;
                                    state  <= S_CALC;
                                end
                            end else begin
                                idx_oh <= idx_oh + 1;
                                state  <= S_CALC;
                            end
                        end else begin
                            idx_co <= idx_co + 1;
                            state  <= S_CALC;
                        end
                    end
                end

                S_DONE: begin
                    if (m_axis_tvalid && m_axis_tready) begin
                        m_axis_tvalid <= 1'b0;
                        m_axis_tlast  <= 1'b0;
                    end
                end
            endcase
        end
    end
endmodule
