/*
 * kws_audio_main.c — live microphone KWS on Zynq AC7020 (AN831 / WM8731)
 *
 * UART-triggered flow:
 *   'r' -> record ~2 s @48.2 kHz stereo over I2S into DDR (S2MM of the SHARED
 *   axi_dma_0; EMIO GPIO 54 muxes the S2MM stream to the mic instead of the
 *   logits) -> extract mono int16 -> decimate x3 to ~16 kHz (Q15 FIR,
 *   decim_fir_coeffs.h) -> pick the best 1 s window by short-time energy ->
 *   optional peak normalization -> the UNCHANGED KWS inference path
 *   (MM2S 16000 x int16 -> preprocessor -> model -> 12 logits via S2MM).
 *
 * Hardware contract (see create_bd_2021.tcl wrapper + src/i2s_mic_rx.v):
 *   - REC_WORDS below must equal i2s_mic_rx BURST_WORDS (192000): the S2MM
 *     simple transfer ends on the tlast the RTL asserts on that word count.
 *   - EMIO GPIO: 54=mux_sel(O) 55=record_en(O) 56=busy(I) 57=overflow(I).
 *     These live in the PS GPIO controller and are NOT cleared by the SLCR
 *     PL reset — reset_pl_and_dma() clears them explicitly first.
 *   - WM8731 is configured once at boot over PS I2C0 (EMIO, addr 0x1A);
 *     its register file is external and survives PL resets.
 *   - Capture rate is actually 48225 Hz (FCLK1 = 12.3457 MHz, not 12.288 —
 *     IO PLL limitation, same as the ALINX demo). 0.47% time-scale error,
 *     harmless for KWS.
 *
 * Fixed DDR buffers (printed at boot for XSCT dumps; the app itself links
 * at the default 0x00100000, far below these):
 *   CAP_BUF  0x10000000  raw stereo, 192000 x u32 ({sext16, sample16})
 *   MONO_BUF 0x10100000  96000 x int16, selected channel, mean-removed
 *   DEC_BUF  0x10200000  32000 x int16, 16 kHz after x3 decimation
 *   WIN_BUF  0x10300000  16000 x int16, the exact inference input
 */
#include <stdio.h>
#include <string.h>
#include "xaxidma.h"
#include "xparameters.h"
#include "xil_cache.h"
#include "xil_printf.h"
#include "xil_io.h"
#include "xtime_l.h"
#include "sleep.h"
#include "xiicps.h"
#include "xgpiops.h"
#include "xuartps_hw.h"

#include "decim_fir_coeffs.h"

#define DMA_DEV_ID         XPAR_AXIDMA_0_DEVICE_ID
#define IIC_DEV_ID         XPAR_XIICPS_0_DEVICE_ID
#define GPIO_DEV_ID        XPAR_XGPIOPS_0_DEVICE_ID
#define UART_BASE          XPAR_XUARTPS_0_BASEADDR

#define NUM_CLASSES        12
#define AUDIO_LEN          16000

#define SLCR_UNLOCK_ADDR   0xF8000008
#define SLCR_LOCK_ADDR     0xF8000004
#define FPGA_RST_CTRL_ADDR 0xF8000240
#define SLCR_UNLOCK_KEY    0xDF0D
#define SLCR_LOCK_KEY      0x767B

/* ---- capture geometry (must equal i2s_mic_rx BURST_WORDS!) ---- */
#define REC_WORDS          192000u                    /* stereo words, ~2 s */
#define MONO_SAMPS         (REC_WORDS / 2)            /* 96000 */
#define DEC_SAMPS          (MONO_SAMPS / DECIM_FACTOR)/* 32000 */

#define CAP_BUF            ((volatile u32 *)0x10000000u)
#define MONO_BUF           ((int16_t *)0x10100000u)
#define DEC_BUF            ((int16_t *)0x10200000u)
#define WIN_BUF            ((int16_t *)0x10300000u)

/* EMIO GPIO pins (PS bank 2 starts at 54) */
#define GPIO_MUX_SEL       54
#define GPIO_RECORD_EN     55
#define GPIO_BUSY          56
#define GPIO_OVERFLOW      57

