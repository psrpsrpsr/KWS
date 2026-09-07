/*
 * Safe KWS-audio provisioner for Micron MT28EW256ABA1HJS-0SIT.
 *
 * Flash word layout (must match kws_main_mt28.c):
 *   base 0x010000 + sample_index * 16384, with 16000 int16 words/sample.
 * Thirty samples occupy 0x010000..0x087fff, hence sectors 1..8.  Only those
 * sectors are erased.  The controller's hardware POLICY is verified before
 * arm, an exact UART phrase is mandatory, every program error stops the run,
 * and every programmed/padding word is read back.  There is no chip erase.
 */
#include <stdint.h>
#include "test_batch.h"
#include "mt28ew256_ctrl.h"

#define AUDIO_FIRST_SECTOR       1u
#define AUDIO_LAST_SECTOR        8u
#define FLASH_AUDIO_BASE_WORD    0x010000u
#define FLASH_SAMPLE_STRIDE      16384u
#define AUDIO_CONFIRM_PHRASE     "PROVISION MT28 AUDIO SECTORS 1-8"

#if AUDIO_LEN > FLASH_SAMPLE_STRIDE
# error AUDIO_LEN must fit in one FLASH_SAMPLE_STRIDE slot
#endif

static int blank_audio_sectors(void)
{
    u32 sector;

    for (sector = AUDIO_FIRST_SECTOR; sector <= AUDIO_LAST_SECTOR; ++sector) {
        u32 base = sector << 16;
        xil_printf("[blank] checking sector %u (65536 words)\r\n", sector);
        if (mt28_verify_erased(base, MT28_SECTOR_WORDS) != 0)
            return -1;
    }
    return 0;
}

static int program_audio(void)
{
    int sample;

    for (sample = 0; sample < NUM_TEST_SAMPLES; ++sample) {
        const int16_t *source = test_samples[sample].audio;
        u32 address = FLASH_AUDIO_BASE_WORD +
                      ((u32)sample * FLASH_SAMPLE_STRIDE);
        u32 remaining = (u32)AUDIO_LEN;
        u32 source_index = 0u;

        while (remaining != 0u) {
            u32 page_left = MT28_WB_PAGE_WORDS -
                            (address & (MT28_WB_PAGE_WORDS - 1u));
            u32 count = remaining;
            if (count > MT28_FIFO_WORDS)
                count = MT28_FIFO_WORDS;
            if (count > page_left)
                count = page_left;
            if (mt28_program_buffer(address, source + source_index,
                                    count) != 0)
                return -1;
            address += count;
            source_index += count;
            remaining -= count;
        }
        xil_printf("[program] sample %d/%d complete @0x%06x\r\n",
                   sample + 1, NUM_TEST_SAMPLES,
                   FLASH_AUDIO_BASE_WORD +
                   ((u32)sample * FLASH_SAMPLE_STRIDE));
    }
    return 0;
}

static int verify_audio_and_padding(void)
{
    int sample;

    for (sample = 0; sample < NUM_TEST_SAMPLES; ++sample) {
        const int16_t *expected = test_samples[sample].audio;
        u32 base = FLASH_AUDIO_BASE_WORD +
                   ((u32)sample * FLASH_SAMPLE_STRIDE);
        u32 word;
        u16 got;

        for (word = 0; word < (u32)AUDIO_LEN; ++word) {
            if (mt28_read_word(base + word, &got) != 0)
                return -1;
            if (got != (u16)expected[word]) {
                xil_printf("[verify] sample %d @0x%06x got=%04x expect=%04x\r\n",
                           sample, base + word, got, (u16)expected[word]);
                return -1;
            }
        }
        /* Slots are fixed at 16K words; prove their unused tails stayed blank. */
        for (word = (u32)AUDIO_LEN; word < FLASH_SAMPLE_STRIDE; ++word) {
            if (mt28_read_word(base + word, &got) != 0)
                return -1;
            if (got != 0xffffu) {
                xil_printf("[verify] padding @0x%06x got=%04x expect=ffff\r\n",
                           base + word, got);
                return -1;
            }
        }
        xil_printf("[verify] sample %d/%d + padding PASS\r\n",
                   sample + 1, NUM_TEST_SAMPLES);
    }
    return 0;
}

