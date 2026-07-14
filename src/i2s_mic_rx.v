`timescale 1ns / 1ps
// ============================================================================
// i2s_mic_rx.v
// I2S master receiver for WM8731 ADC (AN831 module) -> 32-bit AXI-Stream.
//
// Clocking (all from clk_12m = PS FCLK_CLK1, nominally 12.288 MHz, actual
// 12.345679 MHz from the IO PLL — 0.47% fast, same as the ALINX demo, benign):
//   BCLK  = clk_12m / 4  (~3.086 MHz), register-generated, free-running
//   LRCK  = BCLK / 64    (~48.2 kHz),  0 = left slot (standard I2S)
// The codec is slave (reg 0x0e = 0x02: I2S format, IWL=16); its MCLK comes
// from the 12.288 MHz oscillator on the AN831 module itself.
//
// ADCDAT sampling: the codec updates ADCDAT on BCLK falling edges. adcdat
// goes through a 2-FF synchronizer in the clk_12m domain (2-cycle delay,
// ~162 ns). Shifting the synced bit at the BCLK *falling-edge* tick therefore
// observes the line as it was mid-bit-cell (162 ns after the codec's update,
// 162 ns before the next) — mid-eye by construction. Do not move the shift
// to the rising-edge tick: through the 2-FF delay that would sample the line
// exactly at the codec's update instant.
//
// I2S bit alignment: MSB is delayed 1 BCLK after each LRCK transition, so
// within a 32-BCLK half-frame the 16 data bits occupy bit-cells 1..16.
//
// Burst protocol: record_en (async level from PS EMIO GPIO, synced here)
// rising edge arms one burst. Capture starts at the next LEFT half-frame so
// word parity == channel (even = L, odd = R), stereo interleaved, one
// sign-extended 16-bit sample per 32-bit word. tlast on word BURST_WORDS-1,
// then back to IDLE (re-arm requires record_en low then high again).
// BURST_WORDS must equal REC_WORDS in vitis_app/kws_audio_main.c — the
// simple-mode AXI DMA S2MM transfer ends on this tlast.
//
// CDC to m_axis_aclk (100 MHz): toggle handshake; payload is quasi-static
// for a full slot period (10.4 us) so no FIFO is needed. overflow_sticky
// (debug) sets if a new word arrives while tvalid is still pending.
// busy / overflow_sticky outputs are already synchronized to m_axis_aclk.
//
// Reset: rstn_12m stops BCLK/LRCK and clears the FSM (the WM8731 slave just
// stops converting; its I2C config is external and survives PL reset).
// Software must not record within ~100 ms of a PL reset (codec filters
// resettle) — the existing 100 ms reset dwell already guarantees this.
// ============================================================================

module i2s_mic_rx #(
    parameter BURST_WORDS = 192000,   // words per burst (L+R interleaved; 2 s @ 48.2 kHz)
    parameter DATA_BITS   = 16        // codec IWL (reg 0x0e = 0x02)
)(
    // 12 MHz audio clock domain (PS FCLK_CLK1)
    input  wire        clk_12m,
    input  wire        rstn_12m,
    // I2S pins (FPGA is master)
    output reg         i2s_bclk,
    output reg         i2s_lrclk,     // 0 = left
    input  wire        i2s_adcdat,
    // Control/status (record_en async from EMIO GPIO; status in AXIS domain)
    input  wire        record_en,
    output wire        busy,
    output reg         overflow_sticky,
    // AXI-Stream master, 100 MHz domain
    input  wire        m_axis_aclk,
    input  wire        m_axis_aresetn,
    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg         m_axis_tlast
);

    // ------------------------------------------------------------------
    // BCLK / LRCK generation (clk_12m domain)
    // ckdiv: 0,1 -> BCLK low; 2,3 -> BCLK high.
    // Ticks fire on the clk_12m edge where the BCLK edge occurs:
    //   bclk_rise at ckdiv==1 (BCLK about to go high)
    //   bclk_fall at ckdiv==3 (BCLK about to go low)
    // bitcnt counts BCLK cycles in the half-frame, incremented at bclk_fall;
    // its pre-increment value is the index of the bit-cell just ended.
    // LRCK toggles at the bclk_fall tick that wraps bitcnt 31 -> 0.
    // ------------------------------------------------------------------
    reg [1:0] ckdiv;
    reg [4:0] bitcnt;
    wire bclk_rise = (ckdiv == 2'd1);
    wire bclk_fall = (ckdiv == 2'd3);
    wire half_end  = bclk_fall && (bitcnt == 5'd31);

    always @(posedge clk_12m) begin
        if (!rstn_12m) begin
            ckdiv     <= 2'd0;
            i2s_bclk  <= 1'b0;
            i2s_lrclk <= 1'b0;
            bitcnt    <= 5'd0;
        end else begin
            ckdiv <= ckdiv + 2'd1;
            if (bclk_rise) i2s_bclk <= 1'b1;
            if (bclk_fall) i2s_bclk <= 1'b0;
            if (bclk_fall) begin
                bitcnt <= bitcnt + 5'd1;   // wraps 31 -> 0
                if (bitcnt == 5'd31)
                    i2s_lrclk <= ~i2s_lrclk;
            end
        end
    end

    // ------------------------------------------------------------------
    // ADCDAT 2-FF synchronizer + slot deserializer (clk_12m domain)
    // Shift at bclk_fall for bit-cells 1..16 (see header for eye analysis).
    // slot_done pulses when the cell-16 bit (LSB) has been shifted in.
    // ------------------------------------------------------------------
    reg adcdat_ff1, adcdat_ff2;
    always @(posedge clk_12m) begin
        adcdat_ff1 <= i2s_adcdat;
        adcdat_ff2 <= adcdat_ff1;
    end

    reg [DATA_BITS-1:0] shift_reg;
    reg                 slot_done;    // 1-cycle pulse: shift_reg holds a full slot
    reg                 slot_ch;      // lrclk during the slot (0 = left)

    always @(posedge clk_12m) begin
        if (!rstn_12m) begin
            shift_reg <= {DATA_BITS{1'b0}};
            slot_done <= 1'b0;
            slot_ch   <= 1'b0;
        end else begin
            slot_done <= 1'b0;
            if (bclk_fall && (bitcnt >= 5'd1) && (bitcnt <= 5'd16)) begin
                shift_reg <= {shift_reg[DATA_BITS-2:0], adcdat_ff2};
                if (bitcnt == 5'd16) begin
                    slot_done <= 1'b1;
                    slot_ch   <= i2s_lrclk;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Burst FSM (clk_12m domain)
    // IDLE -> (record_en rising edge) ARM -> (next LRCK 1->0, i.e. a left
    // half-frame starts) RUN -> (BURST_WORDS captured) IDLE.
    // Word counter width covers BURST_WORDS up to 2^20-1 (192000 needs 18).
    // ------------------------------------------------------------------
    localparam S_IDLE = 2'd0, S_ARM = 2'd1, S_RUN = 2'd2;

    reg [1:0]  state;
    reg [19:0] word_cnt;
    reg        ren_ff1, ren_ff2, ren_prev;   // record_en sync + edge detect
    wire       ren_rise = ren_ff2 && !ren_prev;

    // Producer-side CDC registers (payload quasi-static, then toggle flips)
    reg [31:0] snd_data;
    reg        snd_last;
    reg        snd_toggle;

    always @(posedge clk_12m) begin
        if (!rstn_12m) begin
            ren_ff1 <= 1'b0; ren_ff2 <= 1'b0; ren_prev <= 1'b0;
        end else begin
            ren_ff1  <= record_en;
            ren_ff2  <= ren_ff1;
            ren_prev <= ren_ff2;
        end
    end

    always @(posedge clk_12m) begin
        if (!rstn_12m) begin
            state      <= S_IDLE;
            word_cnt   <= 20'd0;
            snd_data   <= 32'd0;
            snd_last   <= 1'b0;
            snd_toggle <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    word_cnt <= 20'd0;
                    if (ren_rise)
                        state <= S_ARM;
                end
                S_ARM: begin
                    // half_end with lrclk==1: LRCK toggles to 0, a left
                    // half-frame begins -> word 0 will be a left sample
                    if (half_end && (i2s_lrclk == 1'b1))
                        state <= S_RUN;
                end
                S_RUN: begin
                    if (slot_done) begin
                        snd_data   <= {{(32-DATA_BITS){shift_reg[DATA_BITS-1]}}, shift_reg};
                        snd_last   <= (word_cnt == BURST_WORDS - 1);
                        snd_toggle <= ~snd_toggle;
                        word_cnt   <= word_cnt + 20'd1;
                        if (word_cnt == BURST_WORDS - 1)
                            state <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    wire busy_12m = (state != S_IDLE);

    // ------------------------------------------------------------------
    // CDC into m_axis_aclk (100 MHz): 3-FF toggle sync + edge detect.
    // Payload sampled >=3 aclk cycles after the producer wrote it and is
    // stable for a whole slot period (10.4 us) — safe quasi-static bus.
    // ------------------------------------------------------------------
    reg tog_ff1, tog_ff2, tog_ff3;
    always @(posedge m_axis_aclk) begin
        if (!m_axis_aresetn) begin
            tog_ff1 <= 1'b0; tog_ff2 <= 1'b0; tog_ff3 <= 1'b0;
        end else begin
            tog_ff1 <= snd_toggle;
            tog_ff2 <= tog_ff1;
            tog_ff3 <= tog_ff2;
        end
    end
    wire new_word = (tog_ff2 != tog_ff3);

    always @(posedge m_axis_aclk) begin
        if (!m_axis_aresetn) begin
            m_axis_tdata    <= 32'd0;
            m_axis_tvalid   <= 1'b0;
            m_axis_tlast    <= 1'b0;
            overflow_sticky <= 1'b0;
        end else begin
            if (new_word) begin
                m_axis_tdata  <= snd_data;
                m_axis_tlast  <= snd_last;
                m_axis_tvalid <= 1'b1;
                if (m_axis_tvalid && !m_axis_tready)
                    overflow_sticky <= 1'b1;   // previous word not yet taken
            end else if (m_axis_tvalid && m_axis_tready) begin
                m_axis_tvalid <= 1'b0;
            end
        end
    end

    // busy status, synchronized into the AXIS domain for EMIO GPIO_I
    reg busy_ff1, busy_ff2;
    always @(posedge m_axis_aclk) begin
        if (!m_axis_aresetn) begin
            busy_ff1 <= 1'b0; busy_ff2 <= 1'b0;
        end else begin
            busy_ff1 <= busy_12m;
            busy_ff2 <= busy_ff1;
        end
    end
    assign busy = busy_ff2;

endmodule
