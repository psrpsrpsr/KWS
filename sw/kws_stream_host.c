#include "include/kws_stream_host.h"
#include <string.h>

#define I2S_OWNER (KWS_RM_RESOURCE_BASE + 4 * KWS_RM_RESOURCE_STRIDE)
#define I2S_STATE (I2S_OWNER + 4)
#define I2S_GUARD (I2S_OWNER + 8)
#define I2S_EVENT (I2S_OWNER + 12)

static int host_valid(const struct kws_stream_host *h) {
    return h && h->mailbox.read32 && h->mailbox.write32 &&
        h->resources.read32 && h->resources.write32 && h->read_l2 && h->write_l2 &&
        h->barrier && h->try_lock && h->unlock && h->shared_l2_uncached_or_coherent;
}
static int lock_host(const struct kws_stream_host *h) {
    if (!host_valid(h)) return KWS_HOST_ARGUMENT;
    return h->try_lock(h->context) ? KWS_HOST_BUSY : KWS_HOST_OK;
}
static int rd(const struct kws_reg_io *io, uint32_t off, uint32_t *v) {
    return io->read32(io->context, off, v) ? KWS_HOST_IO : KWS_HOST_OK;
}
static int wr(const struct kws_reg_io *io, uint32_t off, uint32_t v) {
    return io->write32(io->context, off, v) ? KWS_HOST_IO : KWS_HOST_OK;
}
static int mr(const struct kws_stream_host *h, uint32_t a, uint32_t *v) {
    return h->read_l2(h->context, a, v) ? KWS_HOST_IO : KWS_HOST_OK;
}
static int mw(const struct kws_stream_host *h, uint32_t a, uint32_t v) {
    return h->write_l2(h->context, a, v) ? KWS_HOST_IO : KWS_HOST_OK;
}
/* Call sites have a single unlock label, including all error paths. */
#define TRY(expression) do { rc = (expression); if (rc) goto out; } while (0)

static int resource_command(const struct kws_stream_host *h, uint32_t command,
                            uint32_t mask, uint32_t limit) {
    uint32_t seq, now, result, i;
    if (rd(&h->resources, KWS_RM_CPU_RESULT, &result) ||
        rd(&h->resources, KWS_RM_CPU_SEQUENCE, &seq)) return KWS_HOST_IO;
    if (result == 1) return KWS_HOST_BUSY;
    if (wr(&h->resources, command, mask)) return KWS_HOST_IO;
    for (i = 0; i < limit; ++i) {
        if (rd(&h->resources, KWS_RM_CPU_SEQUENCE, &now) ||
            rd(&h->resources, KWS_RM_CPU_RESULT, &result)) return KWS_HOST_IO;
        if (now == seq + 1u) {
            if (result != 1) return result ? KWS_HOST_RESOURCE : KWS_HOST_OK;
        } else if (now != seq) return KWS_HOST_PROTOCOL;
        if (h->relax) h->relax(h->context);
    }
    return KWS_HOST_TIMEOUT;
}

int kws_stream_prepare_i2s(const struct kws_stream_host *h, uint32_t limit) {
    uint32_t status, value, owner, state, authorization;
    int rc;
    if (!limit) return KWS_HOST_ARGUMENT;
    rc = lock_host(h); if (rc) return rc;
    TRY(rd(&h->mailbox, KWS_MB_STATUS, &status));
    if (status & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION)) {
        rc = KWS_HOST_BUSY; goto out;
    }
    TRY(rd(&h->resources, KWS_RM_PRESENT, &value));
    if (!(value & KWS_I2S_RESOURCE_MASK)) { rc = KWS_HOST_UNSUPPORTED; goto out; }
    TRY(rd(&h->resources, KWS_RM_SUPPORTED, &value));
    if (!(value & KWS_I2S_RESOURCE_MASK)) { rc = KWS_HOST_UNSUPPORTED; goto out; }
    TRY(rd(&h->resources, KWS_RM_FAULT_MASK, &value));
    if (value & KWS_I2S_RESOURCE_MASK) { rc = KWS_HOST_RESOURCE; goto out; }
    TRY(rd(&h->resources, I2S_OWNER, &owner));
    TRY(rd(&h->resources, I2S_STATE, &state));
    if (owner == 2 || (state & 1)) { rc = KWS_HOST_BUSY; goto out; }
    if (state & 4) { rc = KWS_HOST_RESOURCE; goto out; }
    if (!(state & 2)) { rc = KWS_HOST_BUSY; goto out; }
    TRY(rd(&h->resources, I2S_GUARD, &value));
    if (value) { rc = KWS_HOST_BUSY; goto out; }
    TRY(rd(&h->resources, I2S_EVENT, &value));
    if (value) { rc = KWS_HOST_BUSY; goto out; }
    TRY(rd(&h->resources, KWS_RM_AUTHORIZE, &authorization));
    if (!(authorization & KWS_I2S_RESOURCE_MASK))
        TRY(resource_command(h, KWS_RM_AUTHORIZE,
                             authorization | KWS_I2S_RESOURCE_MASK, limit));
    if (state & 8) { rc = KWS_HOST_OK; goto out; }
    if (owner == 0) TRY(resource_command(h, KWS_RM_RECLAIM, KWS_I2S_RESOURCE_MASK, limit));
    else if (owner != 1) { rc = KWS_HOST_PROTOCOL; goto out; }
    TRY(resource_command(h, KWS_RM_OFFER, KWS_I2S_RESOURCE_MASK, limit));
    TRY(rd(&h->resources, I2S_STATE, &state));
    TRY(rd(&h->resources, I2S_OWNER, &owner));
    rc = ((state & 15) == 10 && owner == 0) ? KWS_HOST_OK : KWS_HOST_PROTOCOL;