int main(void)
{
    uint64_t image_words = (uint64_t)NUM_TEST_SAMPLES *
                           (uint64_t)FLASH_SAMPLE_STRIDE;
    uint64_t image_end_exclusive = (uint64_t)FLASH_AUDIO_BASE_WORD +
                                   image_words;
    u32 sector;

    xil_printf("\r\n============================================================\r\n");
    xil_printf(" MT28EW256 KWS AUDIO SAFE PROVISIONER\r\n");
    xil_printf(" %d samples x %d words; slot=%u; base=0x%06x\r\n",
               NUM_TEST_SAMPLES, AUDIO_LEN, FLASH_SAMPLE_STRIDE,
               FLASH_AUDIO_BASE_WORD);
    xil_printf("============================================================\r\n");

    /* Fail before probing/arming if this build's corpus no longer fits 1..8. */
    if (NUM_TEST_SAMPLES <= 0 || AUDIO_LEN <= 0 ||
        image_end_exclusive != 0x00088000ull ||
        ((FLASH_AUDIO_BASE_WORD >> 16) != AUDIO_FIRST_SECTOR) ||
        (((image_end_exclusive - 1ull) >> 16) != AUDIO_LAST_SECTOR)) {
        xil_printf("[layout] unexpected corpus extent; refusing to arm\r\n");
        return 1;
    }

    if (mt28_probe(AUDIO_FIRST_SECTOR, AUDIO_LAST_SECTOR) != 0) {
        xil_printf("PROBE FAIL; nothing erased or programmed\r\n");
        if (mt28_fail_closed() != 0)
            xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
        return 2;
    }

    xil_printf("\r\nDANGER: this will ERASE sectors 1 through 8 inclusive.\r\n");
    xil_printf("Range: word 0x010000..0x08ffff (no chip erase).\r\n");
    xil_printf("Type exactly: %s\r\n> ", AUDIO_CONFIRM_PHRASE);
    if (mt28_confirm_phrase(AUDIO_CONFIRM_PHRASE) != 0) {
        if (mt28_fail_closed() != 0)
            xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
        return 3;
    }

    if (mt28_arm() != 0) {
        if (mt28_fail_closed() != 0)
            xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
        return 4;
    }

    for (sector = AUDIO_FIRST_SECTOR; sector <= AUDIO_LAST_SECTOR; ++sector) {
        xil_printf("[erase] sector %u/%u\r\n", sector, AUDIO_LAST_SECTOR);
        if (mt28_erase_sector((u8)sector) != 0)
            goto fail;
    }
    if (blank_audio_sectors() != 0)
        goto fail;
    if (program_audio() != 0)
        goto fail;
    /* No writes are needed during the lengthy full-image readback. */
    if (mt28_disarm() != 0)
        goto fail;
    xil_printf("[safe] programming complete; writes disarmed before readback\r\n");
    if (verify_audio_and_padding() != 0)
        goto fail;

    /* Prove the unused tail of sector 8 was not programmed. */
    if (mt28_verify_erased((u32)image_end_exclusive,
                           (0x00090000u - (u32)image_end_exclusive)) != 0)
        goto fail;

    if (mt28_fail_closed() != 0) {
        xil_printf("PROGRAM/VERIFY passed, but disarm proof FAILED; power down.\r\n");
        return 6;
    }
    xil_printf("============================================================\r\n");
    xil_printf(" PROVISION PASS: full corpus/padding readback matched\r\n");
    xil_printf(" Writes are DISARMED. Audio words: 0x010000..0x087fff\r\n");
    xil_printf("============================================================\r\n");
    return 0;

fail:
    xil_printf("PROVISION FAIL; stopped at first error, no further erase/write\r\n");
    if (mt28_fail_closed() != 0)
        xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
    return 5;
}
