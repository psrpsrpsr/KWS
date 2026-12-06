#include "str1_uart_csv.h"

#define UART_BASE       0x1a102080u
#define UART_TX_ADDR    (UART_BASE + 0x10u)
#define UART_TX_SIZE    (UART_BASE + 0x14u)
#define UART_TX_CFG     (UART_BASE + 0x18u)
#define UART_STATUS     (UART_BASE + 0x20u)
#define UART_SETUP      (UART_BASE + 0x24u)
#define UART_ERROR      (UART_BASE + 0x28u)
#define RM_PRESENT      0x1a107004u
#define RM_UART_OWNER   0x1a107100u
#define RM_UART_STATE   0x1a107104u
#define RM_UART_GUARD   0x1a107108u
#define RM_CG_SET       0x1a107400u
#define RM_CG_CLR       0x1a107404u
#define RM_CG_VALUE     0x1a107408u
#define RM_CG_ACK       0x1a10740cu
#define PAD0_MUX        0x1a121008u
#define UART_MAGIC     0x55435331u
#define TX_PENDING_EN  0x30u

/* The test seam replaces only MMIO/fences, not formatting or driver logic. */
#ifdef STR1_UART_CSV_TEST_MMIO
extern uint32_t str1_uart_csv_test_read32(uint32_t address);
extern void str1_uart_csv_test_write32(uint32_t address, uint32_t value);
extern void str1_uart_csv_test_fence(void);
#define read32 str1_uart_csv_test_read32
#define write32 str1_uart_csv_test_write32
#define io_fence str1_uart_csv_test_fence
#else
#if !defined(__riscv) || __riscv_xlen != 32
#error "UART MMIO backend requires RV32; host tests must explicitly select TEST_MMIO"
#endif
static uint32_t read32(uint32_t address)
{
    uint32_t value = *(volatile uint32_t *)(uintptr_t)address;
    __asm__ volatile ("fence iorw,iorw" ::: "memory");
    return value;
}
static void write32(uint32_t address, uint32_t value)
{
    *(volatile uint32_t *)(uintptr_t)address = value;
    __asm__ volatile ("fence iorw,iorw" ::: "memory");
}
static void io_fence(void)
{
    __asm__ volatile ("fence iorw,iorw" ::: "memory");
}
#endif

const char str1_uart_csv_columns[] =
    "frame,startup,silence,unknown,down,go,left,no,off,on,right,stop,up,yes\r\n";
const size_t str1_uart_csv_columns_bytes = sizeof(str1_uart_csv_columns) - 1u;

static size_t decimal(char *out, uint32_t value)
{
    char reverse[10];
    size_t n = 0u, i;
    do {
        reverse[n++] = (char)('0' + value % 10u);
        value /= 10u;
    } while (value != 0u);
    for (i = 0u; i < n; ++i) out[i] = reverse[n - i - 1u];
    return n;
}

static size_t copy_line(char *out, size_t capacity, const char *line, size_t n)
{
    size_t i;
    if (out == NULL || capacity < n) return 0u;
    for (i = 0u; i < n; ++i) out[i] = line[i];
    return n;
}

size_t str1_uart_csv_format_begin(char *out, size_t capacity,
                                uint32_t task_seq, uint32_t generation)
{
    char line[29];
    size_t n = 0u;
    line[n++] = 'B'; line[n++] = 'E'; line[n++] = 'G';
    line[n++] = 'I'; line[n++] = 'N'; line[n++] = ',';
    n += decimal(line + n, task_seq);
    line[n++] = ',';
    n += decimal(line + n, generation);
    line[n++] = '\r'; line[n++] = '\n';
    return copy_line(out, capacity, line, n);
}

size_t str1_uart_csv_format_record(char *out, size_t capacity, uint32_t frame,
                                 unsigned startup, const int8_t scores[12])
{
    char line[STR1_UART_CSV_MAX_LINE];
    size_t n = 0u;
    unsigned i;
    if (startup > 1u || scores == NULL) return 0u;
    n += decimal(line + n, frame);
    line[n++] = ','; line[n++] = (char)('0' + startup);
    for (i = 0u; i < STR1_UART_CSV_CLASSES; ++i) {
        int value = (int)scores[i];
        line[n++] = ',';
        if (value < 0) { line[n++] = '-'; value = -value; }
        n += decimal(line + n, (uint32_t)value);
    }
    line[n++] = '\r'; line[n++] = '\n';
    return copy_line(out, capacity, line, n);
}