out:
    h->unlock(h->context); return rc;
}

static int resolve_locked(struct kws_stream_session *s) {
    uint32_t seq, submit, status;
    const struct kws_stream_host *h = s->host;
    if (rd(&h->mailbox, KWS_MB_SEQUENCE, &seq) ||
        rd(&h->mailbox, KWS_MB_SUBMIT, &submit) ||
        rd(&h->mailbox, KWS_MB_STATUS, &status)) return KWS_HOST_UNCERTAIN;
    if (seq == s->task_sequence && submit == KWS_MB_SUBMIT_ACCEPTED &&
        (status & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION))) {
        s->phase = KWS_SESSION_ACTIVE; return KWS_HOST_OK;
    }
    if (seq == s->task_sequence - 1u &&
        !(status & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION))) {
        s->phase = KWS_SESSION_IDLE; return KWS_HOST_REJECTED;
    }
    return KWS_HOST_UNCERTAIN;
}

int kws_stream_submit(struct kws_stream_session *s, const struct kws_stream_host *h,
                      uint32_t address, uint32_t id, const struct kws_stream_config *c) {
    uint32_t desc[32], ctrl[16], v, seq, i;
    int rc;
    if (!s || !c || s->phase != KWS_SESSION_IDLE ||
        kws_stream_descriptor(desc, address, c)) return KWS_HOST_ARGUMENT;
    rc = lock_host(h); if (rc) return rc;
    TRY(rd(&h->mailbox, KWS_MB_STATUS, &v));
    if (v & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION)) { rc = KWS_HOST_BUSY; goto out; }
    TRY(rd(&h->mailbox, KWS_MB_AUDIO_VERSION, &v));
    if (v != KWS_STR1_SESSION_ABI_VERSION) { rc = KWS_HOST_UNSUPPORTED; goto out; }
    TRY(rd(&h->mailbox, KWS_MB_CAP, &v));
    if (!(v & KWS_MB_CAP_AUTONOMOUS)) { rc = KWS_HOST_UNSUPPORTED; goto out; }
    TRY(rd(&h->mailbox, KWS_MB_AUDIO_CAP, &v));
    if (!(v & KWS_AUDIO_CAP_STREAM)) { rc = KWS_HOST_UNSUPPORTED; goto out; }
    TRY(rd(&h->mailbox, KWS_MB_DIAGNOSTIC, &v));
    if (!(v & KWS_MB_DIAG_AUDIO_READY)) { rc = KWS_HOST_BUSY; goto out; }
    TRY(rd(&h->resources, I2S_STATE, &v));
    if ((v & 15) != 10) { rc = KWS_HOST_RESOURCE; goto out; }
    TRY(rd(&h->mailbox, KWS_MB_SEQUENCE, &seq));
    kws_stream_control_init(ctrl, c->generation, seq + 1u);
    for (i = 0; i < 32; ++i) TRY(mw(h, address + 4*i, desc[i]));
    for (i = 0; i < 16; ++i) TRY(mw(h, c->control_address + 4*i, ctrl[i]));
    h->barrier(h->context, KWS_HOST_RELEASE);
    TRY(wr(&h->mailbox, KWS_MB_MODE, 1));
    TRY(wr(&h->mailbox, KWS_MB_INPUT_LO, 0));
    TRY(wr(&h->mailbox, KWS_MB_INPUT_HI, 0));
    TRY(wr(&h->mailbox, KWS_MB_OUTPUT_LO, 0));
    TRY(wr(&h->mailbox, KWS_MB_OUTPUT_HI, 0));
    TRY(wr(&h->mailbox, KWS_MB_INPUT_BYTES, 0));
    TRY(wr(&h->mailbox, KWS_MB_OUTPUT_CAPACITY, 0));
    TRY(wr(&h->mailbox, KWS_MB_TASK_ID, id));
    TRY(wr(&h->mailbox, KWS_MB_RESOURCE_MASK, KWS_I2S_RESOURCE_MASK));
    TRY(wr(&h->mailbox, KWS_MB_FLAGS, KWS_TASK_FLAG_STREAM));
    TRY(wr(&h->mailbox, KWS_MB_AUDIO_MODE, 1));
    TRY(wr(&h->mailbox, KWS_MB_AUDIO_DESC_LO, address));
    TRY(wr(&h->mailbox, KWS_MB_AUDIO_DESC_HI, 0));
    TRY(wr(&h->mailbox, KWS_MB_AUDIO_DESC_BYTES, KWS_DESC_BYTES));
    s->host = h; s->config = *c; s->descriptor_address = address;
    s->task_id = id; s->task_sequence = seq + 1u; s->consumer = 0;
    s->decoder = (struct kws_command_state){0};
    s->phase = KWS_SESSION_UNCERTAIN;
    /* Even an MMIO failure can have committed START. Never retry it blindly. */
    (void)wr(&h->mailbox, KWS_MB_COMMAND, KWS_MB_CMD_START);
    rc = resolve_locked(s);
