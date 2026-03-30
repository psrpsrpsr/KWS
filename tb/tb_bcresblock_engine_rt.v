`timescale 1ns / 1ps

module tb_bcresblock_engine_rt();

    localparam C_IN  = 16;
    localparam C_OUT = 8;
    localparam H_IN  = 20;
    localparam H_OUT = 20;
    localparam W     = 101;
    localparam TOTAL_INPUT  = C_IN * H_IN * W;
    localparam TOTAL_OUTPUT = C_OUT * H_OUT * W;
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    bcresblock_engine_rt #(
        .W(W),
        .HAS_TRANSITION(1),
        .HAS_SHORTCUT(0),
        .FIFO_DEPTH(2048)
    ) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .active_c_in(C_IN), .active_c_out(C_OUT),
        .active_h_in(H_IN), .active_h_out(H_OUT),
        .active_stride_h(1), .active_dilation(1), .active_div_m(16'd3277),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .sc_tdata(24'd0), .sc_tvalid(1'b0), .sc_tready(),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready),
        .trans_w_offset(16'd0), .trans_bn_offset(8'd0),
        .dw_w_offset(10'd0), .dw_ssn_offset(10'd0),
        .dw1d_w_offset(10'd0), .dw1d_bn_offset(8'd0),
        .pw_w_offset(16'd0), .pw_shift(5'd9)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [23:0] input_data [0:TOTAL_INPUT-1];
    reg signed [DATA_W-1:0] expected [0:TOTAL_OUTPUT-1];
    integer i, out_cnt, err_cnt;

    initial begin
        $readmemh("dbg_blk0_input.hex", input_data);
        $readmemh("dbg_blk0_expected.hex", expected);
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;
        #100; aresetn = 1; #20;

        $display("=== BCResBlock RT Debug (Block0 transition) ===");
        @(posedge aclk); #1;
        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i];
            s_axis_tlast  = (i == TOTAL_INPUT - 1);
            while (!s_axis_tready) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[%0t] Input done.", $time);

        #500000000;
        $display("TIMEOUT");
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    reg signed [DATA_W-1:0] got;
    integer trans_cnt, dw_cnt, avg_cnt, dw1d_cnt, pw_cnt;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (u_dut.trans_out_tvalid && u_dut.trans_out_tready && trans_cnt < 8) begin
            $display("[TRANS %0d] %0d", trans_cnt, $signed(u_dut.trans_out_tdata));
            trans_cnt = trans_cnt + 1;
        end
        if (u_dut.dw_out_tvalid && u_dut.dw_out_tready && dw_cnt < 8) begin
            $display("[DW %0d] %0d", dw_cnt, $signed(u_dut.dw_out_tdata));
            dw_cnt = dw_cnt + 1;
        end
        if (u_dut.avg_out_tvalid && u_dut.avg_out_tready && avg_cnt < 8) begin
            $display("[AVG %0d] %0d", avg_cnt, $signed(u_dut.avg_out_tdata));
            avg_cnt = avg_cnt + 1;
        end
        if (u_dut.dw1d_out_tvalid && u_dut.dw1d_out_tready && dw1d_cnt < 8) begin
            $display("[DW1D %0d] %0d", dw1d_cnt, $signed(u_dut.dw1d_out_tdata));
            dw1d_cnt = dw1d_cnt + 1;
        end
        if (u_dut.pw_out_tvalid && u_dut.pw_out_tready && pw_cnt < 8) begin
            $display("[PW %0d] %0d", pw_cnt, $signed(u_dut.pw_out_tdata));
            pw_cnt = pw_cnt + 1;
        end
        if (m_axis_tvalid && m_axis_tready) begin
            got = $signed(m_axis_tdata);
            if (got !== expected[out_cnt]) begin
                if (err_cnt < 40)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, expected[out_cnt], got);
                err_cnt = err_cnt + 1;
            end
            if (out_cnt < 20 || out_cnt % 1000 == 0)
                $display("[RX %0d] got=%0d exp=%0d %s", out_cnt, got, expected[out_cnt],
                         (got == expected[out_cnt]) ? "OK" : "MISMATCH");
            out_cnt = out_cnt + 1;
            if (m_axis_tlast) begin
                $display("TLAST at %0d. Errors: %0d/%0d", out_cnt, err_cnt, out_cnt);
                if (err_cnt == 0) $display(">>> BLOCK0 PASS <<<");
                else $display(">>> BLOCK0 FAIL <<<");
                $finish;
            end
        end
    end

    initial begin
        trans_cnt = 0; dw_cnt = 0; avg_cnt = 0; dw1d_cnt = 0; pw_cnt = 0;
    end

endmodule
