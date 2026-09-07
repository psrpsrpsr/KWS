#ifndef MT28EW256_CTRL_H
#define MT28EW256_CTRL_H

/*
 * Small bare-metal driver for norflash_mt28ew256_test_ctrl.v.
 *
 * The driver is deliberately fail-closed.  It requires the exact Micron
 * MT28EW256 four-word identity, the selected ten-word CFI geometry profile,
 * and the synthesized destructive-address POLICY before it can arm writes.
 * All addresses below are x16 word addresses, not byte addresses.
 */
#include <stdint.h>
#include <string.h>
#include "xil_io.h"
#include "xil_printf.h"
#include "xparameters.h"
#include "xtime_l.h"
#include "xuartps_hw.h"
#include "sleep.h"

#ifndef MT28_CTRL_BASEADDR
# if defined(XPAR_NORFLASH_MT28EW256_TEST_CTRL_0_S_AXI_BASEADDR)
#  define MT28_CTRL_BASEADDR XPAR_NORFLASH_MT28EW256_TEST_CTRL_0_S_AXI_BASEADDR
# elif defined(XPAR_MT28_CTRL_0_S_AXI_BASEADDR)
#  define MT28_CTRL_BASEADDR XPAR_MT28_CTRL_0_S_AXI_BASEADDR
# else
#  define MT28_CTRL_BASEADDR 0x40410000u
# endif
#endif

#ifndef MT28_UART_BASEADDR
# define MT28_UART_BASEADDR XPAR_XUARTPS_0_BASEADDR
#endif

#define MT28_REG(off)       (MT28_CTRL_BASEADDR + (u32)(off))

#define MT28_R_CMD          0x00u
#define MT28_R_STATUS       0x04u
#define MT28_R_ADDR         0x08u
#define MT28_R_WCOUNT       0x0cu
#define MT28_R_WDATA        0x10u
#define MT28_R_RDATA        0x14u
#define MT28_R_ID01         0x18u
#define MT28_R_CONFIG       0x1cu
#define MT28_R_VERSION      0x20u
#define MT28_R_ID23         0x24u
#define MT28_R_SAFETY       0x28u
#define MT28_R_POLICY       0x2cu

#define MT28_OP_RESET       1u
#define MT28_OP_AUTOSEL     2u
#define MT28_OP_CFI         3u
#define MT28_OP_ERASE       4u
#define MT28_OP_PROG        5u
#define MT28_OP_WRBUF       6u
#define MT28_OP_READ        7u

#define MT28_ST_BUSY        (1u << 0)
#define MT28_ST_DONE        (1u << 1)
#define MT28_ST_ERR         (1u << 2)
#define MT28_ST_WDTO        (1u << 3)
#define MT28_ST_RYBY_READY  (1u << 4)
#define MT28_ST_FIFO_EMPTY  (1u << 5)
#define MT28_ST_FIFO_FULL   (1u << 6)
#define MT28_ST_BAD_CMD     (1u << 7)
#define MT28_ST_FIFO_COUNT(s) (((s) >> 8) & 0x3ffu)
#define MT28_ST_PROFILE_OK  (1u << 18)
#define MT28_ST_CFI_OK      (1u << 19)
#define MT28_ST_ARMED       (1u << 20)
#define MT28_SAFE_ARMED     (1u << 2)

#define MT28_VERSION_VALUE  0x4d543238u /* "MT28" */
#define MT28_ARM_MAGIC      0x4d543238u /* full-word write required */
#define MT28_ID01_VALUE     0x227e0089u
#define MT28_ID23_VALUE     0x22012222u

#define MT28_SECTOR_WORDS   65536u
#define MT28_WB_PAGE_WORDS  512u
#define MT28_FIFO_WORDS     32u

#define MT28_POLICY_VALUE(first_sector, last_sector) \
    ((1u << 16) | (((u32)(last_sector) & 0xffu) << 8) | \
     ((u32)(first_sector) & 0xffu))

#define MT28_SHORT_TIMEOUT_US    100000u
#define MT28_EMBED_TIMEOUT_US   4000000u
#define MT28_CONFIRM_TIMEOUT_US 120000000u

typedef struct {
    u32 address;
    u16 value;
} mt28_cfi_item;

