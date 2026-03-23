`timescale 1ns / 1ps
// ============================================================================
// body_engine.v
// Time-multiplexed BCResBlock engine: Block 0 + Block 1 (Stage 0).
// Block 0: transition  (16,20,101) -> (8,20,101)
// Block 1: non-transition (8,20,101) -> (8,20,101), no shortcut for now
//
// Uses ping-pong BRAMs (A/B) and fmap_bram_reader/writer helpers.
// ============================================================================

module body_engine #(parameter W = 101)(
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [23:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready
);
    localparam FMAP0 = 16 * 20 * W;  // 32320
    localparam FMAP1 = 8 * 20 * W;   // 16160

    // ===============================================================
    // FSM
    // ===============================================================
    localparam ST_IDLE  = 4'd0, ST_LOAD = 4'd1;
    localparam ST_RD0   = 4'd2, ST_WAIT0 = 4'd3;
    localparam ST_RD1   = 4'd4, ST_WAIT1 = 4'd5;
    localparam ST_RDOUT = 4'd6, ST_DONE  = 4'd7;
    reg [3:0] state;

    // ===============================================================
    // BRAM ports (directly driven)
    // ===============================================================
    reg  [14:0] bram_a_waddr; reg bram_a_we; reg [23:0] bram_a_wdata;
    reg  [14:0] bram_a_raddr; reg bram_a_re; wire [23:0] bram_a_rdata;
    reg  [14:0] bram_b_waddr; reg bram_b_we; reg [23:0] bram_b_wdata;
    reg  [14:0] bram_b_raddr; reg bram_b_re; wire [23:0] bram_b_rdata;

    // ===============================================================
    // Load external input into BRAM_A
    // ===============================================================
    reg [15:0] ld_cnt;
    assign s_axis_tready = (state == ST_LOAD);

    // ===============================================================
    // Block 0 and Block 1 bcresblock_engine instances
    // ===============================================================
    // Block 0 AXI-Stream
    reg  [23:0] b0_s_tdata;  reg b0_s_tvalid, b0_s_tlast; wire b0_s_tready;
    wire [23:0] b0_m_tdata;  wire b0_m_tvalid, b0_m_tlast; reg b0_m_tready;

    bcresblock_engine #(
        .C_IN(16),.C_OUT(8),.H_IN(20),.H_OUT(20),.W(W),
        .STRIDE_H(1),.DILATION(1),.HAS_TRANSITION(1),.HAS_SHORTCUT(0),
        .SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3)
    ) u_blk0 (
        .aclk(aclk),.aresetn(aresetn),
        .s_axis_tdata(b0_s_tdata),.s_axis_tvalid(b0_s_tvalid),
        .s_axis_tlast(b0_s_tlast),.s_axis_tready(b0_s_tready),
        .sc_tdata(24'd0),.sc_tvalid(1'b0),.sc_tready(),
        .m_axis_tdata(b0_m_tdata),.m_axis_tvalid(b0_m_tvalid),
        .m_axis_tlast(b0_m_tlast),.m_axis_tready(b0_m_tready),
        .trans_w_offset(16'd0),.trans_bn_offset(8'd0),
        .dw_w_offset(10'd0),.dw_ssn_offset(10'd0),
        .dw1d_w_offset(10'd0),.dw1d_bn_offset(8'd0),.pw_w_offset(16'd0)
    );

    // Block 1 AXI-Stream
    reg  [23:0] b1_s_tdata;  reg b1_s_tvalid, b1_s_tlast; wire b1_s_tready;
    wire [23:0] b1_m_tdata;  wire b1_m_tvalid, b1_m_tlast; reg b1_m_tready;

    bcresblock_engine #(
        .C_IN(8),.C_OUT(8),.H_IN(20),.H_OUT(20),.W(W),
        .STRIDE_H(1),.DILATION(1),.HAS_TRANSITION(0),.HAS_SHORTCUT(0),
        .SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3)
    ) u_blk1 (
        .aclk(aclk),.aresetn(aresetn),
        .s_axis_tdata(b1_s_tdata),.s_axis_tvalid(b1_s_tvalid),
        .s_axis_tlast(b1_s_tlast),.s_axis_tready(b1_s_tready),
        .sc_tdata(24'd0),.sc_tvalid(1'b0),.sc_tready(),
        .m_axis_tdata(b1_m_tdata),.m_axis_tvalid(b1_m_tvalid),
        .m_axis_tlast(b1_m_tlast),.m_axis_tready(b1_m_tready),
        .trans_w_offset(16'd128),.trans_bn_offset(8'd8),
        .dw_w_offset(10'd24),.dw_ssn_offset(10'd40),
        .dw1d_w_offset(10'd24),.dw1d_bn_offset(8'd8),.pw_w_offset(16'd64)
    );

    // ===============================================================
    // BRAM reader FSM: reads from one BRAM -> AXI-Stream
    // Reusable for Block0 read, Block1 read, and output read.
    // ===============================================================
    reg [15:0] rd_cnt, rd_total;
    reg        rd_pipe;       // 1 = waiting for BRAM data
    reg        rd_active;
    reg [23:0] rd_tdata;
    reg        rd_tvalid, rd_tlast;
    wire       rd_tready;

    // Select which AXI-Stream to drive based on state
    wire rd_is_b0 = (state == ST_RD0 || state == ST_WAIT0);
    wire rd_is_b1 = (state == ST_RD1 || state == ST_WAIT1);
    wire rd_is_out = (state == ST_RDOUT);

    assign rd_tready = rd_is_b0 ? b0_s_tready :
                       rd_is_b1 ? b1_s_tready :
                       rd_is_out ? m_axis_tready : 1'b0;

    // Connect reader output to appropriate sink
    always @(*) begin
        b0_s_tdata = rd_tdata; b0_s_tvalid = 0; b0_s_tlast = 0;
        b1_s_tdata = rd_tdata; b1_s_tvalid = 0; b1_s_tlast = 0;
        if (rd_is_b0) begin b0_s_tvalid = rd_tvalid; b0_s_tlast = rd_tlast; end
        if (rd_is_b1) begin b1_s_tvalid = rd_tvalid; b1_s_tlast = rd_tlast; end
    end

    assign m_axis_tdata  = rd_tdata;
    assign m_axis_tvalid = rd_is_out ? rd_tvalid : 1'b0;
    assign m_axis_tlast  = rd_is_out ? rd_tlast : 1'b0;

    // BRAM read port mux: Block0 reads BRAM_A; Block1 & output read BRAM_B (after swap) or BRAM_A
    // After ST_LOAD: data in BRAM_A. Block0 reads A, writes B.
    // After Block0: data in BRAM_B. Block1 reads B, writes A.
    // After Block1: data in BRAM_A. Output reads A.
    wire rd_from_a = rd_is_b0 || rd_is_out;
    wire rd_from_b = rd_is_b1;

    always @(*) begin
        bram_a_raddr = 0; bram_a_re = 0;
        bram_b_raddr = 0; bram_b_re = 0;
        if (rd_from_a && rd_active && !rd_pipe) begin
            bram_a_raddr = rd_cnt[14:0]; bram_a_re = 1;
        end
        if (rd_from_b && rd_active && !rd_pipe) begin
            bram_b_raddr = rd_cnt[14:0]; bram_b_re = 1;
        end
    end

    wire [23:0] rd_bram_data = rd_from_a ? bram_a_rdata : bram_b_rdata;

    // Reader sequential logic
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            rd_cnt <= 0; rd_pipe <= 0; rd_active <= 0;
            rd_tdata <= 0; rd_tvalid <= 0; rd_tlast <= 0;
        end else begin
            if (rd_tvalid && rd_tready) begin
                rd_tvalid <= 0; rd_tlast <= 0;
            end

            if (rd_active) begin
                if (!rd_pipe) begin
                    rd_pipe <= 1;  // address issued, wait 1cc
                end else if (!rd_tvalid || rd_tready) begin
                    rd_tdata  <= rd_bram_data;
                    rd_tvalid <= 1;
                    rd_tlast  <= (rd_cnt == rd_total - 1);
                    rd_cnt    <= rd_cnt + 1;
                    rd_pipe   <= 0;
                    if (rd_cnt == rd_total - 1) rd_active <= 0;
                end
            end
        end
    end

    // ===============================================================
    // BRAM write: capture block output
    // ===============================================================
    // Block 0 writes to BRAM_B; Block 1 writes to BRAM_A
    reg [15:0] wr_cnt;
    reg        wr_done;

    always @(*) begin
        b0_m_tready = (state == ST_RD0 || state == ST_WAIT0);
        b1_m_tready = (state == ST_RD1 || state == ST_WAIT1);
    end

    always @(*) begin
        bram_b_waddr = 0; bram_b_we = 0; bram_b_wdata = 0;
        bram_a_waddr = 0; bram_a_we = 0; bram_a_wdata = 0;

        // Load external -> BRAM_A
        if (state == ST_LOAD && s_axis_tvalid && s_axis_tready) begin
            bram_a_we = 1; bram_a_waddr = ld_cnt[14:0]; bram_a_wdata = s_axis_tdata;
        end
        // Block 0 output -> BRAM_B
        if ((state == ST_RD0 || state == ST_WAIT0) && b0_m_tvalid && b0_m_tready) begin
            bram_b_we = 1; bram_b_waddr = wr_cnt[14:0]; bram_b_wdata = b0_m_tdata;
        end
        // Block 1 output -> BRAM_A
        if ((state == ST_RD1 || state == ST_WAIT1) && b1_m_tvalid && b1_m_tready) begin
            bram_a_we = 1; bram_a_waddr = wr_cnt[14:0]; bram_a_wdata = b1_m_tdata;
        end
    end

    // ===============================================================
    // Main FSM
    // ===============================================================
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= ST_IDLE; ld_cnt <= 0; wr_cnt <= 0; wr_done <= 0;
        end else begin
            case (state)
                ST_IDLE: begin
                    ld_cnt <= 0;
                    state <= ST_LOAD;
                end

                ST_LOAD: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        ld_cnt <= ld_cnt + 1;
                        if (s_axis_tlast) begin
                            // Start Block 0: read BRAM_A
                            rd_cnt <= 0; rd_total <= FMAP0; rd_active <= 1; rd_pipe <= 0;
                            wr_cnt <= 0; wr_done <= 0;
                            state <= ST_RD0;
                        end
                    end
                end

                ST_RD0: state <= ST_WAIT0;

                ST_WAIT0: begin
                    // Write counter for Block 0 output -> BRAM_B
                    if (b0_m_tvalid && b0_m_tready) begin
                        wr_cnt <= wr_cnt + 1;
                        if (b0_m_tlast) wr_done <= 1;
                    end
                    if (wr_done) begin
                        // Start Block 1: read BRAM_B
                        rd_cnt <= 0; rd_total <= FMAP1; rd_active <= 1; rd_pipe <= 0;
                        wr_cnt <= 0; wr_done <= 0;
                        state <= ST_RD1;
                    end
                end

                ST_RD1: state <= ST_WAIT1;

                ST_WAIT1: begin
                    if (b1_m_tvalid && b1_m_tready) begin
                        wr_cnt <= wr_cnt + 1;
                        if (b1_m_tlast) wr_done <= 1;
                    end
                    if (wr_done) begin
                        // Output: read BRAM_A
                        rd_cnt <= 0; rd_total <= FMAP1; rd_active <= 1; rd_pipe <= 0;
                        state <= ST_RDOUT;
                    end
                end

                ST_RDOUT: begin
                    if (!rd_active && !rd_tvalid) state <= ST_DONE;
                end

                ST_DONE: ;
            endcase
        end
    end

    // ===============================================================
    // BRAMs (SDP, 32768 x 24-bit)
    // ===============================================================
    body_fmap_bram u_bram_a (
        .clka(aclk), .ena(1'b1), .wea({1{bram_a_we}}),
        .addra(bram_a_waddr), .dina(bram_a_wdata),
        .clkb(aclk), .enb(bram_a_re),
        .addrb(bram_a_raddr), .doutb(bram_a_rdata)
    );
    body_fmap_bram u_bram_b (
        .clka(aclk), .ena(1'b1), .wea({1{bram_b_we}}),
        .addra(bram_b_waddr), .dina(bram_b_wdata),
        .clkb(aclk), .enb(bram_b_re),
        .addrb(bram_b_raddr), .doutb(bram_b_rdata)
    );

endmodule
