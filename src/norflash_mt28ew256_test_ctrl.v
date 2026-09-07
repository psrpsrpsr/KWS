`timescale 1ns / 1ps
// ============================================================================
// norflash_mt28ew256_test_ctrl.v
//
// Destructive-test controller for Micron MT28EW256ABA (256Mbit, x16).
// This is intentionally a NEW, stand-alone block.  It does not replace the
// TJ28FW02GA provisioning controller used by the deployed design.
//
// Datasheet anchors (Micron MT28EW256ABA, Rev. G, 05/18):
//   * Table 7, pp.24-26: x16 AMD/CFI command/address sequences.
//   * Table 9, p.28: electronic signature at word addresses 0/1/E/F.
//   * Tables 18-22, pp.53-56: CFI query contents.
//   * Tables 23/24, pp.57-58: power-up and RST# timing.
//   * Tables 30/31, pp.62-63: asynchronous READ timing.
//   * Table 32, p.67: WE#-controlled WRITE timing.
//   * Table 34 and Fig.30, pp.74-75: toggle polling tASO/tOPH timing.
//   * Table 35, p.76: program/erase maximum times.
//
// Safety policy:
//   1. AUTOSELECT must match 0089/227E/2222/2201.
//   2. Ten selected CFI words must match the MT28EW256 profile.
//   3. Software must then write SAFETY_MAGIC ("MT28") to SAFETY.
//   4. By default, ERASE/PROG/WRBUF are restricted to word-address sector 1
//      (0x010000..0x01ffff).  A 128KB MT sector is 64K x16 words.  This avoids
//      the first/last VPP/WP#-protectable sectors during bring-up.
// Any failed gate is rejected without touching the flash and sets bad_cmd.
// ============================================================================
module norflash_mt28ew256_test_ctrl #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 6,
    parameter integer A_WIDTH            = 24, // MT28EW256: 16M x16 words
    parameter integer FIFO_AW            = 5,  // 32-word staging FIFO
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
    parameter [A_WIDTH-1:0] ADDR_UNLOCK1 = 24'h000555,
    parameter [A_WIDTH-1:0] ADDR_UNLOCK2 = 24'h0002AA,
    parameter [A_WIDTH-1:0] ADDR_CFI     = 24'h000555,
    // 16.7M iterations at >160ns/iteration is comfortably beyond the
    // Table 35 maximum 1.1s 128KB-block erase time.
    parameter [27:0] WD_LIMIT = 28'd16777215,
    // Table 23/24: tRP>=100ns, tPHWL>=150ns, tRH>=50ns.  At 100MHz these
    // defaults provide 160ns RST# low and 320ns recovery after RST# rises.
    parameter integer TRP_CYC  = 16,
    parameter integer INIT_CYC = 48,
    // Table 34 requires tASO>=15ns and tOPH>=20ns.  Three 100MHz cycles give
    // every polling read >=30ns with OE# high and the address already valid.
    parameter integer POLL_HIGH_CYC = 3,
    // Leave at zero when RY/BY# is not physically routed.  CONFIG.use_ryby is
    // then forced ineffective, so an unconnected input can never end a poll.
    parameter integer RYBY_PRESENT = 0,
    parameter integer LIMIT_TO_SCRATCH = 1,
    parameter [7:0] SCRATCH_SECTOR = 8'h01,
    // Inclusive upper bound.  Keep the default equal to SCRATCH_SECTOR so a
    // bare controller instance remains a one-sector destructive-test block.
    // The dedicated audio-provisioning wrapper explicitly overrides this to 8.
    parameter [7:0] LAST_SCRATCH_SECTOR = SCRATCH_SECTOR
)(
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
    output reg  [A_WIDTH-1:0]                flash_a,
    input  wire [15:0]                       flash_dq_i,
    output reg  [15:0]                       flash_dq_o,
    output reg                               flash_dq_t,
    output reg                               flash_ce_n,
    output reg                               flash_oe_n,
    output reg                               flash_we_n,
    output reg                               flash_rst_n,
    output wire                              flash_wp_n,
    output wire                              flash_byte_n,
    input  wire                              flash_ryby_n
);
    localparam [31:0] VERSION_VAL  = 32'h4D_54_32_38; // "MT28"
    localparam [31:0] SAFETY_MAGIC = 32'h4D_54_32_38; // "MT28"

    assign flash_wp_n   = 1'b1;
    assign flash_byte_n = 1'b1;

    wire clk  = s_axi_aclk;
    wire rstn = s_axi_aresetn;

    // Optional RY/BY# synchronizer.  flash_ready is a hard zero when the pin
    // is absent; it is not permitted to propagate X into the poll decision.
    reg rb0, rb1;
    always @(posedge clk) begin
        if (!rstn) begin rb0 <= 1'b1; rb1 <= 1'b1; end
        else begin rb0 <= flash_ryby_n; rb1 <= rb0; end
    end

    // ------------------------------------------------------------------
    wire flash_ready = (RYBY_PRESENT != 0) ? rb1 : 1'b0;

    // AXI-visible command/configuration registers.
    reg [7:0]          op_r;
    reg                start_pulse;
    reg [A_WIDTH-1:0]  addr_reg;
    reg [9:0]          wcount;
    reg [15:0]         rdata_reg;
    reg [31:0]         id01_reg; // 0x18 = {device-code-1, manufacturer}
    reg [31:0]         id23_reg; // 0x24 = {device-code-3, device-code-2}
    reg [3:0]          t_as, t_wp, t_wph, t_acc;
    reg                use_ryby;
    reg                armed;

    localparam [7:0] OP_NOP=8'd0, OP_RESET=8'd1, OP_AUTOSEL=8'd2,
                     OP_CFI=8'd3, OP_ERASE=8'd4, OP_PROG=8'd5,
                     OP_WRBUF=8'd6, OP_READ=8'd7;

    // Table 9, p.28, x16 electronic signature.
    // Case equality is intentional for fail-closed simulation: an undriven or
    // partially unknown DQ bus can never be interpreted as an identity match.
    wire profile_ok = (id01_reg === 32'h227E_0089) &&
                      (id23_reg === 32'h2201_2222);

    // CFI second-factor profile.  cfi_seen bit order follows the case table in
    // the READ capture logic below.  A single mismatch latches cfi_bad until a
    // an error or a new AUTOSELECT/CFI probe.  A normal F0 RESET exits CFI
    // mode but deliberately preserves the completed proof: real hardware must
    // leave query mode before program/erase commands can be accepted.
    reg        cfi_active;
    reg [9:0]  cfi_seen;
    reg        cfi_bad;
    wire       cfi_ok = (&cfi_seen) && !cfi_bad;

    localparam [A_WIDTH-1:0] CFI_A_Q    = 24'h000010;
    localparam [A_WIDTH-1:0] CFI_A_R    = 24'h000011;
    localparam [A_WIDTH-1:0] CFI_A_Y    = 24'h000012;
    localparam [A_WIDTH-1:0] CFI_A_SIZE = 24'h000027;
    localparam [A_WIDTH-1:0] CFI_A_WB   = 24'h00002A;
    localparam [A_WIDTH-1:0] CFI_A_NREG = 24'h00002C;
    localparam [A_WIDTH-1:0] CFI_A_R0   = 24'h00002D;
    localparam [A_WIDTH-1:0] CFI_A_R1   = 24'h00002E;
    localparam [A_WIDTH-1:0] CFI_A_R2   = 24'h00002F;
    localparam [A_WIDTH-1:0] CFI_A_R3   = 24'h000030;

    // Payload FIFO.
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

    wire destructive_op = (op_r==OP_ERASE) || (op_r==OP_PROG) ||
                          (op_r==OP_WRBUF);
    wire op_valid = (op_r==OP_RESET) || (op_r==OP_AUTOSEL) ||
                    (op_r==OP_CFI) || (op_r==OP_ERASE) ||
                    (op_r==OP_PROG) || (op_r==OP_WRBUF) ||
                    (op_r==OP_READ);
    wire profile_gate_bad = destructive_op &&
                            !(profile_ok && cfi_ok && armed && !cfi_active);
    // Destructive accesses are constrained to an inclusive, whole-sector
    // window.  Check the complete affected span rather than only its starting
    // sector: this also catches a WRBUF whose address addition overflows A_WIDTH
    // or whose final word falls above LAST_SCRATCH_SECTOR.
    wire [A_WIDTH:0] scratch_first_ext =
        {1'b0, SCRATCH_SECTOR, 16'h0000};
    wire [A_WIDTH:0] scratch_last_ext =
        {1'b0, LAST_SCRATCH_SECTOR, 16'hffff};
    wire [A_WIDTH:0] wrbuf_span_ext =
        (wcount == 10'd0) ? {(A_WIDTH+1){1'b0}} :
        {{(A_WIDTH-9){1'b0}}, wcount} - {{A_WIDTH{1'b0}}, 1'b1};
    wire [A_WIDTH:0] wrbuf_last_ext = {1'b0, addr_reg} + wrbuf_span_ext;
    // MT28 toggle/status polling for buffered programming must use the last
    // address loaded into the buffer (datasheet polling algorithm), not SA.
    wire [A_WIDTH-1:0] poll_addr = (op_r == OP_WRBUF) ?
                                    wrbuf_last_ext[A_WIDTH-1:0] : addr_reg;
    wire [A_WIDTH:0] destructive_last_ext =
        (op_r == OP_ERASE) ?
            {1'b0, addr_reg[A_WIDTH-1:16], 16'hffff} :
        (op_r == OP_WRBUF) ? wrbuf_last_ext : {1'b0, addr_reg};
    wire scratch_policy_bad = (LAST_SCRATCH_SECTOR < SCRATCH_SECTOR);
    wire scratch_bad = destructive_op && (LIMIT_TO_SCRATCH != 0) &&
                       (scratch_policy_bad ||
                        ({1'b0, addr_reg} < scratch_first_ext) ||
                        (destructive_last_ext > scratch_last_ext));
    wire wb_addr_overflow = (op_r == OP_WRBUF) && wrbuf_last_ext[A_WIDTH];
    // Table 7 notes 8/9, pp.25-26: in x16 mode the buffer has at most 512
    // words, and A[MAX:9] must not change.  The local FIFO may be smaller.
    wire wb_page_cross = ({1'b0,addr_reg[8:0]} + wcount) > 10'd512;
    wire cmd_reject = !op_valid || profile_gate_bad || scratch_bad ||
        (op_r==OP_WRBUF && (wcount==10'd0 || wcount > FIFO_DEPTH ||
                            fifo_cnt_w != wcount || wb_page_cross ||
                            wb_addr_overflow)) ||
        (op_r==OP_PROG && fifo_cnt_w != 10'd1);

    // Command sequencer and bus micro-cycle engine.
    localparam [2:0] C_INIT=3'd0, C_IDLE=3'd1, C_RUN=3'd2,
                     C_POLL=3'd3, C_DONE=3'd4, C_ERR=3'd5;
    localparam [2:0] B_IDLE=3'd0, B_WR_SU=3'd1, B_WR_LO=3'd2,
                     B_WR_HI=3'd3, B_RD_SU=3'd4, B_RD_CAP=3'd5,
                     B_POLL_HI=3'd6;
    reg [2:0] cstate, bstate;
    reg [5:0] step;
    reg [4:0] bcnt;
    reg [9:0] init_cnt;
    reg [1:0] err_step;
    reg       busy, done_r, err, wd_to, bad_cmd;
    reg [27:0] wd_cnt;
    reg        prev6, have_prev6;
    reg        dq5_confirm, confirm_have, confirm6;

    localparam [2:0] K_END=3'd0, K_WR=3'd1, K_RD_RDATA=3'd2,
                     K_RD_MFR=3'd3, K_RD_DEV1=3'd4,
                     K_RD_DEV2=3'd5, K_RD_DEV3=3'd6,
                     K_POLL=3'd7;
    reg [2:0]         cyc_kind;
    reg [A_WIDTH-1:0] cyc_addr;
    reg [15:0]        cyc_data;
    reg               cyc_fifo;

    wire [5:0] wb_last_data = 6'd3 + wcount[5:0];

    // Table 7, pp.24-26 command sequences, x16 word addressing.
    always @(*) begin
        cyc_kind = K_END;
        cyc_addr = {A_WIDTH{1'b0}};
        cyc_data = 16'h0000;
        cyc_fifo = 1'b0;
        case (op_r)
        OP_RESET: if (step==0) begin
            cyc_kind=K_WR; cyc_data={8'h00,CMD_RESET};
        end
        OP_AUTOSEL: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_AUTOSEL}; end
            3: begin cyc_kind=K_RD_MFR;  cyc_addr=24'h000000; end
            4: begin cyc_kind=K_RD_DEV1; cyc_addr=24'h000001; end
            5: begin cyc_kind=K_RD_DEV2; cyc_addr=24'h00000E; end
            6: begin cyc_kind=K_RD_DEV3; cyc_addr=24'h00000F; end
            7: begin cyc_kind=K_WR; cyc_addr={A_WIDTH{1'b0}}; cyc_data={8'h00,CMD_RESET}; end
            default: cyc_kind=K_END;
            endcase
        OP_CFI: if (step==0) begin
            cyc_kind=K_WR; cyc_addr=ADDR_CFI; cyc_data={8'h00,CMD_CFI};
        end
        OP_ERASE: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_ERASE}; end
            3: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            4: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            5: begin cyc_kind=K_WR; cyc_addr=addr_reg; cyc_data={8'h00,CMD_ESECTOR}; end
            6: cyc_kind=K_POLL;
            default: cyc_kind=K_END;
            endcase
        OP_PROG: case (step)
            0: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            1: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            2: begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_PROGRAM}; end
            3: begin cyc_kind=K_WR; cyc_addr=addr_reg; cyc_fifo=1'b1; end
            4: cyc_kind=K_POLL;
            default: cyc_kind=K_END;
            endcase
        OP_WRBUF: begin
            if      (step==0) begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK1; cyc_data={8'h00,CMD_UNLOCK1}; end
            else if (step==1) begin cyc_kind=K_WR; cyc_addr=ADDR_UNLOCK2; cyc_data={8'h00,CMD_UNLOCK2}; end
            else if (step==2) begin cyc_kind=K_WR; cyc_addr=addr_reg; cyc_data={8'h00,CMD_WRBUF}; end
            else if (step==3) begin cyc_kind=K_WR; cyc_addr=addr_reg; cyc_data={6'h0,(wcount-10'd1)}; end
            else if (step>=6'd4 && step<=wb_last_data) begin
                cyc_kind=K_WR; cyc_addr=addr_reg+(step-6'd4); cyc_fifo=1'b1;
            end else if (step==wb_last_data+6'd1) begin
                cyc_kind=K_WR; cyc_addr=addr_reg; cyc_data={8'h00,CMD_WRBUF_GO};
            end else if (step==wb_last_data+6'd2) cyc_kind=K_POLL;
            else cyc_kind=K_END;
        end
        OP_READ: if (step==0) begin cyc_kind=K_RD_RDATA; cyc_addr=addr_reg; end
        default: cyc_kind=K_END;
        endcase
    end

    wire [15:0] wr_word = cyc_fifo ? fifo_dout : cyc_data;

    localparam [4:0] POLL_HIGH_COUNT =
        (POLL_HIGH_CYC > 0) ? (POLL_HIGH_CYC - 1) : 0;

    // ------------------------------------------------------------------
    // Main sequencer
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rstn) begin
            cstate <= C_INIT;
            bstate <= B_IDLE;
            step <= 0;
            bcnt <= 0;
            init_cnt <= 0;
            err_step <= 0;
            busy <= 1'b0;
            done_r <= 1'b0;
            err <= 1'b0;
            wd_to <= 1'b0;
            bad_cmd <= 1'b0;
            wd_cnt <= 0;
            prev6 <= 1'b0;
            have_prev6 <= 1'b0;
            dq5_confirm <= 1'b0;
            confirm_have <= 1'b0;
            confirm6 <= 1'b0;
            id01_reg <= 32'b0;
            id23_reg <= 32'b0;
            cfi_active <= 1'b0;
            cfi_seen <= 10'b0;
            cfi_bad <= 1'b0;
            flash_a <= 0;
            flash_dq_o <= 16'h0000;
            flash_dq_t <= 1'b1;
            flash_ce_n <= 1'b1;
            flash_oe_n <= 1'b1;
            flash_we_n <= 1'b1;
            flash_rst_n <= 1'b0;
            fifo_pop <= 1'b0;
            fifo_flush <= 1'b0;
        end else begin
            fifo_pop <= 1'b0;
            fifo_flush <= 1'b0;
            case (cstate)
            // Tables 23/24, pp.57-58: hardware reset and recovery.
            C_INIT: begin
                flash_ce_n <= 1'b1;
                flash_oe_n <= 1'b1;
                flash_we_n <= 1'b1;
                flash_dq_t <= 1'b1;
                flash_rst_n <= (init_cnt < TRP_CYC[9:0]) ? 1'b0 : 1'b1;
                if (init_cnt >= INIT_CYC[9:0]) cstate <= C_IDLE;
                else init_cnt <= init_cnt + 1'b1;
            end

            C_IDLE: begin
                flash_rst_n <= 1'b1;
                flash_ce_n <= 1'b1;
                flash_oe_n <= 1'b1;
                flash_we_n <= 1'b1;
                flash_dq_t <= 1'b1;
                if (start_pulse && op_r != OP_NOP) begin
                    if (cmd_reject) begin
                        busy <= 1'b0;
                        done_r <= 1'b1;
                        err <= 1'b1;
                        bad_cmd <= 1'b1;
                        fifo_flush <= 1'b1;
                        cstate <= C_DONE;
                    end else begin
                        busy <= 1'b1;
                        done_r <= 1'b0;
                        err <= 1'b0;
                        wd_to <= 1'b0;
                        bad_cmd <= 1'b0;
                        step <= 0;
                        bstate <= B_IDLE;
                        wd_cnt <= 0;
                        have_prev6 <= 1'b0;
                        dq5_confirm <= 1'b0;
                        confirm_have <= 1'b0;
                        // A new identity/CFI probe invalidates the old proof.
                        if (op_r==OP_AUTOSEL || op_r==OP_CFI) begin
                            cfi_active <= 1'b0;
                            cfi_seen <= 10'b0;
                            cfi_bad <= 1'b0;
                        end
                        // F0 exits CFI query mode but preserves a completed
                        // proof so software can subsequently arm writes.
                        if (op_r==OP_RESET) begin
                            cfi_active <= 1'b0;
                            fifo_flush <= 1'b1;
                        end
                        if (op_r==OP_AUTOSEL) begin
                            id01_reg <= 32'b0;
                            id23_reg <= 32'b0;
                        end
                        cstate <= C_RUN;
                    end
                end
            end

            C_RUN: begin
                flash_ce_n <= 1'b0;
                case (bstate)
                B_IDLE: begin
                    case (cyc_kind)
                    K_END: begin
                        // A completed 98h entry enables subsequent OP_READs to
                        // accumulate the selected CFI profile words.
                        if (op_r==OP_CFI) cfi_active <= 1'b1;
                        cstate <= C_DONE;
                        flash_ce_n <= 1'b1;
                    end
                    K_POLL: begin
                        cstate <= C_POLL;
                        have_prev6 <= 1'b0;
                        dq5_confirm <= 1'b0;
                        confirm_have <= 1'b0;
                        wd_cnt <= 0;
                        flash_oe_n <= 1'b1;
                        flash_we_n <= 1'b1;
                        flash_dq_t <= 1'b1;
                    end
                    K_WR: begin
                        flash_a <= cyc_addr;
                        flash_dq_o <= wr_word;
                        flash_dq_t <= 1'b0;
                        flash_oe_n <= 1'b1;
                        flash_we_n <= 1'b1;
                        if (cyc_fifo) fifo_pop <= 1'b1;
                        bcnt <= {1'b0,t_as} - 5'd1;
                        bstate <= B_WR_SU;
                    end
                    default: begin
                        flash_a <= cyc_addr;
                        flash_dq_t <= 1'b1;
                        flash_oe_n <= 1'b0;
                        flash_we_n <= 1'b1;
                        bcnt <= {1'b0,t_acc} - 5'd1;
                        bstate <= B_RD_SU;
                    end
                    endcase
                end

                // Table 32, p.67.  Address and DQ remain stable for the entire
                // WE#-low pulse and the programmed high-time margin.
                B_WR_SU: begin
                    if (bcnt==0) begin
                        flash_we_n <= 1'b0;
                        bcnt <= {1'b0,t_wp} - 5'd1;
                        bstate <= B_WR_LO;
                    end else bcnt <= bcnt - 5'd1;
                end
                B_WR_LO: begin
                    if (bcnt==0) begin
                        flash_we_n <= 1'b1;
                        bcnt <= {1'b0,t_wph} - 5'd1;
                        bstate <= B_WR_HI;
                    end else bcnt <= bcnt - 5'd1;
                end
                B_WR_HI: begin
                    if (bcnt==0) begin
                        flash_dq_t <= 1'b1;
                        step <= step + 1'b1;
                        bstate <= B_IDLE;
                    end else bcnt <= bcnt - 5'd1;
                end

                B_RD_SU: begin
                    if (bcnt==0) bstate <= B_RD_CAP;
                    else bcnt <= bcnt - 5'd1;
                end
                B_RD_CAP: begin
                    case (cyc_kind)
                    K_RD_MFR:  id01_reg[15:0]  <= flash_dq_i;
                    K_RD_DEV1: id01_reg[31:16] <= flash_dq_i;
                    K_RD_DEV2: id23_reg[15:0]  <= flash_dq_i;
                    K_RD_DEV3: id23_reg[31:16] <= flash_dq_i;
                    K_RD_RDATA: begin
                        rdata_reg <= flash_dq_i;
                        if (cfi_active) begin
                            // Tables 18-22, pp.53-56.  Only these selected
                            // fields are needed to distinguish this 256Mbit,
                            // 512-word-buffer, one-region MT profile.
                            case (addr_reg)
                            CFI_A_Q: begin
                                cfi_seen[0] <= 1'b1;
                                if (flash_dq_i !== 16'h0051) cfi_bad <= 1'b1;
                            end
                            CFI_A_R: begin
                                cfi_seen[1] <= 1'b1;
                                if (flash_dq_i !== 16'h0052) cfi_bad <= 1'b1;
                            end
                            CFI_A_Y: begin
                                cfi_seen[2] <= 1'b1;
                                if (flash_dq_i !== 16'h0059) cfi_bad <= 1'b1;
                            end
                            CFI_A_SIZE: begin
                                cfi_seen[3] <= 1'b1;
                                if (flash_dq_i !== 16'h0019) cfi_bad <= 1'b1;
                            end
                            CFI_A_WB: begin
                                cfi_seen[4] <= 1'b1;
                                if (flash_dq_i !== 16'h000A) cfi_bad <= 1'b1;
                            end
                            CFI_A_NREG: begin
                                cfi_seen[5] <= 1'b1;
                                if (flash_dq_i !== 16'h0001) cfi_bad <= 1'b1;
                            end
                            CFI_A_R0: begin
                                cfi_seen[6] <= 1'b1;
                                if (flash_dq_i !== 16'h00FF) cfi_bad <= 1'b1;
                            end
                            CFI_A_R1: begin
                                cfi_seen[7] <= 1'b1;
                                if (flash_dq_i !== 16'h0000) cfi_bad <= 1'b1;
                            end
                            CFI_A_R2: begin
                                cfi_seen[8] <= 1'b1;
                                if (flash_dq_i !== 16'h0000) cfi_bad <= 1'b1;
                            end
                            CFI_A_R3: begin
                                cfi_seen[9] <= 1'b1;
                                if (flash_dq_i !== 16'h0002) cfi_bad <= 1'b1;
                            end
                            default: ;
                            endcase
                        end
                    end
                    default: ;
                    endcase
                    flash_oe_n <= 1'b1;
                    step <= step + 1'b1;
                    bstate <= B_IDLE;
                end
                default: bstate <= B_IDLE;
                endcase
            end

            // Table 4/5 and Figure 7, pp.17-20: DQ6 toggle polling.  Every
            // iteration first holds OE# high/address stable for 30ns by default
            // (Table 34 tASO/tOPH), then waits t_acc with OE# low.
            C_POLL: begin
                flash_ce_n <= 1'b0;
                case (bstate)
                B_IDLE: begin
                    flash_a <= poll_addr;
                    flash_dq_t <= 1'b1;
                    flash_oe_n <= 1'b1;
                    flash_we_n <= 1'b1;
                    bcnt <= POLL_HIGH_COUNT;
                    bstate <= B_POLL_HI;
                end
                B_POLL_HI: begin
                    if (bcnt==0) begin
                        flash_oe_n <= 1'b0;
                        bcnt <= {1'b0,t_acc} - 5'd1;
                        bstate <= B_RD_SU;
                    end else bcnt <= bcnt - 5'd1;
                end
                B_RD_SU: begin
                    if (bcnt==0) bstate <= B_RD_CAP;
                    else bcnt <= bcnt - 5'd1;
                end
                B_RD_CAP: begin
                    flash_oe_n <= 1'b1;
                    wd_cnt <= wd_cnt + 28'd1;
                    if (dq5_confirm) begin
                        // After DQ5 is observed while DQ6 toggles, Figure 7
                        // requires a fresh PAIR of reads.  Only continued
                        // toggling across that pair is an operation failure.
                        if (!confirm_have) begin
                            confirm6 <= flash_dq_i[6];
                            confirm_have <= 1'b1;
                            bstate <= B_IDLE;
                        end else if (flash_dq_i[6] != confirm6) begin
                            err <= 1'b1;
                            err_step <= 2'd0;
                            cfi_active <= 1'b0;
                            cfi_seen <= 10'b0;
                            cfi_bad <= 1'b0;
                            cstate <= C_ERR;
                            bstate <= B_IDLE;
                            flash_ce_n <= 1'b1;
                        end else begin
                            cstate <= C_DONE;
                            bstate <= B_IDLE;
                            flash_ce_n <= 1'b1;
                        end
                    end else if (!have_prev6) begin
                        prev6 <= flash_dq_i[6];
                        have_prev6 <= 1'b1;
                        bstate <= B_IDLE;
                    end else if (flash_dq_i[6] == prev6) begin
                        // Figure 7 tests DQ6 first.  Once toggling has stopped,
                        // DQ1 is ordinary array data and must NOT be decoded as
                        // a WRBUF abort (for example, a completed last word may
                        // legitimately have data bit 1 set).
                        cstate <= C_DONE;
                        bstate <= B_IDLE;
                        flash_ce_n <= 1'b1;
                    end else if (op_r==OP_WRBUF && flash_dq_i[1]) begin
                        // DQ6 is still toggling, so DQ1 is now a valid abort
                        // flag and takes priority over DQ5.  A full three-cycle
                        // AA/55/F0 sequence is mandatory to leave abort mode.
                        err <= 1'b1;
                        err_step <= 2'd0;
                        cfi_active <= 1'b0;
                        cfi_seen <= 10'b0;
                        cfi_bad <= 1'b0;
                        cstate <= C_ERR;
                        bstate <= B_IDLE;
                        flash_ce_n <= 1'b1;
                    end else if (flash_dq_i[5]) begin
                        dq5_confirm <= 1'b1;
                        confirm_have <= 1'b0;
                        bstate <= B_IDLE;
                    end else if ((RYBY_PRESENT != 0) && use_ryby && flash_ready) begin
                        cstate <= C_DONE;
                        bstate <= B_IDLE;
                        flash_ce_n <= 1'b1;
                    end else if (wd_cnt >= WD_LIMIT) begin
                        wd_to <= 1'b1;
                        err <= 1'b1;
                        err_step <= 2'd0;
                        cfi_active <= 1'b0;
                        cfi_seen <= 10'b0;
                        cfi_bad <= 1'b0;
                        cstate <= C_ERR;
                        bstate <= B_IDLE;
                        flash_ce_n <= 1'b1;
                    end else begin
                        prev6 <= flash_dq_i[6];
                        bstate <= B_IDLE;
                    end
                end
                default: bstate <= B_IDLE;
                endcase
            end

            // Table 7 note 2 / Figure 7: AA@555, 55@2AA, F0@555 clears a
            // write-buffer abort.  Use this conservative full reset for every
            // poll/watchdog failure.
            C_ERR: begin
                cfi_active <= 1'b0;
                cfi_seen <= 10'b0;
                cfi_bad <= 1'b0;
                flash_ce_n <= 1'b0;
                flash_oe_n <= 1'b1;
                flash_dq_t <= 1'b0;
                case (bstate)
                B_IDLE: begin
                    case (err_step)
                    2'd0: begin flash_a<=ADDR_UNLOCK1; flash_dq_o<={8'h00,CMD_UNLOCK1}; end
                    2'd1: begin flash_a<=ADDR_UNLOCK2; flash_dq_o<={8'h00,CMD_UNLOCK2}; end
                    default: begin flash_a<=ADDR_UNLOCK1; flash_dq_o<={8'h00,CMD_RESET}; end
                    endcase
                    flash_we_n <= 1'b1;
                    bcnt <= {1'b0,t_as} - 5'd1;
                    bstate <= B_WR_SU;
                end
                B_WR_SU: begin
                    if (bcnt==0) begin
                        flash_we_n<=1'b0;
                        bcnt<={1'b0,t_wp}-5'd1;
                        bstate<=B_WR_LO;
                    end else bcnt<=bcnt-5'd1;
                end
                B_WR_LO: begin
                    if (bcnt==0) begin
                        flash_we_n<=1'b1;
                        bcnt<={1'b0,t_wph}-5'd1;
                        bstate<=B_WR_HI;
                    end else bcnt<=bcnt-5'd1;
                end
                B_WR_HI: begin
                    if (bcnt==0) begin
                        flash_dq_t <= 1'b1;
                        if (err_step >= 2'd2) begin
                            flash_ce_n <= 1'b1;
                            cstate <= C_DONE;
                            bstate <= B_IDLE;
                            err_step <= 2'd0;
                        end else begin
                            err_step <= err_step + 2'd1;
                            bstate <= B_IDLE;
                        end
                    end else bcnt <= bcnt - 5'd1;
                end
                default: bstate <= B_IDLE;
                endcase
            end

            C_DONE: begin
                flash_ce_n <= 1'b1;
                flash_oe_n <= 1'b1;
                flash_we_n <= 1'b1;
                flash_dq_t <= 1'b1;
                busy <= 1'b0;
                done_r <= 1'b1;
                if (start_pulse && op_r != OP_NOP) begin
                    if (cmd_reject) begin
                        busy <= 1'b0;
                        done_r <= 1'b1;
                        err <= 1'b1;
                        bad_cmd <= 1'b1;
                        fifo_flush <= 1'b1;
                    end else begin
                        busy <= 1'b1;
                        done_r <= 1'b0;
                        err <= 1'b0;
                        wd_to <= 1'b0;
                        bad_cmd <= 1'b0;
                        step <= 0;
                        bstate <= B_IDLE;
                        wd_cnt <= 0;
                        have_prev6 <= 1'b0;
                        dq5_confirm <= 1'b0;
                        confirm_have <= 1'b0;
                        if (op_r==OP_AUTOSEL || op_r==OP_CFI) begin
                            cfi_active <= 1'b0;
                            cfi_seen <= 10'b0;
                            cfi_bad <= 1'b0;
                        end
                        if (op_r==OP_RESET) begin
                            cfi_active <= 1'b0;
                            fifo_flush <= 1'b1;
                        end
                        if (op_r==OP_AUTOSEL) begin
                            id01_reg <= 32'b0;
                            id23_reg <= 32'b0;
                        end
                        cstate <= C_RUN;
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
    wire cfg_ok  = (cstate == C_IDLE) || (cstate == C_DONE);

    always @(posedge clk) begin
        if (!rstn) begin
            awready_r <= 1'b0;
            wready_r <= 1'b0;
        end else if (!awready_r && s_axi_awvalid && s_axi_wvalid &&
                     !s_axi_bvalid) begin
            awready_r <= 1'b1;
            wready_r <= 1'b1;
        end else begin
            awready_r <= 1'b0;
            wready_r <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (!rstn) begin
            op_r <= OP_NOP;
            start_pulse <= 1'b0;
            addr_reg <= 0;
            wcount <= 10'd1;
            t_as <= 4'd4;
            t_wp <= 4'd5;
            t_wph <= 4'd4;
            t_acc <= 4'd13;
            use_ryby <= 1'b0;
            fifo_push <= 1'b0;
            fifo_pushd <= 16'h0000;
            armed <= 1'b0;
        end else begin
            start_pulse <= 1'b0;
            fifo_push <= 1'b0;
            // armed is an invariant, not just a sticky software bit.
            if (!profile_ok || !cfi_ok) armed <= 1'b0;
            // SAFETY is the emergency brake and therefore remains writable
            // while a command is running.  Any in-flight write to this
            // register disarms; the magic token may arm only while idle/done.
            if (wr_fire && s_axi_awaddr[5:2] == 4'd10) begin
                armed <= cfg_ok && (&s_axi_wstrb) &&
                         (s_axi_wdata == SAFETY_MAGIC) &&
                         profile_ok && cfi_ok && !cfi_active;
            end else if (wr_fire && cfg_ok) begin
                case (s_axi_awaddr[5:2])
                4'd0: begin
                    // CMD lives in byte lane 0.  A legal AXI handshake with
                    // that lane disabled is a no-op, never a command launch.
                    if (s_axi_wstrb[0]) begin
                        op_r <= s_axi_wdata[7:0];
                        start_pulse <= 1'b1;
                    end
                end
                // Fail closed on torn multi-byte control values rather than
                // combining new bytes with stale address/count state.
                4'd2: if (&s_axi_wstrb[2:0])
                    addr_reg <= s_axi_wdata[A_WIDTH-1:0];
                4'd3: if (&s_axi_wstrb[1:0])
                    wcount <= s_axi_wdata[9:0];
                4'd4: begin
                    if (&s_axi_wstrb[1:0]) begin
                        fifo_push <= 1'b1;
                        fifo_pushd <= s_axi_wdata[15:0];
                    end
                end
                4'd7: begin
                    // Deliberately clamp to the slower TJ-compatible envelope
                    // requested for safe cross-device fixture testing.  At
                    // 100MHz: 40ns/50ns/40ns and 130ns read access.
                    if (&s_axi_wstrb[2:0]) begin
                        t_as  <= (s_axi_wdata[3:0]   < 4'd4)  ? 4'd4  : s_axi_wdata[3:0];
                        t_wp  <= (s_axi_wdata[7:4]   < 4'd5)  ? 4'd5  : s_axi_wdata[7:4];
                        t_wph <= (s_axi_wdata[11:8]  < 4'd4)  ? 4'd4  : s_axi_wdata[11:8];
                        t_acc <= (s_axi_wdata[15:12] < 4'd13) ? 4'd13 : s_axi_wdata[15:12];
                        use_ryby <= (RYBY_PRESENT != 0) && s_axi_wdata[16];
                    end
                end
                default: ;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (!rstn) begin
            s_axi_bvalid <= 1'b0;
            s_axi_bresp <= 2'b00;
        end else if (wr_fire) begin
            s_axi_bvalid <= 1'b1;
            s_axi_bresp <= 2'b00;
        end else if (s_axi_bvalid && s_axi_bready) begin
            s_axi_bvalid <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite read channel and register map
    // ------------------------------------------------------------------
    reg [C_S_AXI_ADDR_WIDTH-1:0] raddr_q;
    always @(posedge clk) begin
        if (!rstn) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid <= 1'b0;
            s_axi_rresp <= 2'b00;
            raddr_q <= 0;
        end else begin
            if (!s_axi_arready && s_axi_arvalid && !s_axi_rvalid) begin
                s_axi_arready <= 1'b1;
                raddr_q <= s_axi_araddr;
            end else s_axi_arready <= 1'b0;
            if (s_axi_arready && s_axi_arvalid) s_axi_rvalid <= 1'b1;
            else if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 1'b0;
        end
    end

    // STATUS retains norflash_writer's complete low-bit layout:
    //   [0] busy, [1] done, [2] err, [3] wd_to, [4] ready,
    //   [5] fifo_empty, [6] fifo_full, [7] bad_cmd, [17:8] fifo_cnt.
    // This MT test controller adds only high bits:
    //   [18] profile_ok, [19] cfi_ok, [20] armed; [31:21] reserved zero.
    wire [9:0] fifo_cnt10 = {{(10-(FIFO_AW+1)){1'b0}}, fifo_cnt};
    wire [31:0] status_word =
        {11'b0, armed, cfi_ok, profile_ok, fifo_cnt10, bad_cmd,
         fifo_full, fifo_empty, flash_ready, wd_to, err, done_r, busy};

    always @(*) begin
        case (raddr_q[5:2])
        4'd0:  s_axi_rdata = {21'b0, cstate, busy, 7'b0};
        4'd1:  s_axi_rdata = status_word;
        4'd2:  s_axi_rdata = {{(32-A_WIDTH){1'b0}}, addr_reg};
        4'd3:  s_axi_rdata = {22'b0, wcount};
        4'd5:  s_axi_rdata = {16'b0, rdata_reg};
        4'd6:  s_axi_rdata = id01_reg;
        4'd7:  s_axi_rdata = {15'b0, use_ryby, t_acc, t_wph, t_wp, t_as};
        4'd8:  s_axi_rdata = VERSION_VAL;
        4'd9:  s_axi_rdata = id23_reg;
        // SAFETY debug readback: [0]profile, [1]CFI, [2]armed,
        // [3]cfi_active, [13:4]cfi_seen.  Writes use full-word magic.
        4'd10: s_axi_rdata = {18'b0, cfi_seen, cfi_active,
                              armed, cfi_ok, profile_ok};
        // Compile-time destructive-access policy.  Software must verify this
        // before arming: [7:0] first sector, [15:8] last sector,
        // [16] range limiting enabled; [31:17] reserved zero.
        4'd11: s_axi_rdata = {15'b0, (LIMIT_TO_SCRATCH != 0),
                              LAST_SCRATCH_SECTOR, SCRATCH_SECTOR};
        default: s_axi_rdata = 32'b0;
        endcase
    end
endmodule
