#include "include/kws_soc_driver.h"

static int in_l2(uint32_t base, uint64_t end) {
    return end > base &&
        ((base >= UINT32_C(0x1c000000) && end <= UINT32_C(0x1c008000)) ||
         (base >= UINT32_C(0x1c008000) && end <= UINT32_C(0x1c010000)) ||
         (base >= UINT32_C(0x1c010000) && end <= UINT32_C(0x1c090000)));
}
static int overlap(uint32_t a, uint64_t ae, uint32_t b, uint64_t be) {
    return (uint64_t)a < be && (uint64_t)b < ae;
}
static int clkcfg_bad(uint32_t c) {
    uint32_t source = c & KWS_I2S_CLKCFG_SRC_MASK;
    return (c & KWS_I2S_CLKCFG_ZERO_MASK) ||
        (source != KWS_I2S_CLKCFG_SRC_INTERNAL && source != KWS_I2S_CLKCFG_SRC_EXTERNAL) ||
        (source == KWS_I2S_CLKCFG_SRC_EXTERNAL && (c & KWS_I2S_CLKCFG_DIV_MASK));
}
int kws_stream_descriptor(uint32_t words[32], uint32_t address,
                          const struct kws_stream_config *c) {
    uint64_t re, ce, de;
    unsigned i;
    if (!words || !c) return -1;
    re = (uint64_t)c->ring_address + (uint64_t)c->ring_slots * KWS_RECORD_BYTES;
    ce = (uint64_t)c->control_address + KWS_CONTROL_BYTES;
    de = (uint64_t)address + KWS_DESC_BYTES;
    /* Compact 16-byte slots retain the original 32-byte ring-base contract. */
    if (!c->generation || c->ring_slots < 2 || (c->ring_slots & (c->ring_slots - 1)) ||
        (c->ring_address & 31) || (c->control_address & 63) || (address & 15) ||
        (address & 4095) + KWS_DESC_BYTES > 4096 || c->pcm_format > KWS_PCM_S16_HIGH ||
        c->channel > 1 || clkcfg_bad(c->i2s_clkcfg) ||
        !in_l2(c->ring_address,re) || !in_l2(c->control_address,ce) || !in_l2(address,de) ||
        overlap(c->ring_address,re,c->control_address,ce) ||
        overlap(c->ring_address,re,address,de) || overlap(c->control_address,ce,address,de)) return -1;
    for (i=0;i<32;i++) words[i]=0;
    words[KWS_DESC_W_MAGIC]=KWS_DESC_MAGIC; words[KWS_DESC_W_VERSION]=KWS_STR1_SESSION_ABI_VERSION;
    words[KWS_DESC_W_BYTES]=KWS_DESC_BYTES; words[KWS_DESC_W_MODEL]=KWS_MODEL_ID;
    words[KWS_DESC_W_PROGRAM]=KWS_PROGRAM_ID; words[KWS_DESC_W_GENERATION]=c->generation;
    words[KWS_DESC_W_SAMPLE_RATE]=KWS_SAMPLE_RATE; words[KWS_DESC_W_PCM_FORMAT]=c->pcm_format;
    words[KWS_DESC_W_CHANNEL]=c->channel; words[KWS_DESC_W_RING_LO]=c->ring_address;
    words[KWS_DESC_W_RING_SLOTS]=c->ring_slots; words[KWS_DESC_W_CONTROL_LO]=c->control_address;
    words[KWS_DESC_W_SAMPLE_LIMIT]=c->sample_limit; words[KWS_DESC_W_I2S_CLKCFG]=c->i2s_clkcfg;
    return 0;
}
void kws_stream_control_init(uint32_t words[16], uint32_t generation, uint32_t sequence) {
    unsigned i;
    for(i=0;i<16;i++)words[i]=0;
    words[KWS_CTRL_GENERATION/4]=generation; words[KWS_CTRL_TASK_SEQ/4]=sequence;
}
int kws_model_load(const struct kws_reg_io *io, const struct kws_model_image *m, uint32_t *generation) {
    unsigned b,r,w;
    uint32_t status;
    if(!io || !m || !generation || !io->write32 || !io->read32 || (KWS_MODEL_LUT_BYTES && !m->lut))return -1;
    for(b=0;b<4;b++)if(!m->weight_bank[b] || !m->parameter_bank[b])return -1;
    /* Reject an old session profile before any model or publication writes. */
    if(io->read32(io->context,KWS_CSR_VERSION,&status) ||
       status!=KWS_STR1_SESSION_ABI_VERSION)return -3;
#define WRITE(a,v) do { if(io->write32(io->context,(a),(v)))return -2; } while(0)
    WRITE(0x800,1); WRITE(KWS_CSR_MODEL_CONTROL,KWS_CSR_MODEL_BEGIN);
    WRITE(0x808,KWS_MODEL_ID); WRITE(0x80c,2); WRITE(0x810,KWS_MODEL_PARAMETER_RECORDS); WRITE(0x814,KWS_MODEL_LUT_BYTES); WRITE(0x828,15);
    for(r=0;r<512;r++)for(b=0;b<4;b++) {
        WRITE(0x820,4*r+b); WRITE(0x824,m->weight_bank[b][r]); WRITE(0x82c,1);
        if(4*r+b<KWS_MODEL_PARAMETER_RECORDS) {
            WRITE(0x830,4*r+b);
            for(w=0;w<4;w++)WRITE(0x834+4*w,m->parameter_bank[b][4*r+w]);
            WRITE(0x844,1);
        }
    }
#if KWS_MODEL_LUT_BYTES > 0
    for(r=0;r<KWS_MODEL_LUT_BYTES;r++){WRITE(0x848,r);WRITE(0x84c,m->lut[r]);WRITE(0x850,1);}
#endif
    WRITE(0x800,2);
    for(w=0;w<8;w++)WRITE(KWS_CSR_IMAGE_SHA_BASE+4*w,m->declared_sha[w]);
    WRITE(KWS_CSR_MODEL_CONTROL,KWS_CSR_MODEL_PUBLISH);
#undef WRITE
    if(io->read32(io->context,KWS_CSR_MODEL_STATUS,&status) || !(status&1) ||
       io->read32(io->context,KWS_CSR_GENERATION,generation) || !*generation)return -3;
    return 0;
}
