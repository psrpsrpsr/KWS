`timescale 1ns / 1ps
// ============================================================================
// tb_power_spectrum_v2.v
// Standalone testbench for power_spectrum_v2 module.
// Feeds 257 FFT bins (one frame), checks output against expected.
// ============================================================================

module tb_power_spectrum_v2();

    localparam NUM_BINS   = 257;
    localparam CLK_PERIOD = 10;
    localparam TOLERANCE  = 1;  // allow ±1 due to rounding

    reg clk, rstn;

    // DUT signals
    reg  [63:0] s_axis_tdata;
    reg         s_axis_tvalid;
    reg         s_axis_tlast;
    wire [31:0] m_axis_tdata;
    wire        m_axis_tvalid;
    wire        m_axis_tlast;

    // Test data
    reg [63:0] fft_input [0:NUM_BINS-1];
    reg [31:0] expected  [0:NUM_BINS-1];

    // Output capture
    integer out_cnt;
    integer pass_cnt, fail_cnt;
    reg [31:0] got;

    // DUT
    power_spectrum_v2 #(.POST_SHIFT(5)) u_dut (
        .aclk          (clk),
        .aresetn       (rstn),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tlast  (s_axis_tlast),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tlast  (m_axis_tlast)
    );

    // Clock
    initial begin clk = 0; forever #(CLK_PERIOD/2) clk = ~clk; end

    // Main test
    initial begin
        $readmemh("E:/vivado_pj/KWS/KWS_serial/scripts/ps_test_fft_input.hex", fft_input);
        $readmemh("E:/vivado_pj/KWS/KWS_serial/scripts/ps_test_expected.hex", expected);

        rstn = 0;
        s_axis_tvalid = 0;
        s_axis_tdata  = 0;
        s_axis_tlast  = 0;
        out_cnt = 0;
        pass_cnt = 0;
        fail_cnt = 0;

        #100; rstn = 1; #100;

        // Send idle cycles first (ensure no x propagation)
        repeat(10) @(posedge clk);

        // Send 257 FFT bins
        $display("[TB] Sending %0d FFT bins...", NUM_BINS);
        send_fft_frame();

        // Wait for all outputs
        wait(out_cnt == NUM_BINS);
        #100;

        $display("============================================");
        $display("  power_spectrum_v2 Test Results");
        $display("  PASS: %0d / %0d", pass_cnt, NUM_BINS);
        $display("  FAIL: %0d / %0d", fail_cnt, NUM_BINS);
        if (fail_cnt == 0)
            $display("  >>> ALL PASS <<<");
        else
            $display("  >>> SOME FAILURES <<<");
        $display("============================================");
        $finish;
    end

    // Send task
    task send_fft_frame;
        integer i;
        begin
            for (i = 0; i < NUM_BINS; i = i + 1) begin
                @(posedge clk); #1;
                s_axis_tvalid = 1;
                s_axis_tdata  = fft_input[i];
                s_axis_tlast  = (i == NUM_BINS - 1);
            end
            @(posedge clk); #1;
            s_axis_tvalid = 0;
            s_axis_tdata  = 0;
            s_axis_tlast  = 0;
        end
    endtask

    // Output checker
    always @(posedge clk) begin
        #2;
        if (m_axis_tvalid) begin
            got = m_axis_tdata;
            if (out_cnt < NUM_BINS) begin
                if (got == expected[out_cnt] ||
                    (got > expected[out_cnt] && got - expected[out_cnt] <= TOLERANCE) ||
                    (got < expected[out_cnt] && expected[out_cnt] - got <= TOLERANCE)) begin
                    pass_cnt = pass_cnt + 1;
                    if (out_cnt < 10)
                        $display("[OK] bin[%0d]: got=%0d exp=%0d", out_cnt, got, expected[out_cnt]);
                end else begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] bin[%0d]: got=%0d exp=%0d diff=%0d",
                             out_cnt, got, expected[out_cnt],
                             (got > expected[out_cnt]) ? got - expected[out_cnt] : expected[out_cnt] - got);
                end
            end
            out_cnt = out_cnt + 1;
        end
    end

    // Watchdog
    initial begin
        #500000;
        $display("[WDOG] Timeout! out_cnt=%0d", out_cnt);
        $finish;
    end

endmodule
