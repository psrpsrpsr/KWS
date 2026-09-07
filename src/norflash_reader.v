`timescale 1ns / 1ps
// ============================================================================
// norflash_reader.v  --  read-only async parallel-NOR (PPI) controller
//
// Reads a run of 16-bit words from an asynchronous parallel NOR flash
// (China Flash TJ28FW02GA, x16) into a small FIFO that the PS drains via
// AXI4-Lite PIO. Integration "path (a)": PS copies the drained words into the
// DDR tx_buf, then the existing AXI-DMA MM2S streams them into kws_top.
//
// READ behaviour (datasheet refs, TJ28FW02GA):
//   * Power-up default = read-array; a READ needs NO command (datasheet sec3,
//     sec3.1.1). Just drive address, CE#=0, OE#=0, WE#=1.
//   * Random / page-first word: wait tACC = 105ns @3.3V (Table 16).
//   * In-page word (16-word page, A[3:0] selects word): keep CE#/OE# low,
//     change only the address; wait tPAGE = 20ns (Table 16, Fig.16, sec3.1.1).
//   * Page boundary = A[3:0] wraps F->0 (A[26:4] changes) -> re-incur tACC.
//   * tOH = 0ns -> sample on the cycle the wait counter expires.
// At 100MHz (10ns/cyc) the tACC/tPAGE waits are CYCLE-COUNTED (CONFIG reg),
// so the flash bus is NOT a synchronous-to-100MHz path (XDC false-paths it).
//
// READ-ONLY: flash_dq is an INPUT only (no tristate/IOBUF -> saves LUT and
// removes a timing arc). WE#/WP#/BYTE# are constant; RST# is pulse-timed so a
// bitstream transition cannot leave the device in CFI/autoselect/status mode.
//
// FIFO is a small inferred sync FIFO here for standalone sim/FSM validation.
// TODO(synth): swap to a BRAM-backed fifo_generator IP to spend free BRAM
// (~36% headroom) instead of LUT (LUT is the binding resource, ~90%).
// ============================================================================
module norflash_reader #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 5,    // regs 0x00..0x1C
    parameter integer A_WIDTH            = 27,   // A[26:0], x16 word address
    parameter integer FIFO_AW            = 5,    // FIFO depth = 2^5 = 32
    parameter [15:0]  WD_LIMIT           = 16'd1024, // no-progress watchdog (cycles)
    // MT28EW256 Tables 23/24 require tRP>=100ns, tRH>=50ns and
    // tPHWL>=150ns.  At 100MHz these defaults hold RST# low for 160ns and
    // keep CE#/OE# inactive for another 320ns before the first read.
    parameter integer RST_LOW_CYC        = 16,
    parameter integer INIT_CYC           = 48
)(
    // ---- AXI4-Lite slave ----
    input  wire                              s_axi_aclk,
    input  wire                              s_axi_aresetn,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     s_axi_awaddr,
    input  wire                              s_axi_awvalid,
    output wire                              s_axi_awready,
    input  wire [C_S_AXI_DATA_WIDTH-1:0]     s_axi_wdata,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] s_axi_wstrb,
    input  wire                              s_axi_wvalid,
    output wire                              s_axi_wready,
    output reg  [1:0]                        s_axi_bresp,
    output reg                               s_axi_bvalid,
    input  wire                              s_axi_bready,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     s_axi_araddr,
    input  wire                              s_axi_arvalid,
    output reg                               s_axi_arready,
    output reg  [C_S_AXI_DATA_WIDTH-1:0]     s_axi_rdata,
    output reg  [1:0]                        s_axi_rresp,
    output reg                               s_axi_rvalid,
    input  wire                              s_axi_rready,
    // ---- flash bus (LVCMOS33 to J11/J12) ----
    output reg  [A_WIDTH-1:0]                flash_a,
    input  wire [15:0]                       flash_dq,    // read-only input
    output reg                               flash_ce_n,
    output reg                               flash_oe_n,
    output wire                              flash_we_n,   // tied high (no write)
    output reg                               flash_rst_n,  // timed hardware reset
    output wire                              flash_wp_n,   // tied high
    output wire                              flash_byte_n  // tied high (x16)
);
    localparam [31:0] VERSION_VAL = 32'h4E_4F_52_30; // "NOR0"
    localparam [7:0]  A_WIDTH_VAL = A_WIDTH;
    // CAPABILITY @0x1C: "MT", feature flags (bit0=timed reset/init), A_WIDTH.
    // A MT28 KWS app expects 0x4D54_0118 and therefore rejects the legacy
    // 27-bit NOR bitstream even though both readers report VERSION="NOR0".
    localparam [31:0] CAPABILITY_VAL = {16'h4D54, 8'h01, A_WIDTH_VAL};

    // constant flash control (read-only, x16)
    assign flash_we_n   = 1'b1;
    assign flash_wp_n   = 1'b1;
    assign flash_byte_n = 1'b1;

    wire clk  = s_axi_aclk;
    wire rstn = s_axi_aresetn;

    // ------------------------------------------------------------------
    // Config / command registers
    // ------------------------------------------------------------------
    reg [A_WIDTH-1:0] base_offset;   // 0x04  start word address
    reg [15:0]        word_count;    // 0x08  number of words to read
    reg               page_mode_en;  // 0x14[0]
    reg [3:0]         tacc_cyc;      // 0x14[7:4]   tACC in clk cycles
    reg [3:0]         tpage_cyc;     // 0x14[11:8]  tPAGE in clk cycles
    reg [3:0]         toe_cyc;       // 0x14[15:12] (reserved/spare)
    reg               start_pulse;   // 1-cyc from CTRL[0]
    reg               abort_pulse;   // 1-cyc from CTRL[1]

    // ------------------------------------------------------------------
    // FIFO (inferred; see TODO at top)
    // ------------------------------------------------------------------
    reg  [15:0]        fifo_mem [0:(1<<FIFO_AW)-1];
    reg  [FIFO_AW:0]   wr_ptr, rd_ptr;
    wire [FIFO_AW:0]   fifo_cnt   = wr_ptr - rd_ptr;
    wire               fifo_full  = (fifo_cnt == (1<<FIFO_AW));
    wire               fifo_empty = (fifo_cnt == 0);
    wire [15:0]        fifo_dout  = fifo_mem[rd_ptr[FIFO_AW-1:0]];

    // ------------------------------------------------------------------
    // Read FSM
    // ------------------------------------------------------------------
    localparam [1:0] S_IDLE=2'd0, S_WAIT=2'd1, S_CAP=2'd2, S_DONE=2'd3;
    reg [1:0]         state;
    reg [A_WIDTH-1:0] addr_reg;
    reg [15:0]        rem;
    reg [4:0]         wait_cnt;
    reg [15:0]        wd_cnt;
    reg               busy, done_r, err;
    reg [15:0]        init_cnt;
    reg               init_done;
    reg               start_pending;
    reg [C_S_AXI_ADDR_WIDTH-1:0] raddr_q;   // latched read address (declared early: used by fifo_pop)

    wire fsm_push = (state == S_CAP) && !fifo_full; // push current flash_dq

    always @(posedge clk) begin
        if (!rstn) begin
            state <= S_IDLE; flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
            flash_rst_n <= 1'b0;
            flash_a <= {A_WIDTH{1'b0}};
            addr_reg <= {A_WIDTH{1'b0}}; rem <= 16'd0; wait_cnt <= 5'd0;
            wd_cnt <= 16'd0; busy <= 1'b0; done_r <= 1'b0; err <= 1'b0;
            init_cnt <= 16'd0; init_done <= 1'b0; start_pending <= 1'b0;
        end else if (!init_done) begin
            // Power-up/device-reset initialization.  AXI-Lite remains alive so
            // software may program BASE/COUNT early; a START received here is
            // remembered and executed once the read-recovery interval expires.
            state <= S_IDLE;
            flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
            flash_rst_n <= (init_cnt < RST_LOW_CYC) ? 1'b0 : 1'b1;
            busy <= 1'b0; done_r <= 1'b0; err <= 1'b0; wd_cnt <= 16'd0;
            if (abort_pulse) start_pending <= 1'b0;
            else if (start_pulse) start_pending <= 1'b1;
            if (init_cnt >= ((INIT_CYC > 0) ? (INIT_CYC-1) : 0)) begin
                init_done <= 1'b1;
                flash_rst_n <= 1'b1;
            end else begin
                init_cnt <= init_cnt + 16'd1;
            end
        end else if (abort_pulse) begin
            state <= S_DONE; flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
            flash_rst_n <= 1'b1;
            busy <= 1'b0; done_r <= 1'b1; start_pending <= 1'b0;
        end else begin
            flash_rst_n <= 1'b1;
            case (state)
            // --------------------------------------------------------
            S_IDLE: begin
                flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
                if (start_pulse || start_pending) begin
                    start_pending <= 1'b0;
                    busy <= 1'b1; done_r <= 1'b0; err <= 1'b0; wd_cnt <= 16'd0;
                    addr_reg <= base_offset; rem <= word_count;
                    if (word_count == 16'd0) begin
                        state <= S_DONE;
                    end else begin
                        flash_a <= base_offset;          // drive first address
                        flash_ce_n <= 1'b0; flash_oe_n <= 1'b0;
                        wait_cnt <= {1'b0, tacc_cyc};     // first word = tACC
                        state <= S_WAIT;
                    end
                end
            end
            // --------------------------------------------------------
            S_WAIT: begin // hold address; count down the access latency
                wd_cnt <= wd_cnt + 16'd1;
                if (wd_cnt >= WD_LIMIT) begin err <= 1'b1; state <= S_DONE; end
                else if (wait_cnt != 5'd0) wait_cnt <= wait_cnt - 5'd1;
                else state <= S_CAP;
            end
            // --------------------------------------------------------
            S_CAP: begin // data valid on flash_dq (tOH=0); push to FIFO
                if (!fifo_full) begin
                    wd_cnt <= 16'd0;                      // progress -> kick watchdog
                    if (rem == 16'd1) begin
                        state <= S_DONE;                  // that was the last word
                    end else begin
                        addr_reg <= addr_reg + 1'b1;
                        flash_a  <= addr_reg + 1'b1;      // next word address
                        rem      <= rem - 16'd1;
                        // page boundary: addr[3:0]==F means addr+1 enters a new
                        // 16-word page -> full tACC; else in-page -> tPAGE.
                        wait_cnt <= page_mode_en
                                    ? ((addr_reg[3:0] == 4'hF) ? {1'b0,tacc_cyc}
                                                              : {1'b0,tpage_cyc})
                                    : {1'b0, tacc_cyc};
                        state <= S_WAIT;
                    end
                end else begin                            // FIFO full -> stall
                    wd_cnt <= wd_cnt + 16'd1;
                    if (wd_cnt >= WD_LIMIT) begin err <= 1'b1; state <= S_DONE; end
                end
            end
            // --------------------------------------------------------
            S_DONE: begin
                flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
                busy <= 1'b0; done_r <= 1'b1;
                if (start_pulse || start_pending) begin   // allow restart
                    start_pending <= 1'b0;
                    busy <= 1'b1; done_r <= 1'b0; err <= 1'b0; wd_cnt <= 16'd0;
                    addr_reg <= base_offset; rem <= word_count;
                    if (word_count == 16'd0) state <= S_DONE;
                    else begin
                        flash_a <= base_offset;
                        flash_ce_n <= 1'b0; flash_oe_n <= 1'b0;
                        wait_cnt <= {1'b0, tacc_cyc};
                        state <= S_WAIT;
                    end
                end
            end
            endcase
        end
    end

    // FIFO write (push) / read (pop). Flush on reset or start.
    wire fifo_pop = s_axi_rvalid && s_axi_rready &&
                    (raddr_q[4:2] == 3'd4) && !fifo_empty;
    always @(posedge clk) begin
        if (!rstn || start_pulse) wr_ptr <= {(FIFO_AW+1){1'b0}};
        else if (fsm_push) begin
            fifo_mem[wr_ptr[FIFO_AW-1:0]] <= flash_dq;
            wr_ptr <= wr_ptr + 1'b1;
        end
    end
    always @(posedge clk) begin
        if (!rstn || start_pulse) rd_ptr <= {(FIFO_AW+1){1'b0}};
        else if (fifo_pop) rd_ptr <= rd_ptr + 1'b1;
    end

    // ------------------------------------------------------------------
    // AXI4-Lite write channel
    // ------------------------------------------------------------------
    reg awready_r, wready_r;
    assign s_axi_awready = awready_r;
    assign s_axi_wready  = wready_r;
    wire wr_fire = awready_r && wready_r;

    always @(posedge clk) begin
        if (!rstn) begin awready_r <= 1'b0; wready_r <= 1'b0; end
        else begin
            if (!awready_r && s_axi_awvalid && s_axi_wvalid && !s_axi_bvalid) begin
                awready_r <= 1'b1; wready_r <= 1'b1;
            end else begin
                awready_r <= 1'b0; wready_r <= 1'b0;
            end
        end
    end

    always @(posedge clk) begin
        if (!rstn) begin
            base_offset <= {A_WIDTH{1'b0}}; word_count <= 16'd0;
            page_mode_en <= 1'b1; tacc_cyc <= 4'd11; tpage_cyc <= 4'd3; toe_cyc <= 4'd3;
            start_pulse <= 1'b0; abort_pulse <= 1'b0;
        end else begin
            start_pulse <= 1'b0; abort_pulse <= 1'b0;   // default: 1-cyc pulses
            if (wr_fire) begin
                case (s_axi_awaddr[4:2])
                3'd0: begin start_pulse <= s_axi_wdata[0]; abort_pulse <= s_axi_wdata[1]; end
                3'd1: base_offset <= s_axi_wdata[A_WIDTH-1:0];
                3'd2: word_count  <= s_axi_wdata[15:0];
                3'd5: begin
                          page_mode_en <= s_axi_wdata[0];
                          tacc_cyc     <= s_axi_wdata[7:4];
                          tpage_cyc    <= s_axi_wdata[11:8];
                          toe_cyc      <= s_axi_wdata[15:12];
                      end
                default: ;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (!rstn) begin s_axi_bvalid <= 1'b0; s_axi_bresp <= 2'b00; end
        else begin
            if (wr_fire) begin s_axi_bvalid <= 1'b1; s_axi_bresp <= 2'b00; end
            else if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite read channel
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rstn) begin
            s_axi_arready <= 1'b0; s_axi_rvalid <= 1'b0; s_axi_rresp <= 2'b00;
            raddr_q <= {C_S_AXI_ADDR_WIDTH{1'b0}};
        end else begin
            if (!s_axi_arready && s_axi_arvalid && !s_axi_rvalid) begin
                s_axi_arready <= 1'b1; raddr_q <= s_axi_araddr;
            end else begin
                s_axi_arready <= 1'b0;
            end
            if (s_axi_arready && s_axi_arvalid) begin
                s_axi_rvalid <= 1'b1; s_axi_rresp <= 2'b00;
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

    // STATUS layout: [0]busy [1]done [2]empty [3]full [4]err [5]init_done
    //                [7:6]rsvd [13:8]fifo_cnt
    wire [5:0] fifo_cnt6 = fifo_cnt[5:0];   // FIFO depth<=32 -> 6-bit count
    wire [31:0] status_word =
        { 18'b0, fifo_cnt6, 2'b0, init_done,
          err, fifo_full, fifo_empty, done_r, busy };

    always @(*) begin
        case (raddr_q[4:2])
            3'd0: s_axi_rdata = {30'b0, 1'b0, busy};
            3'd1: s_axi_rdata = {{(32-A_WIDTH){1'b0}}, base_offset};
            3'd2: s_axi_rdata = {16'b0, word_count};
            3'd3: s_axi_rdata = status_word;
            3'd4: s_axi_rdata = {16'b0, fifo_dout};
            3'd5: s_axi_rdata = {16'b0, toe_cyc, tpage_cyc, tacc_cyc, 3'b0, page_mode_en};
            3'd6: s_axi_rdata = VERSION_VAL;
            3'd7: s_axi_rdata = CAPABILITY_VAL;
            default: s_axi_rdata = 32'b0;
        endcase
    end
endmodule