out:
    h->unlock(h->context); return rc;
}

int kws_stream_resolve_submit(struct kws_stream_session *s) {
    int rc;
    if (!s || s->phase != KWS_SESSION_UNCERTAIN) return KWS_HOST_ARGUMENT;
    rc = lock_host(s->host); if (rc) return rc;
    rc = resolve_locked(s); s->host->unlock(s->host->context); return rc;
}

static int session_lock(struct kws_stream_session *s) {
    if (!s || (s->phase != KWS_SESSION_ACTIVE && s->phase != KWS_SESSION_COMPLETE))
        return KWS_HOST_ARGUMENT;
    return lock_host(s->host);
}
static int identity_locked(struct kws_stream_session *s, uint32_t *status) {
    uint32_t seq;
    if (rd(&s->host->mailbox, KWS_MB_SEQUENCE, &seq) ||
        rd(&s->host->mailbox, KWS_MB_STATUS, status)) return KWS_HOST_IO;
    if (seq != s->task_sequence ||
        !(*status & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION))) return KWS_HOST_PROTOCOL;
    return KWS_HOST_OK;
}

int kws_stream_pop(struct kws_stream_session *s, struct kws_stream_record *record) {
    uint32_t words[4], producer, consumer, addr, i, status, generation, seq, meta;
    const struct kws_stream_host *h;
    int rc;
    if (!record) return KWS_HOST_ARGUMENT;
    rc = session_lock(s); if (rc) return rc; h = s->host;
    TRY(identity_locked(s, &status));
    TRY(mr(h, s->config.control_address + KWS_CTRL_GENERATION, &generation));
    TRY(mr(h, s->config.control_address + KWS_CTRL_TASK_SEQ, &seq));
    TRY(mr(h, s->config.control_address + KWS_CTRL_CONSUMER, &consumer));
    TRY(mr(h, s->config.control_address + KWS_CTRL_PRODUCER, &producer));
    if (generation != s->config.generation || seq != s->task_sequence ||
        consumer != s->consumer || (uint32_t)(producer - consumer) > s->config.ring_slots) {
        rc = KWS_HOST_PROTOCOL; goto out;
    }
    if (producer == consumer) { rc = KWS_HOST_OK; goto out; }
    h->barrier(h->context, KWS_HOST_ACQUIRE);
    addr = s->config.ring_address + (consumer & (s->config.ring_slots - 1)) * KWS_RECORD_BYTES;
    for (i = 0; i < KWS_RECORD_BYTES/4; ++i) TRY(mr(h, addr + 4*i, &words[i]));
    /* Compact records carry no per-slot identity. The live mailbox ticket and
     * immutable control identity above own every published slot in this ring. */
    record->task_sequence = seq; record->generation = generation;
    meta = words[KWS_RECORD_META/4];
    record->window_end = meta & KWS_RECORD_FRAME_MASK;
    record->flags = (meta & KWS_RECORD_STARTUP_MASK) ? 1u : 0u;
    for (i = 0; i < 12; ++i) {
        unsigned byte = (words[KWS_RECORD_LOGITS/4+i/4] >> (8*(i%4))) & 255u;
        record->logits[i] = (int8_t)(byte < 128 ? (int)byte : (int)byte - 256);
    }
    /* Record reads must finish before storage becomes reusable by NPU. */
    h->barrier(h->context, KWS_HOST_RELEASE);
    TRY(mw(h, s->config.control_address + KWS_CTRL_CONSUMER, consumer + 1u));
    s->consumer = consumer + 1u;
    h->barrier(h->context, KWS_HOST_RELEASE);
    rc = KWS_HOST_AVAILABLE;
out:
    h->unlock(h->context); return rc;
}

