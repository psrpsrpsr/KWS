/*
 * kws_main.c — KWS batch test on Zynq AC7020
 * 30 real audio samples (10 classes × 3 each) + accuracy report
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

#define DMA_DEV_ID        XPAR_AXIDMA_0_DEVICE_ID
#define NUM_CLASSES        12

#define SLCR_UNLOCK_ADDR   0xF8000008
#define SLCR_LOCK_ADDR     0xF8000004
#define FPGA_RST_CTRL_ADDR 0xF8000240
#define SLCR_UNLOCK_KEY    0xDF0D
#define SLCR_LOCK_KEY      0x767B

static const char *labels[NUM_CLASSES] = {
    "silence","unknown","down","go","left","no",
    "off","on","right","stop","up","yes"
};

static XAxiDma dma;
static int16_t __attribute__((aligned(64))) tx_buf[AUDIO_LEN];
static int32_t __attribute__((aligned(64))) rx_buf[NUM_CLASSES];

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
    return XST_SUCCESS;
}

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

int main(void)
{
    int32_t logits[NUM_CLASSES];
    u32 lat_us;
    int correct = 0, total = 0, fail = 0;
    u32 total_lat_us = 0;

    xil_printf("\r\n================================================\r\n");
    xil_printf("  KWS Batch Test on Zynq AC7020 @ 100MHz\r\n");
    xil_printf("  %d samples, 10 classes x 3 each\r\n", NUM_TEST_SAMPLES);
    xil_printf("================================================\r\n\r\n");

    /* Cold-start warm-up.
     * The very first DMA transfer after a fresh `con` (or after a prior run
     * left the PL streaming path un-primed) can read stale state and report
     * DMA FAIL [0] / a wrong prediction on sample 0. Samples 1..N are fine
     * because the hardware has already moved one good transfer. Run one
     * discarded round here so the measured sample [0] sees the same primed
     * PL/DMA as the rest. Results are thrown away (not counted). */
    if (NUM_TEST_SAMPLES > 0 && reset_pl_and_dma() == XST_SUCCESS) {
        int32_t warm_logits[NUM_CLASSES];
        u32 warm_lat;
        if (run_inference(test_samples[0].audio, warm_logits, &warm_lat) == XST_SUCCESS)
            xil_printf("  [warm-up] PL/DMA primed (discarded)\r\n\r\n");
        else
            xil_printf("  [warm-up] transfer failed (continuing)\r\n\r\n");
    } else {
        xil_printf("  [warm-up] skipped (reset fail)\r\n\r\n");
    }

    for (int t = 0; t < NUM_TEST_SAMPLES; t++) {
        const TestSample *ts = &test_samples[t];

        /* Reset PL before each inference */
        if (reset_pl_and_dma() != XST_SUCCESS) {
            xil_printf("[%2d] %s  RESET FAIL\r\n", t, ts->filename);
            fail++;
            continue;
        }

        int status = run_inference(ts->audio, logits, &lat_us);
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

        xil_printf("[%2d] %-25s  exp=%-8s pred=%-8s  %s  %u.%02u ms\r\n",
                   t, ts->filename,
                   labels[ts->expected_class], labels[pred],
                   ok ? "OK" : "MISS",
                   ms, frac);
    }

    /* Summary */
    u32 avg_ms = 0, avg_frac = 0;
    if (total > 0) {
        u32 avg_us = total_lat_us / total;
        avg_ms = avg_us / 1000;
        avg_frac = (avg_us % 1000) / 10;
    }

    xil_printf("\r\n================================================\r\n");
    xil_printf("  RESULTS\r\n");
    xil_printf("  Total:    %d\r\n", NUM_TEST_SAMPLES);
    xil_printf("  Correct:  %d / %d\r\n", correct, total);
    xil_printf("  DMA Fail: %d\r\n", fail);
    if (total > 0) {
        u32 acc = (correct * 100) / total;
        xil_printf("  Accuracy: %u%%\r\n", acc);
        xil_printf("  Avg Latency: %u.%02u ms\r\n", avg_ms, avg_frac);
    }
    xil_printf("================================================\r\n");

    return 0;
}