/* WM8731 (write-only; every write's I2C ACK status is checked) */
#define WM8731_ADDR        (0x34 >> 1)
#define WM_R0_LINEIN_L     0
#define WM_R1_LINEIN_R     1
#define WM_R2_HP_L         2
#define WM_R3_HP_R         3
#define WM_R4_ANALOG       4
#define WM_R5_DIGITAL      5
#define WM_R6_POWER        6
#define WM_R7_IFACE        7
#define WM_R8_SAMPLING     8
#define WM_R9_ACTIVE       9
#define WM_R15_RESET       15
#define WM_ANALOG_MIC_BOOST   0x015 /* INSEL=mic, DACSEL, MICBOOST(+20dB) */
#define WM_ANALOG_MIC_NOBOOST 0x014

/* energy gate: a 10 ms frame (160 samples) must exceed this to count as
 * speech; peak frame energy is printed every run for easy re-tuning */
#define SILENCE_FRAME_ENERGY  (160LL * 150 * 150)

static const char *labels[NUM_CLASSES] = {
    "silence","unknown","down","go","left","no",
    "off","on","right","stop","up","yes"
};

static XAxiDma dma;
static XIicPs  iic;
static XGpioPs gpio;

static int16_t __attribute__((aligned(64))) tx_buf[AUDIO_LEN];
static int32_t __attribute__((aligned(64))) rx_buf[NUM_CLASSES];

/* runtime knobs (UART menu) */
static int ch_sel        = 0;      /* 0 = even words; which slot has the mic */
static int mic_boost     = 1;
static int normalize_on  = 1;
static int gain_idx      = 1;      /* index into gain_targets */
static const int gain_targets[3] = { 8192, 16384, 26214 }; /* 0.25/0.5/0.8 FS */

/* ------------------------------------------------------------------ */
/* WM8731 over PS I2C0 (EMIO)                                          */
/* ------------------------------------------------------------------ */

/* Bounded bus-idle wait. An unbounded XIicPs_BusIsBusy() spin hangs the
 * whole app when SCL/SDA are floating (module unplugged / wrong port):
 * the controller latches ARB_LOST and Bus-Active sticks — seen live on
 * 2026-07-16 (SR=0x100 BA, ISR=0x200 ARB_LOST, PC stuck in BusIsBusy). */
static int i2c_wait_idle(void)
{
    XTime t0, t1;
    XTime_GetTime(&t0);
    while (XIicPs_BusIsBusy(&iic)) {
        XTime_GetTime(&t1);
        if ((t1 - t0) > (XTime)(COUNTS_PER_SECOND / 10)) { /* 100 ms */
            XIicPs_Abort(&iic);
            return XST_FAILURE;
        }
    }
    return XST_SUCCESS;
}

static int wm8731_write(u8 reg, u16 val9)
{
    u8 buf[2];
    int s;
    buf[0] = (u8)((reg << 1) | ((val9 >> 8) & 1));
    buf[1] = (u8)(val9 & 0xFF);
    s = XIicPs_MasterSendPolled(&iic, buf, 2, WM8731_ADDR);
    if (i2c_wait_idle() != XST_SUCCESS) {
        xil_printf("  I2C bus STUCK on WM8731 reg %d (SR=%08x ISR=%08x)"
                   " — check AN831 seating on J11\r\n",
                   reg, Xil_In32(0xE0004004), Xil_In32(0xE0004010));
        return XST_FAILURE;
    }
    if (s != XST_SUCCESS)
        xil_printf("  I2C NACK on WM8731 reg %d\r\n", reg);
    return s;
}

static int wm8731_init(void)
{
    int s = XST_SUCCESS;
    s |= wm8731_write(WM_R15_RESET,   0x000);
    usleep(10000);
    s |= wm8731_write(WM_R0_LINEIN_L, 0x097); /* line-in muted */
    s |= wm8731_write(WM_R1_LINEIN_R, 0x097);
    s |= wm8731_write(WM_R2_HP_L,     0x07F);
    s |= wm8731_write(WM_R3_HP_R,     0x07F);
    s |= wm8731_write(WM_R4_ANALOG,   mic_boost ? WM_ANALOG_MIC_BOOST
                                                : WM_ANALOG_MIC_NOBOOST);
    /* R5 = 0x000: ADCHPD=0 -> ADC high-pass ENABLED (the ALINX demo's 0x07
     * disables it — its comment is misleading); we want DC removed */
    s |= wm8731_write(WM_R5_DIGITAL,  0x000);
    s |= wm8731_write(WM_R6_POWER,    0x000); /* everything on */
    s |= wm8731_write(WM_R7_IFACE,    0x002); /* I2S, 16-bit, slave */
    s |= wm8731_write(WM_R8_SAMPLING, 0x000); /* normal 256fs, 48 kHz */
    s |= wm8731_write(WM_R9_ACTIVE,   0x001);
    usleep(10000);
    return s;
}

