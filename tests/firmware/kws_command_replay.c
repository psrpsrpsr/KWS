#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "kws_stream_host.h"

enum { RING = 64, SLOTS = 32 };
struct replay {
    uint32_t words[RING / 4 + SLOTS * 8];
    unsigned session;
};
static int read_l2(void *ctx, uint32_t addr, uint32_t *out) {
    struct replay *r = ctx;
    if (addr % 4 || addr >= sizeof(r->words)) return -1;
    *out = r->words[addr / 4];
    return 0;
}
static int write_l2(void *ctx, uint32_t addr, uint32_t val) {
    struct replay *r = ctx;
    if (addr != KWS_CTRL_CONSUMER) return -1;
    r->words[addr / 4] = val;
    return 0;
}
static int mailbox(void *ctx, uint32_t off, uint32_t *val) {
    struct replay *r = ctx;
    if (off == KWS_MB_SEQUENCE) *val = r->session + 1;
    else if (off == KWS_MB_STATUS) *val = KWS_MB_STATUS_ACTIVE;
    else return -1;
    return 0;
}
static void barrier(void *ctx, enum kws_host_barrier direction) {
    (void)ctx; (void)direction;
}
static int lock(void *ctx) { (void)ctx; return 0; }
static void unlock(void *ctx) { (void)ctx; }

/* Each stdin batch publishes up to 10 little-endian records at once. The
 * normal foreground API consumes an actual wrapping STR1 result ring. */
int main(void) {
#ifdef _WIN32
    extern int _setmode(int, int);
    _setmode(0, 0x8000);
#endif
    struct replay r = {0};
    const struct kws_stream_host host = {
        .mailbox = {&r, write_l2, mailbox}, .resources = {&r, write_l2, mailbox},
        .context = &r, .read_l2 = read_l2, .write_l2 = write_l2,
        .barrier = barrier, .try_lock = lock, .unlock = unlock,
        .shared_l2_uncached_or_coherent = 1
    };
    uint32_t count;
    while (1) {
        memset(r.words, 0, sizeof(r.words));
        struct kws_stream_session stream = {
            .host = &host, .phase = KWS_SESSION_ACTIVE, .task_sequence = r.session + 1,
            .config = {.generation = 1, .ring_slots = SLOTS, .ring_address = RING}
        };
        r.words[KWS_CTRL_GENERATION / 4] = 1;
        r.words[KWS_CTRL_TASK_SEQ / 4] = stream.task_sequence;
        while (fread(&count, sizeof(count), 1, stdin) == 1 && count) {
            if (count > 10) return 1;
            uint32_t *producer = &r.words[KWS_CTRL_PRODUCER / 4];
            for (uint32_t i = 0; i < count; ++i) {
                uint32_t *rec = &r.words[RING / 4 + (*producer % SLOTS) * 8];
                rec[0] = stream.task_sequence;
                rec[1] = 1;
                if (fread(&rec[2], 4, 1, stdin) != 1 ||
                    fread(&rec[4], 1, 12, stdin) != 12) return 2;
                ++*producer;
            }
            struct kws_command_event event;
            int rc;
            while ((rc = kws_stream_next_command(&stream, &event)) == KWS_HOST_AVAILABLE)
                printf("%u %u %u\n", r.session, (unsigned)event.window_end, (unsigned)event.label);
            if (rc || stream.consumer != *producer) return 3;
        }
        if (feof(stdin) || ferror(stdin)) return ferror(stdin) != 0;
        ++r.session;
    }
}
