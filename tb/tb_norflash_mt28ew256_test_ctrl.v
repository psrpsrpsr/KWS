`timescale 1ns / 1ps
// ============================================================================
// tb_norflash_mt28ew256_test_ctrl.v
//
// End-to-end self-check for the disposable MT28EW256 bring-up controller.
// The test intentionally proves the safety gates before performing destructive
// operations in scratch sector 1 (word base 0x010000).
// ============================================================================
module tb_norflash_mt28ew256_test_ctrl #(
    parameter [7:0] DUT_LAST_SCRATCH_SECTOR = 8'h08
);
    localparam integer AXI_AW = 6;
    localparam integer FLASH_AW = 24;
    localparam integer CLK_PERIOD = 10;

    localparam [5:0] R_CMD    = 6'h00;
    localparam [5:0] R_STATUS = 6'h04;
    localparam [5:0] R_ADDR   = 6'h08;
    localparam [5:0] R_WCOUNT = 6'h0c;
    localparam [5:0] R_WDATA  = 6'h10;
    localparam [5:0] R_RDATA  = 6'h14;
    localparam [5:0] R_ID01   = 6'h18;
    localparam [5:0] R_CONFIG = 6'h1c;
    localparam [5:0] R_VERSION= 6'h20;
    localparam [5:0] R_ID23   = 6'h24;
    localparam [5:0] R_SAFETY = 6'h28;
    localparam [5:0] R_POLICY = 6'h2c;

    localparam [7:0] OP_RESET   = 8'd1;
    localparam [7:0] OP_AUTOSEL = 8'd2;
    localparam [7:0] OP_CFI     = 8'd3;
    localparam [7:0] OP_ERASE   = 8'd4;
    localparam [7:0] OP_PROG    = 8'd5;
    localparam [7:0] OP_WRBUF   = 8'd6;
    localparam [7:0] OP_READ    = 8'd7;

    localparam [31:0] ARM_MAGIC = 32'h4d54_3238; // "MT28"
    localparam [FLASH_AW-1:0] SCRATCH_BASE = 24'h01_0000;
    localparam [7:0] AFTER_SCRATCH_SECTOR = DUT_LAST_SCRATCH_SECTOR + 8'd1;
    localparam [FLASH_AW-1:0] LAST_SCRATCH_BASE =
        {DUT_LAST_SCRATCH_SECTOR, 16'h0000};
    localparam [FLASH_AW-1:0] AFTER_SCRATCH_BASE =
        {AFTER_SCRATCH_SECTOR, 16'h0000};
    localparam [31:0] EXPECTED_POLICY =
        {15'b0, 1'b1, DUT_LAST_SCRATCH_SECTOR, 8'h01};

    reg aclk;
    reg aresetn;
    reg  [AXI_AW-1:0] awaddr;
    reg               awvalid;
    wire              awready;
    reg  [31:0]       wdata;
    reg  [3:0]        wstrb;
    reg               wvalid;
    wire              wready;
    wire [1:0]        bresp;
    wire              bvalid;
    reg               bready;
    reg  [AXI_AW-1:0] araddr;
    reg               arvalid;
    wire              arready;
    wire [31:0]       rdata;
    wire [1:0]        rresp;
    wire              rvalid;
    reg               rready;

    wire [FLASH_AW-1:0] flash_a;
    wire [15:0] flash_dq_i;
    wire [15:0] flash_dq_o;
    wire        flash_dq_t;
    wire        flash_ce_n;
    wire        flash_oe_n;
    wire        flash_we_n;
    wire        flash_rst_n;
    wire        flash_wp_n;
    wire        flash_byte_n;
    wire        flash_ryby_n;
    wire [15:0] flash_dq;
    reg         force_err;
    reg         force_abort;
    reg         force_fast_done;

    assign flash_dq = flash_dq_t ? 16'hzzzz : flash_dq_o;
    assign flash_dq_i = flash_dq;

    integer checks;
    integer errors;
    integer k;
    integer writes_before;
    integer erases_before;
    integer aborts_before;
    integer dq5_before;
    integer guard;
    reg [31:0] tmp;
    reg [31:0] status;

    norflash_mt28ew256_test_ctrl #(
        .A_WIDTH(FLASH_AW),
        .SCRATCH_SECTOR(8'h01),
        .LAST_SCRATCH_SECTOR(DUT_LAST_SCRATCH_SECTOR)
    ) dut (
        .s_axi_aclk(aclk),
        .s_axi_aresetn(aresetn),
        .s_axi_awaddr(awaddr),
        .s_axi_awvalid(awvalid),
        .s_axi_awready(awready),
        .s_axi_wdata(wdata),
        .s_axi_wstrb(wstrb),
        .s_axi_wvalid(wvalid),
        .s_axi_wready(wready),
        .s_axi_bresp(bresp),
        .s_axi_bvalid(bvalid),
        .s_axi_bready(bready),
        .s_axi_araddr(araddr),
        .s_axi_arvalid(arvalid),
        .s_axi_arready(arready),
        .s_axi_rdata(rdata),
        .s_axi_rresp(rresp),
        .s_axi_rvalid(rvalid),
        .s_axi_rready(rready),
        .flash_a(flash_a),
        .flash_dq_i(flash_dq_i),
        .flash_dq_o(flash_dq_o),
        .flash_dq_t(flash_dq_t),
        .flash_ce_n(flash_ce_n),
        .flash_oe_n(flash_oe_n),
        .flash_we_n(flash_we_n),
        .flash_rst_n(flash_rst_n),
        .flash_wp_n(flash_wp_n),
        .flash_byte_n(flash_byte_n),
        .flash_ryby_n(flash_ryby_n)
    );

    flash_model_mt28ew256_prog #(
        .A_WIDTH(FLASH_AW),
        // Nine sectors are needed so upper-bound tests do not alias sector 8
        // onto sector 0 through the model's modulo addressing.
        .MEM_WORDS(589824),
        .SECTOR_WORDS(65536),
        .WB_PAGE_WORDS(512)
    ) flash (
        .a(flash_a),
        .dq(flash_dq),
        .ce_n(flash_ce_n),
        .oe_n(flash_oe_n),
        .we_n(flash_we_n),
        .rst_n(flash_rst_n),
        .wp_n(flash_wp_n),
        .byte_n(flash_byte_n),
        .ryby_n(flash_ryby_n),
        .force_err(force_err),
        .force_abort(force_abort),
        .force_fast_done(force_fast_done)
    );

    initial begin
        aclk = 1'b0;
        forever #(CLK_PERIOD/2) aclk = ~aclk;
    end

    // AXI-Lite master tasks follow the repository convention: drive #1 after
    // the clock edge and sample only after the corresponding handshake.
    task axil_write;
        input [AXI_AW-1:0] addr;
        input [31:0] data;
        begin
            @(posedge aclk); #1;
            awaddr = addr;
            awvalid = 1'b1;
            wdata = data;
            wstrb = 4'hf;
            wvalid = 1'b1;
            bready = 1'b1;
            @(posedge aclk);
            while (!(awready && wready))
                @(posedge aclk);
            #1;
            awvalid = 1'b0;
            wvalid = 1'b0;
            @(posedge aclk);
            while (!bvalid)
                @(posedge aclk);
            #2;
            if (bresp !== 2'b00) begin
                errors = errors + 1;
                $display("AXI write response FAIL addr=%h bresp=%b", addr, bresp);
            end
            bready = 1'b0;
        end
    endtask

    task axil_write_strb;
        input [AXI_AW-1:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(posedge aclk); #1;
            awaddr = addr;
            awvalid = 1'b1;
            wdata = data;
            wstrb = strb;
            wvalid = 1'b1;
            bready = 1'b1;
            @(posedge aclk);
            while (!(awready && wready))
                @(posedge aclk);
            #1;
            awvalid = 1'b0;
            wvalid = 1'b0;
            @(posedge aclk);
            while (!bvalid)
                @(posedge aclk);
            #2;
            if (bresp !== 2'b00) begin
                errors = errors + 1;
                $display("AXI partial write response FAIL addr=%h bresp=%b",
                         addr, bresp);
            end
            bready = 1'b0;
        end
    endtask

    task axil_read;
        input [AXI_AW-1:0] addr;
        output [31:0] data;
        begin
            @(posedge aclk); #1;
            araddr = addr;
            arvalid = 1'b1;
            rready = 1'b1;
            @(posedge aclk);
            while (!arready)
                @(posedge aclk);
            #1;
            arvalid = 1'b0;
            @(posedge aclk);
            while (!rvalid)
                @(posedge aclk);
            #2;
            data = rdata;
            if (rresp !== 2'b00) begin
                errors = errors + 1;
                $display("AXI read response FAIL addr=%h rresp=%b", addr, rresp);
            end
            rready = 1'b0;
        end
    endtask

    task expect_true;
        input [8*72-1:0] what;
        input condition;
        begin
            checks = checks + 1;
            if (!condition) begin
                errors = errors + 1;
                $display("  FAIL: %0s", what);
            end else begin
                $display("  PASS: %0s", what);
            end
        end
    endtask

    task expect32;
        input [8*72-1:0] what;
        input [31:0] got;
        input [31:0] expected;
        begin
            checks = checks + 1;
            if (got !== expected) begin
                errors = errors + 1;
                $display("  FAIL: %0s got=%08h expected=%08h", what, got, expected);
            end else begin
                $display("  PASS: %0s = %08h", what, got);
            end
        end
    endtask

    // Fire one controller opcode and wait for STATUS.done.  The guard proves
    // that DQ1/DQ5 paths cannot leave software polling forever.
    task run_cmd;
        input [7:0] opcode;
        output [31:0] final_status;
        integer guard;
        reg [31:0] st;
        begin
            axil_write(R_CMD, {24'h0, opcode});
            guard = 0;
            st = 0;
            while (!st[1] && guard < 250000) begin
                axil_read(R_STATUS, st);
                guard = guard + 1;
            end
            if (guard >= 250000) begin
                errors = errors + 1;
                $display("  FAIL: opcode %0d timed out", opcode);
            end
            final_status = st;
        end
    endtask

    task set_flash_addr;
        input [FLASH_AW-1:0] address;
        begin
            axil_write(R_ADDR, {{(32-FLASH_AW){1'b0}}, address});
        end
    endtask

    task flash_read;
        input [FLASH_AW-1:0] address;
        output [15:0] value;
        reg [31:0] st;
        reg [31:0] rd;
        begin
            set_flash_addr(address);
            run_cmd(OP_READ, st);
            if (st[2]) begin
                errors = errors + 1;
                $display("  FAIL: READ command error at flash word %h", address);
            end
            axil_read(R_RDATA, rd);
            value = rd[15:0];
        end
    endtask

    task check_flash_word;
        input [FLASH_AW-1:0] address;
        input [15:0] expected;
        reg [15:0] got;
        begin
            flash_read(address, got);
            checks = checks + 1;
            if (got !== expected) begin
                errors = errors + 1;
                $display("  FAIL: flash[%h]=%04h expected=%04h", address, got, expected);
            end else begin
                $display("  PASS: flash[%h]=%04h", address, got);
            end
        end
    endtask

    task program_word;
        input [FLASH_AW-1:0] address;
        input [15:0] value;
        output [31:0] final_status;
        begin
            set_flash_addr(address);
            axil_write(R_WDATA, {16'h0000, value});
            run_cmd(OP_PROG, final_status);
        end
    endtask

    task cfi_check;
        input [FLASH_AW-1:0] address;
        input [15:0] expected;
        reg [15:0] got;
        begin
            flash_read(address, got);
            checks = checks + 1;
            if (got !== expected) begin
                errors = errors + 1;
                $display("  FAIL: CFI[%02h]=%04h expected=%04h", address[7:0], got, expected);
            end else begin
                $display("  PASS: CFI[%02h]=%04h", address[7:0], got);
            end
        end
    endtask

    // Error recovery intentionally revokes the proof/arm latch.  Repeat the
    // complete non-destructive profile before testing another destructive op.
    task restore_safety_proof;
        reg [31:0] st;
        reg [31:0] safe;
        begin
            run_cmd(OP_AUTOSEL, st);
            expect_true("recovery AUTO SELECT succeeds", !st[2]);
            run_cmd(OP_CFI, st);
            expect_true("recovery CFI entry succeeds", !st[2]);
            cfi_check(24'h10, 16'h0051);
            cfi_check(24'h11, 16'h0052);
            cfi_check(24'h12, 16'h0059);
            cfi_check(24'h27, 16'h0019);
            cfi_check(24'h2a, 16'h000a);
            cfi_check(24'h2c, 16'h0001);
            cfi_check(24'h2d, 16'h00ff);
            cfi_check(24'h2e, 16'h0000);
            cfi_check(24'h2f, 16'h0000);
            cfi_check(24'h30, 16'h0002);
            run_cmd(OP_RESET, st);
            expect_true("recovery RESET exits CFI mode", !st[2]);
            axil_write(R_SAFETY, ARM_MAGIC);
            axil_read(R_SAFETY, safe);
            expect_true("recovery profile is armed", safe[2:0] === 3'b111);
        end
    endtask

    reg [15:0] rd16;
    initial begin
        aresetn = 1'b0;
        awaddr = 0;
        awvalid = 0;
        wdata = 0;
        wstrb = 0;
        wvalid = 0;
        bready = 0;
        araddr = 0;
        arvalid = 0;
        rready = 0;
        force_err = 0;
        force_abort = 0;
        force_fast_done = 0;
        checks = 0;
        errors = 0;

        repeat (8) @(posedge aclk);
        #1 aresetn = 1'b1;
        repeat (140) @(posedge aclk); // controller hardware-reset/init interval

        $display("============================================================");
        $display("  MT28EW256 PPI destructive-test controller simulation");
        $display("============================================================");

        $display("[1] identity and initial safety state");
        axil_read(R_VERSION, tmp);
        expect32("VERSION is MT28", tmp, 32'h4d54_3238);
        axil_read(R_POLICY, tmp);
        expect32("POLICY exposes the configured destructive range",
                 tmp, EXPECTED_POLICY);
        axil_read(R_SAFETY, tmp);
        expect_true("power-up profile/cfi/armed all clear", tmp[2:0] === 3'b000);

        $display("[2] destructive commands are rejected before probe/arm");
        erases_before = flash.completed_erases;
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("unprobed erase reports err+bad_cmd", status[2] && status[7]);
        expect_true("unprobed erase never reaches flash", flash.completed_erases == erases_before);
        program_word(SCRATCH_BASE + 24'h20, 16'h1234, status);
        expect_true("unprobed program reports err+bad_cmd", status[2] && status[7]);
        check_flash_word(SCRATCH_BASE + 24'h20, 16'hffff);

        writes_before = flash.accepted_writes;
        run_cmd(8'hff, status);
        expect_true("unknown opcode reports err+bad_cmd", status[2] && status[7]);
        expect_true("unknown opcode emits no flash writes",
                    flash.accepted_writes == writes_before);

        $display("[3] full four-word AUTO SELECT profile");
        run_cmd(OP_AUTOSEL, status);
        expect_true("AUTO SELECT command succeeds", !status[2]);
        axil_read(R_ID01, tmp);
        expect32("ID01={227E,0089}", tmp, 32'h227e_0089);
        axil_read(R_ID23, tmp);
        expect32("ID23={2201,2222}", tmp, 32'h2201_2222);
        axil_read(R_SAFETY, tmp);
        expect_true("profile_ok set but not cfi_ok/armed", tmp[2:0] === 3'b001);

        $display("[4] bad magic and premature correct magic cannot arm");
        axil_write(R_SAFETY, 32'hdead_beef);
        axil_read(R_SAFETY, tmp);
        expect_true("wrong magic does not arm", !tmp[2]);
        axil_write(R_SAFETY, ARM_MAGIC);
        axil_read(R_SAFETY, tmp);
        expect_true("correct magic before CFI does not arm", !tmp[2]);

        $display("[5] CFI QRY and MT28EW256 geometry");
        run_cmd(OP_CFI, status);
        expect_true("enter CFI succeeds", !status[2]);
        cfi_check(24'h10, 16'h0051);
        cfi_check(24'h11, 16'h0052);
        cfi_check(24'h12, 16'h0059);
        cfi_check(24'h27, 16'h0019);
        cfi_check(24'h2a, 16'h000a);
        cfi_check(24'h2c, 16'h0001);
        cfi_check(24'h2d, 16'h00ff);
        cfi_check(24'h2e, 16'h0000);
        cfi_check(24'h2f, 16'h0000);
        cfi_check(24'h30, 16'h0002);
        axil_read(R_SAFETY, tmp);
        expect_true("CFI proof complete, still disarmed", tmp[2:0] === 3'b011);
        run_cmd(OP_RESET, status);

        $display("[6] profile+CFI still reject destructive operation until armed");
        erases_before = flash.completed_erases;
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("unarmed erase reports err+bad_cmd", status[2] && status[7]);
        expect_true("unarmed erase never reaches flash", flash.completed_erases == erases_before);

        $display("[7] correct magic arms; sector-0 remains protected");
        axil_write_strb(R_SAFETY, ARM_MAGIC, 4'h1);
        axil_read(R_SAFETY, tmp);
        expect_true("partial-strobe magic cannot arm", !tmp[2]);
        axil_write(R_SAFETY, ARM_MAGIC);
        axil_read(R_SAFETY, tmp);
        expect_true("correct magic arms after both probes", tmp[2:0] === 3'b111);
        axil_read(R_STATUS, tmp);
        expect_true("STATUS mirrors profile/cfi/armed", tmp[20:18] === 3'b111);

        // A handshake with no byte lanes enabled is not a register write.
        // Prove that even an ERASE payload cannot reach the flash this way.
        writes_before = flash.accepted_writes;
        axil_write_strb(R_CMD, {24'h0, OP_ERASE}, 4'h0);
        repeat (20) @(posedge aclk);
        expect_true("zero-strobe ERASE command emits no flash writes",
                    flash.accepted_writes == writes_before);

        axil_write(R_WDATA, 32'h0000_1111);
        run_cmd(OP_RESET, status);
        expect_true("RESET flushes staged payload data", status[5]);

        set_flash_addr(SCRATCH_BASE + 24'h0100);
        axil_write(R_WDATA, 32'h0000_1111);
        axil_write(R_WDATA, 32'h0000_2222);
        writes_before = flash.accepted_writes;
        run_cmd(OP_PROG, status);
        expect_true("word program rejects FIFO count other than one",
                    status[2] && status[7] && status[5]);
        expect_true("overfilled word program emits no flash writes",
                    flash.accepted_writes == writes_before);

        set_flash_addr(SCRATCH_BASE + 24'h0120);
        axil_write(R_WCOUNT, 32'd1);
        axil_write(R_WDATA, 32'h0000_3333);
        axil_write(R_WDATA, 32'h0000_4444);
        writes_before = flash.accepted_writes;
        run_cmd(OP_WRBUF, status);
        expect_true("WRBUF rejects FIFO count unequal to WCOUNT",
                    status[2] && status[7] && status[5]);
        expect_true("mismatched WRBUF emits no flash writes",
                    flash.accepted_writes == writes_before);

        // SAFETY must remain an emergency brake even while the sequencer is
        // busy. Launch a real erase, disarm during status polling, then prove
        // the array command can finish but authorization stays revoked.
        set_flash_addr(SCRATCH_BASE);
        axil_write(R_CMD, {24'h0, OP_ERASE});
        guard = 0;
        while (dut.cstate !== 3'd3 && guard < 500) begin
            @(posedge aclk);
            guard = guard + 1;
        end
        expect_true("erase reached in-flight polling state", dut.cstate === 3'd3);
        axil_write(R_SAFETY, 32'h0000_0000);
        axil_read(R_SAFETY, tmp);
        expect_true("in-flight SAFETY write immediately disarms", !tmp[2]);
        guard = 0;
        tmp = 32'h0000_0000;
        while (!tmp[1] && guard < 10000) begin
            axil_read(R_STATUS, tmp);
            guard = guard + 1;
        end
        expect_true("erase completes after asynchronous disarm", tmp[1] && !tmp[2]);
        axil_write(R_SAFETY, ARM_MAGIC);
        axil_read(R_SAFETY, tmp);
        expect_true("explicit magic re-arms after command completion",
                    tmp[2:0] === 3'b111);

        erases_before = flash.completed_erases;
        set_flash_addr(24'h00_0000);
        run_cmd(OP_ERASE, status);
        expect_true("armed erase of sector0 is rejected", status[2] && status[7]);
        expect_true("sector0 erase never reaches flash", flash.completed_erases == erases_before);

        $display("[7b] configured upper boundary is usable; crossing is rejected");
        set_flash_addr(LAST_SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("last policy-sector erase succeeds", !status[2]);

        set_flash_addr(LAST_SCRATCH_BASE + 24'hff_e0);
        axil_write(R_WCOUNT, 32'd32);
        for (k = 0; k < 32; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'h9000 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("last legal 32-word buffer in policy range succeeds", !status[2]);
        for (k = 0; k < 32; k = k + 1)
            check_flash_word(LAST_SCRATCH_BASE + 24'hff_e0 + k,
                             16'h9000 + k);

        writes_before = flash.accepted_writes;
        set_flash_addr(LAST_SCRATCH_BASE + 24'hff_f0);
        axil_write(R_WCOUNT, 32'd32);
        for (k = 0; k < 32; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'ha000 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("WRBUF crossing policy upper bound is rejected",
                    status[2] && status[7]);
        expect_true("upper-bound crossing emits no flash writes",
                    flash.accepted_writes == writes_before);

        erases_before = flash.completed_erases;
        set_flash_addr(AFTER_SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("first sector above policy is rejected", status[2] && status[7]);
        expect_true("above-policy erase never reaches flash",
                    flash.completed_erases == erases_before);

        writes_before = flash.accepted_writes;
        program_word(AFTER_SCRATCH_BASE + 24'h20, 16'h1234, status);
        expect_true("above-policy word program is rejected", status[2] && status[7]);
        expect_true("above-policy word program emits no flash writes",
                    flash.accepted_writes == writes_before);

        writes_before = flash.accepted_writes;
        set_flash_addr(AFTER_SCRATCH_BASE + 24'h200);
        axil_write(R_WCOUNT, 32'd4);
        for (k = 0; k < 4; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'hb000 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("above-policy WRBUF is rejected", status[2] && status[7]);
        expect_true("above-policy WRBUF emits no flash writes",
                    flash.accepted_writes == writes_before);

        $display("[8] erase scratch sector 1");
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("sector1 erase succeeds", !status[2]);
        check_flash_word(SCRATCH_BASE, 16'hffff);
        check_flash_word(SCRATCH_BASE + 24'hffff, 16'hffff);

        $display("[9] word program, readback, and 1-to-0 behavior");
        program_word(SCRATCH_BASE + 24'h20, 16'ha55a, status);
        expect_true("word program succeeds", !status[2]);
        check_flash_word(SCRATCH_BASE + 24'h20, 16'ha55a);
        program_word(SCRATCH_BASE + 24'h20, 16'h0f0f, status);
        expect_true("second word program succeeds", !status[2]);
        check_flash_word(SCRATCH_BASE + 24'h20, 16'h050a);
        program_word(SCRATCH_BASE + 24'h20, 16'hffff, status);
        expect_true("attempted 0-to-1 command completes", !status[2]);
        check_flash_word(SCRATCH_BASE + 24'h20, 16'h050a);

        $display("[10] re-erase restores programmed word");
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("re-erase succeeds", !status[2]);
        check_flash_word(SCRATCH_BASE + 24'h20, 16'hffff);

        $display("[11] aligned 32-word write-buffer program and readback");
        set_flash_addr(SCRATCH_BASE + 24'h200);
        axil_write(R_WCOUNT, 32'd32);
        for (k = 0; k < 32; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'h6000 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("aligned 32-word WRBUF succeeds", !status[2]);
        expect_true("WRBUF status polling uses last programmed address",
                    flash.last_poll_addr === (SCRATCH_BASE + 24'h21f));
        for (k = 0; k < 32; k = k + 1)
            check_flash_word(SCRATCH_BASE + 24'h200 + k, 16'h6000 + k);

        $display("[11b] already-complete WRBUF with array DQ1=1 is not an abort");
        force_fast_done = 1'b1;
        set_flash_addr(SCRATCH_BASE + 24'h300);
        axil_write(R_WCOUNT, 32'd4);
        // Every programmed word has bit 1 set.  In particular, the poll
        // address returns DQ1=1 after the zero-delay operation has completed.
        for (k = 0; k < 4; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'ha002 + (k * 4))});
        run_cmd(OP_WRBUF, status);
        force_fast_done = 1'b0;
        expect_true("stable DQ6 wins over ordinary array DQ1", !status[2]);
        for (k = 0; k < 4; k = k + 1)
            check_flash_word(SCRATCH_BASE + 24'h300 + k,
                             16'ha002 + (k * 4));

        $display("[12] controller rejects a 32-word transfer crossing 512-word page");
        writes_before = flash.accepted_writes;
        set_flash_addr(SCRATCH_BASE + 24'h5f0);
        axil_write(R_WCOUNT, 32'd32);
        for (k = 0; k < 32; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'h7000 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("cross-page WRBUF reports err+bad_cmd", status[2] && status[7]);
        expect_true("cross-page WRBUF emits no flash writes", flash.accepted_writes == writes_before);
        check_flash_word(SCRATCH_BASE + 24'h5f0, 16'hffff);
        check_flash_word(SCRATCH_BASE + 24'h600, 16'hffff);

        $display("[13] injected DQ1 buffer abort is reset and cannot hang");
        aborts_before = flash.observed_aborts;
        force_abort = 1'b1;
        set_flash_addr(SCRATCH_BASE + 24'h400);
        axil_write(R_WCOUNT, 32'd4);
        for (k = 0; k < 4; k = k + 1)
            axil_write(R_WDATA, {16'h0000, (16'h8100 + k)});
        run_cmd(OP_WRBUF, status);
        expect_true("DQ1 abort reports controller error", status[2]);
        expect_true("model observed injected DQ1 abort", flash.observed_aborts == aborts_before + 1);
        force_abort = 1'b0;
        expect_true("three-cycle abort reset released RYBY", flash_ryby_n === 1'b1);
        check_flash_word(SCRATCH_BASE + 24'h400, 16'hffff);
        axil_read(R_SAFETY, tmp);
        expect_true("DQ1 recovery revokes proof and arm", !tmp[2]);

        $display("[14] re-probe, then inject a real DQ5 error without hanging");
        restore_safety_proof;
        dq5_before = flash.observed_dq5_errors;
        force_err = 1'b1;
        program_word(SCRATCH_BASE + 24'h480, 16'h5aa5, status);
        expect_true("DQ5 program failure reports controller error", status[2]);
        expect_true("model observed injected DQ5 error",
                    flash.observed_dq5_errors == dq5_before + 1);
        force_err = 1'b0;
        expect_true("DQ5 recovery reset released RYBY", flash_ryby_n === 1'b1);
        check_flash_word(SCRATCH_BASE + 24'h480, 16'h5aa5);
        axil_read(R_SAFETY, tmp);
        expect_true("DQ5 recovery revokes proof and arm", !tmp[2]);
        erases_before = flash.completed_erases;
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("post-DQ5 destructive command is fail-closed",
                    status[2] && status[7]);
        expect_true("post-DQ5 rejected erase never reaches flash",
                    flash.completed_erases == erases_before);

        $display("[15] re-probe after DQ5, then erase/read normally");
        restore_safety_proof;
        set_flash_addr(SCRATCH_BASE);
        run_cmd(OP_ERASE, status);
        expect_true("erase succeeds after explicit DQ5 re-arm", !status[2]);
        check_flash_word(SCRATCH_BASE + 24'h480, 16'hffff);

        $display("[16] MT28 AC timing assertions");
        expect_true("no tWP/tWPH/tWC/tDS/tAH/tASO/tOPH violation",
                    flash.timing_errors == 0);
        expect_true("all embedded operations used the required polling address",
                    flash.poll_address_errors == 0);

        $display("============================================================");
        $display("  checks=%0d errors=%0d : %0s", checks, errors,
                 (errors == 0) ? ">>> PASS <<<" : ">>> FAIL <<<");
        $display("============================================================");
        $finish;
    end

    initial begin
        #100_000_000;
        errors = errors + 1;
        $display("GLOBAL TIMEOUT: >>> FAIL <<<");
        $finish;
    end
endmodule