/* ------------------------------------------------------------------ */
/* PL reset + DMA re-init (extends the kws_main.c version: EMIO GPIO   */
/* levels survive the SLCR reset, so drop mux_sel/record_en first)     */
/* ------------------------------------------------------------------ */
static int reset_pl_and_dma(void)
{
    XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 0);
    XGpioPs_WritePin(&gpio, GPIO_RECORD_EN, 0);

    Xil_Out32(SLCR_UNLOCK_ADDR, SLCR_UNLOCK_KEY);
    Xil_Out32(FPGA_RST_CTRL_ADDR, 0x1);
    usleep(100000);
    Xil_Out32(FPGA_RST_CTRL_ADDR, 0x0);
    usleep(100000);
    Xil_Out32(SLCR_LOCK_ADDR, SLCR_LOCK_KEY);

    XAxiDma_Config *cfg = XAxiDma_LookupConfig(DMA_DEV_ID);
    if (!cfg) return XST_FAILURE;
    int s = XAxiDma_CfgInitialize(&dma, cfg);
    if (s != XST_SUCCESS) return s;
    XAxiDma_IntrDisable(&dma, XAXIDMA_IRQ_ALL_MASK, XAXIDMA_DEVICE_TO_DMA);
    XAxiDma_IntrDisable(&dma, XAXIDMA_IRQ_ALL_MASK, XAXIDMA_DMA_TO_DEVICE);
    return XST_SUCCESS;
}

/* ------------------------------------------------------------------ */
/* Inference — byte-for-byte the kws_main.c path                       */
/* ------------------------------------------------------------------ */
static int run_inference(const int16_t *audio, int32_t *logits, u32 *lat_us)
{
    int status, timeout;
    XTime t0, t1;

    memcpy(tx_buf, audio, AUDIO_LEN * sizeof(int16_t));
    memset(rx_buf, 0, NUM_CLASSES * sizeof(int32_t));
    Xil_DCacheFlushRange((UINTPTR)tx_buf, AUDIO_LEN * sizeof(int16_t));
    Xil_DCacheInvalidateRange((UINTPTR)rx_buf, NUM_CLASSES * sizeof(int32_t));

    XTime_GetTime(&t0);

    status = XAxiDma_SimpleTransfer(&dma, (UINTPTR)rx_buf,
                NUM_CLASSES * sizeof(int32_t), XAXIDMA_DEVICE_TO_DMA);
    if (status != XST_SUCCESS) return status;

    status = XAxiDma_SimpleTransfer(&dma, (UINTPTR)tx_buf,
                AUDIO_LEN * sizeof(int16_t), XAXIDMA_DMA_TO_DEVICE);
    if (status != XST_SUCCESS) return status;

    timeout = 50000000;
    while (XAxiDma_Busy(&dma, XAXIDMA_DMA_TO_DEVICE))
        if (--timeout == 0) return XST_FAILURE;

    timeout = 200000000;
    while (XAxiDma_Busy(&dma, XAXIDMA_DEVICE_TO_DMA))
        if (--timeout == 0) return XST_FAILURE;

    XTime_GetTime(&t1);
    *lat_us = (u32)((t1 - t0) / (COUNTS_PER_SECOND / 1000000));

    Xil_DCacheInvalidateRange((UINTPTR)rx_buf, NUM_CLASSES * sizeof(int32_t));
    for (int i = 0; i < NUM_CLASSES; i++)
        logits[i] = rx_buf[i];

    return XST_SUCCESS;
}

static int argmax(const int32_t *d, int n)
{
    int mi = 0;
    for (int i = 1; i < n; i++)
        if (d[i] > d[mi]) mi = i;
    return mi;
}

