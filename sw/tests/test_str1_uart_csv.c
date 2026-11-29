/* Host-only MMIO model. This checks formatting/driver ownership, not UART RTL. */
#include "str1_uart_csv.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(c) do { ++checks; if (!(c)) { \
    fprintf(stderr, "UART_HOST_FAIL line=%d condition=%s\n", __LINE__, #c); \
    exit(1); } } while (0)

static unsigned checks, formatter_cases;
static uint8_t dma_storage[STR1_UART_CSV_MAX_SLOTS * STR1_UART_CSV_SLOT_BYTES];
static struct {
    uint32_t present, owner, resource, guard, cg_value, cg_ack;
    uint32_t pad, setup, error, tx_cfg, tx_status, tx_address, tx_size;
    unsigned writes, uart_reads, kicks, phase, clear_count, fences;
    uint8_t fifo[STR1_UART_CSV_SLOT_BYTES];
    size_t fifo_bytes, output_bytes;
    uint8_t output[65536];
} hw;

uint32_t str1_uart_csv_test_read32(uint32_t address)
{
    if (address >= 0x1a102080u && address < 0x1a102100u) {
        ++hw.uart_reads;
        CHECK((hw.cg_ack & 1u) != 0u);
    }
    switch (address) {
    case 0x1a107004u: return hw.present;
    case 0x1a107100u: return hw.owner;
    case 0x1a107104u: return hw.resource;
    case 0x1a107108u: return hw.guard;
    case 0x1a107408u: return hw.cg_value;
    case 0x1a10740cu: return hw.cg_ack;
    case 0x1a121008u: return hw.pad;
    case 0x1a102090u: return hw.tx_address;
    case 0x1a102094u: return hw.tx_size;
    case 0x1a102098u: return hw.tx_cfg;
    case 0x1a1020a0u: return hw.tx_status;
    case 0x1a1020a4u: return hw.setup;
    case 0x1a1020a8u: return hw.error;
    default: CHECK(0); return 0u;
    }
}

void str1_uart_csv_test_write32(uint32_t address, uint32_t value)
{
    ++hw.writes;
    switch (address) {
    case 0x1a121008u:
        hw.pad = value;
        break;
    case 0x1a107400u:
        CHECK(value == 1u && hw.owner == 1u);
        hw.cg_value |= value;
        break;
    case 0x1a107404u:
        CHECK(value == 1u && hw.resource == 2u && hw.guard == 0u);
        CHECK(hw.phase == 0u && hw.tx_status == 0u && hw.tx_cfg == 0u);
        hw.cg_value &= ~value;
        ++hw.clear_count;
        break;
    case 0x1a1020a4u:
        CHECK(hw.cg_ack == 1u && hw.resource == 2u && hw.phase == 0u);
        hw.setup = value;
        break;
    case 0x1a102090u:
        CHECK(hw.phase == 0u);
        hw.tx_address = value;
        break;
    case 0x1a102094u:
        CHECK(hw.phase == 0u);
        hw.tx_size = value;
        break;
    case 0x1a102098u:
        CHECK(hw.phase == 0u && value == 0x10u && hw.tx_size > 0u);
        CHECK(hw.cg_ack == 1u && (hw.setup & 0x3ffu) == 0x106u);
        CHECK(hw.tx_address >= 0x1c018000u &&
              hw.tx_address + hw.tx_size <= 0x1c018000u + sizeof(dma_storage));
        hw.tx_cfg = value;
        hw.resource = 0u;
        hw.phase = 1u;
        ++hw.kicks;
        break;
    default:
        CHECK(0);
    }
}

void str1_uart_csv_test_fence(void) { ++hw.fences; }

/* DMA completes before the FIFO/shifter. Include a deliberate DMA-done,
 * TXbusy=0, lifecycle-not-idle gap, then a shifter-done/CDC-not-idle gap.
 */
