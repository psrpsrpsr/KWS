`timescale 1ns / 1ps

module tb_kws_top();

    localparam TOTAL_INPUT  = 40 * 101;  // 4040
    localparam TOTAL_OUTPUT = 12;
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;
    localparam TOLERANCE = 50;

    reg         aclk, aresetn;
    reg  [31:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    kws_top #(.W(101)) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [DATA_W-1:0] expected [0:TOTAL_OUTPUT-1];
    integer i, out_cnt, err_cnt;

    initial begin
        $readmemh("kws_real_audio_input.hex", input_data);
        $readmemh("kws_real_audio_expected.hex", expected);
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;

        #100; aresetn = 1; #20;

        $display("============================================================");
        $display("  KWS Top System-Level Testbench");
        $display("  Input: %0d (40x101 log-mel)  Output: %0d logits", TOTAL_INPUT, TOTAL_OUTPUT);
        $display("============================================================");

        @(posedge aclk); #1;

        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i];
            s_axis_tlast  = (i == TOTAL_INPUT - 1);
            while (s_axis_tready == 0) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[%0t] All %0d inputs sent.", $time, TOTAL_INPUT);

        // Progress monitor
        repeat (500) begin
            #50000000;
            $display("[PROGRESS %0t] body.state=%0d body.block_id=%0d out_cnt=%0d",
                $time, u_dut.u_body.state, u_dut.u_body.block_id, out_cnt);
        end
        $display("Error: Global timeout!");
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    reg signed [DATA_W-1:0] got_val;
    integer abs_diff;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_axis_tvalid && m_axis_tready) begin
            got_val = $signed(m_axis_tdata);
            abs_diff = (got_val > expected[out_cnt]) ?
                       (got_val - expected[out_cnt]) : (expected[out_cnt] - got_val);

            if (abs_diff > TOLERANCE) begin
                $display("  FAIL [%0d]: exp=%0d got=%0d diff=%0d (>%0d)", out_cnt, expected[out_cnt], got_val, abs_diff, TOLERANCE);
                err_cnt = err_cnt + 1;
            end
            $display("[RX] %0d/%0d: got=%0d exp=%0d diff=%0d %s",
                out_cnt, TOTAL_OUTPUT, got_val, expected[out_cnt], abs_diff,
                (abs_diff <= TOLERANCE) ? "OK" : "FAIL");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[%0t] TLAST. Total outputs: %0d", $time, out_cnt);
                if (err_cnt == 0) $display("  >>> PASS <<< All %0d/%0d within tolerance=%0d", out_cnt, TOTAL_OUTPUT, TOLERANCE);
                else              $display("  >>> FAIL <<< %0d/%0d exceed tolerance=%0d", err_cnt, out_cnt, TOLERANCE);
                $display("============================================================");
                $finish;
            end
        end
    end

endmodule
