`timescale 1ns / 1ps

module tb_header_conv2d_v2();

    // ===============================================================
    // 1. Signal Declarations
    // ===============================================================
    reg aclk;
    reg aresetn;

    reg  [31:0] s_axis_tdata;
    reg         s_axis_tvalid;
    reg         s_axis_tlast;
    wire        s_axis_tready;

    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid;
    wire        m_axis_tlast;
    reg         m_axis_tready;

    integer i;
    integer output_file;
    integer out_cnt;

    localparam TOTAL_INPUT  = 4040;
    localparam TOTAL_OUTPUT = 32320;
    localparam OUT_WIDTH    = 24;

    // Test data
    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [OUT_WIDTH-1:0] expected [0:TOTAL_OUTPUT-1];

    // ===============================================================
    // 2. DUT
    // ===============================================================
    header_conv2d_v2 u_dut (
        .aclk           (aclk),
        .aresetn        (aresetn),
        .s_axis_tdata   (s_axis_tdata),
        .s_axis_tvalid  (s_axis_tvalid),
        .s_axis_tlast   (s_axis_tlast),
        .s_axis_tready  (s_axis_tready),
        .m_axis_tdata   (m_axis_tdata),
        .m_axis_tvalid  (m_axis_tvalid),
        .m_axis_tlast   (m_axis_tlast),
        .m_axis_tready  (m_axis_tready)
    );

    // ===============================================================
    // 3. Clock (100MHz)
    // ===============================================================
    initial begin
        aclk = 0;
        forever #5 aclk = ~aclk;
    end

    // ===============================================================
    // 4. Stimulus (Drive with #1 delay)
    // ===============================================================
    initial begin
        aresetn = 0;
        s_axis_tdata  = 0;
        s_axis_tvalid = 0;
        s_axis_tlast  = 0;
        m_axis_tready = 0;

        output_file = $fopen("test_actual_output.hex", "w");

        $readmemh("header_v2_test_input.hex", input_data);
        $readmemh("header_v2_test_expected.hex", expected);

        #100;
        aresetn = 1;
        #20;

        $display("============================================================");
        $display("  Header Conv2D v2 Testbench (parallelism=2, IP version)");
        $display("============================================================");

        $display("[Time %t] Sending Input Data...", $time);

        @(posedge aclk);
        #1;

        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i];

            if (i == TOTAL_INPUT - 1) s_axis_tlast = 1;
            else                      s_axis_tlast = 0;

            while (s_axis_tready == 0) begin
                @(posedge aclk);
                #1;
            end

            @(posedge aclk);
            #1;
        end

        s_axis_tvalid = 0;
        s_axis_tlast  = 0;
        $display("[Time %t] Input Data Transmission Completed.", $time);

        #50000000;
        $display("Error: Timeout!");
        $fclose(output_file);
        $finish;
    end

    // ===============================================================
    // 5. Downstream ready (always accept)
    // ===============================================================
    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tready <= 0;
        end else begin
            #1;
            m_axis_tready <= 1;
        end
    end

    // ===============================================================
    // 6. Output Monitor (Sample with #2 delay)
    // ===============================================================
    reg signed [OUT_WIDTH-1:0] got_val;
    integer err_cnt;

    initial begin
        out_cnt = 0;
        err_cnt = 0;
    end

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

            if (out_cnt < 32 || out_cnt % 5000 == 0)
                $display("[RX] %0d / %0d : got=%0d exp=%0d %s",
                         out_cnt, TOTAL_OUTPUT, got_val, expected[out_cnt],
                         (got_val == expected[out_cnt]) ? "OK" : "MISMATCH");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[Time %0t] TLAST Detected. Total outputs: %0d", $time, out_cnt);
                if (err_cnt == 0)
                    $display("  >>> PASS <<< All %0d values match!", out_cnt);
                else
                    $display("  >>> FAIL <<< %0d / %0d mismatches", err_cnt, out_cnt);
                $display("============================================================");
                $fclose(output_file);
                $finish;
            end
        end
    end

    // Debug: trace accumulator for ow=1 oh=0 region
    always @(posedge aclk) begin
        #2;
        if (u_dut.pipe_valid[4]) begin
            // Only print for first few rounds of ow=1 (roughly output 320..480)
            if (out_cnt >= 310 && out_cnt < 360) begin
                $display("[P4] T=%0t rnd[4]=%0d lastk=%b lrnd=%b | acc_e=%0d sa0=%0d sa1=%0d | acc_o=%0d sb0=%0d sb1=%0d",
                    $time, u_dut.pipe_round[4], u_dut.pipe_last_k[4], u_dut.pipe_last_round[4],
                    $signed(u_dut.acc_e), $signed(u_dut.signed_a0), $signed(u_dut.signed_a1),
                    $signed(u_dut.acc_o), $signed(u_dut.signed_b0), $signed(u_dut.signed_b1));
            end
        end
        if (u_dut.bn_buf_valid && out_cnt >= 310 && out_cnt < 360) begin
            $display("[BN] T=%0t buf_e=%0d buf_o=%0d lrnd=%b lpix=%b",
                $time, u_dut.bn_buf_e, u_dut.bn_buf_o,
                u_dut.bn_buf_last_round, u_dut.bn_buf_last_pixel);
        end
    end

endmodule