static void advance(void)
{
    if (hw.phase == 1u) {
        hw.fifo_bytes = hw.tx_size;
        memcpy(hw.fifo, dma_storage + (hw.tx_address - 0x1c018000u), hw.fifo_bytes);
        hw.tx_size = hw.tx_cfg = hw.tx_status = 0u;
        hw.phase = 2u;
    } else if (hw.phase == 2u) {
        hw.tx_status = 1u;
        hw.phase = 3u;
    } else if (hw.phase == 3u) {
        CHECK(hw.output_bytes + hw.fifo_bytes <= sizeof(hw.output));
        memcpy(hw.output + hw.output_bytes, hw.fifo, hw.fifo_bytes);
        hw.output_bytes += hw.fifo_bytes;
        hw.tx_status = 0u;
        hw.phase = 4u;
    } else if (hw.phase == 4u) {
        hw.resource = 2u;
        hw.phase = 0u;
    }
}

static void reset_hw(void)
{
    memset(&hw, 0, sizeof(hw));
    memset(dma_storage, 0xa5, sizeof(dma_storage));
    hw.present = hw.owner = 1u;
    hw.resource = 2u;
}

static str1_uart_csv_config config(unsigned slots)
{
    str1_uart_csv_config c;
    c.per_hz = 12288000u;
    c.max_error_ppm = STR1_UART_CSV_DEFAULT_ERROR_PPM;
    c.dma_storage = dma_storage;
    c.dma_address = 0x1c018000u;
    c.storage_bytes = sizeof(dma_storage);
    c.slots = slots;
    return c;
}