size_t str1_uart_csv_format_command(char *out, size_t capacity,
                                    uint32_t task_seq, uint32_t label,
                                    uint32_t frame)
{
    char line[48];
    size_t n = 0u;
    line[n++] = 'C'; line[n++] = 'M'; line[n++] = 'D'; line[n++] = ',';
    n += decimal(line + n, task_seq);
    line[n++] = ',';
    n += decimal(line + n, label);
    line[n++] = ',';
    n += decimal(line + n, frame);
    line[n++] = '\r'; line[n++] = '\n';
    return copy_line(out, capacity, line, n);
}

/* ceil(diff * 1e6 / target), without RV32 libgcc 64-bit division helpers. */
static uint32_t baud_error_ppm(uint32_t diff, uint32_t target)
{
    uint32_t lo = 0u, hi = 1000000u;
    uint64_t scaled = (uint64_t)diff * 1000000u;
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2u;
        if ((uint64_t)mid * target < scaled) lo = mid + 1u;
        else hi = mid;
    }
    return lo;
}

static int valid(const str1_uart_csv *uart)
{
    return uart != NULL && uart->magic == UART_MAGIC;
}

static int fail(str1_uart_csv *uart, int error)
{
    uart->error = error;
    uart->state = STR1_UART_CSV_FAULT;
    return error;
}

static int owner_status(void)
{
    uint32_t state;
    if ((read32(RM_PRESENT) & 1u) == 0u || read32(RM_UART_OWNER) != 1u)
        return STR1_UART_CSV_NO_OWNERSHIP;
    state = read32(RM_UART_STATE);
    if ((state & 4u) != 0u) return STR1_UART_CSV_HW_FAULT;
    if ((state & 9u) != 0u) return STR1_UART_CSV_NO_OWNERSHIP;
    return STR1_UART_CSV_OK;
}

/* Resource idle includes UART FIFOs/CDC/engine and all channel activity.
 * Guard idle is separately required by the production CG_CLR permission.
 */
static int fully_idle(void)
{
    return (read32(UART_TX_CFG) & TX_PENDING_EN) == 0u &&
           (read32(UART_STATUS) & 1u) == 0u &&
           (read32(RM_UART_STATE) & 2u) != 0u &&
           (read32(RM_UART_GUARD) & 1u) == 0u;
}

static uint8_t *slot(str1_uart_csv *uart, unsigned index)
{
    return uart->config.dma_storage + index * STR1_UART_CSV_SLOT_BYTES;
}

static void push(str1_uart_csv *uart, const char *line, size_t n, int record)
{
    unsigned i;
    volatile uint8_t *target = slot(uart, uart->tail);
    for (i = 0u; i < n; ++i) target[i] = (uint8_t)line[i];
    uart->length[uart->tail] = (uint8_t)n;
    uart->is_record[uart->tail] = (uint8_t)record;
    uart->tail = (uint8_t)((uart->tail + 1u) % uart->config.slots);
    ++uart->count;
    uart->bytes_queued += (uint32_t)n;
    if (record) ++uart->records_queued;
    if (uart->count > uart->high_water) uart->high_water = uart->count;
}

int str1_uart_csv_configure_pad(void)
{
    if ((read32(PAD0_MUX) & 63u) == 57u) return STR1_UART_CSV_OK;
    write32(PAD0_MUX, 57u);
    return (read32(PAD0_MUX) & 63u) == 57u ?
        STR1_UART_CSV_OK : STR1_UART_CSV_HW_FAULT;
}