int kws_stream_next_command(struct kws_stream_session *s, struct kws_command_event *event) {
    struct kws_stream_record record;
    int rc;
    if (!event) return KWS_HOST_ARGUMENT;
    while ((rc = kws_stream_pop(s, &record)) == KWS_HOST_AVAILABLE) {
        int label = kws_command_step(&s->decoder, record.window_end, record.logits);
        if (label >= 0) {
            event->label = (uint32_t)label;
            event->window_end = record.window_end;
            return KWS_HOST_AVAILABLE;
        }
    }
    return rc;
}

static int stop_or_abort(struct kws_stream_session *s, int abort_task) {
    uint32_t status;
    const struct kws_stream_host *h;
    int rc = session_lock(s); if (rc) return rc; h = s->host;
    TRY(identity_locked(s, &status));
    if (status & KWS_MB_STATUS_COMPLETION) { rc = KWS_HOST_OK; goto out; }
    if (abort_task) TRY(wr(&h->mailbox, KWS_MB_COMMAND, KWS_MB_CMD_ABORT));
    else {
        TRY(mw(h, s->config.control_address + KWS_CTRL_STOP, 1));
        h->barrier(h->context, KWS_HOST_RELEASE);
    }
out:
    h->unlock(h->context); return rc;
}
int kws_stream_stop(struct kws_stream_session *s) { return stop_or_abort(s, 0); }
int kws_stream_abort(struct kws_stream_session *s) { return stop_or_abort(s, 1); }

int kws_stream_reclaim(struct kws_stream_session *s, uint32_t limit) {
    uint32_t status;
    const struct kws_stream_host *h;
    int rc;
    if (!limit) return KWS_HOST_ARGUMENT;
    rc = session_lock(s); if (rc) return rc; h = s->host;
    TRY(identity_locked(s, &status));
    TRY(resource_command(h, KWS_RM_RECLAIM, KWS_I2S_RESOURCE_MASK, limit));
out:
    h->unlock(h->context); return rc;
}

