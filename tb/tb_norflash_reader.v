`timescale 1ns / 1ps
// ============================================================================
// tb_norflash_reader.v -- self-checking testbench for norflash_reader
//
// Drives the AXI4-Lite slave via tasks, connects a behavioral async-NOR read
// model (mem[addr]=addr), and checks the drained word stream against the
// expected ramp. Cases:
//   (a) hardware RST# pulse/recovery and a START deferred until init_done
//   (b) single word
//   (b) one full 16-word page (1 tACC + 15 tPAGE)
//   (c) multi-page sequential read (crosses page boundaries)
//   (d) longer run (1000 words; same logic as the real 16000)
//   (e) FIFO-full back-pressure (drain slowly -> FSM must stall, drop nothing)
//   (f) watchdog: start a read and never drain -> err must set
// Prints PASS/FAIL counts.  TB style: drive #1 after edge, sample #2.
// ============================================================================
module tb_norflash_reader();
    localparam integer AW   = 5;     // AXI-Lite addr width
    localparam integer A_W  = 24;    // MT28EW256 x16 word-address width
    localparam integer CLKP = 10;    // 100 MHz
    localparam integer RST_LOW_CYC = 16;
    localparam integer INIT_CYC    = 64;

    // register offsets
    localparam [4:0] R_CTRL=5'h00, R_BASE=5'h04, R_WCNT=5'h08,
                     R_STAT=5'h0C, R_DATA=5'h10, R_CFG=5'h14, R_VER=5'h18,
                     R_CAP=5'h1C;

    reg                 aclk, aresetn;
    // AXI-Lite
    reg  [AW-1:0]       awaddr;  reg awvalid; wire awready;
    reg  [31:0]         wdata;   reg [3:0] wstrb; reg wvalid; wire wready;
    wire [1:0]          bresp;   wire bvalid; reg bready;
    reg  [AW-1:0]       araddr;  reg arvalid; wire arready;
    wire [31:0]         rdata;   wire [1:0] rresp; wire rvalid; reg rready;
    // flash bus
    wire [A_W-1:0]      flash_a;
    wire [15:0]         flash_dq;
    wire                flash_ce_n, flash_oe_n, flash_we_n,
                        flash_rst_n, flash_wp_n, flash_byte_n;

    integer errors, checks;
    reg [31:0] tmp;

    // ---- DUT: small watchdog so case (f) trips fast ----
    norflash_reader #(
        .A_WIDTH(A_W), .FIFO_AW(5), .WD_LIMIT(16'd1024),
        .RST_LOW_CYC(RST_LOW_CYC), .INIT_CYC(INIT_CYC)
    ) dut (
        .s_axi_aclk(aclk), .s_axi_aresetn(aresetn),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .flash_a(flash_a), .flash_dq(flash_dq),
        .flash_ce_n(flash_ce_n), .flash_oe_n(flash_oe_n), .flash_we_n(flash_we_n),
        .flash_rst_n(flash_rst_n), .flash_wp_n(flash_wp_n), .flash_byte_n(flash_byte_n)
    );

    flash_model_tj28fw02ga #(.A_WIDTH(A_W)) flash (
        .a(flash_a), .ce_n(flash_ce_n), .oe_n(flash_oe_n), .we_n(flash_we_n),
        .dq(flash_dq)
    );

    initial begin aclk = 1'b0; forever #(CLKP/2) aclk = ~aclk; end

    // ---------------- AXI-Lite tasks ----------------
    task axil_write(input [AW-1:0] addr, input [31:0] data);
    begin
        @(posedge aclk); #1;
        awaddr=addr; awvalid=1; wdata=data; wstrb=4'hF; wvalid=1; bready=1;
        // wait for both ready
        @(posedge aclk);
        while (!(awready && wready)) @(posedge aclk);
        #1; awvalid=0; wvalid=0;
        // wait B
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

    // Read a full burst and self-check against ramp expected[k]=base+k.
    // drain_gap = extra idle cycles between DATA reads (exercise back-pressure).
    task run_burst(input [A_W-1:0] base, input [15:0] count, input integer drain_gap);
        integer got; reg [31:0] st; reg [31:0] d; integer g; reg [15:0] exp;
    begin
        axil_write(R_BASE, {{(32-A_W){1'b0}}, base});
        axil_write(R_WCNT, {16'b0, count});
        axil_write(R_CTRL, 32'h1);          // start
        got = 0;
        while (got < count) begin
            axil_read(R_STAT, st);
            if (!st[2]) begin               // fifo not empty
                axil_read(R_DATA, d);
                exp = (base + got) & 16'hFFFF;
                checks = checks + 1;
                if (d[15:0] !== exp) begin
                    errors = errors + 1;
                    $display("  MISMATCH [%0d] addr=%0d got=%h exp=%h",
                             got, base+got, d[15:0], exp);
                end
                got = got + 1;
                for (g=0; g<drain_gap; g=g+1) @(posedge aclk);
            end else if (st[4]) begin
                $display("  ERROR bit set mid-burst (st=%h) at got=%0d", st, got);
                errors = errors + 1; got = count; // bail
            end
        end
        // wait done
        axil_read(R_STAT, st);
        while (!st[1]) axil_read(R_STAT, st);
        $display("  burst base=%0d count=%0d drained=%0d (gap=%0d)%s",
                 base, count, got, drain_gap, (got==count)?"":"  <-- SHORT");
    end endtask

    integer k;
    initial begin
        aresetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; errors=0; checks=0;
        repeat (5) @(posedge aclk); #1; aresetn=1;

        $display("============================================================");
        $display("  tb_norflash_reader");
        $display("============================================================");

        // sanity: VERSION remains readable while flash initialization runs.
        axil_read(R_VER, tmp);
        $display("[VER] 0x%h (expect 4E4F5230)", tmp);
        if (tmp !== 32'h4E4F5230) errors = errors + 1;
        axil_read(R_CAP, tmp);
        $display("[CAP] 0x%h (expect 4D540118)", tmp);
        checks = checks + 1;
        if (tmp !== 32'h4D540118) errors = errors + 1;

        // (a) RST# must stay low for the programmed pulse, then rise while
        // CE#/OE# remain inactive.  Program a read before init_done; START must
        // be deferred (not lost) and execute after the recovery interval.
        $display("(a) reset/init gate + deferred START");
        checks = checks + 1;
        if (flash_rst_n !== 1'b0) begin
            $display("  RST# was not low during initialization"); errors=errors+1;
        end
        while (dut.init_cnt < RST_LOW_CYC) begin
            @(posedge aclk); #2;
            checks = checks + 1;
            if (flash_rst_n !== 1'b0 || flash_ce_n !== 1'b1 || flash_oe_n !== 1'b1) begin
                $display("  unsafe init bus @cnt=%0d rst/ce/oe=%b/%b/%b",
                         dut.init_cnt, flash_rst_n, flash_ce_n, flash_oe_n);
                errors=errors+1;
            end
        end
        @(posedge aclk); #2;
        checks = checks + 1;
        if (flash_rst_n !== 1'b1 || flash_ce_n !== 1'b1 || flash_oe_n !== 1'b1) begin
            $display("  RST# release or bus inactivity check failed"); errors=errors+1;
        end

        axil_write(R_BASE, 32'd7);
        axil_write(R_WCNT, 32'd1);
        axil_write(R_CTRL, 32'h1);
        axil_read(R_STAT, tmp);
        checks = checks + 1;
        if (tmp[5] !== 1'b0 || tmp[0] !== 1'b0) begin
            $display("  read started before init_done (status=%h)", tmp); errors=errors+1;
        end
        while (!tmp[5]) begin
            checks = checks + 1;
            if (flash_ce_n !== 1'b1 || flash_oe_n !== 1'b1) begin
                $display("  flash selected during recovery (status=%h)", tmp); errors=errors+1;
            end
            axil_read(R_STAT, tmp);
        end
        begin : deferred_drain
            reg [31:0] st; reg [31:0] d; integer guard;
            guard = 0; st = 32'h4;
            while (st[2] && guard < 200) begin axil_read(R_STAT, st); guard=guard+1; end
            axil_read(R_DATA, d);
            checks = checks + 1;
            if (d[15:0] !== 16'd7) begin
                $display("  deferred read mismatch got=%h exp=0007", d[15:0]); errors=errors+1;
            end
            axil_read(R_STAT, st);
            while (!st[1] && guard < 300) begin axil_read(R_STAT, st); guard=guard+1; end
            checks = checks + 1;
            if (!st[1] || st[4]) begin
                $display("  deferred read did not finish cleanly st=%h", st); errors=errors+1;
            end
        end

        // (b) single word
        $display("(b) single word @addr 7");
        run_burst(24'd7, 16'd1, 0);

        // (c) one full 16-word page, page-aligned base
        $display("(c) full 16-word page @addr 16");
        run_burst(24'd16, 16'd16, 0);

        // (d) multi-page crossing (base mid-page, 40 words -> crosses 16,32,48...)
        $display("(d) 40 words @addr 10 (crosses page boundaries)");
        run_burst(24'd10, 16'd40, 0);

        // (e) longer run (same logic as real 16000)
        $display("(e) 1000 words @addr 100");
        run_burst(24'd100, 16'd1000, 0);

        // (f) back-pressure: drain with 8-cycle gaps -> FIFO fills, FSM stalls
        $display("(f) 200 words @addr 64 with slow drain (back-pressure)");
        run_burst(24'd64, 16'd200, 8);

        // (g) watchdog: start a read, never drain -> err must set
        $display("(g) watchdog: start 200 words @addr 0, do not drain");
        axil_write(R_BASE, 32'd0);
        axil_write(R_WCNT, {16'b0, 16'd200});
        axil_write(R_CTRL, 32'h1);
        begin : wd_wait
            reg [31:0] st; integer guard;
            guard = 0;
            forever begin
                axil_read(R_STAT, st);
                if (st[4]) begin $display("  watchdog err set (st=%h) OK", st); disable wd_wait; end
                if (st[1] && !st[4]) begin
                    $display("  done WITHOUT err -- watchdog FAILED"); errors=errors+1; disable wd_wait;
                end
                guard = guard + 1;
                if (guard > 5000) begin
                    $display("  watchdog never tripped -- FAIL"); errors=errors+1; disable wd_wait;
                end
            end
        end

        $display("============================================================");
        $display("  checks=%0d errors=%0d : %s", checks, errors,
                 (errors==0)?">>> PASS <<<":">>> FAIL <<<");
        $display("============================================================");
        $finish;
    end

    // global timeout
    initial begin #20_000_000; $display("Error: global timeout"); $finish; end
endmodule
