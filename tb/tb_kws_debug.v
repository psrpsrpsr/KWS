`timescale 1ns / 1ps
// Debug TB: run one "yes" sample and print header output values
module tb_kws_debug();

    localparam FRAME_SIZE = 4040;
    localparam DATA_W = 24;
    localparam CLK_PERIOD = 10;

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

    reg [31:0] input_data [0:FRAME_SIZE-1];
    integer i, hdr_cnt;

    initial $readmemh("kws_real_audio_input.hex", input_data);

    // Monitor header output (first 32 values)
    initial begin
        hdr_cnt = 0;
    end

    always @(posedge aclk) begin
        #2;
        if (u_dut.hdr_out_tvalid && u_dut.hdr_out_tready) begin
            if (hdr_cnt < 32)
                $display("[HDR %0d] %0d (0x%06x)", hdr_cnt, $signed(u_dut.hdr_out_tdata), u_dut.hdr_out_tdata);
            hdr_cnt = hdr_cnt + 1;
        end
    end

    // Monitor final output
    integer out_cnt;
    initial out_cnt = 0;

    always @(posedge aclk) begin
        #2;
        if (m_axis_tvalid && m_axis_tready) begin
            $display("[OUT %0d] %0d", out_cnt, $signed(m_axis_tdata));
            out_cnt = out_cnt + 1;
            if (m_axis_tlast) begin
                $display("=== DONE: %0d outputs ===", out_cnt);
                $finish;
            end
        end
    end

    initial begin
        aresetn = 0; s_axis_tvalid = 0; s_axis_tlast = 0; s_axis_tdata = 0;
        m_axis_tready = 1;
        #100; aresetn = 1; #20;

        @(posedge aclk); #1;
        for (i = 0; i < FRAME_SIZE; i = i + 1) begin
            s_axis_tvalid = 1;
            s_axis_tdata  = input_data[i];
            s_axis_tlast  = (i == FRAME_SIZE - 1);
            while (s_axis_tready == 0) begin @(posedge aclk); #1; end
            @(posedge aclk); #1;
        end
        s_axis_tvalid = 0; s_axis_tlast = 0;
        $display("[%0t] Input done.", $time);

        #30000000000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
