/*
 * kws_main_mt28.c — KWS batch test on Zynq AC7020, MT28EW256 audio source
 * ----------------------------------------------------------------------------
 * This is the PS app for the isolated Micron MT28EW256 KWS build
 * (Vivado project kws_bd_2021_mt28_kws, XSA kws_mt28_kws.xsa). It is a
 * SEPARATE source from the deployed `kws_main.c` so the signed-off baseline app
 * is never touched.
 *
 * WHAT CHANGES vs. the deployed kws_main.c:
 *   - Audio for each inference is FETCHED FROM AN EXTERNAL PARALLEL-NOR FLASH
 *     via the `norflash_reader` AXI4-Lite slave @0x40410000, instead of being
 *     memcpy'd from the embedded `test_batch.h` arrays.
 *   - The model / DMA datapath is BYTE-IDENTICAL: we still fill the same DDR
 *     `tx_buf`, still flush cache, still S2MM-before-MM2S, still poll + copy
 *     logits. Only the SOURCE of tx_buf's bytes changed (flash, not memcpy).
 *
 * DUAL-SOURCE EQUIVALENCE HARNESS (FLASH_EQUIV_CHECK):
 *   With FLASH_EQUIV_CHECK==1 (default for bring-up) we keep the embedded
 *   test_batch.h arrays and, per sample, memcmp(flash-fetched tx_buf, embedded
 *   array). This isolates flash-read bugs (wrong page handling, endianness,
 *   short read) from model bugs: if memcmp passes AND the logits match the
 *   stable_V6 golden run, the flash path is proven equivalent to the embedded
 *   path. Set FLASH_EQUIV_CHECK 0 to build the final flash-only ELF.
 *
 * Flash layout assumed (produced by the separate provisioning project):
 *   sector 0 is reserved. Sample t lives at word offset
 *   FLASH_AUDIO_BASE_WORD + t*FLASH_SAMPLE_STRIDE. AUDIO_LEN int16 words are
 *   valid in each page-aligned 16K-word slot. Provision before running.
 *
 * Register map (matches src/norflash_reader.v, base 0x40410000):
 *   0x00 CTRL    [0]start [1]abort                       (W)
 *   0x04 BASE_OFFSET  start word address (24-bit)        (RW)
 *   0x08 WORD_COUNT   words to read (=AUDIO_LEN)          (RW)
 *   0x0C STATUS  [0]busy [1]done [2]empty [3]full [4]err [5]init_done
 *                [13:8]fifo_cnt (R)
 *   0x10 DATA    reading pops one 16-bit word from FIFO  (R)
 *   0x14 CONFIG  [0]page_mode_en [7:4]tACC [11:8]tPAGE [15:12]tOE cycles (RW)
 *   0x18 VERSION 0x4E4F5230 ("NOR0")                     (R)
 *   0x1C CAPABILITY 0x4D540118 ("MT", reset/init, A_WIDTH=24) (R)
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

#include "test_batch.h"

#define DMA_DEV_ID         XPAR_AXIDMA_0_DEVICE_ID
#define NUM_CLASSES        12

#define SLCR_UNLOCK_ADDR   0xF8000008
#define SLCR_LOCK_ADDR     0xF8000004
#define FPGA_RST_CTRL_ADDR 0xF8000240
#define SLCR_UNLOCK_KEY    0xDF0D
#define SLCR_LOCK_KEY      0x767B

/* ---- norflash_reader AXI4-Lite slave (BD external master M_AXI_NORFLASH) ---- */
#ifndef NORFLASH_BASE
#define NORFLASH_BASE      0x40410000u   /* create_bd_2021_mt28_kws.tcl */
#endif
#define NF_REG(off)        (NORFLASH_BASE + (off))

#define NF_CTRL            0x00u
#define NF_BASE_OFFSET     0x04u
#define NF_WORD_COUNT      0x08u
#define NF_STATUS          0x0Cu
#define NF_DATA            0x10u
#define NF_CONFIG          0x14u
#define NF_VERSION         0x18u
#define NF_CAPABILITY      0x1Cu

