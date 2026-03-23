`timescale 1ns / 1ps

module tb_residual_add_relu();

    localparam C = 8;
    localparam H = 20;
    localparam W = 101;
    localparam HAS_SHORTCUT = 0;
    localparam TOTAL_AUX = C * H * W;    // 16160
    localparam TOTAL_F1  = C * W;         // 808
    localparam TOTAL_OUT = C * H * W;     // 16160
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;

    // aux port
    reg  [23:0] aux_tdata;
    reg         aux_tvalid, aux_tlast;
    wire        aux_tready;

    // f1 port
    reg  [23:0] f1_tdata;
    reg         f1_tvalid, f1_tlast;
    wire        f1_tready;

    // shortcut port
    reg  [23:0] sc_tdata;
    reg         sc_tvalid;
    wire        sc_tready;

    // output
    wire [23:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    residual_add_relu #(
        .C(C), .H(H), .W(W), .HAS_SHORTCUT(HAS_SHORTCUT)
    ) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .aux_tdata(aux_tdata), .aux_tvalid(aux_tvalid),
        .aux_tlast(aux_tlast), .aux_tready(aux_tready),
        .f1_tdata(f1_tdata), .f1_tvalid(f1_tvalid),
        .f1_tlast(f1_tlast), .f1_tready(f1_tready),
        .sc_tdata(sc_tdata), .sc_tvalid(sc_tvalid), .sc_tready(sc_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    // Test data
    reg [31:0] aux_data [0:TOTAL_AUX-1];
    reg [31:0] f1_data  [0:TOTAL_F1-1];
    reg signed [DATA_W-1:0] expected [0:TOTAL_OUT-1];
    integer i, out_cnt, err_cnt;
    integer output_file;

    initial begin
        $readmemh("res_add_aux_input.hex", aux_data);
        $readmemh("res_add_f1_input.hex",  f1_data);
        $readmemh("res_add_expected.hex",  expected);
    end

    // =====================================================
    // Stimulus: send aux_2d_res, then f1_out column by column
    // =====================================================
    initial begin
        aresetn = 0;
        aux_tvalid = 0; aux_tlast = 0; aux_tdata = 0;
        f1_tvalid = 0; f1_tlast = 0; f1_tdata = 0;
        sc_tdata = 0; sc_tvalid = 0;
        m_axis_tready = 0;
        output_file = $fopen("res_add_actual_output.hex", "w");

        #100;
        aresetn = 1;
        #20;

        $display("============================================================");
        $display("  Residual Add ReLU Testbench");
        $display("  C=%0d, H=%0d, W=%0d, HAS_SHORTCUT=%0d", C, H, W, HAS_SHORTCUT);
        $display("  aux: %0d values, f1: %0d values, out: %0d values",
                 TOTAL_AUX, TOTAL_F1, TOTAL_OUT);
        $display("============================================================");

        // --- Phase 1: Send aux_2d_res ---
        $display("[%0t] Sending aux_2d_res (%0d values)...", $time, TOTAL_AUX);
        @(posedge aclk); #1;

        for (i = 0; i < TOTAL_AUX; i = i + 1) begin
            aux_tvalid = 1;
            aux_tdata  = aux_data[i][DATA_W-1:0];
            if (i == TOTAL_AUX - 1) aux_tlast = 1;
            else                     aux_tlast = 0;

            while (aux_tready == 0) begin
                @(posedge aclk); #1;
            end
            @(posedge aclk); #1;
        end
        aux_tvalid = 0; aux_tlast = 0;
        $display("[%0t] aux_2d_res done.", $time);

        // --- Phase 2: Send f1_out ---
        $display("[%0t] Sending f1_out (%0d values)...", $time, TOTAL_F1);

        for (i = 0; i < TOTAL_F1; i = i + 1) begin
            f1_tvalid = 1;
            f1_tdata  = f1_data[i][DATA_W-1:0];
            if (i == TOTAL_F1 - 1) f1_tlast = 1;
            else                    f1_tlast = 0;

            while (f1_tready == 0) begin
                @(posedge aclk); #1;
            end
            @(posedge aclk); #1;
        end
        f1_tvalid = 0; f1_tlast = 0;
        $display("[%0t] f1_out done.", $time);

        // Wait for output to complete
        #100000000;
        $display("Error: Timeout!");
        $fclose(output_file);
        $finish;
    end

    // Downstream ready
    always @(posedge aclk) begin
        if (!aresetn) m_axis_tready <= 0;
        else begin #1; m_axis_tready <= 1; end
    end

    // =====================================================
    // Output monitor
    // =====================================================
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
                    out_cnt, TOTAL_OUT, got_val, expected[out_cnt],
                    (got_val == expected[out_cnt]) ? "OK" : "MISMATCH");

            out_cnt = out_cnt + 1;

            if (m_axis_tlast) begin
                $display("============================================================");
                $display("[%0t] TLAST. Total: %0d", $time, out_cnt);
                if (err_cnt == 0)
                    $display("  >>> PASS <<< All %0d/%0d match!", out_cnt, TOTAL_OUT);
                else
                    $display("  >>> FAIL <<< %0d/%0d mismatches", err_cnt, out_cnt);
                $display("============================================================");
                $fclose(output_file);
                $finish;
            end
        end
    end

endmodule