int str1_uart_csv_init(str1_uart_csv *uart,
                       const str1_uart_csv_config *config)
{
    uint32_t cycles, target, diff, ppm;
    int result;
    if (uart == NULL || config == NULL || config->dma_storage == NULL ||
        config->slots < 2u || config->slots > STR1_UART_CSV_MAX_SLOTS ||
        config->storage_bytes < config->slots * STR1_UART_CSV_SLOT_BYTES ||
        (config->dma_address & 3u) != 0u ||
        config->dma_address < 0x1c010000u ||
        config->dma_address > 0x1c090000u -
            config->slots * STR1_UART_CSV_SLOT_BYTES ||
        config->max_error_ppm > 1000000u)
        return STR1_UART_CSV_BAD_ARGUMENT;
#ifndef STR1_UART_CSV_TEST_MMIO
    if ((uint32_t)(uintptr_t)config->dma_storage != config->dma_address)
        return STR1_UART_CSV_BAD_ARGUMENT;
#endif
    /* 1 GHz is an explicit supported input bound, not a guessed SoC rate. */
    if (config->per_hz == 0u || config->per_hz > 1000000000u)
        return STR1_UART_CSV_BAD_CLOCK;
    cycles = config->per_hz / STR1_UART_CSV_BAUD;
    if (config->per_hz % STR1_UART_CSV_BAUD >= STR1_UART_CSV_BAUD / 2u)
        ++cycles;
    if (cycles == 0u || cycles > 65536u) return STR1_UART_CSV_BAD_CLOCK;
    target = cycles * STR1_UART_CSV_BAUD;
    diff = config->per_hz > target ? config->per_hz - target : target - config->per_hz;
    ppm = baud_error_ppm(diff, target);
    if (ppm > config->max_error_ppm) return STR1_UART_CSV_BAD_CLOCK;

    uart->magic = UART_MAGIC;
    uart->config.per_hz = config->per_hz;
    uart->config.max_error_ppm = config->max_error_ppm;
    uart->config.dma_storage = config->dma_storage;
    uart->config.dma_address = config->dma_address;
    uart->config.storage_bytes = config->storage_bytes;
    uart->config.slots = config->slots;
    uart->state = STR1_UART_CSV_WAIT_CLOCK;
    uart->error = STR1_UART_CSV_OK;
    uart->divider = cycles - 1u;
    uart->actual_baud = (config->per_hz + cycles / 2u) / cycles;
    uart->error_ppm = ppm;
    uart->last_frame = 0u;
    uart->records_queued = uart->records_retired = 0u;
    uart->bytes_queued = uart->bytes_retired = 0u;
    uart->dma_submissions = uart->high_water = uart->would_block_count = 0u;
    uart->head = uart->tail = uart->count = uart->dma_active = 0u;
    uart->session_started = uart->have_frame = 0u;
    /* Empty-slot metadata is never read: push initializes it before count
     * publishes that slot. Avoid any implicit BSS/memset dependency.
     */
    result = owner_status();
    if (result != STR1_UART_CSV_OK) return fail(uart, result);
    result = str1_uart_csv_configure_pad();
    if (result != STR1_UART_CSV_OK) return fail(uart, result);
    write32(RM_CG_SET, 1u);
    return STR1_UART_CSV_OK;
}

unsigned str1_uart_csv_free_slots(const str1_uart_csv *uart)
{
    if (!valid(uart) || uart->state != STR1_UART_CSV_ACTIVE) return 0u;
    return uart->config.slots - uart->count;
}

int str1_uart_csv_begin(str1_uart_csv *uart, uint32_t task_seq,
                        uint32_t generation)
{
    char line[29];
    size_t n;
    if (!valid(uart)) return STR1_UART_CSV_BAD_STATE;
    if (uart->state == STR1_UART_CSV_FAULT) return uart->error;
    if (uart->state != STR1_UART_CSV_ACTIVE) return STR1_UART_CSV_NOT_READY;
    if (str1_uart_csv_free_slots(uart) < 2u) {
        ++uart->would_block_count;
        return STR1_UART_CSV_WOULD_BLOCK;
    }
    n = str1_uart_csv_format_begin(line, sizeof(line), task_seq, generation);
    push(uart, line, n, 0);
    push(uart, str1_uart_csv_columns, str1_uart_csv_columns_bytes, 0);
    uart->session_started = 1u;
    uart->have_frame = 0u;
    return STR1_UART_CSV_OK;
}

int str1_uart_csv_try_record(str1_uart_csv *uart, uint32_t frame,
                             unsigned startup, const int8_t scores[12])
{
    char line[STR1_UART_CSV_MAX_LINE];
    size_t n;
    if (!valid(uart)) return STR1_UART_CSV_BAD_STATE;
    if (uart->state == STR1_UART_CSV_FAULT) return uart->error;
    if (uart->state != STR1_UART_CSV_ACTIVE) return STR1_UART_CSV_NOT_READY;
    if (startup > 1u || scores == NULL) return STR1_UART_CSV_BAD_ARGUMENT;
    if (!uart->session_started || (uart->have_frame && frame <= uart->last_frame))
        return STR1_UART_CSV_BAD_ORDER;
    if (str1_uart_csv_free_slots(uart) == 0u) {
        ++uart->would_block_count;
        return STR1_UART_CSV_WOULD_BLOCK;
    }
    n = str1_uart_csv_format_record(line, sizeof(line), frame, startup, scores);
    push(uart, line, n, 1);
    uart->last_frame = frame;
    uart->have_frame = 1u;
    return STR1_UART_CSV_OK;
}

int str1_uart_csv_try_command(str1_uart_csv *uart, uint32_t task_seq,
                              uint32_t label, uint32_t frame)
{
    char line[48];
    size_t n;
    if (!valid(uart)) return STR1_UART_CSV_BAD_STATE;
    if (uart->state == STR1_UART_CSV_FAULT) return uart->error;
    if (uart->state != STR1_UART_CSV_ACTIVE) return STR1_UART_CSV_NOT_READY;
    if (str1_uart_csv_free_slots(uart) < 1u) {
        ++uart->would_block_count;
        return STR1_UART_CSV_WOULD_BLOCK;
    }
    n = str1_uart_csv_format_command(line, sizeof(line), task_seq, label, frame);
    if (n == 0u) return STR1_UART_CSV_BAD_ARGUMENT;
    push(uart, line, n, 1);
    return STR1_UART_CSV_OK;
}