#define NF_CTRL_START      (1u << 0)
#define NF_CTRL_ABORT      (1u << 1)

#define NF_ST_BUSY         (1u << 0)
#define NF_ST_DONE         (1u << 1)
#define NF_ST_EMPTY        (1u << 2)
#define NF_ST_FULL         (1u << 3)
#define NF_ST_ERR          (1u << 4)
#define NF_ST_INIT_DONE    (1u << 5)
#define NF_ST_FIFOCNT(s)   (((s) >> 8) & 0x3Fu)

#define NF_VERSION_MAGIC   0x4E4F5230u   /* "NOR0" */
#define NF_CAPABILITY_MT28 0x4D540118u   /* "MT", reset/init feature, 24-bit A */

/* MT28EW256 is 16M x16 words. Sector 0 is deliberately reserved; the corpus
 * begins at sector 1 (0x010000 words). Thirty 16K-word slots occupy sectors
 * 1..8 and end at word 0x087fff. */
#define MT28_WORD_CAPACITY       0x01000000u
#define FLASH_AUDIO_BASE_WORD    0x00010000u
#define FLASH_SAMPLE_STRIDE      16384u
#define FLASH_AUDIO_SPAN_WORDS   ((u32)NUM_TEST_SAMPLES * FLASH_SAMPLE_STRIDE)
#define FLASH_AUDIO_END_EXCL     (FLASH_AUDIO_BASE_WORD + FLASH_AUDIO_SPAN_WORDS)

/* Explicit conservative MT28 reader profile at 100MHz.  The RTL's state
 * overhead makes these waits at least as long as the encoded cycle counts. */
#define NF_MT28_CONFIG           ((1u << 0) | (13u << 4) | (3u << 8) | (3u << 12))

#if FLASH_AUDIO_BASE_WORD >= MT28_WORD_CAPACITY
#error "MT28 audio base is outside the device"
#endif
#if (FLASH_AUDIO_BASE_WORD + (NUM_TEST_SAMPLES * FLASH_SAMPLE_STRIDE)) > MT28_WORD_CAPACITY
#error "MT28 audio corpus does not fit in the device"
#endif

/* 1 = bring-up: fetch from flash AND memcmp vs embedded test_batch.h (headline
 *     equivalence test).  0 = final flash-only ELF (no embedded compare). */
#ifndef FLASH_EQUIV_CHECK
#define FLASH_EQUIV_CHECK  1
#endif

/* load_sample() return codes */
#define LD_OK         0
#define LD_FLASH_ERR  1   /* controller error / short read / timeout */
#define LD_MISMATCH   2   /* flash data != embedded reference (equiv mode) */

static const char *labels[NUM_CLASSES] = {
    "silence","unknown","down","go","left","no",
    "off","on","right","stop","up","yes"
};

static XAxiDma dma;
static int16_t __attribute__((aligned(64))) tx_buf[AUDIO_LEN];
static int32_t __attribute__((aligned(64))) rx_buf[NUM_CLASSES];

/* ---------------------------------------------------------------------------
 * Confirm the norflash_reader slave is mapped and alive before relying on it.
 * Reads VERSION (must be "NOR0") and dumps the default CONFIG. Pure MMIO, no
 * flash access — works even with no chip on the board.
 * ------------------------------------------------------------------------- */
