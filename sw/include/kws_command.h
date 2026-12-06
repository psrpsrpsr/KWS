#ifndef KWS_COMMAND_H
#define KWS_COMMAND_H
#include <stdint.h>

/* One instance per ordered stream. Initialize to zero at task start.
 * Frame is the result record's source window_end, including startup records. */
struct kws_command_state {
    int32_t sum[12];
    uint32_t last_frame;
    uint32_t seen, count, held, quiet;
};

static inline int kws_command_step_words(struct kws_command_state *s, uint32_t frame,
                                   const int32_t logits[12]) {
    int best = -32768, second = -32768, winner = 0;
    uint32_t missing = s->seen ? frame - s->last_frame - 1u : 0;
    if (s->seen && frame == s->last_frame) return -1;
    s->last_frame = frame;
    s->seen = 1;
    if (missing) {
        s->count = 0;
        if (s->held && missing >= 15u - s->quiet) {
            s->held = s->quiet = 0;
        } else if (s->held) {
            s->quiet += missing;
        }
    }
    for (int i = 0; i < 12; ++i) {
        int x = logits[i];
        if (x > best) { second = best; best = x; winner = i; }
        else if (x > second) second = x;
    }
    int cue = winner >= 2 && best - second >= 3;
    if (s->held) {
        s->quiet = cue ? 0 : s->quiet + 1;
        if (s->quiet == 15) s->held = s->quiet = 0;
        return -1;
    }
    if (!s->count && !cue) return -1;
    for (int i = 0; i < 12; ++i)
        s->sum[i] = (s->count ? s->sum[i] : 0) + logits[i];
    if (++s->count < 10) return -1;
    s->count = 0;
    best = second = -32768;
    for (int i = 0; i < 12; ++i) {
        int x = s->sum[i];
        if (x > best) { second = best; best = x; winner = i; }
        else if (x > second) second = x;
    }
    if (winner < 2 || best - second < 60) return -1;
    s->held = 1;
    return winner;
}
/* Byte arrays are convenient for host callers. The SoC consumer uses the
 * word interface above after sign-extending the three aligned ring words. */
static inline int kws_command_step(struct kws_command_state *s, uint32_t frame,
                                   const int8_t logits[12]) {
    int32_t values[12];
    for (int i = 0; i < 12; ++i) values[i] = logits[i];
    return kws_command_step_words(s, frame, values);
}
#endif
