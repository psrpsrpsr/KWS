#ifndef KWS_SOC_DRIVER_H
#define KWS_SOC_DRIVER_H
#include "kws_stream_soc_v1.h"
#include <stddef.h>

/* Callbacks return zero on success and must include platform MMIO ordering.
 * Use kws_stream_host.h for the SoC mailbox/session driver. */
struct kws_reg_io {
    void *context;
    int (*write32)(void *, uint32_t offset, uint32_t value);
    int (*read32)(void *, uint32_t offset, uint32_t *value);
};
struct kws_model_image {
    const uint32_t *weight_bank[4];       /* 512 words in each bank */
    const uint32_t *parameter_bank[4];    /* 512 records x 4 words */
    const uint8_t *lut;                  /* KWS_MODEL_LUT_BYTES; NULL for VB31 */
    uint32_t declared_sha[8];            /* least-significant SHA word first */
};
struct kws_stream_config {
    uint32_t generation, ring_address, ring_slots, control_address;
    /* Default: internal source (high byte zero), platform-selected divider.
     * External source: KWS_I2S_CLKCFG_SRC_EXTERNAL, only with clock-master device. */
    uint32_t pcm_format, channel, sample_limit, i2s_clkcfg;
};

int kws_model_load(const struct kws_reg_io *, const struct kws_model_image *, uint32_t *generation);
/* Source compatibility only; selected model comes from generated schema. */
#define kws_caf1_image kws_model_image
#define kws_caf1_load kws_model_load
int kws_stream_descriptor(uint32_t words[32], uint32_t descriptor_address,
                          const struct kws_stream_config *);
/* Prepare locally, then publish all 64 bytes into uncached/coherent shared L2
 * with a release barrier BEFORE START. CPU owns words 0..3; NPU owns words
 * 4..11 after task admission. Never clean a stale shared control cache line. */
void kws_stream_control_init(uint32_t words[16], uint32_t generation, uint32_t task_sequence);
/* Prepare mailbox STREAM fields: flags=KWS_TASK_FLAG_STREAM, resource_mask=16,
 * audio_valid=1, descriptor bytes=128, input bytes=0, output capacity=0.
 * Submit only to a mailbox that explicitly supports STR1. */
#endif