static int nf_selftest(void)
{
    u32 st;
    u32 guard = 1000000u;
    do {
        st = Xil_In32(NF_REG(NF_STATUS));
        if (st & NF_ST_ERR) {
            xil_printf("  [mt28] reader error during initialization: 0x%08x\r\n", st);
            return XST_FAILURE;
        }
        if (--guard == 0u) {
            xil_printf("  [mt28] reader init timeout (status=0x%08x)\r\n", st);
            return XST_FAILURE;
        }
    } while (!(st & NF_ST_INIT_DONE));

    u32 ver = Xil_In32(NF_REG(NF_VERSION));
    if (ver != NF_VERSION_MAGIC) {
        xil_printf("  [mt28] BAD reader VERSION 0x%08x (expected 0x%08x) - "
                   "slave not "
                   "mapped / wrong bitstream\r\n", ver, NF_VERSION_MAGIC);
        return XST_FAILURE;
    }
    u32 capability = Xil_In32(NF_REG(NF_CAPABILITY));
    if (capability != NF_CAPABILITY_MT28) {
        xil_printf("  [mt28] BAD CAPABILITY 0x%08x (expected 0x%08x) - "
                   "wrong address width / legacy bitstream\r\n",
                   capability, NF_CAPABILITY_MT28);
        return XST_FAILURE;
    }

    Xil_Out32(NF_REG(NF_CONFIG), NF_MT28_CONFIG);
    u32 cfg = Xil_In32(NF_REG(NF_CONFIG));
    if ((cfg & 0xFFFFu) != NF_MT28_CONFIG) {
        xil_printf("  [mt28] CONFIG readback failed: got=0x%04x exp=0x%04x\r\n",
                   cfg & 0xFFFFu, NF_MT28_CONFIG);
        return XST_FAILURE;
    }

    static int reported = 0;
    if (!reported) {
        xil_printf("  [mt28] reader VERSION=0x%08x CAP=0x%08x "
                   "CONFIG=0x%04x init=OK\r\n",
                   ver, capability, cfg & 0xFFFFu);
        reported = 1;
    }
    return XST_SUCCESS;
}

/* ---------------------------------------------------------------------------
 * Fetch `n` 16-bit words starting at flash word address `word_offset` into dst.
 * Programs BASE_OFFSET/WORD_COUNT, pulses CTRL.start, then drains the FIFO via
 * PIO: poll STATUS, pop DATA while !empty. The controller's own watchdog raises
 * STATUS.err if the bus stalls; we also keep a generous PS-side spin guard so a
 * dead/absent chip can never hang the CPU. MMIO is non-cacheable → no cache ops
 * here (the cache flush for tx_buf happens in run_inference before the DMA).
 * ------------------------------------------------------------------------- */
static int nf_fetch(u32 word_offset, int16_t *dst, u32 n)
{
    if (n == 0) return XST_SUCCESS;
    if (dst == NULL || n > 0xFFFFu || word_offset >= MT28_WORD_CAPACITY ||
        n > (MT28_WORD_CAPACITY - word_offset)) {
        xil_printf("  [mt28] rejected out-of-range read off=0x%08x n=%u\r\n",
                   word_offset, n);
        return XST_FAILURE;
    }

    u32 initial_st = Xil_In32(NF_REG(NF_STATUS));
    if (!(initial_st & NF_ST_INIT_DONE) || (initial_st & NF_ST_BUSY)) {
        xil_printf("  [mt28] reader not ready (status=0x%08x)\r\n", initial_st);
        return XST_FAILURE;
    }

    Xil_Out32(NF_REG(NF_BASE_OFFSET), word_offset);
    Xil_Out32(NF_REG(NF_WORD_COUNT),  n);
    Xil_Out32(NF_REG(NF_CTRL),        NF_CTRL_START);

    u32 got   = 0;
    u32 guard = 0;
    const u32 GUARD_MAX = (n * 64u) + 200000u;  /* >> worst-case poll spins */

    while (got < n) {
        u32 st = Xil_In32(NF_REG(NF_STATUS));

        if (st & NF_ST_ERR) {                  /* HW watchdog tripped */
            xil_printf("  [norflash] STATUS.err @word %u/%u\r\n", got, n);
            return XST_FAILURE;
        }
        if (!(st & NF_ST_EMPTY)) {             /* a word is waiting → pop it */
            dst[got++] = (int16_t)(Xil_In32(NF_REG(NF_DATA)) & 0xFFFFu);
            guard = 0;
        } else if ((st & NF_ST_DONE)) {        /* empty + done, but short */
            xil_printf("  [norflash] short read: got %u/%u\r\n", got, n);
            return XST_FAILURE;
        } else if (++guard > GUARD_MAX) {      /* empty + still busy, but stuck */
            xil_printf("  [norflash] PS watchdog @word %u/%u\r\n", got, n);
            Xil_Out32(NF_REG(NF_CTRL), NF_CTRL_ABORT);
            return XST_FAILURE;
        }
    }

    guard = 0;
    for (;;) {
        u32 st = Xil_In32(NF_REG(NF_STATUS));
        if (st & NF_ST_ERR) return XST_FAILURE;
        if ((st & NF_ST_DONE) && !(st & NF_ST_BUSY)) break;
        if (++guard > GUARD_MAX) {
            Xil_Out32(NF_REG(NF_CTRL), NF_CTRL_ABORT);
            xil_printf("  [mt28] completion timeout after %u words\r\n", n);
            return XST_FAILURE;
        }
    }
    return XST_SUCCESS;
}

