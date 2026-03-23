`timescale 1ns / 1ps

module tb_bcresblock_engine();

    localparam C_IN  = 16;
    localparam C_OUT = 8;
    localparam H     = 20;
    localparam W     = 101;
    localparam TOTAL_INPUT  = C_IN * H * W;   // 32320
    localparam TOTAL_OUTPUT = C_OUT * H * W;  // 16160
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    bcresblock_engine #(
        .C_IN          (C_IN),
        .C_OUT         (C_OUT),
        .H_IN          (H),
        .H_OUT         (H),
        .W             (W),
        .STRIDE_H      (1),
        .DILATION       (1),
        .HAS_TRANSITION (1),
        .HAS_SHORTCUT   (0),
        .SSN_GROUPS     (5),
        .PAD_H          (1),
        .KERNEL_H       (3)
    ) u_dut (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tready (s_axis_tready),
        .sc_tdata      (24'd0),
        .sc_tvalid     (1'b0),
        .sc_tready     (),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tready (m_axis_tready),
        .trans_w_offset (16'd0),
        .trans_bn_offset(8'd0),
        .dw_w_offset   (10'd0),
        .dw_ssn_offset (10'd0),
        .dw1d_w_offset (10'd0),
        .dw1d_bn_offset(8'd0),
        .pw_w_offset   (16'd0),
        .pw_shift      (5'd9)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [DATA_W-1:0] expected [0:TOTAL_OUTPUT-1];
    integer i, out_cnt, err_cnt;
    integer output_file;

    initial begin
        $readmemh("bcresblock_test_input.hex", input_data);
        $readmemh("bcresblock_test_expected.hex", expected);
    end

    // Stimulus
    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;
        output_file = $fopen("bcresblock_actual_output.hex", "w");

        #100;
        aresetn = 1;
        #20;

        $display("============================================================");
        $display("  BCResBlock Engine Testbench (Stage0.Block0 transition)");
        $display("  Input: (%0d,%0d,%0d)=%0d  Output: (%0d,%0d,%0d)=%0d",
                 C_IN, H, W, TOTAL_INPUT, C_OUT, H, W, TOTAL_OUTPUT);
        $display("============================================================");

        @(posedge aclk); #1;

        for (i = 0; i < TOTAL_INPUT; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i][DATA_W-1:0];
            if (i == TOTAL_INPUT - 1) s_axis_tlast = 1;
            else                      s_axis_tlast = 0;

            while (s_axis_tready == 0) begin
                @(posedge aclk); #1;
            end
            @(posedge aclk); #1;
        end

        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[%0t] All %0d inputs sent.", $time, TOTAL_INPUT);

        #500000000;
        $display("Error: Timeout waiting for outputs!");
        $fclose(output_file);
        $finish;
    end

    // Downstream ready
    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    // Monitor
    reg signed [DATA_W-1:0] got_val;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_axis_tvalid && m_axis_tready) begin
            got_val = $signed(m_axis_tdata);
            $fwrite(output_file, "%06x\n", m_axis_tdata);

            if (got_val !== expected[out_cnt]) begin
                if (err_cnt < 50)
                    $display("  MISMATCH [%0d]: exp=%0d (0x%06x) got=%0d (0x%06x)",
                        out_cnt, expected[out_cnt], expected[out_cnt], got_val, m_axis_tdata);
                err_cnt = err_cnt + 1;
            end

            if (out_cnt < 16 || out_cnt % 2000 == 0)
                $display("[RX] %0d/%0d: got=%0d exp=%0d %s",
                    out_cnt, TOTAL_OUTPUT, got_val, expected[out_cnt],
                    (got_val == expected[out_cnt]) ? "OK" : "MISMATCH");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[%0t] TLAST. Total: %0d", $time, out_cnt);
                if (err_cnt == 0)
                    $display("  >>> PASS <<< All %0d/%0d match!", out_cnt, TOTAL_OUTPUT);
                else
                    $display("  >>> FAIL <<< %0d/%0d mismatches", err_cnt, out_cnt);
                $display("============================================================");
                $fclose(output_file);
                $finish;
            end
        end
    end

endmodule