static void make_ready(str1_uart_csv *uart, unsigned slots)
{
    str1_uart_csv_config c = config(slots);
    unsigned before;
    reset_hw();
    CHECK(str1_uart_csv_init(uart, &c) == STR1_UART_CSV_OK);
    CHECK(uart->divider == 106u && uart->actual_baud == 114841u);
    CHECK(uart->error_ppm == 3116u);
    CHECK(hw.pad == 57u && hw.cg_value == 1u && hw.setup == 0u);
    before = hw.uart_reads;
    CHECK(str1_uart_csv_poll(uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.uart_reads == before && uart->state == STR1_UART_CSV_WAIT_CLOCK);
    hw.cg_ack = 1u;
    hw.resource = 0u;
    CHECK(str1_uart_csv_poll(uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.setup == 0u);
    hw.resource = 2u;
    CHECK(str1_uart_csv_poll(uart) == STR1_UART_CSV_OK);
    CHECK(hw.setup == ((106u << 16) | 0x106u));
    CHECK(uart->state == STR1_UART_CSV_ACTIVE);
}

static void formatter_tests(void)
{
    const uint32_t frames[] = {0u, 1u, 2147483647u, 2147483648u, 4294967295u};
    const char *columns = "frame,startup,silence,unknown,down,go,left,no,off,on,right,stop,up,yes\r\n";
    int8_t scores[12];
    char got[96], expected[96];
    size_t n, wanted, j;
    unsigned f, startup, i;
    int value;
    CHECK(str1_uart_csv_columns_bytes == strlen(columns));
    CHECK(strcmp(str1_uart_csv_columns, columns) == 0);
    CHECK(str1_uart_csv_columns_bytes <= STR1_UART_CSV_MAX_LINE);
    for (f = 0u; f < sizeof(frames) / sizeof(frames[0]); ++f)
        for (startup = 0u; startup < 2u; ++startup)
            for (value = -128; value <= 127; ++value) {
                for (i = 0u; i < 12u; ++i) scores[i] = (int8_t)value;
                memset(got, 0x5a, sizeof(got));
                n = str1_uart_csv_format_record(got, sizeof(got), frames[f], startup, scores);
                wanted = (size_t)snprintf(expected, sizeof(expected),
                    "%lu,%u,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d\r\n",
                    (unsigned long)frames[f], startup,
                    value,value,value,value,value,value,value,value,value,value,value,value);
                CHECK(n == wanted && n <= 74u && memcmp(got, expected, n) == 0);
                CHECK(got[n] == 0x5a); /* No hidden NUL in the DMA payload. */
                ++formatter_cases;
            }
    for (i = 0u; i < 12u; ++i) scores[i] = -128;
    n = str1_uart_csv_format_record(got, 74u, UINT32_MAX, 1u, scores);
    CHECK(n == 74u);
    memset(got, 0x5a, sizeof(got));
    CHECK(str1_uart_csv_format_record(got, 73u, UINT32_MAX, 1u, scores) == 0u);
    for (j = 0u; j < sizeof(got); ++j) CHECK(got[j] == 0x5a);
    CHECK(str1_uart_csv_format_record(got, sizeof(got), 0u, 2u, scores) == 0u);
    CHECK(str1_uart_csv_format_record(got, sizeof(got), 0u, 0u, NULL) == 0u);
    CHECK(str1_uart_csv_format_record(NULL, sizeof(got), 0u, 0u, scores) == 0u);
    for (i = 0u; i < 12u; ++i) scores[i] = (int8_t)((int)i - 6);
    n = str1_uart_csv_format_record(got, sizeof(got), 100u, 1u, scores);
    CHECK(n == strlen("100,1,-6,-5,-4,-3,-2,-1,0,1,2,3,4,5\r\n"));
    CHECK(memcmp(got, "100,1,-6,-5,-4,-3,-2,-1,0,1,2,3,4,5\r\n", n) == 0);
    n = str1_uart_csv_format_begin(got, sizeof(got), UINT32_MAX, UINT32_MAX);
    CHECK(n == 29u && memcmp(got, "BEGIN,4294967295,4294967295\r\n", n) == 0);
    memset(got, 0x5a, sizeof(got));
    CHECK(str1_uart_csv_format_begin(got, 28u, UINT32_MAX, UINT32_MAX) == 0u);
    CHECK(got[0] == 0x5a && got[28] == 0x5a);
}

static void validation_tests(void)
{
    str1_uart_csv uart;
    str1_uart_csv_config c = config(16u);
    const uint32_t clocks[] = {115200u,12000000u,12288000u,50000000u,1000000000u};
    unsigned i;
    reset_hw();
    CHECK(str1_uart_csv_init(NULL, &c) == STR1_UART_CSV_BAD_ARGUMENT);
    c.slots = 1u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_ARGUMENT);
    c = config(16u); c.storage_bytes = 1279u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_ARGUMENT);
    c = config(16u); c.dma_address = 0x1c08fffcu;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_ARGUMENT);
    c = config(16u); c.dma_address = 0x1c018001u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_ARGUMENT);
    c = config(16u); c.per_hz = 0u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_CLOCK);
    c = config(16u); c.per_hz = 1000000001u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_CLOCK);
    c = config(16u); c.max_error_ppm = 100u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_BAD_CLOCK);
    CHECK(hw.writes == 0u);
    for (i = 0u; i < sizeof(clocks) / sizeof(clocks[0]); ++i) {
        uint32_t periods, target, delta, ppm;
        c = config(16u); c.per_hz = clocks[i];
        reset_hw();
        CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_OK);
        periods = (clocks[i] + 57600u) / 115200u;
        target = periods * 115200u;
        delta = target > clocks[i] ? target-clocks[i] : clocks[i]-target;
        ppm = (uint32_t)(((uint64_t)delta*1000000u+target-1u)/target);
        CHECK(uart.divider == periods - 1u && uart.error_ppm == ppm);
    }
    reset_hw(); c = config(16u);
    CHECK(str1_uart_csv_configure_pad()==STR1_UART_CSV_OK);
    CHECK(hw.writes==1 && hw.cg_value==0);
    CHECK(str1_uart_csv_init(&uart,&c)==STR1_UART_CSV_OK);
    CHECK(hw.writes==2 && hw.cg_value==1);
    reset_hw(); c = config(16u); hw.owner = 2u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_NO_OWNERSHIP);
    CHECK(hw.writes == 0u);
    reset_hw(); hw.resource |= 1u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_NO_OWNERSHIP);
    CHECK(hw.writes == 0u);
    reset_hw(); hw.resource |= 4u;
    CHECK(str1_uart_csv_init(&uart, &c) == STR1_UART_CSV_HW_FAULT);
    CHECK(hw.writes == 0u);
}