/* Fill tx_buf for sample t from flash. In equiv mode also verify it matches the
 * embedded reference. Fetch happens here, BEFORE the timed inference window. */
static int load_sample(int t)
{
    if (t < 0 || (u32)t >= (u32)NUM_TEST_SAMPLES) return LD_FLASH_ERR;

    u32 rel = (u32)t * FLASH_SAMPLE_STRIDE;
    if (rel >= FLASH_AUDIO_SPAN_WORDS ||
        FLASH_AUDIO_BASE_WORD > (MT28_WORD_CAPACITY - rel))
        return LD_FLASH_ERR;
    u32 off = FLASH_AUDIO_BASE_WORD + rel;
    if (off < FLASH_AUDIO_BASE_WORD || off >= FLASH_AUDIO_END_EXCL ||
        (u32)AUDIO_LEN > (FLASH_AUDIO_END_EXCL - off))
        return LD_FLASH_ERR;

    if (nf_fetch(off, tx_buf, AUDIO_LEN) != XST_SUCCESS)
        return LD_FLASH_ERR;

#if FLASH_EQUIV_CHECK
    if (memcmp(tx_buf, test_samples[t].audio,
               AUDIO_LEN * sizeof(int16_t)) != 0)
        return LD_MISMATCH;
#endif
    return LD_OK;
}

static int reset_pl_and_dma(void)
{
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
    return nf_selftest();
}

/* tx_buf must already be filled (by load_sample). DMA datapath identical to the
 * deployed app — this is the part that must stay byte-for-byte the same. */