int str1_uart_csv_finish(str1_uart_csv *uart)
{
    if (!valid(uart)) return STR1_UART_CSV_BAD_STATE;
    if (uart->state == STR1_UART_CSV_FAULT) return uart->error;
    if (uart->state == STR1_UART_CSV_CLOSED) return STR1_UART_CSV_DONE;
    if (uart->state == STR1_UART_CSV_DRAIN || uart->state == STR1_UART_CSV_WAIT_OFF)
        return STR1_UART_CSV_OK;
    if (uart->state != STR1_UART_CSV_ACTIVE) return STR1_UART_CSV_NOT_READY;
    uart->state = STR1_UART_CSV_DRAIN;
    return STR1_UART_CSV_OK;
}

int str1_uart_csv_poll(str1_uart_csv *uart)
{
    int result;
    if (!valid(uart)) return STR1_UART_CSV_BAD_STATE;
    if (uart->state == STR1_UART_CSV_FAULT) return uart->error;
    if (uart->state == STR1_UART_CSV_CLOSED) return STR1_UART_CSV_DONE;
    result = owner_status();
    if (result != STR1_UART_CSV_OK) return fail(uart, result);
    if (uart->state == STR1_UART_CSV_WAIT_OFF) {
        if (((read32(RM_CG_VALUE) | read32(RM_CG_ACK)) & 1u) != 0u)
            return STR1_UART_CSV_NOT_READY;
        uart->state = STR1_UART_CSV_CLOSED;
        return STR1_UART_CSV_DONE;
    }
    if ((read32(RM_CG_ACK) & 1u) == 0u) {
        if (uart->state == STR1_UART_CSV_WAIT_CLOCK) return STR1_UART_CSV_NOT_READY;
        return fail(uart, STR1_UART_CSV_HW_FAULT);
    }
    if (uart->state == STR1_UART_CSV_WAIT_CLOCK) uart->state = STR1_UART_CSV_WAIT_IDLE;
    if ((read32(UART_ERROR) & 3u) != 0u) return fail(uart, STR1_UART_CSV_HW_FAULT);
    if (uart->state == STR1_UART_CSV_WAIT_IDLE) {
        if (!fully_idle()) return STR1_UART_CSV_NOT_READY;
        write32(UART_SETUP, (uart->divider << 16) | 0x106u);
        if (read32(UART_SETUP) != ((uart->divider << 16) | 0x106u))
            return fail(uart, STR1_UART_CSV_HW_FAULT);
        uart->state = STR1_UART_CSV_ACTIVE;
        return STR1_UART_CSV_OK;
    }
    if (uart->state != STR1_UART_CSV_ACTIVE && uart->state != STR1_UART_CSV_DRAIN)
        return fail(uart, STR1_UART_CSV_BAD_STATE);
    if (uart->dma_active) {
        if (!fully_idle()) return STR1_UART_CSV_NOT_READY;
        uart->bytes_retired += uart->length[uart->head];
        if (uart->is_record[uart->head]) ++uart->records_retired;
        uart->head = (uint8_t)((uart->head + 1u) % uart->config.slots);
        --uart->count;
        uart->dma_active = 0u;
    }
    if (uart->count != 0u) {
        /* No queue slot is reused until lifecycle idle, not merely DMA EN=0.
         * Serializing DMA submissions this way also excludes stale FIFO data.
         */
        if (!fully_idle()) return STR1_UART_CSV_NOT_READY;
        io_fence();
        write32(UART_TX_ADDR, uart->config.dma_address +
                uart->head * STR1_UART_CSV_SLOT_BYTES);
        write32(UART_TX_SIZE, uart->length[uart->head]);
        write32(UART_TX_CFG, 0x10u);
        uart->dma_active = 1u;
        ++uart->dma_submissions;
        return STR1_UART_CSV_NOT_READY;
    }
    if (uart->state == STR1_UART_CSV_DRAIN) {
        if (!fully_idle()) return STR1_UART_CSV_NOT_READY;
        write32(UART_SETUP, 0u);
        write32(RM_CG_CLR, 1u);
        uart->state = STR1_UART_CSV_WAIT_OFF;
        return STR1_UART_CSV_NOT_READY;
    }
    return STR1_UART_CSV_OK;
}