static void queue_and_drain_tests(void)
{
    str1_uart_csv uart;
    int8_t scores[12];
    char expected[4096], line[80];
    size_t expected_bytes = 0u, n;
    unsigned i, before, iterations;
    uint32_t records_before;
    make_ready(&uart, 4u);
    for (i = 0u; i < 12u; ++i) scores[i] = (int8_t)((int)i - 6);
    CHECK(str1_uart_csv_try_record(&uart,100u,1u,scores) == STR1_UART_CSV_BAD_ORDER);
    before = hw.writes;
    CHECK(str1_uart_csv_begin(&uart,7u,11u) == STR1_UART_CSV_OK);
    n = str1_uart_csv_format_begin(line,sizeof(line),7u,11u);
    memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    memcpy(expected+expected_bytes,str1_uart_csv_columns,str1_uart_csv_columns_bytes);
    expected_bytes += str1_uart_csv_columns_bytes;
    for (i = 100u; i <= 101u; ++i) {
        CHECK(str1_uart_csv_try_record(&uart,i,1u,scores) == STR1_UART_CSV_OK);
        n = str1_uart_csv_format_record(line,sizeof(line),i,1u,scores);
        memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    }
    CHECK(hw.writes == before && hw.kicks == 0u);
    CHECK(str1_uart_csv_free_slots(&uart) == 0u && uart.high_water == 4u);
    CHECK(str1_uart_csv_try_record(&uart,102u,0u,scores) == STR1_UART_CSV_WOULD_BLOCK);
    CHECK(uart.last_frame == 101u && uart.records_queued == 2u);
    CHECK(str1_uart_csv_begin(&uart,8u,12u) == STR1_UART_CSV_WOULD_BLOCK);
    CHECK(uart.count == 4u && uart.have_frame == 1u);
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.kicks == 1u && uart.count == 4u);
    advance(); /* DMA complete, busy still zero, lifecycle still not idle. */
    CHECK(hw.tx_cfg == 0u && hw.tx_size == 0u && hw.tx_status == 0u);
    before = uart.count;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(uart.count == before && uart.dma_submissions == 1u);
    advance(); advance(); /* Shifter complete but CDC/lifecycle not idle yet. */
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(uart.count == before && hw.clear_count == 0u);
    advance();
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(uart.count == 3u && hw.kicks == 2u);
    CHECK(str1_uart_csv_begin(&uart,8u,12u) == STR1_UART_CSV_WOULD_BLOCK);
    CHECK(uart.count == 3u); /* BEGIN requires two free slots atomically. */
    CHECK(str1_uart_csv_try_record(&uart,102u,0u,scores) == STR1_UART_CSV_OK);
    n = str1_uart_csv_format_record(line,sizeof(line),102u,0u,scores);
    memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    CHECK(uart.count == 4u && uart.tail == 1u); /* Physical wrap. */
    for (i = 0u; i < 12u; ++i) scores[i] = 127; /* Earlier rows are private. */
    for (iterations = 0u; uart.count != 0u && iterations < 100u; ++iterations) {
        advance();
        CHECK(str1_uart_csv_poll(&uart) >= 0);
    }
    CHECK(iterations < 100u && uart.records_retired == 3u);
    CHECK(hw.output_bytes == expected_bytes);
    CHECK(memcmp(hw.output,expected,expected_bytes) == 0);
    CHECK(str1_uart_csv_try_record(&uart,102u,0u,scores) == STR1_UART_CSV_BAD_ORDER);
    CHECK(str1_uart_csv_try_record(&uart,1u,0u,scores) == STR1_UART_CSV_BAD_ORDER);
    CHECK(str1_uart_csv_begin(&uart,8u,12u) == STR1_UART_CSV_OK);
    n = str1_uart_csv_format_begin(line,sizeof(line),8u,12u);
    memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    memcpy(expected+expected_bytes,str1_uart_csv_columns,str1_uart_csv_columns_bytes);
    expected_bytes += str1_uart_csv_columns_bytes;
    CHECK(str1_uart_csv_try_record(&uart,0u,1u,scores) == STR1_UART_CSV_OK);
    n = str1_uart_csv_format_record(line,sizeof(line),0u,1u,scores);
    memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    CHECK(str1_uart_csv_try_record(&uart,UINT32_MAX,0u,scores) == STR1_UART_CSV_OK);
    n = str1_uart_csv_format_record(line,sizeof(line),UINT32_MAX,0u,scores);
    memcpy(expected+expected_bytes,line,n); expected_bytes += n;
    CHECK(str1_uart_csv_try_record(&uart,0u,0u,scores) == STR1_UART_CSV_BAD_ORDER);
    CHECK(str1_uart_csv_finish(&uart) == STR1_UART_CSV_OK);
    records_before = uart.records_queued;
    CHECK(str1_uart_csv_try_record(&uart,1u,0u,scores) == STR1_UART_CSV_NOT_READY);
    CHECK(str1_uart_csv_begin(&uart,9u,12u) == STR1_UART_CSV_NOT_READY);
    CHECK(uart.records_queued == records_before);
    for (iterations = 0u; uart.state != STR1_UART_CSV_WAIT_OFF && iterations < 100u; ++iterations) {
        advance();
        CHECK(str1_uart_csv_poll(&uart) >= 0);
    }
    CHECK(iterations < 100u && uart.count == 0u);
    CHECK(hw.clear_count == 1u && hw.cg_value == 0u && hw.cg_ack == 1u);
    CHECK(uart.records_retired == 5u && uart.bytes_queued == uart.bytes_retired);
    CHECK(uart.bytes_retired == hw.output_bytes && hw.setup == 0u);
    CHECK(hw.output_bytes == expected_bytes && memcmp(hw.output,expected,expected_bytes) == 0);
    before = hw.uart_reads;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.uart_reads == before); /* Off wait must not wake the UART again. */
    hw.cg_ack = 0u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_DONE);
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_DONE);
    CHECK(str1_uart_csv_finish(&uart) == STR1_UART_CSV_DONE);
    CHECK(hw.uart_reads == before && hw.clear_count == 1u);
    CHECK(hw.kicks == uart.dma_submissions && hw.kicks == 9u);
}