static int run_inference(int32_t *logits, u32 *lat_us)
{
    int status, timeout;
    XTime t0, t1;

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

int main(void)
{
    int32_t logits[NUM_CLASSES];
    u32 lat_us;
    int correct = 0, total = 0, fail = 0, mism = 0;
    u32 total_lat_us = 0;

    xil_printf("\r\n================================================\r\n");
    xil_printf("  KWS Batch Test on Zynq AC7020 @ 100MHz\r\n");
    xil_printf("  Audio source: Micron MT28EW256 (x16) @0x%08x\r\n", NORFLASH_BASE);
    xil_printf("  Flash words: 0x%06x..0x%06x (sector 0 reserved)\r\n",
               FLASH_AUDIO_BASE_WORD, FLASH_AUDIO_END_EXCL - 1u);
#if FLASH_EQUIV_CHECK
    xil_printf("  Mode: DUAL-SOURCE EQUIVALENCE (flash vs embedded memcmp)\r\n");
#else
    xil_printf("  Mode: FLASH-ONLY\r\n");
#endif
    xil_printf("  %d samples, 10 classes x 3 each\r\n", NUM_TEST_SAMPLES);
    xil_printf("================================================\r\n\r\n");

    /* Cold-start warm-up (same rationale as the deployed app): the first DMA
     * after a fresh `con` can read un-primed PL state and mis-predict sample 0.
     * Fetch sample 0 from flash too, run one discarded round. */
    if (NUM_TEST_SAMPLES > 0 && reset_pl_and_dma() == XST_SUCCESS) {
        int32_t warm_logits[NUM_CLASSES];
        u32 warm_lat;
        int ld = load_sample(0);
        if (ld == LD_OK &&
            run_inference(warm_logits, &warm_lat) == XST_SUCCESS)
            xil_printf("  [warm-up] PL/DMA primed from flash (discarded)\r\n\r\n");
        else {
            xil_printf("  [warm-up] failed (ld=%d) - ABORT\r\n\r\n", ld);
            return 1;
        }
    } else {
        xil_printf("  [warm-up] reset/reader init failed - ABORT\r\n\r\n");
        return 1;
    }

    for (int t = 0; t < NUM_TEST_SAMPLES; t++) {
        const TestSample *ts = &test_samples[t];

        /* Reset PL before each inference (also re-defaults norflash_reader). */
        if (reset_pl_and_dma() != XST_SUCCESS) {
            xil_printf("[%2d] %s  RESET FAIL\r\n", t, ts->filename);
            fail++;
            continue;
        }

        /* Fetch audio from flash (+ equiv compare). BEFORE the timed window. */
        int ld = load_sample(t);
        if (ld == LD_FLASH_ERR) {
            xil_printf("[%2d] %s  FLASH FAIL\r\n", t, ts->filename);
            fail++;
            continue;
        }
        if (ld == LD_MISMATCH) {
            xil_printf("[%2d] %-25s  FLASH != EMBEDDED (data mismatch)\r\n",
                       t, ts->filename);
            mism++;
            /* Fail closed: never present unproven flash PCM to KWS. */
            continue;
        }

        int status = run_inference(logits, &lat_us);
        if (status != XST_SUCCESS) {
            xil_printf("[%2d] %s  DMA FAIL\r\n", t, ts->filename);
            fail++;
            continue;
        }

        int pred = argmax(logits, NUM_CLASSES);
        int ok = (pred == ts->expected_class);
        if (ok) correct++;
        total++;
        total_lat_us += lat_us;

        u32 ms = lat_us / 1000;
        u32 frac = (lat_us % 1000) / 10;

        xil_printf("[%2d] %-25s  exp=%-8s pred=%-8s  %s  %u.%02u ms%s\r\n",
                   t, ts->filename,
                   labels[ts->expected_class], labels[pred],
                   ok ? "OK" : "MISS",
                   ms, frac,
                   (ld == LD_MISMATCH) ? "  [!!data]" : "");
    }

    /* Summary */
    u32 avg_ms = 0, avg_frac = 0;
    if (total > 0) {
        u32 avg_us = total_lat_us / total;
        avg_ms = avg_us / 1000;
        avg_frac = (avg_us % 1000) / 10;
    }

    xil_printf("\r\n================================================\r\n");
    xil_printf("  RESULTS (flash-sourced)\r\n");
    xil_printf("  Total:     %d\r\n", NUM_TEST_SAMPLES);
    xil_printf("  Correct:   %d / %d\r\n", correct, total);
    xil_printf("  Fail:      %d\r\n", fail);
#if FLASH_EQUIV_CHECK
    xil_printf("  Data mism: %d  (flash != embedded; expect 0)\r\n", mism);
#endif
    if (total > 0) {
        u32 acc = (correct * 100) / total;
        xil_printf("  Accuracy:  %u%%\r\n", acc);
        xil_printf("  Avg Latency: %u.%02u ms\r\n", avg_ms, avg_frac);
    }
    xil_printf("================================================\r\n");

    return (fail || mism) ? 1 : 0;
}
