`timescale 1ns / 1ps
// ============================================================================
// tb_norflash_writer.v -- self-checking testbench for norflash_writer
//
// Drives the AXI4-Lite slave via tasks, connects the behavioral program/erase
// flash model (bidirectional DQ resolved here), and verifies the full command
// set end-to-end:
//   (a) VERSION                         (sanity)
//   (b) AUTOSELECT -> ID = {dev,mfr}     (wiring/addr/data-map proof, non-destruct)
//   (c) CFI enter -> read "QRY" -> reset
//   (d) sector erase -> read-back 0xFFFF (blank)
//   (e) word program -> read-back == data
//   (f) program several words, re-erase -> back to 0xFFFF
//   (g) write-to-buffer N words -> read-back == data
//   (h) force_err program -> STATUS.err set, controller aborts (no hang)
// Prints PASS/FAIL counts. TB style: drive #1 after edge, sample #2.
// ============================================================================
module tb_norflash_writer();
    localparam integer AW   = 6;     // AXI-Lite addr width
    localparam integer A_W  = 27;    // flash addr width
    localparam integer CLKP = 10;    // 100 MHz

    // register offsets (addr[5:2])
    localparam [5:0] R_CMD=6'h00, R_STAT=6'h04, R_ADDR=6'h08, R_WCNT=6'h0C,
                     R_WDATA=6'h10, R_RDATA=6'h14, R_ID=6'h18, R_CFG=6'h1C,
                     R_VER=6'h20;
    // opcodes
    localparam [7:0] OP_RESET=8'd1, OP_AUTOSEL=8'd2, OP_CFI=8'd3, OP_ERASE=8'd4,
                     OP_PROG=8'd5, OP_WRBUF=8'd6, OP_READ=8'd7;

    reg               aclk, aresetn;
    reg  [AW-1:0]     awaddr;  reg awvalid; wire awready;
    reg  [31:0]       wdata;   reg [3:0] wstrb; reg wvalid; wire wready;
    wire [1:0]        bresp;   wire bvalid; reg bready;
    reg  [AW-1:0]     araddr;  reg arvalid; wire arready;
    wire [31:0]       rdata;   wire [1:0] rresp; wire rvalid; reg rready;

    // flash bus
    wire [A_W-1:0]    flash_a;
    wire [15:0]       flash_dq_o; wire flash_dq_t; wire [15:0] flash_dq_i;
    wire              flash_ce_n, flash_oe_n, flash_we_n, flash_rst_n,
                      flash_wp_n, flash_byte_n, flash_ryby_n;
    reg               force_err;

    // bidirectional DQ: controller drives when dq_t=0; model drives on reads
    wire [15:0]       dq;
    assign dq         = flash_dq_t ? 16'hzzzz : flash_dq_o;
    assign flash_dq_i = dq;

    integer errors, checks;
    reg [31:0] tmp;

    norflash_writer #(.A_WIDTH(A_W), .FIFO_AW(5), .WD_LIMIT(28'd100000)) dut (
        .s_axi_aclk(aclk), .s_axi_aresetn(aresetn),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .flash_a(flash_a), .flash_dq_i(flash_dq_i), .flash_dq_o(flash_dq_o), .flash_dq_t(flash_dq_t),
        .flash_ce_n(flash_ce_n), .flash_oe_n(flash_oe_n), .flash_we_n(flash_we_n),
        .flash_rst_n(flash_rst_n), .flash_wp_n(flash_wp_n), .flash_byte_n(flash_byte_n),
        .flash_ryby_n(flash_ryby_n)
    );

    flash_model_tj28fw02ga_prog #(.A_WIDTH(A_W)) flash (
        .a(flash_a), .dq(dq), .ce_n(flash_ce_n), .oe_n(flash_oe_n), .we_n(flash_we_n),
        .rst_n(flash_rst_n), .wp_n(flash_wp_n), .byte_n(flash_byte_n),
        .ryby_n(flash_ryby_n), .force_err(force_err)
    );

    initial begin aclk = 1'b0; forever #(CLKP/2) aclk = ~aclk; end

    // ---------------- AXI-Lite tasks ----------------
    task axil_write(input [AW-1:0] addr, input [31:0] data);
    begin
        @(posedge aclk); #1;
        awaddr=addr; awvalid=1; wdata=data; wstrb=4'hF; wvalid=1; bready=1;
        @(posedge aclk);
        while (!(awready && wready)) @(posedge aclk);
        #1; awvalid=0; wvalid=0;
        @(posedge aclk);
        while (!bvalid) @(posedge aclk);
        #1; bready=0;
    end endtask

    task axil_read(input [AW-1:0] addr, output [31:0] data);
    begin
        @(posedge aclk); #1;
        araddr=addr; arvalid=1; rready=1;
        @(posedge aclk);
        while (!arready) @(posedge aclk);
        #1; arvalid=0;
        @(posedge aclk);
        while (!rvalid) @(posedge aclk);
        data = rdata;
        #1; rready=0;
    end endtask

    // run an opcode, wait done, return STATUS.err
    task do_cmd(input [7:0] op, output reg cmd_err);
        reg [31:0] st; integer g;
    begin
        axil_write(R_CMD, {24'b0, op});
        st = 0; g = 0;
        while (!st[1] && g < 200000) begin axil_read(R_STAT, st); g = g + 1; end
        if (g >= 200000) begin
            $display("  do_cmd op=%0d TIMEOUT (no done)", op); errors=errors+1;
        end
        cmd_err = st[2];
    end endtask

    // program one word, read it back, check
    task prog_check(input [A_W-1:0] pa, input [15:0] pd);
        reg [31:0] d; reg e;
    begin
        axil_write(R_ADDR, {5'b0, pa});
        axil_write(R_WDATA, {16'b0, pd});
        do_cmd(OP_PROG, e);
        axil_write(R_ADDR, {5'b0, pa});
        do_cmd(OP_READ, e);
        axil_read(R_RDATA, d);
        checks = checks + 1;
        if (d[15:0] !== pd) begin
            errors = errors + 1;
            $display("  PROG MISMATCH @%0d got=%h exp=%h", pa, d[15:0], pd);
        end
    end endtask

    // read one word, compare to exp
    task read_check(input [A_W-1:0] pa, input [15:0] exp);
        reg [31:0] d; reg e;
    begin
        axil_write(R_ADDR, {5'b0, pa});
        do_cmd(OP_READ, e);
        axil_read(R_RDATA, d);
        checks = checks + 1;
        if (d[15:0] !== exp) begin
            errors = errors + 1;
            $display("  READ MISMATCH @%0d got=%h exp=%h", pa, d[15:0], exp);
        end
    end endtask

    integer k; reg e;
    initial begin
        aresetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; errors=0; checks=0; force_err=0;
        repeat (8) @(posedge aclk); #1; aresetn=1; repeat (130) @(posedge aclk); // let INIT (RST# pulse) finish

        $display("============================================================");
        $display("  tb_norflash_writer");
        $display("============================================================");

        // (a) VERSION
        axil_read(R_VER, tmp);
        $display("(a) VERSION 0x%h (expect 4E575230)", tmp);
        checks=checks+1; if (tmp !== 32'h4E575230) errors=errors+1;

        // (b) AUTOSELECT -> ID = {DEV_ID, MFR_ID} = 227E0089
        $display("(b) autoselect ID");
        do_cmd(OP_AUTOSEL, e);
        axil_read(R_ID, tmp);
        $display("    ID=0x%h (expect 227E0089)", tmp);
        checks=checks+1; if (tmp !== 32'h227E0089) errors=errors+1;
        do_cmd(OP_RESET, e);

        // (c) CFI -> "QRY" at 0x10/0x11/0x12
        $display("(c) CFI QRY");
        do_cmd(OP_CFI, e);
        read_check(27'h10, 16'h0051);
        read_check(27'h11, 16'h0052);
        read_check(27'h12, 16'h0059);
        do_cmd(OP_RESET, e);

        // (d) erase sector 0, verify blank
        $display("(d) sector erase -> blank");
        axil_write(R_ADDR, 32'd0);
        do_cmd(OP_ERASE, e);
        if (e) begin $display("   erase reported err"); errors=errors+1; end
        read_check(27'h0,   16'hFFFF);
        read_check(27'h20,  16'hFFFF);
        read_check(27'h3FF, 16'hFFFF);

        // (e) word program + read-back
        $display("(e) word program");
        prog_check(27'h20, 16'h1234);
        prog_check(27'h21, 16'hABCD);
        prog_check(27'h2A, 16'h0F0F);

        // (f) program a few, re-erase, verify back to blank
        $display("(f) re-erase clears programmed words");
        axil_write(R_ADDR, 32'd0);
        do_cmd(OP_ERASE, e);
        read_check(27'h20, 16'hFFFF);
        read_check(27'h21, 16'hFFFF);
        read_check(27'h2A, 16'hFFFF);

        // (g) write-to-buffer 8 words at 0x40
        $display("(g) write-buffer 8 words");
        axil_write(R_ADDR, {5'b0, 27'h40});
        axil_write(R_WCNT, 32'd8);
        for (k=0;k<8;k=k+1) axil_write(R_WDATA, {16'b0, (16'h5500 + k[15:0])});
        do_cmd(OP_WRBUF, e);
        if (e) begin $display("   wrbuf reported err"); errors=errors+1; end
        for (k=0;k<8;k=k+1) read_check(27'h40 + k[A_W-1:0], (16'h5500 + k[15:0]));

        // (g2) reject WCOUNT=0 (must err, not hang, device untouched)
        $display("(g2) reject wcount=0");
        axil_write(R_ADDR, {5'b0, 27'h40});
        axil_write(R_WCNT, 32'd0);
        do_cmd(OP_WRBUF, e);
        checks=checks+1;
        if (!e) begin $display("   wcount=0 NOT rejected -- FAIL"); errors=errors+1; end
        else      $display("    rejected OK");

        // (g3) reject WCOUNT=40 (> FIFO depth 32)
        $display("(g3) reject wcount=40 (>32)");
        axil_write(R_ADDR, {5'b0, 27'h40});
        axil_write(R_WCNT, 32'd40);
        do_cmd(OP_WRBUF, e);
        checks=checks+1;
        if (!e) begin $display("   wcount=40 NOT rejected -- FAIL"); errors=errors+1; end
        else      $display("    rejected OK");

        // (g4) reject WRBUF when FIFO under-filled (wcount=8, only 3 pushed)
        $display("(g4) reject under-filled FIFO (need 8, push 3)");
        axil_write(R_ADDR, {5'b0, 27'h40});
        axil_write(R_WCNT, 32'd8);
        for (k=0;k<3;k=k+1) axil_write(R_WDATA, {16'b0, (16'h7700 + k[15:0])});
        do_cmd(OP_WRBUF, e);
        checks=checks+1;
        if (!e) begin $display("   under-fill NOT rejected -- FAIL"); errors=errors+1; end
        else      $display("    rejected OK (flushed)");

        // (g5) after rejects+flush, a normal WRBUF still works (proves flush/recovery)
        $display("(g5) WRBUF recovers after rejects");
        axil_write(R_ADDR, 32'd0); do_cmd(OP_ERASE, e);
        axil_write(R_ADDR, {5'b0, 27'h40});
        axil_write(R_WCNT, 32'd8);
        for (k=0;k<8;k=k+1) axil_write(R_WDATA, {16'b0, (16'h6600 + k[15:0])});
        do_cmd(OP_WRBUF, e);
        if (e) begin $display("   recovery WRBUF erred"); errors=errors+1; end
        for (k=0;k<8;k=k+1) read_check(27'h40 + k[A_W-1:0], (16'h6600 + k[15:0]));

        // (h) error injection: force_err program -> STATUS.err set, no hang
        $display("(h) error injection (force_err)");
        axil_write(R_ADDR, 32'd0);
        do_cmd(OP_ERASE, e);            // blank first
        force_err = 1'b1;
        axil_write(R_ADDR, {5'b0, 27'h80});
        axil_write(R_WDATA, 32'h0000_5A5A);
        do_cmd(OP_PROG, e);
        checks=checks+1;
        if (!e) begin $display("   force_err did NOT set STATUS.err -- FAIL"); errors=errors+1; end
        else      $display("    err flagged + aborted OK");
        force_err = 1'b0;

        $display("============================================================");
        $display("  checks=%0d errors=%0d : %s", checks, errors,
                 (errors==0)?">>> PASS <<<":">>> FAIL <<<");
        $display("============================================================");
        $finish;
    end

    // global timeout
    initial begin #50_000_000; $display("Error: global timeout"); $finish; end
endmodule
