`timescale 1ns / 1ps

module tb_dw_conv1d_1x3_silu();

    localparam C = 8;
    localparam W = 101;
    localparam DILATION = 1;
    localparam TOTAL_INPUT  = C * W;  // 808
    localparam TOTAL_OUTPUT = C * W;  // 808
    localparam OUT_WIDTH = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    dw_conv1d_1x3_silu #(.C(C), .W(W), .DILATION(DILATION)) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [OUT_WIDTH-1:0] expected [0:TOTAL_OUTPUT-1];
    integer i, out_cnt, err_cnt;
    integer output_file;

    initial begin
        $readmemh("dw1d_test_input.hex", input_data);
        $readmemh("dw1d_test_expected.hex", expected);
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;
        output_file = $fopen("dw1d_actual_output.hex", "w");

        #100; aresetn = 1; #20;

        $display("============================================================");
        $display("  DW Conv1d(1,3) + BN + SiLU Testbench (C=%0d, W=%0d, D=%0d)", C, W, DILATION);
        $display("============================================================");

        @(posedge aclk); #1;

        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i][OUT_WIDTH-1:0];
            if (i == TOTAL_INPUT - 1) s_axis_tlast = 1;
            else                      s_axis_tlast = 0;

            while (s_axis_tready == 0) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[Time %t] Input done.", $time);

        #10000000;
        $display("Error: Timeout!");
        $fclose(output_file);
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    reg signed [OUT_WIDTH-1:0] got_val;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_axis_tvalid && m_axis_tready) begin
            got_val = $signed(m_axis_tdata);
            $fwrite(output_file, "%06x\n", m_axis_tdata);

            if (got_val !== expected[out_cnt]) begin
                if (err_cnt < 50)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, expected[out_cnt], got_val);
                err_cnt = err_cnt + 1;
            end

            if (out_cnt < 8 || out_cnt % 100 == 0)
                $display("[RX] %0d/%0d: got=%0d exp=%0d %s",
                    out_cnt, TOTAL_OUTPUT, got_val, expected[out_cnt],
                    (got_val == expected[out_cnt]) ? "OK" : "MISMATCH");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[Time %0t] TLAST. Total: %0d", $time, out_cnt);
                if (err_cnt == 0) $display("  >>> PASS <<< All %0d match!", out_cnt);
                else              $display("  >>> FAIL <<< %0d/%0d mismatches", err_cnt, out_cnt);
                $display("============================================================");
                $fclose(output_file);
                $finish;
            end
        end
    end

    // Debug: trace state transitions and outputs for first column
    always @(posedge aclk) begin
        #2;
        if (u_dut.out_col == 0) begin
            // Print S_OUT_E and S_OUT_O with the actual data being output
            if (u_dut.state == 3'd4) begin // S_OUT_E
                $display("[OE ] T=%0t rnd=%0d tvalid=%b tready=%b data=%0d silu_e=%0d",
                    $time, u_dut.idx_round, m_axis_tvalid, m_axis_tready,
                    $signed(m_axis_tdata), $signed(u_dut.silu_result_e));
            end
            if (u_dut.state == 3'd5) begin // S_OUT_O
                $display("[OO ] T=%0t rnd=%0d tvalid=%b tready=%b data=%0d silu_o=%0d",
                    $time, u_dut.idx_round, m_axis_tvalid, m_axis_tready,
                    $signed(m_axis_tdata), $signed(u_dut.silu_result_o));
            end
        end
        // Print every output handshake for first 16 values
        if (m_axis_tvalid && m_axis_tready && out_cnt < 16) begin
            $display("[HSK] T=%0t idx=%0d got=%0d exp=%0d %s",
                $time, out_cnt, $signed(m_axis_tdata), expected[out_cnt],
                ($signed(m_axis_tdata) == expected[out_cnt]) ? "OK" : "MISMATCH");
        end
    end

endmodule
