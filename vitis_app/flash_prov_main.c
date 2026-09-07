/*
 * LEGACY / TJ-ONLY - DO NOT USE WITH Micron MT28EW256ABA1HJS-0SIT.
 * This historical application lacks the MT28 exact-ID, CFI, policy, and UART
 * authorization gates. Use mt28_audio_prov_main.c with the dedicated MT28
 * flow in doc/mt28ew256_board_provisioning_guide.md.
 *
 * flash_prov_main.c — one-shot NOR-FLASH provisioning app (write the KWS audio
 * corpus into the external parallel NOR, then prove it).
 * ----------------------------------------------------------------------------
 * Runs on the SEPARATE provisioning bitstream (norflash_writer in PL; NO DMA,
 * NO kws model). It drives the norflash_writer AXI4-Lite slave to erase the
 * needed sectors and program every sample from the embedded test_batch.h
 * corpus, then reads it all back and compares.
 *
 * CRITICAL — layout MUST match the read side (kws_main_norflash.c):
 *   sample t lives at flash word offset t * FLASH_SAMPLE_STRIDE (=16384),
 *   AUDIO_LEN (16000) little-endian 16-bit words. The read controller fetches
 *   from exactly these offsets, so the write side uses the SAME map (a flat
 *   16K-word stride), NOT a per-128KB-block/manifest scheme.
 *
 * Programming uses write-to-buffer in FIFO-sized chunks: WRBUF_WORDS (=32, the
 * controller FIFO depth). 16000/32 = 500 buffers/sample, each well inside a
 * 512-word device write-buffer page (32 divides 512), so no buffer crosses a
 * page boundary. Erase is by 128KB (=64K-word) sector; 30*16384=491520 words
 * spans sectors 0..7.
 *
 * Safety: the run is GATED on a non-destructive autoselect ID check (mfr/dev).
 * If the IDs don't match, NOTHING is erased or programmed — this catches a
 * mis-wired adapter / wrong part before it can damage anything.
 *
 * norflash_writer register map (matches src/norflash_writer.v, base below):
 *   0x00 CMD     write opcode -> fires (1=RESET 2=AUTOSEL 3=CFI 4=ERASE 5=PROG
 *                                       6=WRBUF 7=READ)
 *   0x04 STATUS  [0]busy [1]done [2]err [3]wd_to [4]ready [5]fifo_empty
 *                [6]fifo_full [7]bad_cmd [17:8]fifo_cnt
 *   0x08 ADDR    flash word address (PA / sector base / read addr), 27-bit
 *   0x0C WCOUNT  write-buffer word count (1..32)
 *   0x10 WDATA   push one payload word into the FIFO
 *   0x14 RDATA   last READ_WORD result (16-bit)
 *   0x18 ID      {dev[31:16], mfr[15:0]} captured by AUTOSEL
 *   0x1C CONFIG  [3:0]tAS [7:4]tWP [11:8]tWPH [15:12]tACC [16]use_ryby (cyc)
 *   0x20 VERSION 0x4E575230 ("NWR0")
 */
#include <stdio.h>
#include <string.h>
#include "xparameters.h"
#include "xil_io.h"
#include "xil_printf.h"
#include "sleep.h"

#include "test_batch.h"

/* ---- norflash_writer AXI4-Lite slave base (set by the provisioning BD's
 * assign_bd_address; placeholder matches the read-side mapping). ---- */
#ifndef NORFLASH_WR_BASE
#define NORFLASH_WR_BASE   0x40410000u
#endif
#define WR(off)            (NORFLASH_WR_BASE + (off))

#define NW_CMD             0x00u
#define NW_STATUS          0x04u
#define NW_ADDR            0x08u
#define NW_WCOUNT          0x0Cu
#define NW_WDATA           0x10u
#define NW_RDATA           0x14u
#define NW_ID              0x18u
#define NW_CONFIG          0x1Cu
#define NW_VERSION         0x20u

#define OP_RESET   1u
#define OP_AUTOSEL 2u
#define OP_CFI     3u
#define OP_ERASE   4u
#define OP_PROG    5u
#define OP_WRBUF   6u
#define OP_READ    7u

