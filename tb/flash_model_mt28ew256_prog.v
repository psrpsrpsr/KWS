`timescale 1ns / 1ps
// ============================================================================
// flash_model_mt28ew256_prog.v
//
// Small, self-checking behavioral model for Micron MT28EW256ABA (x16 mode).
// It is intentionally not a full vendor model.  It implements the command,
// identification, CFI, status-polling and array behavior exercised by
// norflash_mt28ew256_test_ctrl:
//
//   reset, AUTO SELECT, READ CFI, sector erase, word program and write-buffer
//   program (512-word hardware page; the controller normally sends 32 words).
//
// The simulated array contains two real-size 64K-word erase sectors.  Array
// programming is one-way (1 -> 0), and erase restores 16'hffff.  DQ6 toggles
// during an embedded operation, DQ5 reports injected program/erase failure,
// DQ1 reports a write-buffer abort, and RY/BY# is low while busy.
//
// force_err makes the next confirmed embedded operation stay busy with DQ5=1.
// force_abort makes the next write-buffer confirm stay busy with DQ1=1.  A
// DQ1 abort is deliberately cleared only by the full AA/55/F0 three-cycle
// BUFFERED PROGRAM ABORT AND RESET sequence.  force_fast_done gives program
// operations zero modeled latency, covering the case where the first poll
// already returns array data (whose ordinary DQ1 bit may legally be one).
//
// AC checks correspond to MT28EW256ABA Rev. G tables 32 and 34.  Violations
// increment timing_errors, which the system TB checks at the end.
// ============================================================================
module flash_model_mt28ew256_prog #(
    parameter integer A_WIDTH       = 24,
    parameter integer MEM_WORDS     = 131072, // two 64K-word sectors
    parameter integer SECTOR_WORDS  = 65536,
    parameter integer WB_PAGE_WORDS = 512,
    parameter integer TACC          = 105,    // ns
    parameter integer TPROG         = 500,    // shortened simulation time
    parameter integer TERASE        = 3000,
    parameter [15:0] MFR_ID         = 16'h0089,
    parameter [15:0] DEV_ID1        = 16'h227e,
    parameter [15:0] DEV_ID2        = 16'h2222,
    parameter [15:0] DEV_ID3        = 16'h2201
)(
    input  wire [A_WIDTH-1:0] a,
    inout  wire [15:0]        dq,
    input  wire               ce_n,
    input  wire               oe_n,
    input  wire               we_n,
    input  wire               rst_n,
    input  wire               wp_n,
    input  wire               byte_n,
    output wire               ryby_n,
    input  wire               force_err,
    input  wire               force_abort,
    input  wire               force_fast_done
);
    localparam [7:0] C_UNLOCK1 = 8'haa;
    localparam [7:0] C_UNLOCK2 = 8'h55;
    localparam [7:0] C_AUTOSEL = 8'h90;
    localparam [7:0] C_CFI     = 8'h98;
    localparam [7:0] C_PROGRAM = 8'ha0;
    localparam [7:0] C_ERASE   = 8'h80;
    localparam [7:0] C_ESECT   = 8'h30;
    localparam [7:0] C_WRBUF   = 8'h25;
    localparam [7:0] C_WBCONF  = 8'h29;
    localparam [7:0] C_RESET   = 8'hf0;

    localparam [A_WIDTH-1:0] A_UNLOCK1 = {{(A_WIDTH-11){1'b0}}, 11'h555};
    localparam [A_WIDTH-1:0] A_UNLOCK2 = {{(A_WIDTH-10){1'b0}}, 10'h2aa};
    localparam [A_WIDTH-1:0] A_CFI     = A_UNLOCK1;

    localparam [3:0] M_READ    = 4'd0;
    localparam [3:0] M_AUTOSEL = 4'd1;
    localparam [3:0] M_CFI     = 4'd2;
    localparam [3:0] M_PROG    = 4'd3;
    localparam [3:0] M_ERASE2  = 4'd4;
    localparam [3:0] M_ERASE3  = 4'd5;
    localparam [3:0] M_ERASEC  = 4'd6;
    localparam [3:0] M_WBCOUNT = 4'd7;
    localparam [3:0] M_WBDATA  = 4'd8;

    reg [15:0] mem [0:MEM_WORDS-1];
    reg [3:0] mode;
    reg [1:0] unlock_step;
    reg       busy_r;
    reg       dq5_err;
    reg       dq1_abort;
    reg       dq6_toggle;
    reg [1:0] abort_reset_step;
    integer   op_delay;
    integer   i;

    reg [A_WIDTH-1:0] wb_addr [0:WB_PAGE_WORDS-1];
    reg [15:0]        wb_data [0:WB_PAGE_WORDS-1];
    reg [A_WIDTH-1:0] wb_base;
    integer           wb_total;
    integer           wb_got;
    reg               wb_invalid;

    // Exposed hierarchically to the self-checking TB.
    integer timing_errors;
    integer accepted_writes;
    integer completed_programs;
    integer completed_erases;
    integer observed_aborts;
    integer observed_dq5_errors;
    integer poll_address_errors;
    reg [A_WIDTH-1:0] status_addr;
    reg [A_WIDTH-1:0] last_poll_addr;

    event embedded_op;
    assign ryby_n = busy_r ? 1'b0 : 1'b1;

    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1)
            mem[i] = 16'hffff;
        mode = M_READ;
        unlock_step = 0;
        busy_r = 0;
        dq5_err = 0;
        dq1_abort = 0;
        dq6_toggle = 0;
        abort_reset_step = 0;
        op_delay = 0;
        wb_base = 0;
        wb_total = 0;
        wb_got = 0;
        wb_invalid = 0;
        timing_errors = 0;
        accepted_writes = 0;
        completed_programs = 0;
        completed_erases = 0;
        observed_aborts = 0;
        observed_dq5_errors = 0;
        poll_address_errors = 0;
        status_addr = 0;
        last_poll_addr = 0;
    end

    // Normal embedded operation timer.  Injected errors do not trigger this
    // event and therefore remain busy until the controller resets the part.
    always @(embedded_op) begin
        busy_r = 1'b1;
        #(op_delay);
        if (!dq5_err && !dq1_abort)
            busy_r = 1'b0;
    end

    // Hardware reset always returns to array-read mode.
    always @(negedge rst_n) begin
        mode = M_READ;
        unlock_step = 0;
        busy_r = 0;
        dq5_err = 0;
        dq1_abort = 0;
        dq6_toggle = 0;
        abort_reset_step = 0;
        wb_total = 0;
        wb_got = 0;
        wb_invalid = 0;
    end

    // Toggle on each status read strobe while an embedded operation is active.
    always @(negedge oe_n)
        if (busy_r && !ce_n) begin
            last_poll_addr = a;
            if (a !== status_addr) begin
                poll_address_errors = poll_address_errors + 1;
                $display("MT28 POLL ADDR FAIL got=%h expected=%h at %0t",
                         a, status_addr, $time);
            end
            dq6_toggle = ~dq6_toggle;
        end

    task enter_dq5_error;
    begin
        busy_r = 1'b1;
        dq5_err = 1'b1;
        dq1_abort = 1'b0;
        dq6_toggle = 1'b0;
        observed_dq5_errors = observed_dq5_errors + 1;
    end
    endtask

    task enter_dq1_abort;
    begin
        busy_r = 1'b1;
        dq5_err = 1'b0;
        dq1_abort = 1'b1;
        dq6_toggle = 1'b0;
        abort_reset_step = 0;
        observed_aborts = observed_aborts + 1;
    end
    endtask

    task return_to_read;
    begin
        mode = M_READ;
        unlock_step = 0;
        busy_r = 0;
        dq5_err = 0;
        dq1_abort = 0;
        dq6_toggle = 0;
        abort_reset_step = 0;
        wb_total = 0;
        wb_got = 0;
        wb_invalid = 0;
    end
    endtask

    reg [A_WIDTH-1:0] latched_a;
    reg [15:0] latched_word;
    reg [7:0]  latched_cmd;
    integer sector_base;
    integer page_of_base;
    integer page_of_word;

    // MT28EW latches a WE#-controlled write on WE# rising while CE# is low.
    always @(posedge we_n) begin
        if (!ce_n && rst_n) begin
            latched_a = a;
            latched_word = dq;
            latched_cmd = dq[7:0];
            accepted_writes = accepted_writes + 1;

            // A write-buffer abort requires the complete AA/55/F0 sequence.
            if (dq1_abort) begin
                case (abort_reset_step)
                2'd0: begin
                    if (latched_a == A_UNLOCK1 && latched_cmd == C_UNLOCK1)
                        abort_reset_step = 2'd1;
                    else
                        abort_reset_step = 2'd0;
                end
                2'd1: begin
                    if (latched_a == A_UNLOCK2 && latched_cmd == C_UNLOCK2)
                        abort_reset_step = 2'd2;
                    else
                        abort_reset_step = 2'd0;
                end
                default: begin
                    if (latched_a == A_UNLOCK1 && latched_cmd == C_RESET)
                        return_to_read;
                    else
                        abort_reset_step = 2'd0;
                end
                endcase
            end else if (busy_r && dq5_err) begin
                // A regular program/erase error is cleared by READ/RESET.  The
                // controller uses the conservative AA/55/F0 sequence.
                if (latched_cmd == C_RESET)
                    return_to_read;
            end else if (!busy_r) begin
                case (mode)
                M_READ, M_AUTOSEL, M_CFI: begin
                    // F0 is valid from read, auto-select, and CFI modes.
                    if (latched_cmd == C_RESET) begin
                        return_to_read;
                    end else if (unlock_step == 2'd0) begin
                        if (latched_a == A_UNLOCK1 && latched_cmd == C_UNLOCK1)
                            unlock_step = 2'd1;
                        else if (latched_a == A_CFI && latched_cmd == C_CFI) begin
                            mode = M_CFI;
                            unlock_step = 0;
                        end else begin
                            unlock_step = 0;
                        end
                    end else if (unlock_step == 2'd1) begin
                        if (latched_a == A_UNLOCK2 && latched_cmd == C_UNLOCK2)
                            unlock_step = 2'd2;
                        else
                            unlock_step = 0;
                    end else begin
                        unlock_step = 0;
                        if (latched_a == A_UNLOCK1 && latched_cmd == C_AUTOSEL)
                            mode = M_AUTOSEL;
                        else if (latched_a == A_UNLOCK1 && latched_cmd == C_PROGRAM)
                            mode = M_PROG;
                        else if (latched_a == A_UNLOCK1 && latched_cmd == C_ERASE)
                            mode = M_ERASE2;
                        else if (latched_cmd == C_WRBUF) begin
                            mode = M_WBCOUNT;
                            wb_base = latched_a;
                            wb_total = 0;
                            wb_got = 0;
                            wb_invalid = 0;
                        end
                    end
                end

                M_PROG: begin
                    // Program data is not decoded as a command; 00F0 is legal.
                    mem[latched_a % MEM_WORDS] =
                        mem[latched_a % MEM_WORDS] & latched_word;
                    completed_programs = completed_programs + 1;
                    mode = M_READ;
                    status_addr = latched_a;
                    if (force_err)
                        enter_dq5_error;
                    else begin
                        dq5_err = 0;
                        dq1_abort = 0;
                        op_delay = force_fast_done ? 0 : TPROG;
                        -> embedded_op;
                    end
                end

                M_ERASE2: begin
                    if (latched_a == A_UNLOCK1 && latched_cmd == C_UNLOCK1)
                        mode = M_ERASE3;
                    else
                        return_to_read;
                end

                M_ERASE3: begin
                    if (latched_a == A_UNLOCK2 && latched_cmd == C_UNLOCK2)
                        mode = M_ERASEC;
                    else
                        return_to_read;
                end

                M_ERASEC: begin
                    if (latched_cmd == C_ESECT) begin
                        sector_base = (latched_a / SECTOR_WORDS) * SECTOR_WORDS;
                        for (i = 0; i < SECTOR_WORDS; i = i + 1)
                            mem[(sector_base + i) % MEM_WORDS] = 16'hffff;
                        completed_erases = completed_erases + 1;
                        mode = M_READ;
                        status_addr = latched_a;
                        if (force_err)
                            enter_dq5_error;
                        else begin
                            dq5_err = 0;
                            dq1_abort = 0;
                            op_delay = TERASE;
                            -> embedded_op;
                        end
                    end else begin
                        return_to_read;
                    end
                end

                M_WBCOUNT: begin
                    // N is encoded as N-1.  The count write must use the same
                    // block address supplied by the 25h load command.
                    wb_total = latched_word + 1;
                    wb_got = 0;
                    if ((latched_a / SECTOR_WORDS) != (wb_base / SECTOR_WORDS) ||
                        wb_total < 1 || wb_total > WB_PAGE_WORDS)
                        wb_invalid = 1'b1;
                    mode = M_WBDATA;
                end

                M_WBDATA: begin
                    if (wb_got < wb_total) begin
                        if (wb_got < WB_PAGE_WORDS) begin
                            wb_addr[wb_got] = latched_a;
                            wb_data[wb_got] = latched_word;
                        end
                        page_of_base = wb_base / WB_PAGE_WORDS;
                        page_of_word = latched_a / WB_PAGE_WORDS;
                        if (page_of_word != page_of_base ||
                            (latched_a / SECTOR_WORDS) != (wb_base / SECTOR_WORDS))
                            wb_invalid = 1'b1;
                        wb_got = wb_got + 1;
                    end else begin
                        // Confirm must use the original buffer address.
                        if (latched_a != wb_base || latched_cmd != C_WBCONF)
                            wb_invalid = 1'b1;
                        mode = M_READ;
                        status_addr = wb_addr[wb_total-1];
                        if (force_abort || wb_invalid) begin
                            enter_dq1_abort;
                        end else if (force_err) begin
                            enter_dq5_error;
                        end else begin
                            for (i = 0; i < wb_total; i = i + 1)
                                mem[wb_addr[i] % MEM_WORDS] =
                                    mem[wb_addr[i] % MEM_WORDS] & wb_data[i];
                            completed_programs = completed_programs + 1;
                            dq5_err = 0;
                            dq1_abort = 0;
                            op_delay = force_fast_done ? 0 : TPROG;
                            -> embedded_op;
                        end
                    end
                end

                default: return_to_read;
                endcase
            end
        end
    end

    // --------------------------------------------------------------------
    // Read path.  The bus is X during tACC so an early controller sample is
    // visible as a test failure instead of being accidentally accepted.
    // --------------------------------------------------------------------
    function [15:0] cfi_value;
        input [A_WIDTH-1:0] aa;
        begin
            case (aa[7:0])
            8'h10: cfi_value = 16'h0051; // Q
            8'h11: cfi_value = 16'h0052; // R
            8'h12: cfi_value = 16'h0059; // Y
            8'h13: cfi_value = 16'h0002; // AMD/Fujitsu command set
            8'h14: cfi_value = 16'h0000;
            8'h15: cfi_value = 16'h0040; // primary extended table
            8'h16: cfi_value = 16'h0000;
            8'h1b: cfi_value = 16'h0027;
            8'h1c: cfi_value = 16'h0036;
            8'h1f: cfi_value = 16'h0005;
            8'h20: cfi_value = 16'h0009;
            8'h21: cfi_value = 16'h0008;
            8'h22: cfi_value = 16'h0010;
            8'h23: cfi_value = 16'h0003;
            8'h24: cfi_value = 16'h0002;
            8'h25: cfi_value = 16'h0003;
            8'h26: cfi_value = 16'h0003;
            8'h27: cfi_value = 16'h0019; // 2^25 bytes = 256 Mbit
            8'h28: cfi_value = 16'h0002; // x8/x16 async interface
            8'h29: cfi_value = 16'h0000;
            8'h2a: cfi_value = 16'h000a; // 2^10 bytes = 512 x16 words
            8'h2b: cfi_value = 16'h0000;
            8'h2c: cfi_value = 16'h0001; // one erase region
            8'h2d: cfi_value = 16'h00ff; // 0xff + 1 = 256 sectors
            8'h2e: cfi_value = 16'h0000;
            8'h2f: cfi_value = 16'h0000;
            8'h30: cfi_value = 16'h0002; // 0x0200 * 256B = 128KB
            default: cfi_value = 16'h0000;
            endcase
        end
    endfunction

    function [15:0] read_value;
        input [A_WIDTH-1:0] aa;
        begin
            if (busy_r)
                read_value = {8'h00, 1'b0, dq6_toggle, dq5_err,
                              3'b000, dq1_abort, 1'b0};
            else begin
                case (mode)
                M_AUTOSEL: begin
                    case (aa[3:0])
                    4'h0: read_value = MFR_ID;
                    4'h1: read_value = DEV_ID1;
                    4'he: read_value = DEV_ID2;
                    4'hf: read_value = DEV_ID3;
                    default: read_value = 16'hffff;
                    endcase
                end
                M_CFI: read_value = cfi_value(aa);
                default: read_value = mem[aa % MEM_WORDS];
                endcase
            end
        end
    endfunction

    reg [15:0] dq_r;
    reg        drive_dq;
    assign dq = drive_dq ? dq_r : 16'hzzzz;

    always @(a or ce_n or oe_n or we_n or rst_n) begin
        if (!rst_n || ce_n || oe_n || (we_n !== 1'b1)) begin
            drive_dq = 1'b0;
            dq_r = 16'hxxxx;
        end else begin
            drive_dq = 1'b0;
            dq_r = 16'hxxxx;
            #(TACC);
            if (rst_n && !ce_n && !oe_n && we_n) begin
                dq_r = read_value(a);
                drive_dq = 1'b1;
            end
        end
    end

    // --------------------------------------------------------------------
    // AC timing assertions (all times are ns due to the module timescale).
    // --------------------------------------------------------------------
    time last_addr_change;
    time last_dq_change;
    time last_we_fall;
    time last_we_rise;
    time last_write_rise;
    time last_oe_rise;
    reg  have_we_fall;
    reg  have_we_rise;
    reg  have_write_rise;
    reg  have_oe_rise;

    initial begin
        last_addr_change = 0;
        last_dq_change = 0;
        last_we_fall = 0;
        last_we_rise = 0;
        last_write_rise = 0;
        last_oe_rise = 0;
        have_we_fall = 0;
        have_we_rise = 0;
        have_write_rise = 0;
        have_oe_rise = 0;
    end

    always @(a) begin
        if (have_we_fall && (($time - last_we_fall) < 45)) begin
            timing_errors = timing_errors + 1;
            $display("MT28 AC FAIL tAH=%0t ns (<45) at %0t", $time-last_we_fall, $time);
        end
        last_addr_change = $time;
    end

    always @(dq)
        last_dq_change = $time;

    always @(negedge we_n) begin
        if (!ce_n && rst_n) begin
            if (have_we_rise && (($time - last_we_rise) < 20)) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tWPH=%0t ns (<20) at %0t", $time-last_we_rise, $time);
            end
            last_we_fall = $time;
            have_we_fall = 1'b1;
        end
    end

    always @(posedge we_n) begin
        if (!ce_n && rst_n && have_we_fall) begin
            if (($time - last_we_fall) < 35) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tWP=%0t ns (<35) at %0t", $time-last_we_fall, $time);
            end
            if (($time - last_dq_change) < 30) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tDS=%0t ns (<30) at %0t", $time-last_dq_change, $time);
            end
            if (have_write_rise && (($time - last_write_rise) < 60)) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tWC=%0t ns (<60) at %0t", $time-last_write_rise, $time);
            end
            last_write_rise = $time;
            have_write_rise = 1'b1;
            last_we_rise = $time;
            have_we_rise = 1'b1;
        end
    end

    always @(posedge oe_n) begin
        if (busy_r && !ce_n) begin
            last_oe_rise = $time;
            have_oe_rise = 1'b1;
        end
    end

    always @(negedge oe_n) begin
        if (busy_r && !ce_n) begin
            if (($time - last_addr_change) < 15) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tASO=%0t ns (<15) at %0t", $time-last_addr_change, $time);
            end
            if (have_oe_rise && (($time - last_oe_rise) < 20)) begin
                timing_errors = timing_errors + 1;
                $display("MT28 AC FAIL tOPH=%0t ns (<20) at %0t", $time-last_oe_rise, $time);
            end
        end
    end

    // The target setup is x16 and unprotected; flag accidental strap changes.
    always @(byte_n or wp_n) begin
        if (rst_n && ((byte_n !== 1'b1) || (wp_n !== 1'b1))) begin
            timing_errors = timing_errors + 1;
            $display("MT28 CONFIG FAIL: BYTE# and WP# must both be high");
        end
    end
endmodule
