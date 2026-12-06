/* UART0 CSV transport for STR1. Caller owns all writable storage.
 * This module has no writable globals and requires no libc or BSS startup.
 * Single foreground caller only: do not call it from the IRQ handler.
 */
#ifndef STR1_UART_CSV_H
#define STR1_UART_CSV_H

#include <stddef.h>
#include <stdint.h>

#define STR1_UART_CSV_BAUD 115200u
#define STR1_UART_CSV_CLASSES 12u
#define STR1_UART_CSV_MAX_LINE 74u
#define STR1_UART_CSV_SLOT_BYTES 80u
#define STR1_UART_CSV_MAX_SLOTS 16u
#define STR1_UART_CSV_DEFAULT_ERROR_PPM 20000u

enum str1_uart_csv_result {
    STR1_UART_CSV_OK = 0,
    STR1_UART_CSV_WOULD_BLOCK = 1,
    STR1_UART_CSV_NOT_READY = 2,
    STR1_UART_CSV_DONE = 3,
    STR1_UART_CSV_BAD_ARGUMENT = -1,
    STR1_UART_CSV_BAD_CLOCK = -2,
    STR1_UART_CSV_NO_OWNERSHIP = -3,
    STR1_UART_CSV_HW_FAULT = -4,
    STR1_UART_CSV_BAD_ORDER = -5,
    STR1_UART_CSV_BAD_STATE = -6
};

enum str1_uart_csv_state {
    STR1_UART_CSV_UNINITIALIZED = 0,
    STR1_UART_CSV_WAIT_CLOCK,
    STR1_UART_CSV_WAIT_IDLE,
    STR1_UART_CSV_ACTIVE,
    STR1_UART_CSV_DRAIN,
    STR1_UART_CSV_WAIT_OFF,
    STR1_UART_CSV_CLOSED,
    STR1_UART_CSV_FAULT
};

typedef struct {
    uint32_t per_hz;          /* Actual UART PER leaf source rate, before CG. */
    uint32_t max_error_ppm;   /* Exact rational baud error, rounded upward. */
    uint8_t *dma_storage;    /* Exclusive L2 area; contents live through poll. */
    uint32_t dma_address;    /* Same CPU/bus address on the RV32 SoC. */
    size_t storage_bytes;
    unsigned slots;         /* 2..16; recommended 16, or 1280 bytes. */
} str1_uart_csv_config;

typedef struct {
    uint32_t magic;
    str1_uart_csv_config config;
    enum str1_uart_csv_state state;
    int error;
    uint32_t divider;
    uint32_t actual_baud;     /* Rounded integer; per_hz/(divider+1) is exact. */
    uint32_t error_ppm;
    uint32_t last_frame;
    uint32_t records_queued, records_retired;
    uint32_t bytes_queued, bytes_retired;
    uint32_t dma_submissions, high_water, would_block_count;
    uint8_t length[STR1_UART_CSV_MAX_SLOTS];
    uint8_t is_record[STR1_UART_CSV_MAX_SLOTS];
    uint8_t head, tail, count, dma_active, session_started, have_frame;
} str1_uart_csv;

extern const char str1_uart_csv_columns[];
extern const size_t str1_uart_csv_columns_bytes;

/* Return byte count, excluding a NUL (none is written), or 0 on invalid input.
 * A too-small output buffer is unchanged. All lines include CRLF.
 */
size_t str1_uart_csv_format_begin(char *out, size_t capacity,
                                uint32_t task_seq, uint32_t generation);
size_t str1_uart_csv_format_record(char *out, size_t capacity, uint32_t frame,
                                 unsigned startup, const int8_t scores[12]);

/* Format a compact keyword confirmation line: CMD,<seq>,<label>,<frame>\r\n */
size_t str1_uart_csv_format_command(char *out, size_t capacity,
                                    uint32_t task_seq, uint32_t label,
                                    uint32_t frame);
int str1_uart_csv_try_command(str1_uart_csv *uart, uint32_t task_seq,
                              uint32_t label, uint32_t frame);

/* Call BEFORE START, resource offering, or any autonomy lock: init changes
 * pad0's global mux to UART0 TX (57). It never changes the pad1 RX mux.
 * UART resource0 must remain CPU-owned, unfrozen, and fault-free throughout.
 * The DMA region must be a caller-reserved [0x1c010000,0x1c090000) area that
 * overlaps neither NPU records/control/descriptors/fixtures nor other buffers.
 * State may be on the stack; DMA staging must use that separate reserved L2.
 * init returns OK after requesting CG0; poll returns NOT_READY until configured.
 * No function spins waiting for a clock, FIFO, DMA, or serial completion.
 */
/* Set the TX pin before submitting a task that locks global pad writes. */
int str1_uart_csv_configure_pad(void);
int str1_uart_csv_init(str1_uart_csv *uart,
                       const str1_uart_csv_config *config);
int str1_uart_csv_poll(str1_uart_csv *uart);

/* Queue only: these calls perform no MMIO and never start DMA. BEGIN and the
 * column header enqueue atomically, or WOULD_BLOCK without changing the queue.
 * A subsequent BEGIN resets frame ordering and preserves all queued prior data.
 * Records require a BEGIN and strictly increasing frame values within it;
 * sparse frames are legal. A successful call owns a complete private copy.
 * Copy a ring record, publish its consumer, then call poll; never hold an NPU
 * ring slot while waiting for UART space. Caller must handle WOULD_BLOCK with
 * its own retained copy/backpressure; no line is silently discarded.
 */
int str1_uart_csv_begin(str1_uart_csv *uart, uint32_t task_seq,
                        uint32_t generation);
int str1_uart_csv_try_record(str1_uart_csv *uart, uint32_t frame,
                             unsigned startup, const int8_t scores[12]);
unsigned str1_uart_csv_free_slots(const str1_uart_csv *uart);

/* Stop enqueueing, send every queued line, and retain CG0 through full UART
 * lifecycle idle (DMA flags, FIFOs/CDC, shifter, guard). poll returns DONE only
 * after CG VALUE and ACK bit0 are both zero. SIZE==0 is never a flush condition.
 * To start another campaign after CLOSED, call init again before its START.
 * Keep calling poll with a caller-enforced watchdog; do not assume a fixed
 * number of calls can replace downstream/clock progress. On an error the
 * driver retains the clock, buffers, and failure state; it never retries a DMA.
 * Continuous ACTIVE logging deliberately keeps CG0 and the PER root open.
 */
int str1_uart_csv_finish(str1_uart_csv *uart);

#endif
