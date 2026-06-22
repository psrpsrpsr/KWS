`timescale 1ns / 1ps

module tb_classifier();

    localparam C_IN  = 20;
    localparam C_OUT = 12;
    localparam H_IN  = 5;
    localparam W     = 101;
    localparam TOTAL_INPUT  = C_IN * H_IN * W;  // 10100
    localparam TOTAL_OUTPUT = C_OUT;             // 12
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    classifier #(
        .C_IN(C_IN), .C_MID(32), .C_OUT(C_OUT), .H_IN(H_IN), .W(W)
    ) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready),
        // standalone: classifier conv1x1 weights/BN ROMs start at address 0
        .conv1x1_rom_offset(16'd0), .conv1x1_bn_offset(8'd0)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [DATA_W-1:0] expected [0:TOTAL_OUTPUT-1];
    integer i, out_cnt, err_cnt;

    initial begin
        $readmemh("cls_test_input.hex", input_data);
        $readmemh("cls_test_expected.hex", expected);
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;

        #100; aresetn = 1; #20;

        $display("============================================================");
        $display("  Classifier Testbench");
        $display("  Input: (%0d,%0d,%0d)=%0d  Output: %0d logits",
                 C_IN, H_IN, W, TOTAL_INPUT, TOTAL_OUTPUT);
        $display("============================================================");

        @(posedge aclk); #1;

        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i][DATA_W-1:0];
            s_axis_tlast  = (i == TOTAL_INPUT - 1);

            while (s_axis_tready == 0) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end

        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[%0t] All %0d inputs sent.", $time, TOTAL_INPUT);

        #100000000;
        $display("Error: Timeout!");
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    reg signed [DATA_W-1:0] got_val;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_axis_tvalid && m_axis_tready) begin
            got_val = $signed(m_axis_tdata);

            if (got_val !== expected[out_cnt]) begin
                $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, expected[out_cnt], got_val);
                err_cnt = err_cnt + 1;
            end

            $display("[RX] %0d/%0d: got=%0d exp=%0d %s",
                out_cnt, TOTAL_OUTPUT, got_val, expected[out_cnt],
                (got_val == expected[out_cnt]) ? "OK" : "MISMATCH");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[%0t] TLAST. Total: %0d", $time, out_cnt);
                if (err_cnt == 0) $display("  >>> PASS <<< All %0d/%0d match!", out_cnt, TOTAL_OUTPUT);
                else              $display("  >>> FAIL <<< %0d/%0d mismatches", err_cnt, out_cnt);
                $display("============================================================");
                $finish;
            end
        end
    end

endmodule
