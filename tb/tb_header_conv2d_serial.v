`timescale 1ns / 1ps

module tb_header_conv2d_serial;

    localparam INPUT_H  = 40;
    localparam INPUT_W  = 101;
    localparam OUTPUT_H = 20;
    localparam OUTPUT_W = 101;
    localparam OUT_CH   = 16;
    localparam TOTAL_INPUT  = INPUT_H * INPUT_W;
    localparam TOTAL_OUTPUT = OUTPUT_H * OUTPUT_W * OUT_CH;
    localparam OUT_WIDTH = 24;
    localparam BN_WIDTH  = 16;
    localparam CLK_PERIOD = 10;

    reg         clk, rst_n;
    reg  [31:0] s_axis_tdata;
    reg         s_axis_tvalid, s_axis_tlast;
    wire        s_axis_tready;
    wire [OUT_WIDTH-1:0] m_axis_tdata;
    wire        m_axis_tvalid, m_axis_tlast;
    reg         m_axis_tready;

    // Weight ROM (simulation: readmemh)
    reg [7:0] weight_rom_mem [0:415];
    wire [8:0] weight_rom_addr;
    wire [7:0] weight_rom_data;
    assign weight_rom_data = weight_rom_mem[weight_rom_addr];

    // BN params
    reg signed [BN_WIDTH-1:0] bn_scale_arr [0:OUT_CH-1];
    reg signed [BN_WIDTH-1:0] bn_bias_arr  [0:OUT_CH-1];
    wire [OUT_CH*BN_WIDTH-1:0] bn_scale_packed, bn_bias_packed;

    genvar i;
    generate
        for (i = 0; i < OUT_CH; i = i + 1) begin : PACK
            assign bn_scale_packed[i*BN_WIDTH +: BN_WIDTH] = bn_scale_arr[i];
            assign bn_bias_packed [i*BN_WIDTH +: BN_WIDTH] = bn_bias_arr[i];
        end
    endgenerate

    initial begin
        $readmemh("header_conv_weights.hex", weight_rom_mem);
        $readmemh("header_bn_scale.hex", bn_scale_arr);
        $readmemh("header_bn_bias.hex", bn_bias_arr);
    end


    // DUT
    header_conv2d_serial u_dut (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready),
        .weight_rom_addr(weight_rom_addr), .weight_rom_data(weight_rom_data),
        .bn_scale_in(bn_scale_packed), .bn_bias_in(bn_bias_packed)
    );

    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // Test data
    reg [31:0] input_data [0:TOTAL_INPUT-1];
    reg signed [OUT_WIDTH-1:0] expected [0:TOTAL_OUTPUT-1];
    reg signed [OUT_WIDTH-1:0] actual   [0:TOTAL_OUTPUT-1];
    integer out_cnt, err_cnt, total_cmp;
    integer ii, jj;

    initial begin
        $readmemh("test_input.hex", input_data);
        $readmemh("test_expected_output.hex", expected);
        for (ii = 0; ii < TOTAL_OUTPUT; ii = ii + 1)
            actual[ii] = 0;
    end

    initial begin
        $display("============================================================");
        $display("  Header Conv2D Serial Testbench");
        $display("  Input: %0dx%0d  Output: %0dx%0dx%0d  Total: %0d",
                 INPUT_H, INPUT_W, OUT_CH, OUTPUT_H, OUTPUT_W, TOTAL_OUTPUT);
        $display("============================================================");

        rst_n = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 1; out_cnt = 0;

        repeat (20) @(posedge clk);
        rst_n = 1;

        // Wait for weights to load
        wait (u_dut.weights_loaded == 1'b1);
        $display("[TB] Weights loaded.");
        wait (u_dut.state == 3'd1); // S_INPUT
        $display("[TB] RAM cleared, ready for input.");
        repeat (3) @(posedge clk);

        fork
            // TX: send input
            begin : TX_BLOCK
                integer p;
                for (p = 0; p < TOTAL_INPUT; p = p + 1) begin
                    s_axis_tdata = input_data[p];
                    s_axis_tvalid = 1;
                    s_axis_tlast = (p == TOTAL_INPUT - 1);
                    @(posedge clk);
                    while (!s_axis_tready) @(posedge clk);
                end
                s_axis_tvalid = 0; s_axis_tlast = 0;
                $display("[TX] All %0d input pixels sent.", TOTAL_INPUT);
            end

            // RX: capture output
            begin : RX_BLOCK
                integer idx;
                idx = 0;
                while (idx < TOTAL_OUTPUT) begin
                    @(posedge clk);
                    if (m_axis_tvalid && m_axis_tready) begin
                        actual[idx] = $signed(m_axis_tdata);
                        if (idx % 5000 == 0)
                            $display("[RX] %0d / %0d", idx, TOTAL_OUTPUT);
                        idx = idx + 1;
                    end
                end
                out_cnt = idx;
                $display("[RX] Done. %0d values.", out_cnt);
                disable TX_BLOCK;
            end
        join

        repeat (10) @(posedge clk);

        // Compare
        $display("");
        $display("============================================================");
        $display("  Comparing Results");
        $display("============================================================");
        err_cnt = 0;
        total_cmp = TOTAL_OUTPUT;
        for (ii = 0; ii < total_cmp; ii = ii + 1) begin
            if (actual[ii] !== expected[ii]) begin
                if (err_cnt < 30)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", ii, expected[ii], actual[ii]);
                err_cnt = err_cnt + 1;
            end
        end

        $display("");
        if (err_cnt == 0)
            $display("  >>> PASS <<< All %0d values match!", total_cmp);
        else
            $display("  >>> FAIL <<< %0d / %0d mismatches", err_cnt, total_cmp);

        begin : SAVE
            integer fp;
            fp = $fopen("test_actual_output.hex", "w");
            for (ii = 0; ii < total_cmp; ii = ii + 1)
                $fwrite(fp, "%06x\n", actual[ii]);
            $fclose(fp);
        end

        $display("============================================================");
        $finish;
    end

    // Timeout: 4040 input + 32320 * (25*2 + 3) calc cycles + margin
    initial begin
        #(CLK_PERIOD * 2500000);
        $display("ERROR: Timeout!");
        $finish;
    end

endmodule
