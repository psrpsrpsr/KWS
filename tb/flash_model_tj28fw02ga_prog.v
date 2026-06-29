`timescale 1ns / 1ps
// ============================================================================
// flash_model_tj28fw02ga_prog.v -- behavioral PROGRAM/ERASE model of the
// TJ28FW02GA (async parallel NOR, x16) for validating norflash_writer.
//
// Decodes the AMD/CFI command set the controller emits and models the embedded
// program/erase algorithm + status (DQ6 toggle, DQ5 error, RY/BY#). It is the
// independent counterpart to the controller: if the two disagree on the bus
// protocol, the testbench mismatches -- which is the point.
//
// Bus convention (WE#-controlled write): the controller holds A and DQ stable
// across the whole WE# low pulse, so we latch (A, DQ) on the RISING edge of WE#
// (with CE# low). Reads: CE#=0, OE#=0, WE#=1 -> drive DQ after tACC (data driven
// X during the access window so a too-short wait latches X and fails).
//
// Commands modelled (x16 word addresses):
//   Reset F0; Autoselect (555<-AA,2AA<-55,555<-90; rd 0=mfr,1=dev); CFI (55<-98;
//   rd 10/11/12="QRY"); Sector erase (...,80,...,SA<-30); Word program (...,A0,
//   PA<-PD); Write-to-buffer (...,SA<-25,SA<-N-1, N x PA<-PD, SA<-29).
//
// Program is 1->0 only (mem &= data); erase sets a (small, sim-sized) sector to
// 0xFFFF. force_err (TB input) makes the next program/erase report DQ5=1 and
// never finish, so the controller's error/abort path is exercised.
// ============================================================================
module flash_model_tj28fw02ga_prog #(
    parameter integer A_WIDTH      = 27,
    parameter integer MEM_WORDS    = 65536,
    parameter integer SECTOR_WORDS = 4096,   // sim sector (real part = 64K words)
    parameter         TACC         = 105,    // ns, read access
    parameter         TPROG        = 400,    // ns, modelled program time (sim)
    parameter         TERASE       = 2000,   // ns, modelled erase time (sim)
    parameter [7:0]   MFR_ID       = 8'h89,  // Micron/clone manufacturer
    parameter [15:0]  DEV_ID       = 16'h227E
)(
    input  wire [A_WIDTH-1:0] a,
    inout  wire [15:0]        dq,
    input  wire               ce_n,
    input  wire               oe_n,
    input  wire               we_n,
    input  wire               rst_n,
    input  wire               wp_n,
    input  wire               byte_n,
    output wire               ryby_n,    // open-drain: low = busy
    input  wire               force_err  // TB: next op reports DQ5 error
);
    // command bytes
    localparam [7:0] C_UNLOCK1=8'hAA, C_UNLOCK2=8'h55, C_AUTOSEL=8'h90,
                     C_CFI=8'h98, C_PROGRAM=8'hA0, C_ERASE=8'h80, C_ESECT=8'h30,
                     C_WRBUF=8'h25, C_WRBUF_GO=8'h29, C_RESET=8'hF0;
    localparam [A_WIDTH-1:0] A_UNLOCK1=27'h555, A_UNLOCK2=27'h2AA, A_CFI=27'h555;

    // modes
    localparam [3:0] M_READ=4'd0, M_AUTOSEL=4'd1, M_CFI=4'd2, M_PROG=4'd3,
                     M_ER2=4'd4, M_ER3=4'd5, M_ERC=4'd6, M_WBN=4'd7, M_WBD=4'd8;

    reg [15:0] mem [0:MEM_WORDS-1];
    reg [3:0]  mode;
    reg [1:0]  uls;            // unlock progress 0..2
    reg        busy_r, dq5_err, tog;
    integer    op_dur, i;

    // write-buffer staging
    reg [A_WIDTH-1:0] wb_addr [0:1023];
    reg [15:0]        wb_data [0:1023];
    integer           wb_total, wb_got;
    reg [A_WIDTH-1:0] wb_sa;

    event ev_op;

    assign ryby_n = busy_r ? 1'b0 : 1'b1;

    initial begin
        for (i=0;i<MEM_WORDS;i=i+1) mem[i]=16'hFFFF;   // erased/blank
        mode=M_READ; uls=0; busy_r=0; dq5_err=0; tog=0;
        wb_total=0; wb_got=0; wb_sa=0; op_dur=0;
    end

    // busy timer: triggered by -> ev_op with op_dur preset
    always @(ev_op) begin
        busy_r = 1'b1;
        #(op_dur) busy_r = 1'b0;
    end

    // DQ6 toggles on every read strobe while busy
    always @(negedge oe_n) if (busy_r && !ce_n) tog = ~tog;

    // ---- command/data latch on rising WE# (CE# low, not in reset) ----
    reg [A_WIDTH-1:0] la;
    reg [15:0]        lf;     // full latched data word
    reg [7:0]         ld;     // low byte (command)
    always @(posedge we_n) begin
        if (!ce_n && rst_n) begin
            la = a; lf = dq; ld = dq[7:0];
            // reset always returns to read array
            if (ld == C_RESET) begin mode=M_READ; uls=0; end
            else begin
                case (mode)
                M_READ, M_AUTOSEL, M_CFI: begin
                    if (uls==2'd0) begin
                        if (la==A_UNLOCK1 && ld==C_UNLOCK1) uls=2'd1;
                        else if (la==A_CFI && ld==C_CFI)    mode=M_CFI;
                        else uls=2'd0;
                    end else if (uls==2'd1) begin
                        if (la==A_UNLOCK2 && ld==C_UNLOCK2) uls=2'd2; else uls=2'd0;
                    end else begin // uls==2: 3rd cycle selects the operation
                        uls=2'd0;
                        if      (la==A_UNLOCK1 && ld==C_AUTOSEL) mode=M_AUTOSEL;
                        else if (la==A_UNLOCK1 && ld==C_PROGRAM) mode=M_PROG;
                        else if (la==A_UNLOCK1 && ld==C_ERASE)   mode=M_ER2;
                        else if (ld==C_WRBUF) begin mode=M_WBN; wb_sa=la; end
                    end
                end
                M_PROG: begin // (PA, PD)
                    mem[la % MEM_WORDS] = mem[la % MEM_WORDS] & lf;  // 1->0
                    if (force_err) begin dq5_err=1'b1; busy_r=1'b1; end
                    else begin dq5_err=1'b0; op_dur=TPROG; -> ev_op; end
                    mode=M_READ;
                end
                M_ER2: begin if (la==A_UNLOCK1 && ld==C_UNLOCK1) mode=M_ER3; else mode=M_READ; end
                M_ER3: begin if (la==A_UNLOCK2 && ld==C_UNLOCK2) mode=M_ERC; else mode=M_READ; end
                M_ERC: begin
                    if (ld==C_ESECT) begin            // sector erase at SA=la
                        for (i=0;i<SECTOR_WORDS;i=i+1)
                            mem[((la & ~(SECTOR_WORDS-1)) + i) % MEM_WORDS] = 16'hFFFF;
                        if (force_err) begin dq5_err=1'b1; busy_r=1'b1; end
                        else begin dq5_err=1'b0; op_dur=TERASE; -> ev_op; end
                    end
                    mode=M_READ;
                end
                M_WBN: begin wb_total = lf + 1; wb_got = 0; mode=M_WBD; end
                M_WBD: begin
                    if (wb_got < wb_total) begin
                        wb_addr[wb_got]=la; wb_data[wb_got]=lf; wb_got=wb_got+1;
                    end else begin                    // this write is the 0x29 confirm
                        for (i=0;i<wb_total;i=i+1)
                            mem[wb_addr[i] % MEM_WORDS] = mem[wb_addr[i] % MEM_WORDS] & wb_data[i];
                        if (force_err) begin dq5_err=1'b1; busy_r=1'b1; end
                        else begin dq5_err=1'b0; op_dur=TPROG; -> ev_op; end
                        mode=M_READ;
                    end
                end
                default: mode=M_READ;
                endcase
            end
        end
    end

    // ---- read data path (drive X during access window, value after tACC) ----
    reg [15:0] dq_r;
    reg        drv;
    assign dq = drv ? dq_r : 16'hzzzz;

    function [15:0] read_value(input [A_WIDTH-1:0] aa);
        if (busy_r) read_value = {8'h00, 1'b0, tog, dq5_err, 5'b0}; // [7]dq7 [6]tog [5]dq5
        else case (mode)
            M_AUTOSEL: read_value = (aa==0) ? {8'h00, MFR_ID} :
                                    (aa==1) ? DEV_ID : mem[aa % MEM_WORDS];
            M_CFI:     read_value = (aa=={{(A_WIDTH-5){1'b0}},5'h10}) ? 16'h0051 :
                                    (aa=={{(A_WIDTH-5){1'b0}},5'h11}) ? 16'h0052 :
                                    (aa=={{(A_WIDTH-5){1'b0}},5'h12}) ? 16'h0059 :
                                    mem[aa % MEM_WORDS];
            default:   read_value = mem[aa % MEM_WORDS];
        endcase
    endfunction

    always @(a or ce_n or oe_n or we_n) begin
        if (ce_n || oe_n || (we_n !== 1'b1)) begin
            drv = 1'b0; dq_r = 16'hxxxx;       // deselected / write / OE# high
        end else begin
            drv = 1'b0; dq_r = 16'hxxxx;       // invalidate during access window
            #(TACC) ;
            dq_r = read_value(a);
            drv  = 1'b1;
        end
    end
endmodule