/* ------------------------------------------------------------------ */
/* Record: arm S2MM FIRST (same discipline as inference), then start   */
/* the I2S burst via record_en. The burst ends itself after REC_WORDS. */
/* ------------------------------------------------------------------ */
static int do_record(void)
{
    XTime t0, t1;
    int status;

    XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 1);
    Xil_DCacheInvalidateRange((UINTPTR)CAP_BUF, REC_WORDS * 4);

    status = XAxiDma_SimpleTransfer(&dma, (UINTPTR)CAP_BUF,
                REC_WORDS * 4, XAXIDMA_DEVICE_TO_DMA);
    if (status != XST_SUCCESS) {
        XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 0);
        return status;
    }

    xil_printf("  REC (speak now, ~2 s)...\r\n");
    XGpioPs_WritePin(&gpio, GPIO_RECORD_EN, 1);

    XTime_GetTime(&t0);
    while (XAxiDma_Busy(&dma, XAXIDMA_DEVICE_TO_DMA)) {
        XTime_GetTime(&t1);
        if ((t1 - t0) > 4ull * COUNTS_PER_SECOND) {
            XGpioPs_WritePin(&gpio, GPIO_RECORD_EN, 0);
            XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 0);
            xil_printf("  RECORD TIMEOUT (busy=%d ovf=%d)\r\n",
                       (int)XGpioPs_ReadPin(&gpio, GPIO_BUSY),
                       (int)XGpioPs_ReadPin(&gpio, GPIO_OVERFLOW));
            return XST_FAILURE;
        }
    }
    XGpioPs_WritePin(&gpio, GPIO_RECORD_EN, 0);
    XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 0);
    Xil_DCacheInvalidateRange((UINTPTR)CAP_BUF, REC_WORDS * 4);

    if (XGpioPs_ReadPin(&gpio, GPIO_OVERFLOW))
        xil_printf("  WARN: i2s overflow_sticky set\r\n");
    return XST_SUCCESS;
}

/* integer sqrt (values < 2^62) */
static u32 isqrt64(u64 m)
{
    u64 r = 0;
    for (int b = 31; b >= 0; b--) {
        u64 t = r | (1ull << b);
        if (t * t <= m) r = t;
    }
    return (u32)r;
}

/* per-channel stats of the raw capture (bring-up aid: find the mic slot) */
static void print_capture_stats(void)
{
    for (int ch = 0; ch < 2; ch++) {
        s64 sum = 0, sumsq = 0;
        int peak = 0;
        for (u32 i = 0; i < MONO_SAMPS; i++) {
            int v = (int16_t)CAP_BUF[2 * i + ch];
            sum += v;
            sumsq += (s64)v * v;
            if (v < 0) v = -v;
            if (v > peak) peak = v;
        }
        int mean = (int)(sum / (s64)MONO_SAMPS);
        u32 rms = isqrt64((u64)(sumsq / (s64)MONO_SAMPS));
        xil_printf("  ch%d: peak=%d rms=%u dc=%d\r\n", ch, peak, rms, mean);
    }
}

/* ------------------------------------------------------------------ */
/* Mono extract (+ mean removal), decimate x3, energy window, gain     */
/* ------------------------------------------------------------------ */
static void extract_mono(void)
{
    s64 acc = 0;
    for (u32 i = 0; i < MONO_SAMPS; i++) {
        MONO_BUF[i] = (int16_t)CAP_BUF[2 * i + ch_sel];
        acc += MONO_BUF[i];
    }
    int mean = (int)(acc / (s64)MONO_SAMPS);
    if (mean != 0) {
        for (u32 i = 0; i < MONO_SAMPS; i++) {
            int v = MONO_BUF[i] - mean;
            if (v > 32767) v = 32767;
            else if (v < -32768) v = -32768;
            MONO_BUF[i] = (int16_t)v;
        }
    }
}

/* Bit-identical to gen_decim_fir.decimate_int() — keep in sync! */
static void decimate_x3(void)
{
    for (u32 n = 0; n < DEC_SAMPS; n++) {
        int32_t acc = 0;             /* sum|h|*32768 < 2^31: int32 is safe */
        int base = (int)(DECIM_FACTOR * n);
        int kmax = (base < DECIM_FIR_TAPS - 1) ? base : DECIM_FIR_TAPS - 1;
        for (int k = 0; k <= kmax; k++)
            acc += (int32_t)DECIM_FIR[k] * (int32_t)MONO_BUF[base - k];
        acc = (acc + (1 << (DECIM_FIR_QBITS - 1))) >> DECIM_FIR_QBITS;
        if (acc > 32767) acc = 32767;
        else if (acc < -32768) acc = -32768;
        DEC_BUF[n] = (int16_t)acc;
    }
}

/* pick the max-energy 1 s window (10 ms frames); returns start sample
 * index into DEC_BUF, or -1 if everything is below the silence gate */
