`timescale 1ns / 1ps

module tb_body_engine_full();

    localparam TOTAL_INPUT  = 16 * 20 * 101;  // 32320
    localparam TOTAL_OUTPUT = 20 * 5 * 101;   // 10100
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    body_engine_full #(.W(101)) u_dut (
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
    integer output_file;

    initial begin
        $readmemh("body_full_test_input.hex", input_data);
        $readmemh("body_full_test_expected.hex", expected);
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 0;
        output_file = $fopen("body_full_actual_output.hex", "w");

        #100; aresetn = 1; #20;

        $display("============================================================");
        $display("  Body Engine Full (12 blocks) Testbench");
        $display("  Input: %0d  Output: %0d", TOTAL_INPUT, TOTAL_OUTPUT);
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

        // Wait for output with periodic progress check
        repeat (200) begin
            #50000000;  // 50ms intervals
            $display("[PROGRESS %0t] state=%0d block_id=%0d wr_cnt=%0d rd_cnt=%0d out_cnt=%0d",
                $time, u_dut.state, u_dut.block_id, u_dut.wr_cnt, u_dut.rd_cnt, out_cnt);
            if (u_dut.state == 7) begin  // S_DONE
                $display("Body reached S_DONE but TB didn't see TLAST?");
                #1000;
                $fclose(output_file);
                $finish;
            end
        end
        $display("Error: Global timeout after 10s simulated!");
        $fclose(output_file);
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
            $fwrite(output_file, "%06x\n", m_axis_tdata);

            if (got_val !== expected[out_cnt]) begin
                if (err_cnt < 30)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, expected[out_cnt], got_val);
                err_cnt = err_cnt + 1;
            end

            if (out_cnt < 16 || out_cnt % 1000 == 0)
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
                $fclose(output_file);
                $finish;
            end
        end
    end

endmodule
