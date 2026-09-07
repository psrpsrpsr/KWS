`timescale 1ns / 1ps
// LEGACY / TJ-ONLY - DO NOT USE WITH Micron MT28EW256ABA1HJS-0SIT.
// This historical controller does not implement the MT28 identity/CFI/range
// safety gates. Use norflash_mt28ew256_test_ctrl.v and follow
// doc/mt28ew256_board_provisioning_guide.md instead.
// ============================================================================
// norflash_writer.v  --  async parallel-NOR (PPI) PROGRAM/ERASE controller
//
// The write half of the provisioning feature: loads the KWS audio corpus into
// an external async parallel NOR flash (China-Flash TJ28FW02GA, x16; an
// MT28EW/MT28FW / S29GL clone, AMD/CFI command set). A PS pushes high-level
// commands + payload words over AXI4-Lite; this controller owns the pins and
// enforces the write AC timing IN HARDWARE (cycle-counted at 100 MHz), so the
// enforces the legacy target's write AC timing independently of PS jitter.
//
// This is a SEPARATE, run-once controller from norflash_reader.v. It shares the
// SAME physical pinout/adapter (see constraints/norflash_writer.xdc) but adds a
// bidirectional DQ bus (IOBUF at the wrapper: flash_dq_i / flash_dq_o /
// flash_dq_t) because programming must DRIVE the data bus.
//
// AMD / CFI command set, x16 word mode (verify exact addresses against the
// TJ28FW02GA "Command Definitions" table — these are the standard word-mode
// values and are PARAMETERIZED so they can be retargeted without editing logic):
//   * Reset:            X <- F0
//   * Autoselect (ID):  555<-AA, 2AA<-55, 555<-90, read 00=mfr, 01=dev, X<-F0
//   * CFI enter:        55 <-98   (then read 10/11/12 = "QRY"; reset to exit)
//   * Sector erase:     555<-AA, 2AA<-55, 555<-80, 555<-AA, 2AA<-55, SA<-30 -> poll
//   * Word program:     555<-AA, 2AA<-55, 555<-A0, PA<-PD -> poll
//   * Write-to-buffer:  555<-AA, 2AA<-55, SA<-25, SA<-(N-1), N x (PA<-PD), SA<-29 -> poll
//
// Write AC timing (datasheet Table 18, LOCKED; cycle-counted @100MHz, 10ns/cyc).
// Defaults clear every spec with margin; tunable via the CONFIG register:
//   t_as=4cyc(40ns): data setup (with t_wp -> 90ns >= tDS 30); tAS(addr setup)=0.
//   t_wp=5cyc(50ns) >= tWP 35.  t_wph=4cyc(40ns) >= tWPH 20.
//   tWC total = t_as+t_wp+t_wph = 13cyc(130ns) >= tWC 60.
//   Address held across WE#-low + WE#-high = 90ns >= tAH 45 (addr hold after WE#low).
//   Read/poll t_acc=13cyc(130ns) >= tACC 105 (margin for header-stub edge derating).
// **Address & data never change while WE# is low.** OE# is HIGH during every
// write cycle (no DQ contention); the controller drives DQ (dq_t=0) only while
// OE# is high.
//
// Embedded-op done-detection: DQ6 TOGGLE-bit (read twice; DQ6 stable => done) is
// the primary method (portable; works even if RY/BY# is unrouted). DQ5=1 from
// the device => internal-timing error => abort + reset. RY/BY# is synchronized
// and exposed in STATUS (optional accelerator, CONFIG.use_ryby). A wide watchdog
// is the final backstop so a missing/locked chip can never hang.
// ============================================================================
module norflash_writer #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 6,     // 16 word-regs (0x00..0x3C)
    parameter integer A_WIDTH            = 27,     // A[26:0] x16 word address
    parameter integer FIFO_AW            = 5,      // payload FIFO depth = 32 words
    // command bytes (AMD/CFI)
    parameter [7:0] CMD_UNLOCK1 = 8'hAA,
    parameter [7:0] CMD_UNLOCK2 = 8'h55,
    parameter [7:0] CMD_AUTOSEL = 8'h90,
    parameter [7:0] CMD_CFI     = 8'h98,
    parameter [7:0] CMD_PROGRAM = 8'hA0,
    parameter [7:0] CMD_ERASE   = 8'h80,
    parameter [7:0] CMD_ESECTOR = 8'h30,
    parameter [7:0] CMD_WRBUF   = 8'h25,
    parameter [7:0] CMD_WRBUF_GO= 8'h29,
    parameter [7:0] CMD_RESET   = 8'hF0,
    // command (unlock) word addresses, x16 mode (TJ28FW02GA Table 22, LOCKED).
    parameter [A_WIDTH-1:0] ADDR_UNLOCK1 = 27'h555,
    parameter [A_WIDTH-1:0] ADDR_UNLOCK2 = 27'h2AA,
    parameter [A_WIDTH-1:0] ADDR_CFI     = 27'h555,   // x16 READ CFI addr = 555 (Table 22)
    // Safety watchdog on a busy poll (in poll-read iterations). Datasheet Table
    // 21: block-erase max = 1100ms; 16.7M iters x ~16cyc(160ns) ~ 2.7s > that.
    parameter [27:0] WD_LIMIT = 28'd16777215,
    // Power-on/reset sequence (datasheet Table 8 / Table 10, LOCKED):
    //   tRP  (RST# low pulse)        >= 100ns -> TRP_CYC = 16 (160ns).
    //   tPHWL (RST# high -> WE# low)  >= 150ns, tRH (RST# high -> CE# low) >= 50ns
    //   -> hold (INIT_CYC-TRP_CYC) = 32 cyc (320ns) RST#-high before commands.
    //   (tVCS = 300us VCC-to-RST# is guaranteed by board power-up before PL config.)
    parameter integer TRP_CYC  = 16,
    parameter integer INIT_CYC = 48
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
    // ---- flash bus (LVCMOS33 to J11/J12); DQ is bidirectional via wrapper IOBUF
    output reg  [A_WIDTH-1:0]                flash_a,
    input  wire [15:0]                       flash_dq_i,  // from IOBUF (read)
    output reg  [15:0]                       flash_dq_o,  // to   IOBUF (write)
    output reg                               flash_dq_t,  // 1 = Hi-Z (input), 0 = drive
    output reg                               flash_ce_n,
    output reg                               flash_oe_n,
    output reg                               flash_we_n,
    output reg                               flash_rst_n,
    output wire                              flash_wp_n,   // tied high (writes allowed)
    output wire                              flash_byte_n, // tied high (x16)
    input  wire                              flash_ryby_n  // open-drain, low = busy
);
    localparam [31:0] VERSION_VAL = 32'h4E_57_52_30; // "NWR0"

    assign flash_wp_n   = 1'b1;   // WP# high: boundary sectors writable
    assign flash_byte_n = 1'b1;   // x16

    wire clk  = s_axi_aclk;
    wire rstn = s_axi_aresetn;

    // ------------------------------------------------------------------
    // RY/BY# 2-FF synchronizer (async, open-drain; high = ready)
    // ------------------------------------------------------------------
    reg rb0, rb1;
    always @(posedge clk) begin
        if (!rstn) begin rb0 <= 1'b1; rb1 <= 1'b1; end
        else begin rb0 <= flash_ryby_n; rb1 <= rb0; end
    end
    wire flash_ready = rb1;   // 1 = ready

    // ------------------------------------------------------------------
    // Registers
    // ------------------------------------------------------------------
    reg [7:0]          op_r;          // 0x00 CMD[7:0]
    reg                start_pulse;   // 1-cyc go
    reg [A_WIDTH-1:0]  addr_reg;      // 0x08 flash word address (PA / SA / read)
    reg [9:0]          wcount;        // 0x0C write-buffer word count (1..FIFO_DEPTH=32)
    reg [15:0]         rdata_reg;     // 0x14 last READ_WORD result
    reg [31:0]         id_reg;        // 0x18 {dev,mfr}
    reg [3:0]          t_as, t_wp, t_wph, t_acc; // 0x1C timing (cyc)
    reg                use_ryby;      // 0x1C[16]

    // opcodes
    localparam [7:0] OP_NOP=8'd0, OP_RESET=8'd1, OP_AUTOSEL=8'd2, OP_CFI=8'd3,
                     OP_ERASE=8'd4, OP_PROG=8'd5, OP_WRBUF=8'd6, OP_READ=8'd7;

    // ------------------------------------------------------------------
    // Payload FIFO (inferred; 32x16). PS pushes via WDATA; sequencer pops.
    // ------------------------------------------------------------------
    reg  [15:0]      fifo_mem [0:(1<<FIFO_AW)-1];
    reg  [FIFO_AW:0] wr_ptr, rd_ptr;
    wire [FIFO_AW:0] fifo_cnt   = wr_ptr - rd_ptr;
    wire             fifo_full  = (fifo_cnt == (1<<FIFO_AW));
    wire             fifo_empty = (fifo_cnt == 0);
    wire [15:0]      fifo_dout  = fifo_mem[rd_ptr[FIFO_AW-1:0]];
    reg              fifo_push, fifo_pop, fifo_flush;
    reg  [15:0]      fifo_pushd;
    localparam [9:0] FIFO_DEPTH = (1 << FIFO_AW);
    wire [9:0]       fifo_cnt_w = {{(10-(FIFO_AW+1)){1'b0}}, fifo_cnt};

    always @(posedge clk) begin
        if (!rstn || fifo_flush) wr_ptr <= 0;
        else if (fifo_push && !fifo_full) begin
            fifo_mem[wr_ptr[FIFO_AW-1:0]] <= fifo_pushd;
            wr_ptr <= wr_ptr + 1'b1;
        end
    end
    always @(posedge clk) begin
        if (!rstn || fifo_flush) rd_ptr <= 0;
        else if (fifo_pop && !fifo_empty) rd_ptr <= rd_ptr + 1'b1;
    end

    // launch-time validation: WRBUF needs a sane wcount (1..FIFO_DEPTH) with the
    // payload already staged; PROG needs >=1 staged word. Rejected -> err+bad_cmd,
    // device untouched. (Real device write-buffer max is 512 words; v1 uses the
    // FIFO depth, 32, per buffer -> PS splits 16000-word samples into 500 buffers,
    // each well inside a 512-word page since 32 divides 512.)
    wire cmd_reject =
        (op_r==OP_WRBUF && (wcount==10'd0 || wcount > FIFO_DEPTH || fifo_cnt_w < wcount)) ||
        (op_r==OP_PROG  && fifo_empty);

    // ------------------------------------------------------------------
    // Command sequencer + AC-timed bus-cycle engine
    // ------------------------------------------------------------------
    // command-level state
    localparam [2:0] C_INIT=3'd0, C_IDLE=3'd1, C_RUN=3'd2, C_POLL=3'd3,
                     C_DONE=3'd4, C_ERR=3'd5;
    reg [2:0] cstate;
    // bus micro-cycle state
    localparam [2:0] B_IDLE=3'd0, B_WR_SU=3'd1, B_WR_LO=3'd2, B_WR_HI=3'd3,
                     B_RD_SU=3'd4, B_RD_CAP=3'd5;
    reg [2:0] bstate;

    reg [5:0]          step;          // sequence step index
    reg [4:0]          bcnt;          // bus-cycle down-counter
    reg [9:0]          init_cnt;      // power-on RST# pulse counter
    reg [1:0]          err_step;      // C_ERR abort-reset cycle (0..2)
    reg                busy, done_r, err, wd_to, bad_cmd;
    reg [27:0]         wd_cnt;
    reg                prev6, have_prev6;

    // decoder outputs for (op_r, step): what bus cycle to run next
    localparam [2:0] K_END=3'd0, K_WR=3'd1, K_RD_RDATA=3'd2, K_RD_MFR=3'd3,
                     K_RD_DEV=3'd4, K_POLL=3'd5;
    reg [2:0]          cyc_kind;
    reg [A_WIDTH-1:0]  cyc_addr;
    reg [15:0]         cyc_data;
    reg                cyc_fifo;      // data comes from FIFO (program payload)

    // last data-load step index of a WRITE_BUFFER op (3 + wcount); confirm at +1
    wire [5:0] wb_last_data = 6'd3 + wcount[5:0];

    always @(*) begin
        cyc_kind = K_END; cyc_addr = {A_WIDTH{1'b0}};
        cyc_data = 16'h0000; cyc_fifo = 1'b0;
        case (op_r)
        OP_RESET: if (step==0) begin cyc_kind=K_WR; cyc_data={8'h00,CMD_RESET}; end
        OP_AUTOSEL: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_AUTOSEL}; end
            3: begin cyc_kind=K_RD_MFR; cyc_addr={A_WIDTH{1'b0}}; end          // addr 0
            4: begin cyc_kind=K_RD_DEV; cyc_addr={{(A_WIDTH-1){1'b0}},1'b1}; end // addr 1
            5: begin cyc_kind=K_WR; cyc_addr={A_WIDTH{1'b0}}; cyc_data={8'h00,CMD_RESET}; end
            default: cyc_kind=K_END;
            endcase
        OP_CFI: if (step==0) begin cyc_kind=K_WR; cyc_addr=ADDR_CFI; cyc_data={8'h00,CMD_CFI}; end
        OP_ERASE: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_ERASE}; end
            3: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            4: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            5: begin cyc_kind=K_WR; cyc_addr=addr_reg;     cyc_data={8'h00,CMD_ESECTOR}; end
            6: cyc_kind=K_POLL;
            default: cyc_kind=K_END;
            endcase
        OP_PROG: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_PROGRAM}; end
            3: begin cyc_kind=K_WR; cyc_addr=addr_reg;     cyc_fifo=1'b1; end
            4: cyc_kind=K_POLL;
            default: cyc_kind=K_END;
            endcase
        OP_WRBUF: begin
            if      (step==0) begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            else if (step==1) begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            else if (step==2) begin cyc_kind=K_WR; cyc_addr=addr_reg;     cyc_data={8'h00,CMD_WRBUF}; end
            else if (step==3) begin cyc_kind=K_WR; cyc_addr=addr_reg;     cyc_data={6'h0,(wcount-10'd1)}; end
            else if (step>=6'd4 && step<=wb_last_data)
                              begin cyc_kind=K_WR; cyc_addr=addr_reg + (step-6'd4); cyc_fifo=1'b1; end
            else if (step==wb_last_data+6'd1)
                              begin cyc_kind=K_WR; cyc_addr=addr_reg;     cyc_data={8'h00,CMD_WRBUF_GO}; end
            else if (step==wb_last_data+6'd2) cyc_kind=K_POLL;
            else cyc_kind=K_END;
        end
        OP_READ: if (step==0) begin cyc_kind=K_RD_RDATA; cyc_addr=addr_reg; end
        default: cyc_kind=K_END;
        endcase
    end

    // data actually driven on a K_WR (FIFO payload or decoder constant)
    wire [15:0] wr_word = cyc_fifo ? fifo_dout : cyc_data;

    // ------------------------------------------------------------------
    // Main FSM
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rstn) begin
            cstate <= C_INIT; bstate <= B_IDLE; step <= 0; bcnt <= 0;
            init_cnt <= 0; busy <= 1'b0; done_r <= 1'b0; err <= 1'b0; wd_to <= 1'b0;
            bad_cmd <= 1'b0; err_step <= 2'd0;
            wd_cnt <= 0; prev6 <= 1'b0; have_prev6 <= 1'b0;
            flash_a <= 0; flash_dq_o <= 16'h0000; flash_dq_t <= 1'b1;
            flash_ce_n <= 1'b1; flash_oe_n <= 1'b1; flash_we_n <= 1'b1;
            flash_rst_n <= 1'b0;   // hold device in reset during init
            fifo_pop <= 1'b0; fifo_flush <= 1'b0;
        end else begin
            fifo_pop <= 1'b0;      // default 1-cyc pop strobe
            fifo_flush <= 1'b0;    // default 1-cyc flush strobe
            case (cstate)
            // ---- power-on: RST# low for tRP, then high for tPHWL/tRH recovery
            //      before accepting any command ----
            C_INIT: begin
                flash_ce_n <= 1'b1; flash_oe_n <= 1'b1; flash_we_n <= 1'b1; flash_dq_t <= 1'b1;
                flash_rst_n <= (init_cnt < TRP_CYC[9:0]) ? 1'b0 : 1'b1;
                if (init_cnt >= INIT_CYC[9:0]) cstate <= C_IDLE;
                else init_cnt <= init_cnt + 1'b1;
            end
            // ---- idle: wait for a command ----
            C_IDLE: begin
                flash_rst_n <= 1'b1; flash_ce_n <= 1'b1; flash_oe_n <= 1'b1;
                flash_we_n <= 1'b1; flash_dq_t <= 1'b1;
                if (start_pulse && op_r != OP_NOP) begin
                    if (cmd_reject) begin
                        busy <= 1'b0; done_r <= 1'b1; err <= 1'b1; bad_cmd <= 1'b1;
                        fifo_flush <= 1'b1; cstate <= C_DONE;   // reject, device untouched
                    end else begin
                        busy <= 1'b1; done_r <= 1'b0; err <= 1'b0; wd_to <= 1'b0;
                        bad_cmd <= 1'b0; step <= 0; bstate <= B_IDLE; wd_cnt <= 0;
                        have_prev6 <= 1'b0; cstate <= C_RUN;
                    end
                end
            end
            // ---- run the opcode's bus-cycle sequence ----
            C_RUN: begin
                flash_ce_n <= 1'b0;            // selected for the whole command
                case (bstate)
                B_IDLE: begin
                    // launch the cycle the decoder picked for this step
                    case (cyc_kind)
                    K_END:  begin cstate <= C_DONE; flash_ce_n <= 1'b1; end
                    K_POLL: begin cstate <= C_POLL; have_prev6 <= 1'b0; wd_cnt <= 0;
                                  flash_oe_n <= 1'b1; flash_we_n <= 1'b1; flash_dq_t <= 1'b1; end
                    K_WR: begin                 // AC-timed WE#-controlled write
                        flash_a    <= cyc_addr;
                        flash_dq_o <= wr_word;  // latch current FIFO head (pre-pop)
                        flash_dq_t <= 1'b0;     // drive DQ
                        flash_oe_n <= 1'b1;     // OE# high: no contention
                        flash_we_n <= 1'b1;
                        // pop NOW (at launch) so rd_ptr advances over the whole
                        // write cycle and the next data-load sees the next word.
                        if (cyc_fifo) fifo_pop <= 1'b1;
                        bcnt   <= {1'b0, t_as} - 5'd1;
                        bstate <= B_WR_SU;
                    end
                    default: begin              // a read cycle (RDATA/MFR/DEV)
                        flash_a    <= cyc_addr;
                        flash_dq_t <= 1'b1;     // Hi-Z
                        flash_oe_n <= 1'b0;     // OE# low: device drives DQ
                        flash_we_n <= 1'b1;
                        bcnt   <= {1'b0, t_acc} - 5'd1;
                        bstate <= B_RD_SU;
                    end
                    endcase
                end
                // ---- write micro-cycle ----
                B_WR_SU: if (bcnt==0) begin flash_we_n <= 1'b0; bcnt <= {1'b0,t_wp}-5'd1; bstate <= B_WR_LO; end
                         else bcnt <= bcnt - 5'd1;
                B_WR_LO: if (bcnt==0) begin flash_we_n <= 1'b1; bcnt <= {1'b0,t_wph}-5'd1; bstate <= B_WR_HI; end
                         else bcnt <= bcnt - 5'd1;     // A/DQ held stable while WE# low
                B_WR_HI: if (bcnt==0) begin
                             flash_dq_t <= 1'b1;       // release DQ after the cycle
                             step   <= step + 1'b1;
                             bstate <= B_IDLE;
                         end else bcnt <= bcnt - 5'd1;
                // ---- read micro-cycle ----
                B_RD_SU: if (bcnt==0) bstate <= B_RD_CAP;
                         else bcnt <= bcnt - 5'd1;
                B_RD_CAP: begin
                    case (cyc_kind)
                    K_RD_MFR:   id_reg[15:0]  <= flash_dq_i;
                    K_RD_DEV:   id_reg[31:16] <= flash_dq_i;
                    K_RD_RDATA: rdata_reg     <= flash_dq_i;
                    default: ;
                    endcase
                    flash_oe_n <= 1'b1;
                    step   <= step + 1'b1;
                    bstate <= B_IDLE;
                end
                endcase
            end
            // ---- poll an embedded program/erase via DQ6 toggle (+DQ5 err) ----
            C_POLL: begin
                flash_ce_n <= 1'b0;
                case (bstate)
                B_IDLE: begin
                    flash_a <= addr_reg; flash_dq_t <= 1'b1;
                    flash_oe_n <= 1'b0; flash_we_n <= 1'b1;
                    bcnt <= {1'b0,t_acc} - 5'd1; bstate <= B_RD_SU;
                end
                B_RD_SU: if (bcnt==0) bstate <= B_RD_CAP;
                         else bcnt <= bcnt - 5'd1;
                B_RD_CAP: begin
                    flash_oe_n <= 1'b1;
                    wd_cnt <= wd_cnt + 28'd1;
                    if (use_ryby && flash_ready) begin           // RY/BY# accelerator
                        cstate <= C_DONE; flash_ce_n <= 1'b1;
                    end else if (have_prev6 && (flash_dq_i[6] == prev6)) begin
                        cstate <= C_DONE; flash_ce_n <= 1'b1;    // DQ6 stable -> done
                    end else if (flash_dq_i[5]) begin            // DQ5=1 -> device error
                        err <= 1'b1; err_step <= 2'd0; cstate <= C_ERR; flash_ce_n <= 1'b1;
                    end else if (wd_cnt >= WD_LIMIT) begin
                        wd_to <= 1'b1; err <= 1'b1; err_step <= 2'd0; cstate <= C_ERR; flash_ce_n <= 1'b1;
                    end else begin
                        prev6 <= flash_dq_i[6]; have_prev6 <= 1'b1;
                        bstate <= B_IDLE;                        // poll again
                    end
                end
                default: bstate <= B_IDLE;
                endcase
            end
            // ---- error: write-buffer-abort reset (AA->555,55->2AA,F0->555) then
            //      finish. This 3-cycle reset is a superset of the plain F0 reset
            //      and is the sequence the datasheet requires to clear a
            //      write-to-buffer abort (a lone F0 does not). busy clears; err
            //      stays set. ----
            C_ERR: begin
                flash_ce_n <= 1'b0; flash_oe_n <= 1'b1; flash_dq_t <= 1'b0;
                case (bstate)
                B_IDLE: begin
                    case (err_step)
                    2'd0: begin flash_a <= ADDR_UNLOCK1; flash_dq_o <= {8'h00,CMD_UNLOCK1}; end
                    2'd1: begin flash_a <= ADDR_UNLOCK2; flash_dq_o <= {8'h00,CMD_UNLOCK2}; end
                    default: begin flash_a <= ADDR_UNLOCK1; flash_dq_o <= {8'h00,CMD_RESET}; end
                    endcase
                    flash_we_n <= 1'b1; bcnt <= {1'b0,t_as}-5'd1; bstate <= B_WR_SU;
                end
                B_WR_SU: if (bcnt==0) begin flash_we_n<=1'b0; bcnt<={1'b0,t_wp}-5'd1; bstate<=B_WR_LO; end else bcnt<=bcnt-5'd1;
                B_WR_LO: if (bcnt==0) begin flash_we_n<=1'b1; bcnt<={1'b0,t_wph}-5'd1; bstate<=B_WR_HI; end else bcnt<=bcnt-5'd1;
                B_WR_HI: if (bcnt==0) begin
                            flash_dq_t <= 1'b1;
                            if (err_step >= 2'd2) begin
                                flash_ce_n <= 1'b1; cstate <= C_DONE; bstate <= B_IDLE; err_step <= 2'd0;
                            end else begin
                                err_step <= err_step + 2'd1; bstate <= B_IDLE;  // next reset cycle
                            end
                         end else bcnt <= bcnt - 5'd1;
                default: bstate <= B_IDLE;
                endcase
            end
            // ---- done: park the bus, raise done, allow a restart ----
            C_DONE: begin
                flash_ce_n <= 1'b1; flash_oe_n <= 1'b1; flash_we_n <= 1'b1;
                flash_dq_t <= 1'b1; busy <= 1'b0; done_r <= 1'b1;
                if (start_pulse && op_r != OP_NOP) begin
                    if (cmd_reject) begin
                        busy <= 1'b0; done_r <= 1'b1; err <= 1'b1; bad_cmd <= 1'b1;
                        fifo_flush <= 1'b1; cstate <= C_DONE;
                    end else begin
                        busy <= 1'b1; done_r <= 1'b0; err <= 1'b0; wd_to <= 1'b0;
                        bad_cmd <= 1'b0; step <= 0; bstate <= B_IDLE; wd_cnt <= 0;
                        have_prev6 <= 1'b0; cstate <= C_RUN;
                    end
                end
            end
            default: cstate <= C_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite write channel
    // ------------------------------------------------------------------
    reg awready_r, wready_r;
    assign s_axi_awready = awready_r;
    assign s_axi_wready  = wready_r;
    wire wr_fire = awready_r && wready_r;
    // Only apply register writes when not mid-operation, so the PS cannot corrupt
    // an in-flight command's addr/wcount/op or push into a FIFO being drained.
    // (Writes are still ACKed with OKAY; the PS polls STATUS.busy before writing.)
    wire cfg_ok  = (cstate == C_IDLE) || (cstate == C_DONE);

    always @(posedge clk) begin
        if (!rstn) begin awready_r <= 1'b0; wready_r <= 1'b0; end
        else if (!awready_r && s_axi_awvalid && s_axi_wvalid && !s_axi_bvalid) begin
            awready_r <= 1'b1; wready_r <= 1'b1;
        end else begin awready_r <= 1'b0; wready_r <= 1'b0; end
    end

    always @(posedge clk) begin
        if (!rstn) begin
            op_r <= OP_NOP; start_pulse <= 1'b0; addr_reg <= 0; wcount <= 10'd1;
            t_as <= 4'd4; t_wp <= 4'd5; t_wph <= 4'd4; t_acc <= 4'd13; use_ryby <= 1'b0;
            fifo_push <= 1'b0; fifo_pushd <= 16'h0;
        end else begin
            start_pulse <= 1'b0; fifo_push <= 1'b0;
            if (wr_fire && cfg_ok) begin
                case (s_axi_awaddr[5:2])
                4'd0: begin op_r <= s_axi_wdata[7:0]; start_pulse <= 1'b1; end // CMD (fire)
                4'd2: addr_reg <= s_axi_wdata[A_WIDTH-1:0];                    // ADDR
                4'd3: wcount   <= s_axi_wdata[9:0];                            // WCOUNT
                4'd4: begin fifo_push <= 1'b1; fifo_pushd <= s_axi_wdata[15:0]; end // WDATA push
                4'd7: begin                                                   // CONFIG
                          t_as     <= s_axi_wdata[3:0];
                          t_wp     <= s_axi_wdata[7:4];
                          t_wph    <= s_axi_wdata[11:8];
                          t_acc    <= s_axi_wdata[15:12];
                          use_ryby <= s_axi_wdata[16];
                      end
                default: ;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (!rstn) begin s_axi_bvalid <= 1'b0; s_axi_bresp <= 2'b00; end
        else if (wr_fire) begin s_axi_bvalid <= 1'b1; s_axi_bresp <= 2'b00; end
        else if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;
    end

    // ------------------------------------------------------------------
    // AXI4-Lite read channel
    // ------------------------------------------------------------------
    reg [C_S_AXI_ADDR_WIDTH-1:0] raddr_q;
    always @(posedge clk) begin
        if (!rstn) begin
            s_axi_arready <= 1'b0; s_axi_rvalid <= 1'b0; s_axi_rresp <= 2'b00;
            raddr_q <= 0;
        end else begin
            if (!s_axi_arready && s_axi_arvalid && !s_axi_rvalid) begin
                s_axi_arready <= 1'b1; raddr_q <= s_axi_araddr;
            end else s_axi_arready <= 1'b0;
            if (s_axi_arready && s_axi_arvalid) s_axi_rvalid <= 1'b1;
            else if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 1'b0;
        end
    end

    // STATUS: [0]busy [1]done [2]err [3]wd_to [4]ready [5]fifo_empty [6]fifo_full
    //         [7]bad_cmd [17:8]fifo_cnt
    wire [9:0] fifo_cnt10 = {{(10-(FIFO_AW+1)){1'b0}}, fifo_cnt};
    wire [31:0] status_word =
        { 14'b0, fifo_cnt10, bad_cmd, fifo_full, fifo_empty, flash_ready,
          wd_to, err, done_r, busy };

    always @(*) begin
        case (raddr_q[5:2])
            4'd0: s_axi_rdata = {21'b0, cstate, busy, 7'b0};   // CMD/state (debug)
            4'd1: s_axi_rdata = status_word;                   // STATUS
            4'd2: s_axi_rdata = {{(32-A_WIDTH){1'b0}}, addr_reg};
            4'd3: s_axi_rdata = {22'b0, wcount};
            4'd5: s_axi_rdata = {16'b0, rdata_reg};            // RDATA
            4'd6: s_axi_rdata = id_reg;                        // ID {dev,mfr}
            4'd7: s_axi_rdata = {15'b0, use_ryby, t_acc, t_wph, t_wp, t_as}; // CONFIG
            4'd8: s_axi_rdata = VERSION_VAL;                   // VERSION
            default: s_axi_rdata = 32'b0;
        endcase
    end
endmodule