static const mt28_cfi_item mt28_required_cfi[10] = {
    {0x000010u, 0x0051u}, /* Q */
    {0x000011u, 0x0052u}, /* R */
    {0x000012u, 0x0059u}, /* Y */
    {0x000027u, 0x0019u}, /* 2^25 bytes */
    {0x00002au, 0x000au}, /* 2^10 bytes = 512 x16 words */
    {0x00002cu, 0x0001u}, /* one erase region */
    {0x00002du, 0x00ffu}, /* 256 sectors minus one */
    {0x00002eu, 0x0000u},
    {0x00002fu, 0x0000u},
    {0x000030u, 0x0002u}  /* 0x0200 * 256 B = 128 KiB */
};

static u32 mt28_status(void)
{
    return Xil_In32(MT28_REG(MT28_R_STATUS));
}

/*
 * Submit one opcode and wait for its sticky DONE indication.  The ordered
 * readback plus 1 us delay prevents a previous command's sticky DONE bit from
 * being mistaken for completion of the command just written.
 */
static int mt28_command(u32 opcode, u32 timeout_us, u32 *final_status)
{
    XTime start, now;
    XTime timeout_ticks;
    u32 status;

    if (opcode < MT28_OP_RESET || opcode > MT28_OP_READ)
        return -1;

    Xil_Out32(MT28_REG(MT28_R_CMD), opcode);
    (void)Xil_In32(MT28_REG(MT28_R_CMD));
    usleep(1);

    timeout_ticks = ((XTime)COUNTS_PER_SECOND * (XTime)timeout_us) /
                    (XTime)1000000u;
    XTime_GetTime(&start);
    do {
        status = mt28_status();
        if (status & MT28_ST_DONE) {
            if (final_status != NULL)
                *final_status = status;
            return (status & (MT28_ST_ERR | MT28_ST_WDTO |
                              MT28_ST_BAD_CMD)) ? -1 : 0;
        }
        XTime_GetTime(&now);
    } while ((now - start) <= timeout_ticks);

    if (final_status != NULL)
        *final_status = mt28_status() | MT28_ST_WDTO;
    return -1;
}

static int mt28_disarm(void)
{
    u32 safety;

    Xil_Out32(MT28_REG(MT28_R_SAFETY), 0u);
    safety = Xil_In32(MT28_REG(MT28_R_SAFETY));
    if (safety & MT28_SAFE_ARMED) {
        xil_printf("[safe] CRITICAL: disarm readback failed, SAFETY=0x%08x\r\n",
                   safety);
        return -1;
    }
    return 0;
}

/* Call only after a command has completed or the HW watchdog has returned. */
static int mt28_fail_closed(void)
{
    u32 ignored;
    int rc = 0;

    if (mt28_disarm() != 0)
        rc = -1;
    if (mt28_command(MT28_OP_RESET, MT28_SHORT_TIMEOUT_US, &ignored) != 0)
        rc = -1;
    if (mt28_disarm() != 0)
        rc = -1;
    return rc;
}

static int mt28_read_word(u32 word_address, u16 *value)
{
    u32 status;

    if (word_address > 0x00ffffffu || value == NULL)
        return -1;
    Xil_Out32(MT28_REG(MT28_R_ADDR), word_address);
    if (mt28_command(MT28_OP_READ, MT28_SHORT_TIMEOUT_US, &status) != 0)
        return -1;
    *value = (u16)(Xil_In32(MT28_REG(MT28_R_RDATA)) & 0xffffu);
    return 0;
}

static int mt28_require_policy(u8 first_sector, u8 last_sector)
{
    u32 got = Xil_In32(MT28_REG(MT28_R_POLICY));
    u32 expected = MT28_POLICY_VALUE(first_sector, last_sector);

    xil_printf("[policy] got=0x%08x expect=0x%08x (sector %u..%u)\r\n",
               got, expected, first_sector, last_sector);
    return (got == expected) ? 0 : -1;
}