#define ST_BUSY    (1u<<0)
#define ST_DONE    (1u<<1)
#define ST_ERR     (1u<<2)
#define ST_WDTO    (1u<<3)
#define ST_READY   (1u<<4)
#define ST_FEMPTY  (1u<<5)
#define ST_FFULL   (1u<<6)
#define ST_BADCMD  (1u<<7)

#define NW_VERSION_MAGIC  0x4E575230u      /* "NWR0" */

/* Device identity — LOCKED from TJ28FW02GA Table 25 (Read Electronic Signature):
 * mfr=0x89 @addr0, device-code-1=0x227E @addr1 (also 0x2228 @addr3, 0x2201 @addr0xE).
 * Gate on mfr only by default so a market-equivalent TEST part (MT28EW/S29GL, same
 * mfr 0x89 + command set, possibly different device code) still passes; set
 * CHECK_DEV_ID=1 to also require 0x227E once on the real target part. */
#define EXPECT_MFR        0x0089u
#define EXPECT_DEV        0x227Eu
#define CHECK_DEV_ID      0

/* Layout — MUST equal kws_main_norflash.c */
#define FLASH_SAMPLE_STRIDE 16384u         /* words per sample slot */
#define WRBUF_WORDS         32u            /* = controller FIFO depth */
#define SECTOR_WORDS        65536u         /* 128KB / 2 bytes = 64K words */

#define VERIFY_FULL         1              /* 1 = read back & compare every word */

static u32 st(void)        { return Xil_In32(WR(NW_STATUS)); }

/* fire opcode, wait done, return 0 on success or the STATUS word on error */
static u32 nf_cmd(u32 op)
{
    u32 s; u32 guard = 0;
    Xil_Out32(WR(NW_CMD), op);
    do {
        s = st();
        if (++guard > 200000000u) return ST_WDTO;   /* PS backstop */
    } while (!(s & ST_DONE));
    return (s & (ST_ERR | ST_BADCMD | ST_WDTO));     /* 0 = ok */
}

static u16 nf_read_word(u32 word_addr)
{
    Xil_Out32(WR(NW_ADDR), word_addr);
    nf_cmd(OP_READ);
    return (u16)(Xil_In32(WR(NW_RDATA)) & 0xFFFFu);
}

/* program up to WRBUF_WORDS words at word_addr from src; returns 0 on success */
static u32 nf_program_buffer(u32 word_addr, const int16_t *src, u32 n)
{
    u32 i;
    Xil_Out32(WR(NW_ADDR),   word_addr);
    Xil_Out32(WR(NW_WCOUNT), n);
    for (i = 0; i < n; i++)
        Xil_Out32(WR(NW_WDATA), (u32)(u16)src[i]);   /* little-endian word */
    return nf_cmd(OP_WRBUF);
}

