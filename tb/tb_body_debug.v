`timescale 1ns / 1ps
// Test body_engine_full alone with Python header output as input
module tb_body_debug();
    localparam TOTAL_IN  = 32320;  // 16*20*101
    localparam TOTAL_OUT = 10100;  // 20*5*101
    localparam CLK_PERIOD = 10;

    reg         aclk, aresetn;
    reg  [23:0] s_tdata; reg s_tvalid, s_tlast; wire s_tready;
    wire [23:0] m_tdata; wire m_tvalid, m_tlast; reg m_tready;

    body_engine_full #(.W(101)) u_dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_tdata), .s_axis_tvalid(s_tvalid),
        .s_axis_tlast(s_tlast), .s_axis_tready(s_tready),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid),
        .m_axis_tlast(m_tlast), .m_axis_tready(m_tready)
    );

    initial begin aclk = 0; forever #(CLK_PERIOD/2) aclk = ~aclk; end

    reg [23:0] inp [0:TOTAL_IN-1];
    reg signed [23:0] exp_out [0:TOTAL_OUT-1];
    integer i, out_cnt, err_cnt;

    initial begin
        $readmemh("dbg_body_input.hex", inp);
        $readmemh("dbg_body_expected.hex", exp_out);
    end

    initial begin
        aresetn = 0; s_tvalid = 0; s_tlast = 0; s_tdata = 0; m_tready = 0;
        #100; aresetn = 1; #20;
        $display("=== Body Debug Test (12 blocks with shortcut) ===");
        @(posedge aclk); #1;
        for (i = 0; i < TOTAL_IN; i = i + 1) begin
            s_tvalid = 1; s_tdata = inp[i]; s_tlast = (i == TOTAL_IN - 1);
            while (!s_tready) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_tvalid = 0; s_tlast = 0;
        $display("[%0t] Input done.", $time);

        // Progress + dump BRAM after each block
        repeat (200) begin
            #50000000;
            if (u_dut.state == 2 && u_dut.block_id > 0) begin // S_START_BLK for next block
                $display("[BRAM DUMP after block %0d] First 20 values from BRAM:", u_dut.block_id - 1);
                // Can't easily read BRAM from TB... just print state
            end
            $display("[PROG %0t] state=%0d blk=%0d wr=%0d rd=%0d out=%0d",
                $time, u_dut.state, u_dut.block_id, u_dut.wr_cnt, u_dut.rd_cnt, out_cnt);
        end
        $display("TIMEOUT");
        $finish;
    end

    always @(posedge aclk) begin
        if (!aresetn) m_tready <= 0;
        else begin #1; m_tready <= 1; end
    end

    reg signed [23:0] got;
    initial begin out_cnt = 0; err_cnt = 0; end

    always @(posedge aclk) begin
        #2;
        if (m_tvalid && m_tready) begin
            got = $signed(m_tdata);
            if (got !== exp_out[out_cnt]) begin
                if (err_cnt < 30)
                    $display("  MISMATCH [%0d]: exp=%0d got=%0d", out_cnt, exp_out[out_cnt], got);
                err_cnt = err_cnt + 1;
            end
            if (out_cnt < 20 || out_cnt % 1000 == 0)
                $display("[RX %0d] got=%0d exp=%0d %s", out_cnt, got, exp_out[out_cnt],
                    (got == exp_out[out_cnt]) ? "OK" : "MISMATCH");
            out_cnt = out_cnt + 1;
            if (m_tlast) begin
                $display("TLAST at %0d. Errors: %0d/%0d", out_cnt, err_cnt, out_cnt);
                if (err_cnt == 0) $display(">>> BODY PASS <<<");
                else $display(">>> BODY FAIL <<<");
                $finish;
            end
        end
    end
endmodule
