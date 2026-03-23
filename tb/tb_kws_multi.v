`timescale 1ns / 1ps

module tb_kws_multi();

    localparam N_SAMPLES    = 10;
    localparam FRAME_INPUT  = 40 * 101;
    localparam TOTAL_INPUT  = N_SAMPLES * FRAME_INPUT;
    localparam N_LOGITS     = 12;
    localparam TOTAL_OUTPUT = N_SAMPLES * N_LOGITS;
    localparam DATA_W       = 24;
    localparam CLK_PERIOD   = 10;
    localparam TOLERANCE    = 50;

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
    reg [7:0] true_labels [0:N_SAMPLES-1];

    initial begin
        $readmemh("kws_multi_input.hex", input_data);
        $readmemh("kws_multi_expected.hex", expected);
        $readmemh("kws_multi_labels.hex", true_labels);
    end

    integer frame_idx, in_idx, out_cnt, err_cnt, frame_err;
    integer sample_correct, sample_total;
    integer logit_idx;
    reg signed [DATA_W-1:0] got_val;
    integer abs_diff;

    reg signed [DATA_W-1:0] max_logit;
    integer max_idx;

    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0; out_cnt = 0; err_cnt = 0;
        sample_correct = 0; sample_total = 0;

        #100; aresetn = 1; #20;

        $display("============================================================");
        $display("  KWS Multi-Sample Testbench: %0d samples", N_SAMPLES);
        $display("============================================================");

        for (frame_idx = 0; frame_idx < N_SAMPLES; frame_idx = frame_idx + 1) begin
            $display("\n--- Frame %0d: sending %0d inputs ---", frame_idx, FRAME_INPUT);
            @(posedge aclk); #1;

            for (in_idx = 0; in_idx < FRAME_INPUT; in_idx = in_idx + 1) begin
                s_axis_tvalid = 1;
                s_axis_tdata  = input_data[frame_idx * FRAME_INPUT + in_idx];
                s_axis_tlast  = (in_idx == FRAME_INPUT - 1);
                while (s_axis_tready == 0) begin @(posedge aclk); #1; end
                @(posedge aclk); #1;
            end
            s_axis_tvalid = 0; s_axis_tlast = 0;
            $display("[%0t] Frame %0d: all inputs sent, waiting for outputs...", $time, frame_idx);

            frame_err = 0;
            max_logit = -(1 << (DATA_W-1));
            max_idx = 0;

            for (logit_idx = 0; logit_idx < N_LOGITS; logit_idx = logit_idx + 1) begin
                @(posedge aclk); #2;
                while (!(m_axis_tvalid && m_axis_tready)) begin
                    @(posedge aclk); #2;
                end

                got_val = $signed(m_axis_tdata);
                abs_diff = (got_val > expected[out_cnt]) ?
                           (got_val - expected[out_cnt]) : (expected[out_cnt] - got_val);

                if (abs_diff > TOLERANCE) begin
                    frame_err = frame_err + 1;
                    err_cnt = err_cnt + 1;
                end

                if (got_val > max_logit) begin
                    max_logit = got_val;
                    max_idx = logit_idx;
                end

                out_cnt = out_cnt + 1;
            end

            sample_total = sample_total + 1;
            if (max_idx == true_labels[frame_idx])
                sample_correct = sample_correct + 1;

            $display("[Frame %0d] argmax=%0d true=%0d max_logit=%0d errs=%0d %s",
                frame_idx, max_idx, true_labels[frame_idx], max_logit, frame_err,
                (max_idx == true_labels[frame_idx]) ? "CORRECT" : "WRONG");

            // Reset DUT between frames
            aresetn = 0;
            repeat (10) @(posedge aclk);
            aresetn = 1;
            repeat (5) @(posedge aclk);
        end

        $display("\n============================================================");
        $display("  RESULTS: %0d/%0d samples classified correctly (%0d%%)",
            sample_correct, sample_total, sample_correct * 100 / sample_total);
        $display("  Logit tolerance errors: %0d/%0d (tolerance=%0d)",
            err_cnt, out_cnt, TOLERANCE);
        $display("============================================================");
        $finish;
    end

endmodule
