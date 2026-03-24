`timescale 1ns / 1ps
// ============================================================================
// body_engine_full.v — Full 12-block BCResNet body engine WITH SHORTCUT
// 8 bcresblock_engine instances, ping-pong BRAM, 12-block FSM.
// Non-transition engines (1,3,5,7) use HAS_SHORTCUT=1.
// Shortcut data read from source BRAM during S_DRAIN phase.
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
        case(b) 0: fmap_in=32320; 1,2: fmap_in=16160; 3,4: fmap_in=12120;
                 5,6,7,8: fmap_in=8080; 9,10,11: fmap_in=10100; default: fmap_in=0; endcase
    endfunction
    function [15:0] fmap_out; input [3:0] b;
        case(b) 0: fmap_out=16160; 1: fmap_out=16160; 2: fmap_out=12120; 3: fmap_out=12120;
                 4: fmap_out=8080; 5,6,7: fmap_out=8080; 8: fmap_out=10100; 9,10,11: fmap_out=10100;
                 default: fmap_out=0; endcase
    endfunction
    function [3:0] eng_of; input [3:0] b;
        case(b) 0:eng_of=0;1:eng_of=1;2:eng_of=2;3:eng_of=3;4:eng_of=4;
                5,6,7:eng_of=5;8:eng_of=6;9,10,11:eng_of=7;default:eng_of=0; endcase
    endfunction
    // Is this block non-transition (has shortcut)?
    function has_sc; input [3:0] b;
        case(b) 1,3,5,6,7,9,10,11: has_sc=1; default: has_sc=0; endcase
    endfunction

    // ===============================================================
    // FSM
    // ===============================================================
    localparam S_IDLE=0, S_LOAD=1, S_START_BLK=2, S_FEED=3, S_DRAIN=4, S_NEXT=5, S_OUTPUT=6, S_DONE=7;
    reg [2:0] state;
    reg [3:0] block_id;
    reg       buf_sel;

    // ===============================================================
    // BRAM
    // ===============================================================
    reg  [14:0] bram_a_wa; reg bram_a_we; reg [23:0] bram_a_wd;
    reg  [14:0] bram_a_ra; reg bram_a_re; wire [23:0] bram_a_rd;
    reg  [14:0] bram_b_wa; reg bram_b_we; reg [23:0] bram_b_wd;
    reg  [14:0] bram_b_ra; reg bram_b_re; wire [23:0] bram_b_rd;

    // ===============================================================
    // 8 Engine instances — engines 1,3,5,7 have HAS_SHORTCUT=1
    // ===============================================================
    wire [23:0] es_td[0:7]; wire es_tv[0:7], es_tl[0:7], es_tr[0:7];
    wire [23:0] em_td[0:7]; wire em_tv[0:7], em_tl[0:7]; wire em_tr[0:7];
    // Shortcut ports for each engine
    wire [23:0] esc_td[0:7]; wire esc_tv[0:7]; wire esc_tr[0:7];

    reg [15:0] otw,otb; reg [9:0] odw,oss,od1w; reg [7:0] od1b; reg [15:0] opw; reg [4:0] opws;

    // Shortcut mux: sc_tdata/tvalid driven by shortcut reader, connected to active engine
    reg  [23:0] sc_feed_data;
    reg         sc_feed_valid;
    wire        sc_feed_ready;

    // Engine 0: transition, NO shortcut
    bcresblock_engine #(.C_IN(16),.C_OUT(8),.H_IN(20),.H_OUT(20),.W(W),.STRIDE_H(1),.DILATION(1),.HAS_TRANSITION(1),.HAS_SHORTCUT(0),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(1024)) u_e0(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[0]),.s_axis_tvalid(es_tv[0]),.s_axis_tlast(es_tl[0]),.s_axis_tready(es_tr[0]),.sc_tdata(esc_td[0]),.sc_tvalid(esc_tv[0]),.sc_tready(esc_tr[0]),.m_axis_tdata(em_td[0]),.m_axis_tvalid(em_tv[0]),.m_axis_tlast(em_tl[0]),.m_axis_tready(em_tr[0]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 1: non-transition, HAS_SHORTCUT=1
    bcresblock_engine #(.C_IN(8),.C_OUT(8),.H_IN(20),.H_OUT(20),.W(W),.STRIDE_H(1),.DILATION(1),.HAS_TRANSITION(0),.HAS_SHORTCUT(1),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(1024)) u_e1(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[1]),.s_axis_tvalid(es_tv[1]),.s_axis_tlast(es_tl[1]),.s_axis_tready(es_tr[1]),.sc_tdata(esc_td[1]),.sc_tvalid(esc_tv[1]),.sc_tready(esc_tr[1]),.m_axis_tdata(em_td[1]),.m_axis_tvalid(em_tv[1]),.m_axis_tlast(em_tl[1]),.m_axis_tready(em_tr[1]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 2: transition, NO shortcut
    bcresblock_engine #(.C_IN(8),.C_OUT(12),.H_IN(20),.H_OUT(10),.W(W),.STRIDE_H(2),.DILATION(2),.HAS_TRANSITION(1),.HAS_SHORTCUT(0),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048)) u_e2(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[2]),.s_axis_tvalid(es_tv[2]),.s_axis_tlast(es_tl[2]),.s_axis_tready(es_tr[2]),.sc_tdata(esc_td[2]),.sc_tvalid(esc_tv[2]),.sc_tready(esc_tr[2]),.m_axis_tdata(em_td[2]),.m_axis_tvalid(em_tv[2]),.m_axis_tlast(em_tl[2]),.m_axis_tready(em_tr[2]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 3: non-transition, HAS_SHORTCUT=1
    bcresblock_engine #(.C_IN(12),.C_OUT(12),.H_IN(10),.H_OUT(10),.W(W),.STRIDE_H(1),.DILATION(2),.HAS_TRANSITION(0),.HAS_SHORTCUT(1),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048)) u_e3(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[3]),.s_axis_tvalid(es_tv[3]),.s_axis_tlast(es_tl[3]),.s_axis_tready(es_tr[3]),.sc_tdata(esc_td[3]),.sc_tvalid(esc_tv[3]),.sc_tready(esc_tr[3]),.m_axis_tdata(em_td[3]),.m_axis_tvalid(em_tv[3]),.m_axis_tlast(em_tl[3]),.m_axis_tready(em_tr[3]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 4: transition, NO shortcut
    bcresblock_engine #(.C_IN(12),.C_OUT(16),.H_IN(10),.H_OUT(5),.W(W),.STRIDE_H(2),.DILATION(4),.HAS_TRANSITION(1),.HAS_SHORTCUT(0),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048),.USE_SMALL_BRAM(1)) u_e4(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[4]),.s_axis_tvalid(es_tv[4]),.s_axis_tlast(es_tl[4]),.s_axis_tready(es_tr[4]),.sc_tdata(esc_td[4]),.sc_tvalid(esc_tv[4]),.sc_tready(esc_tr[4]),.m_axis_tdata(em_td[4]),.m_axis_tvalid(em_tv[4]),.m_axis_tlast(em_tl[4]),.m_axis_tready(em_tr[4]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 5: non-transition, HAS_SHORTCUT=1
    bcresblock_engine #(.C_IN(16),.C_OUT(16),.H_IN(5),.H_OUT(5),.W(W),.STRIDE_H(1),.DILATION(4),.HAS_TRANSITION(0),.HAS_SHORTCUT(1),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048),.USE_SMALL_BRAM(1)) u_e5(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[5]),.s_axis_tvalid(es_tv[5]),.s_axis_tlast(es_tl[5]),.s_axis_tready(es_tr[5]),.sc_tdata(esc_td[5]),.sc_tvalid(esc_tv[5]),.sc_tready(esc_tr[5]),.m_axis_tdata(em_td[5]),.m_axis_tvalid(em_tv[5]),.m_axis_tlast(em_tl[5]),.m_axis_tready(em_tr[5]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 6: transition, NO shortcut
    bcresblock_engine #(.C_IN(16),.C_OUT(20),.H_IN(5),.H_OUT(5),.W(W),.STRIDE_H(1),.DILATION(8),.HAS_TRANSITION(1),.HAS_SHORTCUT(0),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048)) u_e6(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[6]),.s_axis_tvalid(es_tv[6]),.s_axis_tlast(es_tl[6]),.s_axis_tready(es_tr[6]),.sc_tdata(esc_td[6]),.sc_tvalid(esc_tv[6]),.sc_tready(esc_tr[6]),.m_axis_tdata(em_td[6]),.m_axis_tvalid(em_tv[6]),.m_axis_tlast(em_tl[6]),.m_axis_tready(em_tr[6]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));
    // Engine 7: non-transition, HAS_SHORTCUT=1
    bcresblock_engine #(.C_IN(20),.C_OUT(20),.H_IN(5),.H_OUT(5),.W(W),.STRIDE_H(1),.DILATION(8),.HAS_TRANSITION(0),.HAS_SHORTCUT(1),.SSN_GROUPS(5),.PAD_H(1),.KERNEL_H(3),.FIFO_DEPTH(2048)) u_e7(.aclk(aclk),.aresetn(aresetn),.s_axis_tdata(es_td[7]),.s_axis_tvalid(es_tv[7]),.s_axis_tlast(es_tl[7]),.s_axis_tready(es_tr[7]),.sc_tdata(esc_td[7]),.sc_tvalid(esc_tv[7]),.sc_tready(esc_tr[7]),.m_axis_tdata(em_td[7]),.m_axis_tvalid(em_tv[7]),.m_axis_tlast(em_tl[7]),.m_axis_tready(em_tr[7]),.trans_w_offset(otw),.trans_bn_offset(otb[7:0]),.dw_w_offset(odw),.dw_ssn_offset(oss),.dw1d_w_offset(od1w),.dw1d_bn_offset(od1b),.pw_w_offset(opw),.pw_shift(opws));

    // ===============================================================
    // Engine mux
    // ===============================================================
    wire [3:0] eid = eng_of(block_id);
    wire feeding  = (state == S_FEED);
    wire draining = (state == S_FEED || state == S_DRAIN);

    reg  [23:0] feed_tdata;
    reg         feed_tvalid, feed_tlast;
    reg         feed_tready_r;
    always @(*) begin
        feed_tready_r = 0;
        if (feeding) case(eid)
            0: feed_tready_r = es_tr[0]; 1: feed_tready_r = es_tr[1];
            2: feed_tready_r = es_tr[2]; 3: feed_tready_r = es_tr[3];
            4: feed_tready_r = es_tr[4]; 5: feed_tready_r = es_tr[5];
            6: feed_tready_r = es_tr[6]; 7: feed_tready_r = es_tr[7];
            default: feed_tready_r = 0;
        endcase
    end
    wire feed_tready = feed_tready_r;

    // Shortcut ready from active engine
    reg sc_tready_r;
    always @(*) begin
        sc_tready_r = 0;
        if (draining) case(eid)
            0: sc_tready_r = esc_tr[0]; 1: sc_tready_r = esc_tr[1];
            2: sc_tready_r = esc_tr[2]; 3: sc_tready_r = esc_tr[3];
            4: sc_tready_r = esc_tr[4]; 5: sc_tready_r = esc_tr[5];
            6: sc_tready_r = esc_tr[6]; 7: sc_tready_r = esc_tr[7];
            default: sc_tready_r = 0;
        endcase
    end
    assign sc_feed_ready = sc_tready_r;

    genvar gi;
    generate for (gi=0; gi<8; gi=gi+1) begin : EMUX
        assign es_td[gi]  = feed_tdata;
        assign es_tv[gi]  = feeding && (eid == gi) ? feed_tvalid : 1'b0;
        assign es_tl[gi]  = feeding && (eid == gi) ? feed_tlast  : 1'b0;
        assign em_tr[gi]  = draining && (eid == gi) ? 1'b1 : 1'b0;
        assign esc_td[gi] = sc_feed_data;
        assign esc_tv[gi] = draining && (eid == gi) ? sc_feed_valid : 1'b0;
    end endgenerate

    // ===============================================================
    // BRAM read: feed (S_FEED) + shortcut (S_DRAIN) + output (S_OUTPUT)
    // ===============================================================
    reg [15:0] rd_cnt, rd_total;
    reg        rd_pipe;
    wire [23:0] src_data = buf_sel ? bram_b_rd : bram_a_rd;

    // Shortcut reader: reads from SAME source BRAM during S_DRAIN
    reg [15:0] sc_rd_cnt;
    reg        sc_rd_pipe;
    reg        sc_rd_active;

    // BRAM read port mux: feed OR shortcut OR output
    always @(*) begin
        bram_a_ra = 0; bram_a_re = 0;
        bram_b_ra = 0; bram_b_re = 0;

        if (feeding && !rd_pipe && rd_cnt < rd_total) begin
            // Feed reader
            if (!buf_sel) begin bram_a_ra = rd_cnt[14:0]; bram_a_re = 1; end
            else          begin bram_b_ra = rd_cnt[14:0]; bram_b_re = 1; end
        end else if ((state == S_FEED || state == S_DRAIN) && sc_rd_active && !sc_rd_pipe) begin
            // Shortcut reader (same source BRAM)
            if (!buf_sel) begin bram_a_ra = sc_rd_cnt[14:0]; bram_a_re = 1; end
            else          begin bram_b_ra = sc_rd_cnt[14:0]; bram_b_re = 1; end
        end else if (state == S_OUTPUT && !rd_pipe && rd_cnt < rd_total) begin
            // Output reader
            if (!buf_sel) begin bram_a_ra = rd_cnt[14:0]; bram_a_re = 1; end
            else          begin bram_b_ra = rd_cnt[14:0]; bram_b_re = 1; end
        end
    end

    // Output port
    assign m_axis_tdata  = (state == S_OUTPUT) ? feed_tdata  : 24'd0;
    assign m_axis_tvalid = (state == S_OUTPUT) ? feed_tvalid : 1'b0;
    assign m_axis_tlast  = (state == S_OUTPUT) ? feed_tlast  : 1'b0;

    // ===============================================================
    // Drain: write engine output to dest BRAM
    // ===============================================================
    reg [15:0] wr_cnt, wr_target;
    reg        wr_done;
    reg [23:0] act_m_td; reg act_m_tv, act_m_tl;
    always @(*) begin
        act_m_td = 0; act_m_tv = 0; act_m_tl = 0;
        case(eid)
            0: begin act_m_td=em_td[0]; act_m_tv=em_tv[0]; act_m_tl=em_tl[0]; end
            1: begin act_m_td=em_td[1]; act_m_tv=em_tv[1]; act_m_tl=em_tl[1]; end
            2: begin act_m_td=em_td[2]; act_m_tv=em_tv[2]; act_m_tl=em_tl[2]; end
            3: begin act_m_td=em_td[3]; act_m_tv=em_tv[3]; act_m_tl=em_tl[3]; end
            4: begin act_m_td=em_td[4]; act_m_tv=em_tv[4]; act_m_tl=em_tl[4]; end
            5: begin act_m_td=em_td[5]; act_m_tv=em_tv[5]; act_m_tl=em_tl[5]; end
            6: begin act_m_td=em_td[6]; act_m_tv=em_tv[6]; act_m_tl=em_tl[6]; end
            7: begin act_m_td=em_td[7]; act_m_tv=em_tv[7]; act_m_tl=em_tl[7]; end
        endcase
    end

    always @(*) begin
        bram_a_wa = 0; bram_a_we = 0; bram_a_wd = 0;
        bram_b_wa = 0; bram_b_we = 0; bram_b_wd = 0;
        if (state == S_LOAD && s_axis_tvalid && s_axis_tready) begin
            bram_a_we = 1; bram_a_wa = ld_cnt[14:0]; bram_a_wd = s_axis_tdata;
        end else if (draining && act_m_tv) begin
            if (buf_sel) begin bram_a_we = 1; bram_a_wa = wr_cnt[14:0]; bram_a_wd = act_m_td; end
            else         begin bram_b_we = 1; bram_b_wa = wr_cnt[14:0]; bram_b_wd = act_m_td; end
        end
    end

    // ===============================================================
    // Offset LUT
    // ===============================================================
    always @(*) begin
        case (block_id)
            0:  begin otw=0;   otb=0;  odw=0;   oss=0;   od1w=0;   od1b=0;  opw=0;    opws=9; end
            1:  begin otw=128; otb=8;  odw=24;  oss=40;  od1w=24;  od1b=8;  opw=64;   opws=9; end
            2:  begin otw=128; otb=8;  odw=48;  oss=80;  od1w=48;  od1b=16; opw=128;  opws=9; end
            3:  begin otw=224; otb=20; odw=84;  oss=140; od1w=84;  od1b=28; opw=272;  opws=9; end
            4:  begin otw=224; otb=20; odw=120; oss=200; od1w=120; od1b=40; opw=416;  opws=8; end
            5:  begin otw=416; otb=36; odw=168; oss=280; od1w=168; od1b=56; opw=672;  opws=9; end
            6:  begin otw=416; otb=36; odw=216; oss=360; od1w=216; od1b=72; opw=928;  opws=9; end
            7:  begin otw=416; otb=36; odw=264; oss=440; od1w=264; od1b=88; opw=1184; opws=8; end
            8:  begin otw=416; otb=36; odw=312; oss=520; od1w=312; od1b=104;opw=1440; opws=8; end
            9:  begin otw=736; otb=56; odw=372; oss=620; od1w=372; od1b=124;opw=1840; opws=8; end
            10: begin otw=736; otb=56; odw=432; oss=720; od1w=432; od1b=144;opw=2240; opws=8; end
            11: begin otw=736; otb=56; odw=492; oss=820; od1w=492; od1b=164;opw=2640; opws=8; end
            default: begin otw=0;otb=0;odw=0;oss=0;od1w=0;od1b=0;opw=0;opws=9; end
        endcase
    end

    // ===============================================================
    // Load
    // ===============================================================
    reg [15:0] ld_cnt;
    assign s_axis_tready = (state == S_LOAD);

    // ===============================================================
    // Main FSM
    // ===============================================================
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            state <= S_IDLE; block_id <= 0; buf_sel <= 0;
            ld_cnt <= 0; wr_cnt <= 0; wr_target <= 0; wr_done <= 0;
            feed_tdata <= 0; feed_tvalid <= 0; feed_tlast <= 0;
            rd_cnt <= 0; rd_pipe <= 0; rd_total <= 0;
            sc_feed_data <= 0; sc_feed_valid <= 0;
            sc_rd_cnt <= 0; sc_rd_pipe <= 0; sc_rd_active <= 0;
        end else begin
            // Default: clear feed valid on handshake
            if (feeding && feed_tvalid && feed_tready)
                begin feed_tvalid <= 0; feed_tlast <= 0; end
            if (state == S_OUTPUT && feed_tvalid && m_axis_tready)
                begin feed_tvalid <= 0; feed_tlast <= 0; end

            // Default: clear sc_feed_valid on handshake
            if (sc_feed_valid && sc_feed_ready)
                sc_feed_valid <= 0;

            // BRAM feed reader (S_FEED and S_OUTPUT)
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

            // Shortcut BRAM reader (S_FEED/S_DRAIN, only when feed reader idle)
            // Activates when sc_tready pulses from active engine
            if (sc_rd_active && (state == S_FEED || state == S_DRAIN)) begin
                // Only read when feed reader is NOT using the port
                if (!(feeding && !rd_pipe && rd_cnt < rd_total)) begin
                    if (!sc_rd_pipe) begin
                        sc_rd_pipe <= 1;
                    end else if (!sc_feed_valid || sc_feed_ready) begin
                        sc_feed_data  <= src_data;
                        sc_feed_valid <= 1;
                        sc_rd_cnt     <= sc_rd_cnt + 1;
                        sc_rd_pipe    <= 0;
                        if (sc_rd_cnt + 1 >= fmap_in(block_id))
                            sc_rd_active <= 0;
                    end
                end
            end

            case (state)
                S_IDLE: begin
                    ld_cnt <= 0; block_id <= 0; buf_sel <= 0;
                    state <= S_LOAD;
                end

                S_LOAD: begin
                    if (s_axis_tvalid && s_axis_tready) begin
                        ld_cnt <= ld_cnt + 1;
                        if (s_axis_tlast) state <= S_START_BLK;
                    end
                end

                S_START_BLK: begin
                    rd_cnt    <= 0;
                    rd_total  <= fmap_in(block_id);
                    rd_pipe   <= 0;
                    wr_cnt    <= 0;
                    wr_target <= fmap_out(block_id);
                    wr_done   <= 0;
                    // Initialize shortcut reader for non-transition blocks
                    sc_rd_cnt    <= 0;
                    sc_rd_pipe   <= 0;
                    sc_rd_active <= has_sc(block_id);
                    sc_feed_valid <= 0;
                    state     <= S_FEED;
                end

                S_FEED: begin
                    if (act_m_tv) begin
                        // synthesis translate_off
                        if (wr_cnt < 8)
                            $display("[BLK%0d WR%0d] %0d", block_id, wr_cnt, $signed(act_m_td));
                        // synthesis translate_on
                        wr_cnt <= wr_cnt + 1;
                        if (wr_cnt + 1 >= wr_target) wr_done <= 1;
                    end
                    if (wr_done) begin
                        state <= S_NEXT;
                    end else if (rd_cnt >= rd_total && !feed_tvalid) begin
                        state <= S_DRAIN;
                    end
                end

                S_DRAIN: begin
                    if (act_m_tv) begin
                        // synthesis translate_off
                        if (wr_cnt < 8)
                            $display("[BLK%0d WR%0d] %0d", block_id, wr_cnt, $signed(act_m_td));
                        // synthesis translate_on
                        wr_cnt <= wr_cnt + 1;
                        if (wr_cnt + 1 >= wr_target) wr_done <= 1;
                    end
                    if (wr_done) state <= S_NEXT;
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
                    if (rd_cnt >= rd_total && !feed_tvalid) state <= S_DONE;
                end

                S_DONE: ;
            endcase
        end
    end

    // ===============================================================
    // Watchdog
    // ===============================================================
    reg [19:0] watchdog; reg [15:0] last_wr_cnt;
    // synthesis translate_off
    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin watchdog <= 0; last_wr_cnt <= 0;
        end else if (state == S_FEED || state == S_DRAIN) begin
            if (wr_cnt != last_wr_cnt) begin last_wr_cnt <= wr_cnt; watchdog <= 0;
            end else begin
                watchdog <= watchdog + 1;
                if (watchdog == 500000) begin
                    $display("[WD %0t] blk=%0d st=%0d eid=%0d rd=%0d/%0d wr=%0d sc_act=%b sc_cnt=%0d sc_v=%b sc_r=%b",
                        $time, block_id, state, eid, rd_cnt, rd_total, wr_cnt,
                        sc_rd_active, sc_rd_cnt, sc_feed_valid, sc_feed_ready);
                    watchdog <= 0;
                end
            end
        end else begin watchdog <= 0; last_wr_cnt <= 0; end
    end
    // synthesis translate_on

    // ===============================================================
    // BRAMs
    // ===============================================================
    body_fmap_bram u_ba(.clka(aclk),.ena(1'b1),.wea({1{bram_a_we}}),.addra(bram_a_wa),.dina(bram_a_wd),.clkb(aclk),.enb(bram_a_re),.addrb(bram_a_ra),.doutb(bram_a_rd));
    body_fmap_bram u_bb(.clka(aclk),.ena(1'b1),.wea({1{bram_b_we}}),.addra(bram_b_wa),.dina(bram_b_wd),.clkb(aclk),.enb(bram_b_re),.addrb(bram_b_ra),.doutb(bram_b_rd));

endmodule
