`timescale 1ns / 1ps
// Test header alone with real audio input
module tb_header_debug();
    localparam TOTAL_IN  = 4040;
    localparam TOTAL_OUT = 32320;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [31:0] s_tdata; reg s_tvalid, s_tlast; wire s_tready;
    wire [23:0] m_tdata; wire m_tvalid, m_tlast; reg m_tready;

    header_conv2d_v2 u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_tdata), .s_axis_tvalid(s_tvalid),
        .s_axis_tlast(s_tlast), .s_axis_tready(s_tready),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid),
        .m_axis_tlast(m_tlast), .m_axis_tready(m_tready)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [31:0] inp [0:TOTAL_IN-1];
    reg signed [23:0] exp_out [0:TOTAL_OUT-1];
    integer i, out_cnt, err_cnt;

    initial begin
        $readmemh("dbg_header_input.hex", inp);
        $readmemh("dbg_header_expected.hex", exp_out);
    end

    initial begin
        aresetn = 0; s_tvalid = 0; s_tlast = 0; s_tdata = 0; m_tready = 0;
        #100; aresetn = 1; #20;
        $display("=== Header Debug Test ===");
        @(posedge aclk); #1;
        for (i = 0; i < TOTAL_IN; i = i + 1) begin
            s_tvalid = 1; s_tdata = inp[i]; s_tlast = (i == TOTAL_IN - 1);
            while (!s_tready) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_tvalid = 0; s_tlast = 0;
        $display("[%0t] Input done.", $time);
        #100000000;
        $display("TIMEOUT: only got %0d/%0d outputs", out_cnt, TOTAL_OUT);
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_tready <= 0;
        else begin #1; m_tready <= 1; end
    end

    reg signed [23:0] got;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_tvalid && m_tready) begin
            got = $signed(m_tdata);
            if (got !== exp_out[out_cnt]) begin
                if (err_cnt < 20)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, exp_out[out_cnt], got);
                err_cnt = err_cnt + 1;
            end
            if (out_cnt < 16 || out_cnt % 5000 == 0)
                $display("[RX %0d] got=%0d exp=%0d %s", out_cnt, got, exp_out[out_cnt],
                    (got == exp_out[out_cnt]) ? "OK" : "MISMATCH");
            out_cnt = out_cnt + 1;
            if (m_tlast) begin
                $display("TLAST at %0d. Errors: %0d/%0d", out_cnt, err_cnt, out_cnt);
                if (err_cnt == 0) $display(">>> HEADER PASS <<<");
                else $display(">>> HEADER FAIL <<<");
                $finish;
            end
        end
    end
endmodule