/* Exact silicon/geometry probe.  This routine never arms or modifies array. */
static int mt28_probe(u8 policy_first, u8 policy_last)
{
    u32 version, id01, id23, status, safety;
    u16 value;
    unsigned i;

    version = Xil_In32(MT28_REG(MT28_R_VERSION));
    xil_printf("[ctrl] VERSION=0x%08x expect=0x%08x\r\n",
               version, MT28_VERSION_VALUE);
    if (version != MT28_VERSION_VALUE)
        return -1;
    if (mt28_require_policy(policy_first, policy_last) != 0)
        return -1;

    if (mt28_disarm() != 0)
        return -1;
    if (mt28_command(MT28_OP_RESET, MT28_SHORT_TIMEOUT_US, &status) != 0)
        return -1;

    if (mt28_command(MT28_OP_AUTOSEL, MT28_SHORT_TIMEOUT_US, &status) != 0)
        return -1;
    id01 = Xil_In32(MT28_REG(MT28_R_ID01));
    id23 = Xil_In32(MT28_REG(MT28_R_ID23));
    xil_printf("[id] ID01=0x%08x ID23=0x%08x\r\n", id01, id23);
    if (id01 != MT28_ID01_VALUE || id23 != MT28_ID23_VALUE) {
        xil_printf("[id] exact MT28EW256 identity mismatch\r\n");
        return -1;
    }

    if (mt28_command(MT28_OP_CFI, MT28_SHORT_TIMEOUT_US, &status) != 0)
        return -1;
    for (i = 0; i < (sizeof(mt28_required_cfi) /
                     sizeof(mt28_required_cfi[0])); ++i) {
        if (mt28_read_word(mt28_required_cfi[i].address, &value) != 0)
            return -1;
        xil_printf("[cfi] %02x = %04x (expect %04x)\r\n",
                   mt28_required_cfi[i].address, value,
                   mt28_required_cfi[i].value);
        if (value != mt28_required_cfi[i].value)
            return -1;
    }

    safety = Xil_In32(MT28_REG(MT28_R_SAFETY));
    /* seen[9:0]=all ones, cfi_active=1, armed=0, cfi/profile=1 */
    if ((safety & 0x3fffu) != 0x3ffbu) {
        xil_printf("[cfi] HW proof incomplete, SAFETY=0x%08x\r\n", safety);
        return -1;
    }
    if (mt28_command(MT28_OP_RESET, MT28_SHORT_TIMEOUT_US, &status) != 0)
        return -1;

    safety = Xil_In32(MT28_REG(MT28_R_SAFETY));
    /* RESET exits CFI but intentionally preserves the completed proof. */
    if ((safety & 0x3fffu) != 0x3ff3u) {
        xil_printf("[cfi] reset/proof state wrong, SAFETY=0x%08x\r\n", safety);
        return -1;
    }
    xil_printf("[probe] exact ID + CFI PASS; array remains unmodified\r\n");
    return 0;
}

static int mt28_arm(void)
{
    u32 safety, status;

    Xil_Out32(MT28_REG(MT28_R_SAFETY), MT28_ARM_MAGIC);
    safety = Xil_In32(MT28_REG(MT28_R_SAFETY));
    status = mt28_status();
    if ((safety & 0x0fu) != 0x07u ||
        (status & (MT28_ST_PROFILE_OK | MT28_ST_CFI_OK |
                   MT28_ST_ARMED)) !=
        (MT28_ST_PROFILE_OK | MT28_ST_CFI_OK | MT28_ST_ARMED)) {
        xil_printf("[arm] rejected, SAFETY=0x%08x STATUS=0x%08x\r\n",
                   safety, status);
        return -1;
    }
    return 0;
}

static int mt28_erase_sector(u8 sector)
{
    u32 status;
    u32 address = ((u32)sector) << 16;

    Xil_Out32(MT28_REG(MT28_R_ADDR), address);
    if (mt28_command(MT28_OP_ERASE, MT28_EMBED_TIMEOUT_US, &status) != 0) {
        xil_printf("[erase] sector %u failed, STATUS=0x%08x\r\n",
                   sector, status);
        return -1;
    }
    return 0;
}

static int mt28_program_word(u32 word_address, u16 value)
{
    u32 status;

    if (word_address > 0x00ffffffu)
        return -1;
    status = mt28_status();
    if (!(status & MT28_ST_FIFO_EMPTY))
        return -1;
    Xil_Out32(MT28_REG(MT28_R_ADDR), word_address);
    Xil_Out32(MT28_REG(MT28_R_WDATA), (u32)value);
    status = mt28_status();
    if (MT28_ST_FIFO_COUNT(status) != 1u)
        return -1;
    if (mt28_command(MT28_OP_PROG, MT28_EMBED_TIMEOUT_US, &status) != 0) {
        xil_printf("[program] word @0x%06x failed, STATUS=0x%08x\r\n",
                   word_address, status);
        return -1;
    }
    return (status & MT28_ST_FIFO_EMPTY) ? 0 : -1;
}

