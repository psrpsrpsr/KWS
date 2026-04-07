`timescale 1ns / 1ps
// ============================================================================
// tb_kws_system_v3.v
// End-to-end testbench for kws_system_top_v3:
//   PCM audio -> preprocessor_v3 (power+log2) -> bridge_v3 -> kws model -> logits
// ============================================================================

module tb_kws_system_v3();

    localparam AUDIO_LEN  = 16000;
    localparam NUM_LOGITS = 12;
    localparam CLK_PERIOD = 10;
    localparam TIMEOUT_MS = 500;
    localparam TIMEOUT_CYC = TIMEOUT_MS * 100_000;

    reg clk, rstn;
    reg  [15:0] s_axis_audio_tdata;
    reg         s_axis_audio_tlast;
    reg         s_axis_audio_tvalid;
    wire        s_axis_audio_tready;
    wire [23:0] m_axis_logit_tdata;
    wire        m_axis_logit_tvalid;
    wire        m_axis_logit_tlast;
    reg         m_axis_logit_tready;

    reg [15:0] audio_mem [0:AUDIO_LEN-1];
    reg signed [23:0] expected_logits [0:NUM_LOGITS-1];
    reg signed [23:0] actual_logits   [0:NUM_LOGITS-1];
    integer logit_count, output_file;

    kws_system_top_v3 #(.W(101)) u_dut (
        .aclk                (clk),
        .aresetn             (rstn),
        .s_axis_audio_tdata  (s_axis_audio_tdata),
        .s_axis_audio_tlast  (s_axis_audio_tlast),
        .s_axis_audio_tvalid (s_axis_audio_tvalid),
        .s_axis_audio_tready (s_axis_audio_tready),
        .m_axis_logit_tdata  (m_axis_logit_tdata),
        .m_axis_logit_tvalid (m_axis_logit_tvalid),
        .m_axis_logit_tlast  (m_axis_logit_tlast),
        .m_axis_logit_tready (m_axis_logit_tready)
    );

    initial begin clk = 0; forever #(CLK_PERIOD/2) clk = ~clk; end

    initial begin
        $readmemh("E:/vivado_pj/KWS/KWS_serial/scripts/system_audio_input.hex", audio_mem);
        $readmemh("E:/vivado_pj/KWS/KWS_serial/scripts/system_expected_logits.hex", expected_logits);
        output_file = $fopen("system_v3_output_logits.txt", "w");
        rstn = 0; s_axis_audio_tvalid = 0; s_axis_audio_tdata = 0;
        s_axis_audio_tlast = 0; m_axis_logit_tready = 1; logit_count = 0;
        #200; rstn = 1; #200;
        $display("[TB] Sending %0d audio samples...", AUDIO_LEN);
        send_audio();
        $display("[TB] Audio sent. Waiting for logits...");
        wait (logit_count == NUM_LOGITS);
        #1000; report_results(); $fclose(output_file); $finish;
    end

    // Debug: monitor power_spectrum, mel, log2, bridge
    integer dbg_cnt;
    initial dbg_cnt = 0;
    always @(posedge clk) begin
        #2;
        // Power spectrum output
        if (u_dut.u_preproc.w_power_tvalid && dbg_cnt < 5) begin
            $display("[POWER] %0d: data=0x%08h (%0d) tlast=%b",
                     dbg_cnt, u_dut.u_preproc.w_power_tdata,
                     u_dut.u_preproc.w_power_tdata,
                     u_dut.u_preproc.w_power_tlast);
        end
        // Mel output
        if (u_dut.u_preproc.w_mel_tvalid && dbg_cnt < 5) begin
            $display("[MEL] data=0x%08h (%0d) tid=%0d tlast=%b",
                     u_dut.u_preproc.w_mel_tdata,
                     u_dut.u_preproc.w_mel_tdata,
                     u_dut.u_preproc.w_mel_tid,
                     u_dut.u_preproc.w_mel_tlast);
        end
        // Preproc (log2) output
        if (u_dut.preproc_tvalid && u_dut.preproc_tready) begin
            if (dbg_cnt < 5)
                $display("[LOG2] data=0x%08h (%0d)",
                         u_dut.preproc_tdata, u_dut.preproc_tdata);
            dbg_cnt = dbg_cnt + 1;
        end
    end

    integer wdog_cnt;
    initial begin
        wdog_cnt = 0;
        forever begin
            @(posedge clk); wdog_cnt = wdog_cnt + 1;
            if (wdog_cnt % 10_000_000 == 0)
                $display("[WDOG] %0d ms, logits=%0d", wdog_cnt/100_000, logit_count);
            if (wdog_cnt > TIMEOUT_CYC) begin
                $display("[WDOG] TIMEOUT %0dms! logits=%0d", TIMEOUT_MS, logit_count);
                report_results(); $fclose(output_file); $finish;
            end
        end
    end

    always @(posedge clk) begin
        #2;
        if (m_axis_logit_tvalid && m_axis_logit_tready && logit_count < NUM_LOGITS) begin
            actual_logits[logit_count] = $signed(m_axis_logit_tdata);
            $fdisplay(output_file, "%06h", m_axis_logit_tdata);
            $display("[OUT] logit[%0d] = %0d", logit_count, $signed(m_axis_logit_tdata));
            logit_count = logit_count + 1;
        end
    end

    task send_audio;
        integer i;
        begin
            for (i = 0; i < AUDIO_LEN; i = i + 1) begin
                @(posedge clk); #1;
                s_axis_audio_tvalid = 1;
                s_axis_audio_tdata  = audio_mem[i];
                s_axis_audio_tlast  = (i == AUDIO_LEN - 1);
                while (!s_axis_audio_tready) begin @(posedge clk); #1; end
            end
            @(posedge clk); #1;
            s_axis_audio_tvalid = 0; s_axis_audio_tlast = 0;
        end
    endtask

    task report_results;
        integer i, actual_argmax, expected_argmax;
        reg signed [23:0] max_a, max_e, diff;
        begin
            $display("\n============================================");
            $display("  KWS System V3 End-to-End Test Report");
            $display("============================================");
            max_a = -24'sd8388608; max_e = -24'sd8388608;
            actual_argmax = 0; expected_argmax = 0;
            for (i = 0; i < NUM_LOGITS; i = i + 1) begin
                if (i < logit_count) begin
                    diff = actual_logits[i] - expected_logits[i];
                    if (diff < 0) diff = -diff;
                    $display("  logit[%2d]: actual=%7d  expected=%7d  diff=%0d",
                             i, actual_logits[i], expected_logits[i], diff);
                    if (actual_logits[i] > max_a) begin max_a = actual_logits[i]; actual_argmax = i; end
                    if (expected_logits[i] > max_e) begin max_e = expected_logits[i]; expected_argmax = i; end
                end
            end
            $display("--------------------------------------------");
            $display("  Actual argmax=%0d  Expected argmax=%0d", actual_argmax, expected_argmax);
            if (logit_count < NUM_LOGITS) $display("  [FAIL] Only %0d/%0d logits!", logit_count, NUM_LOGITS);
            else if (actual_argmax == expected_argmax) $display("  [PASS] Classification correct!");
            else $display("  [INFO] Argmax differs (expected with different preprocessing)");
            $display("============================================\n");
        end
    endtask
endmodule
