`timescale 1ns / 1ps
// ============================================================================
// tb_i2s_mic_rx.v
// Self-checking unit test for i2s_mic_rx (BURST_WORDS overridden to 16).
//
// A behavioral WM8731-ADC model transmits standard I2S (MSB-first, 1-BCLK
// delay after each LRCK edge, data changes on BCLK falling edge + ~10 ns
// propagation delay). Pattern: left = 0x1100+k, right = 0xA200+k (negative,
// exercises sign extension), k = frame counter free-running from power-up.
// The DUT may start capture at any frame, so checks are relative to the k0
// recovered from the first captured word.
//
// Checks:
//   1. burst 1: word order L,R,L,R..., frame continuity, sign extension
//   2. burst 1: tlast exactly on word 15
//   3. burst 2 re-arms after record_en 0->1 and starts on a LEFT slot
//   4. burst 2: no data lost under intermittent tready back-pressure
//   5. busy envelope correct, overflow_sticky never set
// ============================================================================

module tb_i2s_mic_rx;

    localparam BURST_WORDS = 16;

    // Clocks: 12.288 MHz (81.38 ns) and 100 MHz
    reg clk12 = 0;
    reg aclk  = 0;
    always #40.69 clk12 = ~clk12;
    always #5     aclk  = ~aclk;

    reg rstn_12m  = 0;
    reg aresetn   = 0;
    reg record_en = 0;
    reg tready    = 1;

    wire        bclk, lrclk;
    wire        busy, overflow_sticky;
    wire [31:0] tdata;
    wire        tvalid, tlast;

    reg sdata_r = 0;

    i2s_mic_rx #(.BURST_WORDS(BURST_WORDS)) dut (
        .clk_12m         (clk12),
        .rstn_12m        (rstn_12m),
        .i2s_bclk        (bclk),
        .i2s_lrclk       (lrclk),
        .i2s_adcdat      (sdata_r),
        .record_en       (record_en),
        .busy            (busy),
        .overflow_sticky (overflow_sticky),
        .m_axis_aclk     (aclk),
        .m_axis_aresetn  (aresetn),
        .m_axis_tdata    (tdata),
        .m_axis_tvalid   (tvalid),
        .m_axis_tready   (tready),
        .m_axis_tlast    (tlast)
    );

    // ------------------------------------------------------------------
    // Behavioral WM8731 ADC (I2S slave transmitter)
    // ------------------------------------------------------------------
    reg        lrclk_d = 0;
    integer    cellidx = 0;
    reg [15:0] tx_word = 0;
    reg [15:0] frame_k = 0;

    always @(negedge bclk) begin
        #1; // let LRCK settle (real codec sees clean edges)
        if (lrclk !== lrclk_d) begin
            cellidx = 0;
            lrclk_d = lrclk;
            if (lrclk == 1'b0) begin
                frame_k = frame_k + 16'd1;       // new frame starts on left
                tx_word = 16'h1100 + frame_k;
            end else begin
                tx_word = 16'hA200 + frame_k;    // negative: sign-ext test
            end
        end else begin
            cellidx = cellidx + 1;
        end
        #9; // codec output propagation delay
        if (cellidx >= 1 && cellidx <= 16) sdata_r = tx_word[16 - cellidx];
        else                               sdata_r = 1'b0;
    end

    // ------------------------------------------------------------------
    // AXIS capture
    // ------------------------------------------------------------------
    reg [31:0] rx_word [0:BURST_WORDS-1];
    reg [15:0] rx_last_pos;      // word index where tlast was seen (bitmap-ish)
    integer    rx_cnt = 0;
    integer    tlast_at = -1;

    always @(posedge aclk) begin
        if (tvalid && tready) begin
            if (rx_cnt < BURST_WORDS) rx_word[rx_cnt] = tdata;
            if (tlast) tlast_at = rx_cnt;
            rx_cnt = rx_cnt + 1;
        end
    end

    // ------------------------------------------------------------------
    // Expected-sequence checker (relative to recovered k0)
    // ------------------------------------------------------------------
    integer errors;
    integer pass_cnt = 0;
    integer fail_cnt = 0;

    task check_burst(input integer check_id);
        reg [15:0] k0;
        reg [15:0] exp16;
        reg [31:0] exp32;
        integer i;
        begin
            errors = 0;
            // word 0 must be a LEFT slot (0x11 in the high byte)
            if (rx_word[0][15:8] !== 8'h11) begin
                $display("  [ERR] word0 not a left slot: %h", rx_word[0]);
                errors = errors + 1;
            end
            k0 = rx_word[0][15:0] - 16'h1100;
            for (i = 0; i < BURST_WORDS; i = i + 1) begin
                if (i[0] == 1'b0) exp16 = 16'h1100 + k0 + i/2;
                else              exp16 = 16'hA200 + k0 + i/2;
                exp32 = {{16{exp16[15]}}, exp16};
                if (rx_word[i] !== exp32) begin
                    $display("  [ERR] word %0d: got %h expected %h", i, rx_word[i], exp32);
                    errors = errors + 1;
                end
            end
            if (errors == 0) begin
                $display("CHECK %0d PASS: sequence/continuity/sign-extension", check_id);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("CHECK %0d FAIL: %0d errors", check_id, errors);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    task check_simple(input integer check_id, input cond, input [511:0] msg);
        begin
            if (cond) begin
                $display("CHECK %0d PASS: %0s", check_id, msg);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("CHECK %0d FAIL: %0s", check_id, msg);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // ------------------------------------------------------------------
    // Back-pressure generator: phase 0 = always ready; phase 1 = stall 15
    // aclk cycles after every accepted beat (plus a long initial stall).
    // ------------------------------------------------------------------
    integer bp_phase = 0;
    integer j;
    always @(posedge aclk) begin
        if (bp_phase == 1 && tvalid && tready) begin
            #1 tready = 0;
            for (j = 0; j < 15; j = j + 1) @(posedge aclk);
            #1 tready = 1;
        end
    end

    // ------------------------------------------------------------------
    // Main sequence
    // ------------------------------------------------------------------
    reg busy_seen = 0;
    always @(posedge busy) busy_seen = 1;   // latch: busy asserted at least once

    initial begin
        $display("=== tb_i2s_mic_rx ===");
        #200;
        rstn_12m = 1;
        aresetn  = 1;
        #2000;

        // ---------------- burst 1: no back-pressure ----------------
        rx_cnt = 0; tlast_at = -1;
        #3 record_en = 1;
        wait (rx_cnt == BURST_WORDS);
        #5000;

        check_burst(1);                                        // check 1
        check_simple(2, (tlast_at == BURST_WORDS-1),
                     "tlast exactly on final word");           // check 2
        record_en = 0;
        #30000;

        // ---------------- burst 2: with back-pressure ----------------
        bp_phase = 1;
        tready   = 0;                    // start stalled for 5 us
        rx_cnt = 0; tlast_at = -1;
        #3 record_en = 1;
        #5000 tready = 1;
        wait (rx_cnt == BURST_WORDS);
        #5000;

        check_burst(3);                                        // check 3 (re-arm + left start)
        check_simple(4, (tlast_at == BURST_WORDS-1),
                     "no loss under back-pressure (tlast on final word)"); // check 4
        record_en = 0;

        // busy must drop after burst completes; overflow never set
        #30000;
        check_simple(5, (busy_seen && busy == 0 && overflow_sticky == 0),
                     "busy envelope + no overflow");           // check 5

        $display("=== RESULT: %0d/5 PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt == 0) $display("ALL TESTS PASSED");
        else               $display("TEST FAILED");
        $finish;
    end

    // watchdog
    initial begin
        #3_000_000; // 3 ms
        $display("TIMEOUT: rx_cnt=%0d", rx_cnt);
        $display("=== RESULT: %0d/5 PASS (TIMEOUT) ===", pass_cnt);
        $finish;
    end

endmodule
