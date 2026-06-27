`timescale 1ns / 1ps
// ============================================================================
// flash_model_tj28fw02ga.v  --  behavioral READ model of the TJ28FW02GA
// (async parallel NOR, x16) for validating norflash_reader.
//
// Models datasheet Table 16 read timing (VCC=VCCQ=3.3V):
//   * random / page-first access : data valid tACC = 105ns after addr stable
//   * in-page access (same 16-word page, A[3:0] selects word) : tPAGE = 20ns
//   * page = 16 words -> page bits = A[26:4]
//   * tOH = 0  (data held until next access)
// During the access window the model drives DQ = X, so if the controller
// samples too early (waited fewer cycles than tACC/tPAGE) it latches X and the
// testbench self-check fails -- exactly the bug we want to catch.
//
// Read array only (no command decode needed): on power-up the real device is
// in read-array mode (datasheet sec3). WE# must be high to read.
// Memory preloaded with a ramp: mem[addr] = addr[15:0]  (value == address) so
// a wrong-address read produces a wrong value.
// ============================================================================
module flash_model_tj28fw02ga #(
    parameter integer A_WIDTH   = 27,
    parameter integer MEM_WORDS = 65536,  // 64K-word window (enough for tests)
    parameter integer PAGE_BITS = 4,      // 16-word page
    parameter         TACC      = 105,    // ns
    parameter         TPAGE     = 20      // ns
)(
    input  wire [A_WIDTH-1:0] a,
    input  wire               ce_n,
    input  wire               oe_n,
    input  wire               we_n,
    output wire [15:0]        dq
);
    reg [15:0] mem [0:MEM_WORDS-1];
    reg [15:0] dq_r;
    reg        drv;     // 1 = drive dq_r, 0 = Hi-Z
    assign dq = drv ? dq_r : 16'hzzzz;

    reg [A_WIDTH-1:0] prev_a;
    reg               have_prev;
    integer i;

    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1) mem[i] = i[15:0];
        drv = 1'b0; dq_r = 16'hxxxx; have_prev = 1'b0; prev_a = {A_WIDTH{1'b0}};
    end

    // The controller holds (a, ce_n, oe_n) stable for the whole access window
    // (>= tACC), so re-triggering this block only happens once per word.
    always @(a or ce_n or oe_n or we_n) begin
        if (ce_n || oe_n || (we_n !== 1'b1)) begin
            drv       = 1'b0;        // deselected / output-disabled / not a read
            have_prev = 1'b0;        // next selected access is a fresh random one
        end else begin
            drv  = 1'b0;             // invalidate output during the access window
            dq_r = 16'hxxxx;
            if (have_prev && (a[A_WIDTH-1:PAGE_BITS] == prev_a[A_WIDTH-1:PAGE_BITS]))
                #(TPAGE) ;           // in-page fast access
            else
                #(TACC)  ;           // random / new-page access
            dq_r      = mem[a % MEM_WORDS];
            drv       = 1'b1;        // data + drive asserted together
            prev_a    = a;
            have_prev = 1'b1;
        end
    end
endmodule
