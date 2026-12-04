#ifndef KWS_STREAM_HOST_H
#define KWS_STREAM_HOST_H

#include "kws_soc_driver.h"
#include "kws_command.h"

/* This driver uses uncached/coherent shared L2, not cache-line flushes. CPU and
 * NPU fields occupy the same 64-byte control line. A write-back cache clean can
 * destroy NPU-owned fields. The platform must attest this mapping explicitly. */
enum kws_host_result {
    KWS_HOST_OK = 0, KWS_HOST_AVAILABLE = 1,
    KWS_HOST_ARGUMENT = -1, KWS_HOST_IO = -2, KWS_HOST_BUSY = -3,
    KWS_HOST_UNSUPPORTED = -4, KWS_HOST_PROTOCOL = -5,
    KWS_HOST_TIMEOUT = -6, KWS_HOST_RESOURCE = -7,
    KWS_HOST_UNCERTAIN = -8, KWS_HOST_REJECTED = -9
};
enum kws_host_barrier { KWS_HOST_RELEASE, KWS_HOST_ACQUIRE };
struct kws_stream_host {
    /* Offsets relative to the management page and its TASK window (+0x800).
     * NPU model-loader MMIO is a separate kws_reg_io passed to kws_caf1_load. */
    struct kws_reg_io mailbox, resources;
    void *context;
    int (*read_l2)(void *, uint32_t physical_address, uint32_t *);
    int (*write_l2)(void *, uint32_t physical_address, uint32_t);
    void (*barrier)(void *, enum kws_host_barrier);
    /* Nonblocking exclusive CPU command lock. All users of this mailbox and
     * CPU resource-command port must use the same lock, including ISRs. */
    int (*try_lock)(void *);
    void (*unlock)(void *);
    void (*relax)(void *); /* optional while polling; must not submit commands */
    int shared_l2_uncached_or_coherent;
};
enum kws_session_phase {
    KWS_SESSION_IDLE, KWS_SESSION_UNCERTAIN, KWS_SESSION_ACTIVE,
    KWS_SESSION_COMPLETE
};
struct kws_stream_session {
    const struct kws_stream_host *host;
    struct kws_stream_config config;
    uint32_t descriptor_address, task_id, task_sequence, consumer;
    enum kws_session_phase phase;
    struct kws_command_state decoder;
};
struct kws_stream_record {
    uint32_t task_sequence, generation, window_end, flags;
    int8_t logits[12];
};
struct kws_stream_completion {
    uint32_t task_sequence, task_id, error, bytes;
    uint64_t fault_address;
    /* Only zero-error mailbox completion proves complete publication. All
     * failed/aborted tasks have control_valid=0 and zero diagnostic fields;
     * status alone cannot detect a partially written terminal AXI burst. */
    int control_valid;
    uint32_t status, control_error, producer, i2s_sequence;
    uint64_t samples, retired_i2s_slots;
};

/* AUTHORIZE preserves existing authorizations; reclaim an unowned, idle I2S
 * after a prior release, then OFFER. Rejects active/unread mailbox tasks and
 * faulted or NPU-owned I2S. poll_limit counts reads, not hardware cycles. */
int kws_stream_prepare_i2s(const struct kws_stream_host *, uint32_t poll_limit);
/* Zero-initialize session before first use. Never overwrites an unread result.
 * Writes descriptor/control, RELEASE barrier, START, verifies accepted sequence.
 * UNKNOWN/UNCERTAIN return must be reconciled; do not free/reuse buffers. */
int kws_stream_submit(struct kws_stream_session *, const struct kws_stream_host *,
                      uint32_t descriptor_address, uint32_t task_id,
                      const struct kws_stream_config *);
int kws_stream_resolve_submit(struct kws_stream_session *);
/* pop: 1 record copied and consumer published, 0 empty, negative host error. */
int kws_stream_pop(struct kws_stream_session *, struct kws_stream_record *);
/* Use a single foreground consumer. Call on batch, timeout and completion,
 * until empty. A returned event carries its original confirmation frame. */
struct kws_command_event { uint32_t label, window_end; };
int kws_stream_next_command(struct kws_stream_session *, struct kws_command_event *);
int kws_stream_stop(struct kws_stream_session *);
int kws_stream_abort(struct kws_stream_session *);
/* RECLAIM asks the resource manager to quiesce the NPU. Timeout does not mean
 * drain finished and does not release or acknowledge the mailbox task. */
int kws_stream_reclaim(struct kws_stream_session *, uint32_t poll_limit);
/* poll: 1 terminal mailbox result, 0 still active. Final 64-bit control counters
 * are read only after mailbox completion, which follows all DMA B responses. */
int kws_stream_poll(struct kws_stream_session *, struct kws_stream_completion *);
int kws_stream_wait(struct kws_stream_session *, uint32_t poll_limit,
                    struct kws_stream_completion *);
/* Only after poll reported completion and all published records were consumed.
 * ACK uses the matching sequence; it never clears another task's result. */
int kws_stream_ack(struct kws_stream_session *);
/* Explicit error-recovery policy: acknowledge a previously polled completion
 * while discarding unread/invalid records. No active task can be discarded. */
int kws_stream_discard_and_ack(struct kws_stream_session *);

#endif