static int mt28_program_buffer(u32 word_address, const int16_t *source,
                               u32 count)
{
    u32 i, status;

    if (source == NULL || count == 0u || count > MT28_FIFO_WORDS ||
        word_address > 0x00ffffffu ||
        ((word_address & (MT28_WB_PAGE_WORDS - 1u)) + count) >
            MT28_WB_PAGE_WORDS)
        return -1;

    status = mt28_status();
    if (!(status & MT28_ST_FIFO_EMPTY)) {
        xil_printf("[program] FIFO was not empty, STATUS=0x%08x\r\n", status);
        return -1;
    }

    Xil_Out32(MT28_REG(MT28_R_ADDR), word_address);
    Xil_Out32(MT28_REG(MT28_R_WCOUNT), count);
    for (i = 0; i < count; ++i)
        Xil_Out32(MT28_REG(MT28_R_WDATA), (u32)(u16)source[i]);

    status = mt28_status();
    if (MT28_ST_FIFO_COUNT(status) != count) {
        xil_printf("[program] FIFO count %u, expected %u\r\n",
                   MT28_ST_FIFO_COUNT(status), count);
        return -1;
    }
    if (mt28_command(MT28_OP_WRBUF, MT28_EMBED_TIMEOUT_US, &status) != 0) {
        xil_printf("[program] WRBUF @0x%06x failed, STATUS=0x%08x\r\n",
                   word_address, status);
        return -1;
    }
    if (!(status & MT28_ST_FIFO_EMPTY)) {
        xil_printf("[program] FIFO did not drain, STATUS=0x%08x\r\n", status);
        return -1;
    }
    return 0;
}

static int mt28_verify_erased(u32 first_word, u32 word_count)
{
    u32 i;
    u16 got;

    for (i = 0; i < word_count; ++i) {
        if (mt28_read_word(first_word + i, &got) != 0)
            return -1;
        if (got != 0xffffu) {
            xil_printf("[blank] @0x%06x got=%04x, expected ffff\r\n",
                       first_word + i, got);
            return -1;
        }
    }
    return 0;
}

/* Read one exact confirmation line without ever accepting a prefix. */
static int mt28_confirm_phrase(const char *expected)
{
    char line[64];
    unsigned used = 0;
    size_t expected_len;
    XTime start, now;
    XTime timeout_ticks =
        ((XTime)COUNTS_PER_SECOND * (XTime)MT28_CONFIRM_TIMEOUT_US) /
        (XTime)1000000u;

    if (expected == NULL)
        return -1;
    expected_len = strlen(expected);
    if (expected_len >= sizeof(line))
        return -1;
    XTime_GetTime(&start);
    while (used < (sizeof(line) - 1u)) {
        if (XUartPs_IsReceiveData(MT28_UART_BASEADDR)) {
            u8 ch = XUartPs_RecvByte(MT28_UART_BASEADDR);
            if (ch == '\r' || ch == '\n') {
                xil_printf("\r\n");
                break;
            }
            if ((ch == 8u || ch == 127u) && used != 0u) {
                --used;
                xil_printf("\b \b");
                continue;
            }
            /* Reject NUL and every other control/non-ASCII byte.  Otherwise
             * strcmp() could accept "expected\\0garbage" as the expected
             * phrase even though the operator entered additional bytes. */
            if (ch < 0x20u || ch > 0x7eu) {
                xil_printf("\r\n[confirm] invalid input byte; destructive action cancelled\r\n");
                return -1;
            }
            line[used++] = (char)ch;
            xil_printf("%c", ch);
            XTime_GetTime(&start); /* 120 s of inactivity, not total typing */
        } else {
            XTime_GetTime(&now);
            if ((now - start) > timeout_ticks) {
                xil_printf("\r\n[confirm] UART timeout; destructive action cancelled\r\n");
                return -1;
            }
        }
    }
    line[used] = '\0';
    if (used != expected_len || memcmp(line, expected, expected_len) != 0) {
        xil_printf("[confirm] phrase mismatch; destructive action cancelled\r\n");
        return -1;
    }
    return 0;
}

#endif /* MT28EW256_CTRL_H */