int kws_stream_poll(struct kws_stream_session *s, struct kws_stream_completion *result) {
    uint32_t status, lo, hi, ctrl[12], i;
    struct kws_stream_completion r;
    const struct kws_stream_host *h;
    int rc;
    if (!result) return KWS_HOST_ARGUMENT;
    rc = session_lock(s); if (rc) return rc; h = s->host;
    TRY(identity_locked(s, &status));
    if (!(status & KWS_MB_STATUS_COMPLETION)) { rc = KWS_HOST_OK; goto out; }
    memset(&r, 0, sizeof(r));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_SEQUENCE, &r.task_sequence));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_ID, &r.task_id));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_ERROR, &r.error));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_BYTES, &r.bytes));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_FAULT_LO, &lo));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_FAULT_HI, &hi));
    r.fault_address = ((uint64_t)hi << 32) | lo;
    if (r.task_sequence != s->task_sequence || r.task_id != s->task_id) {
        rc = KWS_HOST_PROTOCOL; goto out;
    }
    /* This exact task is retired even if its result/control is malformed.
     * Permit explicit discard-and-ACK recovery after reporting the error. */
    s->phase = KWS_SESSION_COMPLETE;
    *result = r;
    if (r.bytes) { rc = KWS_HOST_PROTOCOL; goto out; }
    /* No publication-complete sideband exists. A failed final burst may have
     * written a terminal status before failing; mailbox ABORT/SoC fault can
     * also mask that transport error. Only successful completion proves the
     * whole terminal snapshot was published. Failed tasks remain ACK-able. */
    if (r.error) { rc = KWS_HOST_AVAILABLE; goto out; }
    h->barrier(h->context, KWS_HOST_ACQUIRE);
    for (i = 0; i < 12; ++i) TRY(mr(h, s->config.control_address + 4*i, &ctrl[i]));
    r.control_valid = ctrl[KWS_CTRL_GENERATION/4] == s->config.generation &&
        ctrl[KWS_CTRL_TASK_SEQ/4] == s->task_sequence &&
        ctrl[KWS_CTRL_STATUS/4] >= KWS_STATUS_STOPPED && ctrl[KWS_CTRL_STATUS/4] <= KWS_STATUS_FAILED;
    if (r.control_valid) {
        r.status = ctrl[KWS_CTRL_STATUS/4]; r.control_error = ctrl[KWS_CTRL_ERROR/4];
        r.producer = ctrl[KWS_CTRL_PRODUCER/4]; r.i2s_sequence = ctrl[KWS_CTRL_I2S_SEQ/4];
        r.samples = ((uint64_t)ctrl[KWS_CTRL_SAMPLES_HI/4] << 32) | ctrl[KWS_CTRL_SAMPLES/4];
        r.retired_i2s_slots = ((uint64_t)ctrl[KWS_CTRL_I2S_SLOTS_HI/4] << 32) | ctrl[KWS_CTRL_I2S_SLOTS_LO/4];
    }
    if (!r.error && (!r.control_valid || r.status != KWS_STATUS_STOPPED || r.control_error)) {
        *result = r; rc = KWS_HOST_PROTOCOL; goto out;
    }
    *result = r; s->phase = KWS_SESSION_COMPLETE; rc = KWS_HOST_AVAILABLE;
out:
    h->unlock(h->context); return rc;
}

int kws_stream_wait(struct kws_stream_session *s, uint32_t limit,
                    struct kws_stream_completion *result) {
    uint32_t i;
    int rc;
    if (!s || !result || !limit) return KWS_HOST_ARGUMENT;
    for (i = 0; i < limit; ++i) {
        rc = kws_stream_poll(s, result);
        if (rc != KWS_HOST_OK) return rc;
        if (s->host->relax) s->host->relax(s->host->context);
    }
    return KWS_HOST_TIMEOUT;
}

static int acknowledge(struct kws_stream_session *s, int discard) {
    uint32_t status, seq, current_seq, id, producer;
    const struct kws_stream_host *h;
    int rc;
    if (!s || s->phase != KWS_SESSION_COMPLETE) return KWS_HOST_ARGUMENT;
    rc = session_lock(s); if (rc) return rc; h = s->host;
    TRY(rd(&h->mailbox, KWS_MB_STATUS, &status));
    TRY(rd(&h->mailbox, KWS_MB_SEQUENCE, &current_seq));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_SEQUENCE, &seq));
    TRY(rd(&h->mailbox, KWS_MB_COMPLETE_ID, &id));
    if (current_seq != s->task_sequence || seq != s->task_sequence || id != s->task_id ||
        (status & KWS_MB_STATUS_ACTIVE)) {
        rc = KWS_HOST_PROTOCOL; goto out;
    }
    /* Retry after a lost ACK response: completion identity is retained until
     * another task finishes, and no new START may have changed current_seq. */
    if (!(status & KWS_MB_STATUS_COMPLETION)) {
        s->phase = KWS_SESSION_IDLE; rc = KWS_HOST_OK; goto out;
    }
    if (!discard) {
        TRY(mr(h, s->config.control_address + KWS_CTRL_PRODUCER, &producer));
        if (producer != s->consumer) { rc = KWS_HOST_BUSY; goto out; }
    }
    TRY(wr(&h->mailbox, KWS_MB_ACK_SEQUENCE, s->task_sequence));
    TRY(wr(&h->mailbox, KWS_MB_COMMAND, KWS_MB_CMD_ACK));
    TRY(rd(&h->mailbox, KWS_MB_STATUS, &status));
    if (status & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION)) { rc = KWS_HOST_PROTOCOL; goto out; }
    s->phase = KWS_SESSION_IDLE;
out:
    h->unlock(h->context); return rc;
}
int kws_stream_ack(struct kws_stream_session *s) { return acknowledge(s, 0); }
int kws_stream_discard_and_ack(struct kws_stream_session *s) { return acknowledge(s, 1); }
#undef TRY
