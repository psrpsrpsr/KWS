/*
 * MT28EW256 first-board diagnostic.
 *
 * Phase 1 is strictly non-destructive: controller policy, exact four-word ID,
 * and the selected CFI geometry are read and checked.  Phase 2 runs only after
 * the operator types the complete UART phrase.  It erases/programs/verifies
 * sector 1 only and leaves that sector erased.  No chip-erase opcode exists in
 * the controller or this application.
 */
#include <stdint.h>
#include "mt28ew256_ctrl.h"

#define POLICY_FIRST_SECTOR  1u
#define POLICY_LAST_SECTOR   1u
#define SCRATCH_SECTOR       1u
#define SCRATCH_BASE_WORD    0x010000u
#define SCRATCH_WORD_ADDR    (SCRATCH_BASE_WORD + 0x0020u)
#define SCRATCH_BUF_ADDR     (SCRATCH_BASE_WORD + 0x0200u)
#define SCRATCH_CONFIRM      "ERASE MT28 SECTOR 1"

static int run_scratch_test(void)
{
    int16_t pattern[MT28_FIFO_WORDS];
    u16 got = 0u;
    u32 i;

    if (mt28_arm() != 0)
        return -1;

    xil_printf("[scratch] erasing sector 1 @ word 0x%06x\r\n",
               SCRATCH_BASE_WORD);
    if (mt28_erase_sector(SCRATCH_SECTOR) != 0)
        return -1;
    xil_printf("[scratch] full-sector blank check (65536 words)\r\n");
    if (mt28_verify_erased(SCRATCH_BASE_WORD, MT28_SECTOR_WORDS) != 0)
        return -1;

    if (mt28_program_word(SCRATCH_WORD_ADDR, 0xa55au) != 0)
        return -1;
    if (mt28_read_word(SCRATCH_WORD_ADDR, &got) != 0 || got != 0xa55au) {
        xil_printf("[scratch] word verify failed: got=%04x expect=a55a\r\n",
                   got);
        return -1;
    }

    for (i = 0; i < MT28_FIFO_WORDS; ++i)
        pattern[i] = (int16_t)(0x6000u + i);
    if (mt28_program_buffer(SCRATCH_BUF_ADDR, pattern,
                            MT28_FIFO_WORDS) != 0)
        return -1;
    for (i = 0; i < MT28_FIFO_WORDS; ++i) {
        if (mt28_read_word(SCRATCH_BUF_ADDR + i, &got) != 0 ||
            got != (u16)pattern[i]) {
            xil_printf("[scratch] WRBUF verify @0x%06x got=%04x expect=%04x\r\n",
                       SCRATCH_BUF_ADDR + i, got, (u16)pattern[i]);
            return -1;
        }
    }

    /* Leave the designated scratch block blank for the next test. */
    xil_printf("[scratch] final erase; leaving sector 1 blank\r\n");
    if (mt28_erase_sector(SCRATCH_SECTOR) != 0)
        return -1;
    if (mt28_verify_erased(SCRATCH_BASE_WORD, MT28_SECTOR_WORDS) != 0)
        return -1;
    return 0;
}

int main(void)
{
    xil_printf("\r\n============================================================\r\n");
    xil_printf(" Micron MT28EW256ABA1HJS-0SIT board diagnostic\r\n");
    xil_printf("============================================================\r\n");

    if (mt28_probe(POLICY_FIRST_SECTOR, POLICY_LAST_SECTOR) != 0) {
        xil_printf("NON-DESTRUCTIVE PROBE FAIL; refusing destructive phase\r\n");
        if (mt28_fail_closed() == 0)
            xil_printf("SAFETY readback confirms writes are locked.\r\n");
        return 1;
    }
    xil_printf("\r\nNON-DESTRUCTIVE PROBE PASS. No array word was changed.\r\n");
    xil_printf("WARNING: the optional next phase ERASES all of sector 1.\r\n");
    xil_printf("Type exactly: %s\r\n> ", SCRATCH_CONFIRM);
    if (mt28_confirm_phrase(SCRATCH_CONFIRM) != 0) {
        if (mt28_fail_closed() == 0)
            xil_printf("Scratch test skipped; SAFETY confirms disarmed.\r\n");
        else
            xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
        return 2;
    }

    if (run_scratch_test() != 0) {
        xil_printf("SCRATCH TEST FAIL; stopped at first error\r\n");
        if (mt28_fail_closed() != 0)
            xil_printf("CRITICAL: could not prove disarm; power down the fixture.\r\n");
        return 3;
    }

    if (mt28_fail_closed() != 0) {
        xil_printf("SCRATCH data test passed, but disarm proof FAILED; power down.\r\n");
        return 4;
    }
    xil_printf("SCRATCH TEST PASS; sector 1 is blank and writes are locked.\r\n");
    return 0;
}