static int select_window(void)
{
    enum { FR_LEN = 160,
           NFRAMES = DEC_SAMPS / FR_LEN,          /* 200 */
           WIN_FRAMES = AUDIO_LEN / FR_LEN };     /* 100 */
    static u64 fe[NFRAMES];
    u64 peak_fe = 0;

    for (int f = 0; f < NFRAMES; f++) {
        u64 e = 0;
        const int16_t *p = DEC_BUF + f * FR_LEN;
        for (int i = 0; i < FR_LEN; i++)
            e += (u64)((s64)p[i] * p[i]);
        fe[f] = e;
        if (e > peak_fe) peak_fe = e;
    }
    /* report as frame RMS (xil_printf has no %llu); gate RMS is 150 */
    xil_printf("  peak frame RMS = %u (gate 150)\r\n",
               isqrt64(peak_fe / 160u));
    if (peak_fe < (u64)SILENCE_FRAME_ENERGY)
        return -1;

    u64 sum = 0, best;
    int besti = 0;
    for (int f = 0; f < WIN_FRAMES; f++) sum += fe[f];
    best = sum;
    for (int f = 1; f <= NFRAMES - WIN_FRAMES; f++) {
        sum += fe[f + WIN_FRAMES - 1] - fe[f - 1];
        if (sum > best) { best = sum; besti = f; }
    }
    memcpy(WIN_BUF, DEC_BUF + besti * FR_LEN, AUDIO_LEN * sizeof(int16_t));
    return besti * FR_LEN;
}

/* peak-normalize WIN_BUF toward gain_targets[gain_idx] (Q15 multiply) */
static void normalize_window(void)
{
    int peak = 0;
    for (int i = 0; i < AUDIO_LEN; i++) {
        int v = WIN_BUF[i];
        if (v < 0) v = -v;
        if (v > peak) peak = v;
    }
    if (peak < 50) {                 /* don't amplify pure noise floor */
        xil_printf("  normalize: peak %d too small, skipped\r\n", peak);
        return;
    }
    s64 m = ((s64)gain_targets[gain_idx] << 15) / peak;
    if (m > (64ll << 15)) m = 64ll << 15;   /* cap gain at 64x */
    for (int i = 0; i < AUDIO_LEN; i++) {
        s64 v = ((s64)WIN_BUF[i] * m + (1 << 14)) >> 15;
        if (v > 32767) v = 32767;
        else if (v < -32768) v = -32768;
        WIN_BUF[i] = (int16_t)v;
    }
    xil_printf("  normalize: peak %d -> %d (x%d.%02d)\r\n", peak,
               gain_targets[gain_idx], (int)(m >> 15),
               (int)(((m & 0x7FFF) * 100) >> 15));
}

/* ------------------------------------------------------------------ */
static void print_help(void)
{
    xil_printf("\r\nkeys: r=record+infer  p=record only (stats)  b=mic boost(%d)\r\n"
               "      c=channel(%d)  g/G=gain target(%d)  n=normalize(%d)  h=help\r\n",
               mic_boost, ch_sel, gain_targets[gain_idx], normalize_on);
}