static void failure_retention_tests(void)
{
    str1_uart_csv uart;
    unsigned count;
    make_ready(&uart,4u);
    CHECK(str1_uart_csv_begin(&uart,1u,1u) == STR1_UART_CSV_OK);
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    count = uart.count;
    hw.error = 1u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_HW_FAULT);
    CHECK(uart.count == count && uart.dma_active && hw.clear_count == 0u);
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_HW_FAULT);
    CHECK(hw.kicks == 1u); /* No retry or automatic destructive clear. */
    make_ready(&uart,4u);
    CHECK(str1_uart_csv_begin(&uart,1u,1u) == STR1_UART_CSV_OK);
    hw.owner = 2u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NO_OWNERSHIP);
    CHECK(hw.kicks == 0u && uart.count == 2u && hw.clear_count == 0u);
    make_ready(&uart,4u);
    hw.cg_ack = 0u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_HW_FAULT);
    CHECK(hw.kicks == 0u && hw.clear_count == 0u);
    make_ready(&uart,4u);
    CHECK(str1_uart_csv_finish(&uart) == STR1_UART_CSV_OK);
    hw.guard = 1u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.clear_count == 0u && hw.setup != 0u);
    hw.guard = 0u;
    CHECK(str1_uart_csv_poll(&uart) == STR1_UART_CSV_NOT_READY);
    CHECK(hw.clear_count == 1u && uart.state == STR1_UART_CSV_WAIT_OFF);
}

int main(void)
{
    formatter_tests();
    validation_tests();
    queue_and_drain_tests();
    failure_retention_tests();
    printf("STR1_UART_CSV_HOST_PASS checks=%u formatter_cases=%u max_line=74 dma_model=not_RTL\n",
           checks, formatter_cases);
    return 0;
}
