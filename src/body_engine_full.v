`timescale 1ns / 1ps
// ============================================================================
// body_engine_full.v
// Dual-engine body scheduler:
//   - one transition engine
//   - one non-transition engine
// Reuses ping-pong BRAM and per-block runtime configuration.
// ============================================================================

module body_engine_full #(parameter W = 101)(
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

    // ===============================================================
    // Block tables
    // ===============================================================
    function [15:0] fmap_in; input [3:0] b;
        case (b)
            0: fmap_in=32320;
            1,2: fmap_in=16160;
            3,4: fmap_in=12120;
            5,6,7,8: fmap_in=8080;
            9,10,11: fmap_in=10100;
            default: fmap_in=0;
        endcase
    endfunction
    function [15:0] fmap_out; input [3:0] b;
        case (b)
            0,1: fmap_out=16160;
            2,3: fmap_out=12120;
            4,5,6,7: fmap_out=8080;
            8,9,10,11: fmap_out=10100;
            default: fmap_out=0;
        endcase
    endfunction
    function is_trans; input [3:0] b;
        case (b) 0,2,4,8: is_trans=1; default: is_trans=0; endcase
    endfunction
    function has_sc; input [3:0] b;
        case (b) 1,3,5,6,7,9,10,11: has_sc=1; default: has_sc=0; endcase
    endfunction
    function [5:0] c_in_of; input [3:0] b;
        case (b)
            0: c_in_of=16; 1: c_in_of=8;  2: c_in_of=8;  3: c_in_of=12;
            4: c_in_of=12; 5,6,7,8: c_in_of=16; 9,10,11: c_in_of=20;
            default: c_in_of=0;
        endcase
    endfunction
    function [5:0] c_out_of; input [3:0] b;
        case (b)
            0,1: c_out_of=8;
            2,3: c_out_of=12;
            4,5,6,7: c_out_of=16;
            8,9,10,11: c_out_of=20;
            default: c_out_of=0;
        endcase
    endfunction
    function [5:0] h_in_of; input [3:0] b;
        case (b)
            0,1,2: h_in_of=20;
            3,4: h_in_of=10;
            default: h_in_of=5;
        endcase
    endfunction
    function [5:0] h_out_of; input [3:0] b;
        case (b)
            0,1: h_out_of=20;
            2,3: h_out_of=10;
            default: h_out_of=5;
        endcase
    endfunction
    function [1:0] stride_of; input [3:0] b;
        case (b) 2,4: stride_of=2; default: stride_of=1; endcase
    endfunction
    function [3:0] dil_of; input [3:0] b;
        case (b)
            0,1: dil_of=1;
            2,3: dil_of=2;
            4,5,6,7: dil_of=4;
            default: dil_of=8;
        endcase
    endfunction
    function [15:0] div_m_of; input [3:0] b;
        case (b)
            0,1: div_m_of=16'd3277;
            2,3: div_m_of=16'd6554;
            default: div_m_of=16'd13107;
        endcase
    endfunction
    function [15:0] trans_w_of; input [3:0] b;
        case (b)
            0: trans_w_of=0;
            1,2: trans_w_of=128;
            3,4: trans_w_of=224;
            5,6,7,8: trans_w_of=416;
            9,10,11: trans_w_of=736;
            default: trans_w_of=0;
        endcase
    endfunction
    function [7:0] trans_bn_of; input [3:0] b;
        case (b)
            0: trans_bn_of=0;
            1,2: trans_bn_of=8;
            3,4: trans_bn_of=20;
            5,6,7,8: trans_bn_of=36;
            9,10,11: trans_bn_of=56;
            default: trans_bn_of=0;
        endcase
    endfunction
    function [9:0] dw_w_of; input [3:0] b;
        case (b)
            0: dw_w_of=0;   1: dw_w_of=24;  2: dw_w_of=48;  3: dw_w_of=84;
            4: dw_w_of=120; 5: dw_w_of=168; 6: dw_w_of=216; 7: dw_w_of=264;
            8: dw_w_of=312; 9: dw_w_of=372; 10:dw_w_of=432; 11:dw_w_of=492;
            default: dw_w_of=0;
        endcase
    endfunction
    function [9:0] ssn_of; input [3:0] b;
        case (b)
            0: ssn_of=0;   1: ssn_of=40;  2: ssn_of=80;  3: ssn_of=140;
            4: ssn_of=200; 5: ssn_of=280; 6: ssn_of=360; 7: ssn_of=440;
            8: ssn_of=520; 9: ssn_of=620; 10:ssn_of=720; 11:ssn_of=820;
            default: ssn_of=0;
        endcase
    endfunction
    function [9:0] dw1d_w_of; input [3:0] b;
        case (b)
            0: dw1d_w_of=0;   1: dw1d_w_of=24;  2: dw1d_w_of=48;  3: dw1d_w_of=84;
            4: dw1d_w_of=120; 5: dw1d_w_of=168; 6: dw1d_w_of=216; 7: dw1d_w_of=264;
            8: dw1d_w_of=312; 9: dw1d_w_of=372; 10:dw1d_w_of=432; 11:dw1d_w_of=492;
            default: dw1d_w_of=0;
        endcase
    endfunction
    function [7:0] dw1d_bn_of; input [3:0] b;
        case (b)
            0: dw1d_bn_of=0;   1: dw1d_bn_of=8;   2: dw1d_bn_of=16;  3: dw1d_bn_of=28;
            4: dw1d_bn_of=40;  5: dw1d_bn_of=56;  6: dw1d_bn_of=72;  7: dw1d_bn_of=88;
            8: dw1d_bn_of=104; 9: dw1d_bn_of=124; 10:dw1d_bn_of=144; 11:dw1d_bn_of=164;
            default: dw1d_bn_of=0;
        endcase
    endfunction
    function [15:0] pw_w_of; input [3:0] b;
        case (b)
            0: pw_w_of=0;    1: pw_w_of=64;   2: pw_w_of=128;  3: pw_w_of=272;
            4: pw_w_of=416;  5: pw_w_of=672;  6: pw_w_of=928;  7: pw_w_of=1184;
            8: pw_w_of=1440; 9: pw_w_of=1840; 10:pw_w_of=2240; 11:pw_w_of=2640;
            default: pw_w_of=0;
        endcase
    endfunction
    function [4:0] pw_shift_of; input [3:0] b;
        case (b)
            0,1,2,3,5,6: pw_shift_of=9;
            default: pw_shift_of=8;
        endcase
    endfunction

    // ===============================================================
    // FSM
    // ===============================================================
    localparam S_IDLE=0, S_LOAD=1, S_START_BLK=2, S_WARM=3, S_FEED=4, S_DRAIN=5, S_NEXT=6, S_OUTPUT=7, S_DONE=8;
    reg [3:0] state;
    reg [3:0] block_id;
    reg       buf_sel;

    // Latched block config
    reg       cfg_is_trans, cfg_has_sc;
    reg [5:0] cfg_c_in, cfg_c_out, cfg_h_in, cfg_h_out;
    reg [1:0] cfg_stride_h;
    reg [3:0] cfg_dilation;
    reg [15:0] cfg_div_m, cfg_trans_w, cfg_pw_w;
    reg [7:0]  cfg_trans_bn, cfg_dw1d_bn;
    reg [9:0]  cfg_dw_w, cfg_ssn, cfg_dw1d_w;
    reg [4:0]  cfg_pw_shift;

    // ===============================================================
    // BRAM
    // ===============================================================
    reg  [14:0] bram_a_wa; reg bram_a_we; reg [23:0] bram_a_wd; wire [23:0] bram_a_rda;
    reg  [14:0] bram_a_ra; reg bram_a_re; wire [23:0] bram_a_rd;
    reg  [14:0] bram_b_wa; reg bram_b_we; reg [23:0] bram_b_wd; wire [23:0] bram_b_rda;
    reg  [14:0] bram_b_ra; reg bram_b_re; wire [23:0] bram_b_rd;

    // ===============================================================
    // Two engine instances
    // ===============================================================
    reg  [23:0] feed_tdata;
    reg         feed_tvalid, feed_tlast;
    wire        trans_eng_aresetn = aresetn && cfg_is_trans  && (state == S_FEED || state == S_DRAIN);
    wire        nontr_eng_aresetn = aresetn && !cfg_is_trans && (state == S_FEED || state == S_DRAIN);

    wire [23:0] trans_m_td, non_m_td;
    wire        trans_m_tv, trans_m_tl;
    wire        non_m_tv, non_m_tl;
    wire        trans_s_tr, non_s_tr;
    wire        non_sc_tr;

    wire feeding  = (state == S_FEED);
    wire draining = (state == S_FEED || state == S_DRAIN);

    bcresblock_engine_rt #(
        .W(W), .HAS_TRANSITION(1), .HAS_SHORTCUT(0), .SSN_GROUPS(5), .FIFO_DEPTH(2048)
    ) u_eng_trans (
        .aclk(aclk), .aresetn(trans_eng_aresetn),
        .active_c_in(cfg_c_in), .active_c_out(cfg_c_out),
        .active_h_in(cfg_h_in), .active_h_out(cfg_h_out),
        .active_stride_h(cfg_stride_h), .active_dilation(cfg_dilation),
        .active_div_m(cfg_div_m),
        .s_axis_tdata(feed_tdata),
        .s_axis_tvalid(feeding &&  cfg_is_trans ? feed_tvalid : 1'b0),
        .s_axis_tlast (feeding &&  cfg_is_trans ? feed_tlast  : 1'b0),
        .s_axis_tready(trans_s_tr),
        .sc_tdata(24'd0), .sc_tvalid(1'b0), .sc_tready(),
        .m_axis_tdata(trans_m_td), .m_axis_tvalid(trans_m_tv), .m_axis_tlast(trans_m_tl),
        .m_axis_tready(draining && cfg_is_trans),
        .trans_w_offset(cfg_trans_w), .trans_bn_offset(cfg_trans_bn),
        .dw_w_offset(cfg_dw_w), .dw_ssn_offset(cfg_ssn),
        .dw1d_w_offset(cfg_dw1d_w), .dw1d_bn_offset(cfg_dw1d_bn),
        .pw_w_offset(cfg_pw_w), .pw_shift(cfg_pw_shift)
    );

    reg  [23:0] sc_in_data;
    reg         sc_in_valid;
    wire        sc_in_ready;
    wire [23:0] sc_feed_data;
    wire        sc_feed_valid;

    bcresblock_engine_rt #(
        .W(W), .HAS_TRANSITION(0), .HAS_SHORTCUT(1), .SSN_GROUPS(5), .FIFO_DEPTH(2048)
    ) u_eng_nontrans (
        .aclk(aclk), .aresetn(nontr_eng_aresetn),
        .active_c_in(cfg_c_in), .active_c_out(cfg_c_out),
        .active_h_in(cfg_h_in), .active_h_out(cfg_h_out),
        .active_stride_h(cfg_stride_h), .active_dilation(cfg_dilation),
        .active_div_m(cfg_div_m),
        .s_axis_tdata(feed_tdata),
        .s_axis_tvalid(feeding && !cfg_is_trans ? feed_tvalid : 1'b0),
        .s_axis_tlast (feeding && !cfg_is_trans ? feed_tlast  : 1'b0),
        .s_axis_tready(non_s_tr),
        .sc_tdata(sc_feed_data),
        .sc_tvalid(draining && !cfg_is_trans ? sc_feed_valid : 1'b0),
        .sc_tready(non_sc_tr),
        .m_axis_tdata(non_m_td), .m_axis_tvalid(non_m_tv), .m_axis_tlast(non_m_tl),
        .m_axis_tready(draining && !cfg_is_trans),
        .trans_w_offset(cfg_trans_w), .trans_bn_offset(cfg_trans_bn),
        .dw_w_offset(cfg_dw_w), .dw_ssn_offset(cfg_ssn),
        .dw1d_w_offset(cfg_dw1d_w), .dw1d_bn_offset(cfg_dw1d_bn),
        .pw_w_offset(cfg_pw_w), .pw_shift(cfg_pw_shift)
    );

    wire feed_tready = cfg_is_trans ? trans_s_tr : non_s_tr;
    wire sc_feed_ready = (!cfg_is_trans && draining) ? non_sc_tr : 1'b0;

    axis_fifo_simple #(
        .DEPTH (1024),
        .DATA_W(25)
    ) u_sc_fifo (
        .aclk    (aclk),
        .aresetn (nontr_eng_aresetn),
        .s_tdata (sc_in_data),
        .s_tvalid(sc_in_valid),
        .s_tlast (1'b0),
        .s_tready(sc_in_ready),
        .m_tdata (sc_feed_data),
        .m_tvalid(sc_feed_valid),
        .m_tlast (),
        .m_tready(sc_feed_ready)
    );

    // ===============================================================
    // BRAM read: feed (S_FEED) + shortcut (S_DRAIN) + output (S_OUTPUT)
    // ===============================================================
    reg [15:0] rd_cnt, rd_total;
    reg        rd_pipe;
    wire [23:0] src_data    = buf_sel ? bram_b_rd  : bram_a_rd;
    wire [23:0] sc_src_data = buf_sel ? bram_b_rda : bram_a_rda;

    reg [15:0] sc_rd_cnt;
    reg [1:0]  sc_rd_pipe;
    reg        sc_rd_active;
    // synthesis translate_off
    reg [7:0] dbg_feed_cnt, dbg_sc_cnt;
    // synthesis translate_on

    always @(*) begin
        bram_a_ra = 0; bram_a_re = 0;
        bram_b_ra = 0; bram_b_re = 0;

        if (feeding && !rd_pipe && rd_cnt < rd_total) begin
            if (!buf_sel) begin bram_a_ra = rd_cnt[14:0]; bram_a_re = 1; end
            else          begin bram_b_ra = rd_cnt[14:0]; bram_b_re = 1; end
        end else if (state == S_OUTPUT && !rd_pipe && rd_cnt < rd_total) begin
            if (!buf_sel) begin bram_a_ra = rd_cnt[14:0]; bram_a_re = 1; end
            else          begin bram_b_ra = rd_cnt[14:0]; bram_b_re = 1; end
        end
    end

    // Output port
    assign m_axis_tdata  = (state == S_OUTPUT) ? feed_tdata  : 24'd0;
    assign m_axis_tvalid = (state == S_OUTPUT) ? feed_tvalid : 1'b0;
    assign m_axis_tlast  = (state == S_OUTPUT) ? feed_tlast  : 1'b0;

    // ===============================================================
    // Drain: write selected engine output to dest BRAM
    // ===============================================================
    reg [15:0] wr_cnt, wr_target;
    reg        wr_done;
    wire [23:0] act_m_td = cfg_is_trans ? trans_m_td : non_m_td;
    wire        act_m_tv = cfg_is_trans ? trans_m_tv : non_m_tv;
    wire        act_m_tl = cfg_is_trans ? trans_m_tl : non_m_tl;

    always @(*) begin
        bram_a_wa = 0; bram_a_we = 0; bram_a_wd = 0;
        bram_b_wa = 0; bram_b_we = 0; bram_b_wd = 0;
        if (state == S_LOAD && s_axis_tvalid && s_axis_tready) begin
            bram_a_we = 1; bram_a_wa = ld_cnt[14:0]; bram_a_wd = s_axis_tdata;
        end else begin
            // Destination write on port A of destination BRAM
            if (draining && act_m_tv) begin
                if (buf_sel) begin bram_a_we = 1; bram_a_wa = wr_cnt[14:0]; bram_a_wd = act_m_td; end
                else         begin bram_b_we = 1; bram_b_wa = wr_cnt[14:0]; bram_b_wd = act_m_td; end
            end
            // Shortcut read on port A of source BRAM can happen simultaneously,
            // because source and destination BRAM are opposite banks.
            if (!cfg_is_trans && (state == S_FEED || state == S_DRAIN) && sc_rd_active && !sc_rd_pipe && sc_in_ready) begin
                if (!buf_sel) begin bram_a_we = 0; bram_a_wa = sc_rd_cnt[14:0]; bram_a_wd = 0; end
                else          begin bram_b_we = 0; bram_b_wa = sc_rd_cnt[14:0]; bram_b_wd = 0; end
            end
        end
    end

    // ===============================================================
    // Load
    // ===============================================================
    reg [15:0] ld_cnt;
    reg [2:0] warm_cnt;
    assign s_axis_tready = (state == S_LOAD);

    // ===============================================================
    // Main FSM
    // ===============================================================
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_IDLE; block_id <= 0; buf_sel <= 0;
            cfg_is_trans <= 0; cfg_has_sc <= 0;
            cfg_c_in <= 0; cfg_c_out <= 0; cfg_h_in <= 0; cfg_h_out <= 0;
            cfg_stride_h <= 0; cfg_dilation <= 0; cfg_div_m <= 0;
            cfg_trans_w <= 0; cfg_trans_bn <= 0; cfg_dw_w <= 0; cfg_ssn <= 0;
            cfg_dw1d_w <= 0; cfg_dw1d_bn <= 0; cfg_pw_w <= 0; cfg_pw_shift <= 0;
            ld_cnt <= 0; warm_cnt <= 0; wr_cnt <= 0; wr_target <= 0; wr_done <= 0;
            feed_tdata <= 0; feed_tvalid <= 0; feed_tlast <= 0;
            rd_cnt <= 0; rd_pipe <= 0; rd_total <= 0;
            sc_in_data <= 0; sc_in_valid <= 0;
            sc_rd_cnt <= 0; sc_rd_pipe <= 0; sc_rd_active <= 0;
            // synthesis translate_off
            dbg_feed_cnt <= 0; dbg_sc_cnt <= 0;
            // synthesis translate_on
        end else begin
            if (feeding && feed_tvalid && feed_tready) begin
                // synthesis translate_off
                if ((block_id == 1 || block_id == 2) && dbg_feed_cnt < 48) begin
                    $display("[BLK%0d IN%0d] %0d", block_id, dbg_feed_cnt, $signed(feed_tdata));
                    dbg_feed_cnt <= dbg_feed_cnt + 1;
                end
                // synthesis translate_on
                feed_tvalid <= 0;
                feed_tlast  <= 0;
            end
            if (state == S_OUTPUT && feed_tvalid && m_axis_tready) begin
                feed_tvalid <= 0;
                feed_tlast  <= 0;
            end
            if (sc_in_valid && sc_in_ready)
                sc_in_valid <= 0;
            if (sc_feed_valid && sc_feed_ready) begin
                // synthesis translate_off
                if ((block_id == 1 || block_id == 2) && dbg_sc_cnt < 48) begin
                    $display("[BLK%0d SC%0d] %0d", block_id, dbg_sc_cnt, $signed(sc_feed_data));
                    dbg_sc_cnt <= dbg_sc_cnt + 1;
                end
                // synthesis translate_on
            end

            // Feed reader / output reader
            if (feeding || state == S_OUTPUT) begin
                if (rd_cnt < rd_total) begin
                    if (!rd_pipe) begin
                        rd_pipe <= 1;
                    end else if (!feed_tvalid || (feeding ? feed_tready : m_axis_tready)) begin
                        feed_tdata  <= src_data;
                        feed_tvalid <= 1;
                        feed_tlast  <= (rd_cnt == rd_total - 1);
                        rd_cnt      <= rd_cnt + 1;
                        rd_pipe     <= 0;
                    end
                end
            end

            // Shortcut reader (non-transition only)
            if (sc_rd_active && (state == S_FEED || state == S_DRAIN)) begin
                if (!sc_rd_pipe && sc_in_ready) begin
                    sc_rd_pipe <= 1;
                end else if (sc_rd_pipe) begin
                    sc_in_data    <= sc_src_data;
                    sc_in_valid   <= 1;
                    sc_rd_cnt     <= sc_rd_cnt + 1;
                    sc_rd_pipe    <= 0;
                    if (sc_rd_cnt + 1 >= fmap_in(block_id))
                        sc_rd_active <= 0;
                end
            end

            case (state)
                S_IDLE: begin
                    ld_cnt <= 0;
                    block_id <= 0;
                    buf_sel <= 0;
                    state <= S_LOAD;
                end

                S_LOAD: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        ld_cnt <= ld_cnt + 1;
                        if (s_axis_tlast)
                            state <= S_START_BLK;
                    end
                end

                S_START_BLK: begin
                    cfg_is_trans  <= is_trans(block_id);
                    cfg_has_sc    <= has_sc(block_id);
                    cfg_c_in      <= c_in_of(block_id);
                    cfg_c_out     <= c_out_of(block_id);
                    cfg_h_in      <= h_in_of(block_id);
                    cfg_h_out     <= h_out_of(block_id);
                    cfg_stride_h  <= stride_of(block_id);
                    cfg_dilation  <= dil_of(block_id);
                    cfg_div_m     <= div_m_of(block_id);
                    cfg_trans_w   <= trans_w_of(block_id);
                    cfg_trans_bn  <= trans_bn_of(block_id);
                    cfg_dw_w      <= dw_w_of(block_id);
                    cfg_ssn       <= ssn_of(block_id);
                    cfg_dw1d_w    <= dw1d_w_of(block_id);
                    cfg_dw1d_bn   <= dw1d_bn_of(block_id);
                    cfg_pw_w      <= pw_w_of(block_id);
                    cfg_pw_shift  <= pw_shift_of(block_id);

                    rd_cnt    <= 0;
                    rd_total  <= fmap_in(block_id);
                    rd_pipe   <= 0;
                    wr_cnt    <= 0;
                    wr_target <= fmap_out(block_id);
                    wr_done   <= 0;
                    sc_rd_cnt    <= 0;
                    sc_rd_pipe   <= 0;
                    sc_rd_active <= has_sc(block_id);
                    sc_in_valid <= 0;
                    // synthesis translate_off
                    dbg_feed_cnt <= 0;
                    dbg_sc_cnt <= 0;
                    // synthesis translate_on
                    warm_cnt <= 0;
                    state <= S_WARM;
                end

                S_WARM: begin
                    warm_cnt <= warm_cnt + 1;
                    if (warm_cnt == 3'd6)
                        state <= S_FEED;
                end

                S_FEED: begin
                    if (act_m_tv) begin
                        // synthesis translate_off
                        if (((block_id == 1 || block_id == 2) && wr_cnt < 48) ||
                            (!(block_id == 1 || block_id == 2) && wr_cnt < 8))
                            $display("[BLK%0d WR%0d] %0d", block_id, wr_cnt, $signed(act_m_td));
                        // synthesis translate_on
                        wr_cnt <= wr_cnt + 1;
                        if (wr_cnt + 1 >= wr_target) wr_done <= 1;
                    end
                    if (wr_done)
                        state <= S_NEXT;
                    else if (rd_cnt >= rd_total && !feed_tvalid)
                        state <= S_DRAIN;
                end

                S_DRAIN: begin
                    if (act_m_tv) begin
                        // synthesis translate_off
                        if (((block_id == 1 || block_id == 2) && wr_cnt < 48) ||
                            (!(block_id == 1 || block_id == 2) && wr_cnt < 8))
                            $display("[BLK%0d WR%0d] %0d", block_id, wr_cnt, $signed(act_m_td));
                        // synthesis translate_on
                        wr_cnt <= wr_cnt + 1;
                        if (wr_cnt + 1 >= wr_target) wr_done <= 1;
                    end
                    if (wr_done)
                        state <= S_NEXT;
                end

                S_NEXT: begin
                    buf_sel <= ~buf_sel;
                    sc_rd_active <= 0;
                    if (block_id == 11) begin
                        rd_cnt   <= 0;
                        rd_total <= 16'd10100;
                        rd_pipe  <= 0;
                        state    <= S_OUTPUT;
                    end else begin
                        block_id <= block_id + 1;
                        state    <= S_START_BLK;
                    end
                end

                S_OUTPUT: begin
                    if (rd_cnt >= rd_total && !feed_tvalid)
                        state <= S_DONE;
                end

                S_DONE: ;
            endcase
        end
    end

    // ===============================================================
    // Watchdog
    // ===============================================================
    reg [19:0] watchdog;
    reg [15:0] last_wr_cnt;
    // synthesis translate_off
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            watchdog <= 0;
            last_wr_cnt <= 0;
        end else if (state == S_FEED || state == S_DRAIN) begin
            if (wr_cnt != last_wr_cnt) begin
                last_wr_cnt <= wr_cnt;
                watchdog <= 0;
            end else begin
                watchdog <= watchdog + 1;
                if (watchdog == 500000) begin
                    $display("[WD %0t] blk=%0d st=%0d trans=%b rd=%0d/%0d wr=%0d sc_act=%b sc_cnt=%0d sc_v=%b sc_r=%b",
                        $time, block_id, state, cfg_is_trans, rd_cnt, rd_total, wr_cnt,
                        sc_rd_active, sc_rd_cnt, sc_feed_valid, sc_feed_ready);
                    watchdog <= 0;
                end
            end
        end else begin
            watchdog <= 0;
            last_wr_cnt <= 0;
        end
    end
    // synthesis translate_on

    // ===============================================================
    // BRAMs
    // ===============================================================
    body_fmap_bram u_ba(
        .clka(aclk), .ena(1'b1), .wea({1{bram_a_we}}), .addra(bram_a_wa), .dina(bram_a_wd), .douta(bram_a_rda),
        .clkb(aclk), .enb(bram_a_re), .web(1'b0), .addrb(bram_a_ra), .dinb(24'd0), .doutb(bram_a_rd)
    );
    body_fmap_bram u_bb(
        .clka(aclk), .ena(1'b1), .wea({1{bram_b_we}}), .addra(bram_b_wa), .dina(bram_b_wd), .douta(bram_b_rda),
        .clkb(aclk), .enb(bram_b_re), .web(1'b0), .addrb(bram_b_ra), .dinb(24'd0), .doutb(bram_b_rd)
    );

endmodule