int main(void)
{
    int32_t logits[NUM_CLASSES];
    u32 lat_us;

    xil_printf("\r\n================================================\r\n");
    xil_printf("  KWS live-mic demo (AN831/WM8731) on AC7020\r\n");
    xil_printf("================================================\r\n");
    xil_printf("  XSCT dump commands:\r\n");
    xil_printf("   raw stereo: mrd -bin -file capture.bin 0x10000000 192000\r\n");
    xil_printf("   16k mono:   mrd -bin -file dec.bin     0x10200000 16000\r\n");
    xil_printf("   inf input:  mrd -bin -file win.bin     0x10300000 8000\r\n");

    /* GPIO first (reset_pl_and_dma touches the EMIO pins) */
    XGpioPs_Config *gcfg = XGpioPs_LookupConfig(GPIO_DEV_ID);
    if (!gcfg || XGpioPs_CfgInitialize(&gpio, gcfg, gcfg->BaseAddr) != XST_SUCCESS) {
        xil_printf("GPIO init FAIL\r\n");
        return -1;
    }
    XGpioPs_SetDirectionPin(&gpio, GPIO_MUX_SEL, 1);
    XGpioPs_SetOutputEnablePin(&gpio, GPIO_MUX_SEL, 1);
    XGpioPs_SetDirectionPin(&gpio, GPIO_RECORD_EN, 1);
    XGpioPs_SetOutputEnablePin(&gpio, GPIO_RECORD_EN, 1);
    XGpioPs_SetDirectionPin(&gpio, GPIO_BUSY, 0);
    XGpioPs_SetDirectionPin(&gpio, GPIO_OVERFLOW, 0);
    XGpioPs_WritePin(&gpio, GPIO_MUX_SEL, 0);
    XGpioPs_WritePin(&gpio, GPIO_RECORD_EN, 0);

    XIicPs_Config *icfg = XIicPs_LookupConfig(IIC_DEV_ID);
    if (!icfg || XIicPs_CfgInitialize(&iic, icfg, icfg->BaseAddress) != XST_SUCCESS) {
        xil_printf("I2C init FAIL\r\n");
        return -1;
    }
    XIicPs_SetSClk(&iic, 100000);

    if (reset_pl_and_dma() != XST_SUCCESS) {
        xil_printf("PL/DMA reset FAIL\r\n");
        return -1;
    }

    if (wm8731_init() != XST_SUCCESS)
        xil_printf("WM8731 init: at least one write NACKed — check AN831 wiring\r\n");
    else
        xil_printf("  WM8731 configured (mic, 48 kHz, 16-bit, HPF on)\r\n");

    /* cold-start warm-up, same rationale as kws_main.c (discarded) */
    memset(tx_buf, 0, sizeof(tx_buf));
    if (run_inference(tx_buf, logits, &lat_us) == XST_SUCCESS)
        xil_printf("  [warm-up] PL/DMA primed (discarded)\r\n");
    else
        xil_printf("  [warm-up] transfer failed (continuing)\r\n");

    print_help();

    while (1) {
        xil_printf("\r\n> ");
        u8 key = XUartPs_RecvByte(UART_BASE);
        xil_printf("%c\r\n", key);

        switch (key) {
        case 'r':
        case 'p': {
            if (do_record() != XST_SUCCESS) {
                xil_printf("  record FAIL\r\n");
                /* recover the datapath for the next attempt */
                reset_pl_and_dma();
                break;
            }
            print_capture_stats();
            extract_mono();
            decimate_x3();
            int wstart = select_window();
            if (wstart < 0) {
                xil_printf("  no speech detected\r\n");
                break;
            }
            xil_printf("  window @ %d ms\r\n", wstart / 16);
            if (normalize_on)
                normalize_window();
            Xil_DCacheFlushRange((UINTPTR)WIN_BUF, AUDIO_LEN * sizeof(int16_t));
            Xil_DCacheFlushRange((UINTPTR)DEC_BUF, DEC_SAMPS * sizeof(int16_t));

            if (key == 'p') {
                xil_printf("  record-only done (dump buffers via XSCT)\r\n");
                break;
            }

            if (reset_pl_and_dma() != XST_SUCCESS) {
                xil_printf("  RESET FAIL\r\n");
                break;
            }
            if (run_inference(WIN_BUF, logits, &lat_us) != XST_SUCCESS) {
                xil_printf("  DMA FAIL\r\n");
                break;
            }
            int pred = argmax(logits, NUM_CLASSES);
            xil_printf("  ==> %s  (%u.%02u ms)\r\n", labels[pred],
                       lat_us / 1000, (lat_us % 1000) / 10);
            for (int i = 0; i < NUM_CLASSES; i++)
                xil_printf("      %-8s %d\r\n", labels[i], (int)logits[i]);
            break;
        }
        case 'b':
            mic_boost = !mic_boost;
            wm8731_write(WM_R4_ANALOG, mic_boost ? WM_ANALOG_MIC_BOOST
                                                 : WM_ANALOG_MIC_NOBOOST);
            xil_printf("  mic boost = %d\r\n", mic_boost);
            break;
        case 'c':
            ch_sel = !ch_sel;
            xil_printf("  channel = %d\r\n", ch_sel);
            break;
        case 'g':
            if (gain_idx > 0) gain_idx--;
            xil_printf("  gain target = %d\r\n", gain_targets[gain_idx]);
            break;
        case 'G':
            if (gain_idx < 2) gain_idx++;
            xil_printf("  gain target = %d\r\n", gain_targets[gain_idx]);
            break;
        case 'n':
            normalize_on = !normalize_on;
            xil_printf("  normalize = %d\r\n", normalize_on);
            break;
        case 'h':
        default:
            print_help();
            break;
        }
    }
    return 0;
}
