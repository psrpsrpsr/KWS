#include "kws_soc_driver.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t weights[4][512], parameters[4][2048];
static unsigned weight_push,parameter_push,lut_push,begin,publish,sha_words;
static uint32_t words[32];
static uint32_t session_version=UINT32_C(0x00010001);
static int write_reg(void *ctx,uint32_t address,uint32_t value) {
    (void)ctx;
    if(address==0x810)assert(value==KWS_MODEL_PARAMETER_RECORDS);
    if(address==0x814)assert(value==KWS_MODEL_LUT_BYTES);
    if(address==0x82c)weight_push++;
    if(address==0x844)parameter_push++;
    if(address==0x850)lut_push++;
    if(address==KWS_CSR_MODEL_CONTROL) {
        if(value==KWS_CSR_MODEL_BEGIN)begin++;
        if(value==KWS_CSR_MODEL_PUBLISH)publish++;
    }
    if(address>=KWS_CSR_IMAGE_SHA_BASE&&address<KWS_CSR_IMAGE_SHA_BASE+32)sha_words++;
    return 0;
}
static int read_reg(void *ctx,uint32_t address,uint32_t *value) {
    (void)ctx;
    if(address==KWS_CSR_VERSION){*value=session_version;return 0;}
    assert(address==KWS_CSR_MODEL_STATUS||address==KWS_CSR_GENERATION);
    *value=address==KWS_CSR_MODEL_STATUS?1:2;return 0;
}
int main(void) {
    struct kws_model_image image={0};
    struct kws_reg_io io={0,write_reg,read_reg};uint32_t generation=0;
    struct kws_stream_config c={2,0x1c011000,16,0x1c010100,0,0,0,0};
    for(unsigned i=0;i<4;i++){image.weight_bank[i]=weights[i];image.parameter_bank[i]=parameters[i];}
    assert(KWS_MODEL_ID==UINT32_C(0x56423331)&&KWS_MODEL_LUT_BYTES==0);
    assert(kws_model_load(&io,&image,&generation)==-3 && !weight_push && !begin);
    session_version=KWS_STR1_SESSION_ABI_VERSION;
    assert(kws_model_load(&io,&image,&generation)==0&&generation==2);
    assert(weight_push==2048&&parameter_push==880&&lut_push==0);
    assert(begin==1&&publish==1&&sha_words==8);
    assert(kws_stream_descriptor(words,0x1c010000,&c)==0);
    assert(words[KWS_DESC_W_MODEL]==KWS_MODEL_ID&&words[KWS_DESC_W_PROGRAM]==KWS_PROGRAM_ID);
    assert(words[KWS_DESC_W_VERSION]==UINT32_C(0x00010002));
    /* Four compact slots fit exactly in this L2 interval; a 32B stride would
     * cross the interval. Ring base alignment remains 32B, not just 16B. */
    c.ring_address=UINT32_C(0x1c007fc0);c.ring_slots=4;
    assert(kws_stream_descriptor(words,0x1c010000,&c)==0);
    c.ring_address+=16;
    assert(kws_stream_descriptor(words,0x1c010000,&c)==-1);
    c.ring_address=UINT32_C(0x1c011000);c.ring_slots=16;
    for(unsigned hi=0;hi<256;hi++) for(unsigned lo=0;lo<2;lo++) {
        c.i2s_clkcfg=(hi<<24)|lo;
        assert((kws_stream_descriptor(words,0x1c010000,&c)==0)==(hi==0 || (hi==48 && lo==0)));
    }
    for(unsigned bit=0;bit<24;bit++) {
        c.i2s_clkcfg=UINT32_C(0x30000000)|(UINT32_C(1)<<bit);
        assert(kws_stream_descriptor(words,0x1c010000,&c)==-1);
    }
    uint32_t random=UINT32_C(0x20261105);
    for(unsigned i=0;i<100000;i++) {
        random=random*UINT32_C(1664525)+UINT32_C(1013904223);
        c.i2s_clkcfg=random;
        assert((kws_stream_descriptor(words,0x1c010000,&c)==0)==
               ((random>>24)==0 || random==UINT32_C(0x30000000)));
    }
    image.parameter_bank[0]=0;assert(kws_model_load(&io,&image,&generation)==-1);
    puts("PASS V3 loader: 2048 weight words, 880 parameters, NULL LUT, VB31 identity");
    return 0;
}