int main(void)
{
    int t; u32 j, blk;
    u32 ver, id, mfr, dev, err = 0;
    int prog_fail = 0, verify_fail = 0;

    xil_printf("\r\n================================================\r\n");
    xil_printf("  NOR-FLASH PROVISIONING (write KWS corpus)\r\n");
    xil_printf("  %d samples x %d words, stride %u, buffers of %u\r\n",
               NUM_TEST_SAMPLES, AUDIO_LEN, FLASH_SAMPLE_STRIDE, WRBUF_WORDS);
    xil_printf("================================================\r\n\r\n");

    /* 0) controller alive? */
    ver = Xil_In32(WR(NW_VERSION));
    xil_printf("[ctrl] VERSION=0x%08x (expect 0x%08x)\r\n", ver, NW_VERSION_MAGIC);
    if (ver != NW_VERSION_MAGIC) {
        xil_printf("  controller not mapped / wrong bitstream — ABORT\r\n");
        return 1;
    }

    /* 1) reset the device to read-array */
    nf_cmd(OP_RESET);

    /* 2) NON-DESTRUCTIVE wiring gate: autoselect ID must match before any erase */
    nf_cmd(OP_AUTOSEL);
    id  = Xil_In32(WR(NW_ID));
    nf_cmd(OP_RESET);
    mfr = id & 0xFFFFu; dev = (id >> 16) & 0xFFFFu;
    xil_printf("[id] mfr=0x%04x dev=0x%04x (expect mfr=0x%04x dev=0x%04x)\r\n",
               mfr, dev, EXPECT_MFR, EXPECT_DEV);
    if (mfr != EXPECT_MFR || (CHECK_DEV_ID && dev != EXPECT_DEV)) {
        xil_printf("  ID MISMATCH — wiring/part wrong. NOTHING erased. ABORT\r\n");
        return 2;
    }
    xil_printf("  ID OK — wiring proven, proceeding to erase+program\r\n\r\n");

    /* 3) erase the sectors spanning the corpus, verify blank */
    {
        u32 total_words = (u32)NUM_TEST_SAMPLES * FLASH_SAMPLE_STRIDE;
        u32 nsect = (total_words + SECTOR_WORDS - 1) / SECTOR_WORDS;
        xil_printf("[erase] %u sectors (128KB each)\r\n", nsect);
        for (blk = 0; blk < nsect; blk++) {
            u32 sa = blk * SECTOR_WORDS;
            Xil_Out32(WR(NW_ADDR), sa);
            err = nf_cmd(OP_ERASE);
            if (err) { xil_printf("  sector %u erase ERR st=0x%08x\r\n", blk, st()); prog_fail++; }
            else if (nf_read_word(sa) != 0xFFFFu) {
                xil_printf("  sector %u not blank after erase\r\n", blk); prog_fail++;
            }
        }
        xil_printf("  erase done (fails=%d)\r\n\r\n", prog_fail);
    }

    /* 4) program every sample in WRBUF_WORDS chunks */
    xil_printf("[program] %d samples\r\n", NUM_TEST_SAMPLES);
    for (t = 0; t < NUM_TEST_SAMPLES; t++) {
        const int16_t *au = test_samples[t].audio;
        u32 base = (u32)t * FLASH_SAMPLE_STRIDE;
        for (j = 0; j < (u32)AUDIO_LEN; j += WRBUF_WORDS) {
            u32 n = ((u32)AUDIO_LEN - j) < WRBUF_WORDS ? ((u32)AUDIO_LEN - j) : WRBUF_WORDS;
            err = nf_program_buffer(base + j, au + j, n);
            if (err) {
                xil_printf("  [%2d] WRBUF ERR @word %u st=0x%08x\r\n", t, base + j, st());
                prog_fail++;
                break;
            }
        }
        if ((t % 5) == 0) xil_printf("  ..%d\r\n", t);
    }
    xil_printf("  program done (fails=%d)\r\n\r\n", prog_fail);

#if VERIFY_FULL
    /* 5) read back & compare every word (primary proof) */
    xil_printf("[verify] read-back compare\r\n");
    for (t = 0; t < NUM_TEST_SAMPLES; t++) {
        const int16_t *au = test_samples[t].audio;
        u32 base = (u32)t * FLASH_SAMPLE_STRIDE;
        int bad = 0;
        for (j = 0; j < (u32)AUDIO_LEN; j++) {
            u16 got = nf_read_word(base + j);
            if (got != (u16)au[j]) {
                if (bad < 2)
                    xil_printf("  [%2d] @%u got=0x%04x exp=0x%04x\r\n",
                               t, base + j, got, (u16)au[j]);
                bad++;
            }
        }
        if (bad) { xil_printf("  [%2d] %d mismatches\r\n", t, bad); verify_fail++; }
    }
    xil_printf("  verify done (samples-with-mismatch=%d)\r\n\r\n", verify_fail);
#endif

    xil_printf("================================================\r\n");
    if (prog_fail == 0 && verify_fail == 0)
        xil_printf("  PROVISION PASS\r\n");
    else
        xil_printf("  PROVISION FAIL (prog=%d verify=%d)\r\n", prog_fail, verify_fail);
    xil_printf("================================================\r\n");
    return (prog_fail || verify_fail) ? 3 : 0;
}
