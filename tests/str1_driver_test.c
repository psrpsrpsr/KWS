#include "kws_stream_host.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define BASE UINT32_C(0x1c010000)
#define DESC (BASE + 0x000)
#define CTRL (BASE + 0x100)
#define RING (BASE + 0x200)
#define OWNER (KWS_RM_RESOURCE_BASE + 4*KWS_RM_RESOURCE_STRIDE)
#define STATE (OWNER+4)

struct mock {
    uint32_t mb[32], rm[256], mem[1024];
    int locked, read_fail, start_reply_error, ack_reply_error, reject_start, resource_stall;
    unsigned starts, aborts, acks, release, acquire, writes, control_owned_writes;
    unsigned ring_reads, last_ring_release, consumer_writes;
    uint32_t pending_resource, memory_read_fail_at;
};
static struct mock m;
static struct kws_stream_host host;
static struct kws_stream_config cfg;
static unsigned checks;
#define CHECK(x) do { ++checks; assert(x); } while (0)
static uint32_t *mem_ptr(uint32_t address) {
    assert(address >= BASE && address < BASE + sizeof(m.mem) && !(address & 3));
    return &m.mem[(address-BASE)/4];
}
static int lock(void *v) {
    struct mock *p=v;
    if (p->locked) return -1;
    p->locked=1; return 0;
}
static void unlock(void *v) { struct mock *p=v; assert(p->locked); p->locked=0; }
static void barrier(void *v, enum kws_host_barrier b) {
    struct mock *p=v;
    assert(p->locked);
    if (b==KWS_HOST_RELEASE) ++p->release; else ++p->acquire;
}
static int mb_read(void *v, uint32_t offset, uint32_t *value) {
    struct mock *p=v; assert(p->locked && offset<sizeof(p->mb) && !(offset&3));
    if (p->read_fail) return -1;
    *value=p->mb[offset/4]; return 0;
}
static int mb_write(void *v, uint32_t offset, uint32_t value) {
    struct mock *p=v; assert(p->locked && offset<sizeof(p->mb) && !(offset&3));
    ++p->writes;
    if (offset==KWS_MB_COMMAND && value==KWS_MB_CMD_START) {
        ++p->starts;
        assert(p->release && p->mb[KWS_MB_FLAGS/4]==KWS_TASK_FLAG_STREAM);
        assert(p->mb[KWS_MB_RESOURCE_MASK/4]==KWS_I2S_RESOURCE_MASK);
        assert(p->mb[KWS_MB_AUDIO_MODE/4]==1 && p->mb[KWS_MB_AUDIO_DESC_BYTES/4]==128);
        assert(p->mb[KWS_MB_INPUT_LO/4]==0 && p->mb[KWS_MB_OUTPUT_LO/4]==0);
        assert(p->mb[KWS_MB_INPUT_BYTES/4]==0 && p->mb[KWS_MB_OUTPUT_CAPACITY/4]==0);
        assert(*mem_ptr(CTRL+KWS_CTRL_TASK_SEQ)==p->mb[KWS_MB_SEQUENCE/4]+1u);
        assert(*mem_ptr(DESC+4*KWS_DESC_W_VERSION)==KWS_ABI_VERSION);
        if (p->reject_start) { p->mb[KWS_MB_SUBMIT/4]=0x00070002; return -1; }
        ++p->mb[KWS_MB_SEQUENCE/4]; p->mb[KWS_MB_STATUS/4]=KWS_MB_STATUS_ACTIVE;
        p->mb[KWS_MB_SUBMIT/4]=KWS_MB_SUBMIT_ACCEPTED;
        *mem_ptr(CTRL+KWS_CTRL_STATUS)=KWS_STATUS_RUNNING;
        p->rm[OWNER/4]=2; p->rm[STATE/4]=0;
        if (p->start_reply_error) { p->read_fail=1; return -1; }
    } else if (offset==KWS_MB_COMMAND && value==KWS_MB_CMD_ABORT) {
        ++p->aborts; assert(p->mb[KWS_MB_STATUS/4]&KWS_MB_STATUS_ACTIVE);
    } else if (offset==KWS_MB_COMMAND && value==KWS_MB_CMD_ACK) {
        assert(p->mb[KWS_MB_ACK_SEQUENCE/4]==p->mb[KWS_MB_COMPLETE_SEQUENCE/4]);
        ++p->acks; p->mb[KWS_MB_STATUS/4]=0;
        if (p->ack_reply_error) return -1;
    } else p->mb[offset/4]=value;
    return 0;
}
static int rm_read(void *v, uint32_t offset, uint32_t *value) {
    struct mock *p=v; assert(p->locked && offset<sizeof(p->rm) && !(offset&3));
    *value=p->rm[offset/4]; return 0;
}
static int rm_write(void *v, uint32_t offset, uint32_t value) {
    struct mock *p=v; assert(p->locked);
    ++p->rm[KWS_RM_CPU_SEQUENCE/4]; p->rm[KWS_RM_CPU_RESULT/4]=0;
    if (p->resource_stall) {
        p->pending_resource=offset; p->rm[KWS_RM_CPU_RESULT/4]=1; return 0;
    }
    if (offset==KWS_RM_AUTHORIZE) p->rm[KWS_RM_AUTHORIZE/4]=value;
    else if (offset==KWS_RM_OFFER) { p->rm[OWNER/4]=0; p->rm[STATE/4]=10; }
    else if (offset==KWS_RM_RECLAIM) { p->rm[OWNER/4]=1; p->rm[STATE/4]=2; }
    else assert(0);
    return 0;
}
static int read_mem(void *v, uint32_t address, uint32_t *value) {
    struct mock *p=v; assert(p->locked);
    if (address==p->memory_read_fail_at) return -1;
    if (address>=RING && address<RING+cfg.ring_slots*KWS_RECORD_BYTES) {
        assert(p->acquire);
        ++p->ring_reads; p->last_ring_release=p->release;
    }
    *value=*mem_ptr(address); return 0;
}
static int write_mem(void *v, uint32_t address, uint32_t value) {
    struct mock *p=v; assert(p->locked);
    if (p->mb[KWS_MB_STATUS/4]&KWS_MB_STATUS_ACTIVE) {
        if (address>=CTRL+16 && address<CTRL+64) ++p->control_owned_writes;
        assert(address==CTRL+KWS_CTRL_CONSUMER || address==CTRL+KWS_CTRL_STOP);
    }
    if ((p->mb[KWS_MB_STATUS/4] & (KWS_MB_STATUS_ACTIVE | KWS_MB_STATUS_COMPLETION)) &&
        address==CTRL+KWS_CTRL_CONSUMER && value!=*mem_ptr(address)) {
        assert(p->ring_reads>=4 && p->release>p->last_ring_release);
        ++p->consumer_writes;
    }
    *mem_ptr(address)=value; return 0;
}
static void initialize(void) {
    memset(&m,0,sizeof(m)); memset(&host,0,sizeof(host)); memset(&cfg,0,sizeof(cfg));
    host.mailbox.context=&m; host.mailbox.read32=mb_read; host.mailbox.write32=mb_write;
    host.resources.context=&m; host.resources.read32=rm_read; host.resources.write32=rm_write;
    host.context=&m; host.read_l2=read_mem; host.write_l2=write_mem; host.barrier=barrier;
    host.try_lock=lock; host.unlock=unlock; host.shared_l2_uncached_or_coherent=1;
    m.mb[KWS_MB_AUDIO_VERSION/4]=KWS_ABI_VERSION;
    m.mb[KWS_MB_CAP/4]=KWS_MB_CAP_AUTONOMOUS; /* STR1-only has no finite backend bit. */
    m.mb[KWS_MB_AUDIO_CAP/4]=KWS_AUDIO_CAP_STREAM;
    /* Finite backend_ready bit4 deliberately zero: STR1 must still start. */
    m.mb[KWS_MB_DIAGNOSTIC/4]=KWS_MB_DIAG_AUDIO_READY;
    m.rm[KWS_RM_PRESENT/4]=m.rm[KWS_RM_SUPPORTED/4]=0x11;
    m.rm[KWS_RM_AUTHORIZE/4]=1; m.rm[OWNER/4]=1; m.rm[STATE/4]=2;
    cfg.generation=7; cfg.ring_address=RING; cfg.ring_slots=4; cfg.control_address=CTRL;
    cfg.pcm_format=KWS_PCM_S16_HIGH; cfg.channel=1; cfg.i2s_clkcfg=0x10203;
}
static void publish(struct kws_stream_session *s, uint32_t number) {
    uint32_t *p=mem_ptr(RING+(number&(cfg.ring_slots-1))*KWS_RECORD_BYTES);
    (void)s;
    p[0]=0x7f00ff80; p[1]=0x04030201; p[2]=0xfcfdfeff;
    p[3]=((number+101u)&UINT32_C(0x7fffffff)) | (number==0?UINT32_C(0x80000000):0);
    *mem_ptr(CTRL+KWS_CTRL_PRODUCER)=number+1u;
}
static void complete(struct kws_stream_session *s, uint32_t error, uint32_t status) {
    m.mb[KWS_MB_STATUS/4]=KWS_MB_STATUS_COMPLETION | (error ? KWS_MB_STATUS_ERROR : 0);
    m.mb[KWS_MB_COMPLETE_SEQUENCE/4]=s->task_sequence;
    m.mb[KWS_MB_COMPLETE_ID/4]=s->task_id; m.mb[KWS_MB_COMPLETE_ERROR/4]=error;
    m.mb[KWS_MB_COMPLETE_BYTES/4]=0; m.rm[OWNER/4]=0; m.rm[STATE/4]=2;
    *mem_ptr(CTRL+KWS_CTRL_STATUS)=status;
    *mem_ptr(CTRL+KWS_CTRL_ERROR)=error;
    *mem_ptr(CTRL+KWS_CTRL_SAMPLES)=0x12345678;
    *mem_ptr(CTRL+KWS_CTRL_SAMPLES_HI)=3;
    *mem_ptr(CTRL+KWS_CTRL_I2S_SLOTS_LO)=0x87654321;
    *mem_ptr(CTRL+KWS_CTRL_I2S_SLOTS_HI)=6;
}

static void normal_flow(void) {
    struct kws_stream_session s={0}; struct kws_stream_record r; struct kws_stream_completion c;
    initialize();
    CHECK(kws_stream_prepare_i2s(&host,5)==0);
    CHECK(m.rm[KWS_RM_AUTHORIZE/4]==0x11 && m.rm[KWS_RM_CPU_SEQUENCE/4]==2);
    CHECK(kws_stream_submit(&s,&host,DESC,99,&cfg)==0);
    CHECK(s.task_sequence==1 && s.phase==KWS_SESSION_ACTIVE && !m.locked);
    CHECK(kws_stream_pop(&s,&r)==0);
    publish(&s,0);
    CHECK(kws_stream_pop(&s,&r)==1 && r.window_end==101 && r.flags==1);
    CHECK(r.task_sequence==s.task_sequence && r.generation==cfg.generation && m.ring_reads==4);
    CHECK(r.logits[0]==-128 && r.logits[1]==-1 && r.logits[2]==0 && r.logits[3]==127);
    CHECK(r.logits[8]==-1 && r.logits[11]==-4 && s.consumer==1);
    CHECK(kws_stream_stop(&s)==0 && *mem_ptr(CTRL+KWS_CTRL_STOP)==1);
    CHECK(kws_stream_wait(&s,3,&c)==KWS_HOST_TIMEOUT && s.phase==KWS_SESSION_ACTIVE);
    publish(&s,1); complete(&s,0,KWS_STATUS_STOPPED);
    CHECK(kws_stream_poll(&s,&c)==1 && c.control_valid && c.error==0);
    CHECK(c.samples==UINT64_C(0x312345678) && c.retired_i2s_slots==UINT64_C(0x687654321));
    CHECK(kws_stream_ack(&s)==KWS_HOST_BUSY && m.acks==0);
    CHECK(kws_stream_pop(&s,&r)==1 && s.consumer==2);
    CHECK(kws_stream_ack(&s)==0 && s.phase==KWS_SESSION_IDLE && m.acks==1);
    CHECK(m.control_owned_writes==0 && m.acquire>=3 && !m.locked);
    /* RELEASE left owner=0; prepare reclaims, then offers the next task. */
    CHECK(kws_stream_prepare_i2s(&host,5)==0 && m.rm[KWS_RM_CPU_SEQUENCE/4]==4);
    CHECK(kws_stream_submit(&s,&host,DESC,100,&cfg)==0 && s.task_sequence==2);
    /* Reusing a ring does not publish its old physical bytes in a new task. */
    CHECK(kws_stream_pop(&s,&r)==0 && s.consumer==0 && m.ring_reads==8);
    CHECK(kws_stream_abort(&s)==0 && m.aborts==1);
    complete(&s,KWS_MB_ERR_ABORTED,KWS_STATUS_ABORTED);
    *mem_ptr(CTRL+KWS_CTRL_ERROR)=KWS_ERR_ABORTED;
    CHECK(kws_stream_poll(&s,&c)==1 && !c.control_valid && c.error==KWS_MB_ERR_ABORTED);
    CHECK(kws_stream_ack(&s)==0 && m.acks==2);
}
static void validation_and_ownership(void) {
    struct kws_stream_session s={0}; struct kws_stream_record r; struct kws_stream_completion c;
    initialize(); host.shared_l2_uncached_or_coherent=0;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_ARGUMENT && !m.starts);
    host.shared_l2_uncached_or_coherent=1; m.locked=1;
    CHECK(kws_stream_prepare_i2s(&host,5)==KWS_HOST_BUSY); m.locked=0;
    CHECK(kws_stream_prepare_i2s(&host,5)==0);
    cfg.ring_slots=3; CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_ARGUMENT);
    cfg.ring_slots=4; m.mb[KWS_MB_AUDIO_CAP/4]=1;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_UNSUPPORTED && !m.starts);
    m.mb[KWS_MB_AUDIO_CAP/4]=KWS_AUDIO_CAP_STREAM;
    m.mb[KWS_MB_AUDIO_VERSION/4]=UINT32_C(0x00010001);
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_UNSUPPORTED && !m.starts);
    m.mb[KWS_MB_AUDIO_VERSION/4]=KWS_STR1_SESSION_ABI_VERSION;
    m.mb[KWS_MB_AUDIO_CAP/4]=2; m.mb[KWS_MB_DIAGNOSTIC/4]=0;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_BUSY && !m.starts);
    m.mb[KWS_MB_DIAGNOSTIC/4]=KWS_MB_DIAG_AUDIO_READY;
    m.mb[KWS_MB_STATUS/4]=KWS_MB_STATUS_COMPLETION;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_BUSY && !m.acks);
    m.mb[KWS_MB_STATUS/4]=0;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==0);
    publish(&s,0); *mem_ptr(CTRL+KWS_CTRL_GENERATION)=cfg.generation+1;
    CHECK(kws_stream_pop(&s,&r)==KWS_HOST_PROTOCOL && s.consumer==0);
    *mem_ptr(CTRL+KWS_CTRL_GENERATION)=cfg.generation;
    *mem_ptr(CTRL+KWS_CTRL_TASK_SEQ)=s.task_sequence+1;
    CHECK(kws_stream_pop(&s,&r)==KWS_HOST_PROTOCOL && s.consumer==0);
    *mem_ptr(CTRL+KWS_CTRL_TASK_SEQ)=s.task_sequence; *mem_ptr(CTRL+KWS_CTRL_PRODUCER)=5;
    CHECK(kws_stream_pop(&s,&r)==KWS_HOST_PROTOCOL && s.consumer==0);
    *mem_ptr(CTRL+KWS_CTRL_PRODUCER)=1;
    CHECK(kws_stream_pop(&s,&r)==1);
    ++m.mb[KWS_MB_SEQUENCE/4];
    CHECK(kws_stream_stop(&s)==KWS_HOST_PROTOCOL);
    CHECK(kws_stream_abort(&s)==KWS_HOST_PROTOCOL && !m.aborts);
    --m.mb[KWS_MB_SEQUENCE/4]; complete(&s,0,KWS_STATUS_RUNNING);
    CHECK(kws_stream_poll(&s,&c)==KWS_HOST_PROTOCOL);
    complete(&s,KWS_ERR_AXI,KWS_STATUS_RUNNING);
    CHECK(kws_stream_poll(&s,&c)==1 && !c.control_valid && c.error==KWS_ERR_AXI);
    /* A final burst can write status before a later beat/B fails. Even valid
     * identity and a terminal status cannot make those counters trustworthy. */
    complete(&s,KWS_ERR_AXI,KWS_STATUS_STOPPED);
    CHECK(kws_stream_poll(&s,&c)==1 && !c.control_valid && !c.samples && !c.retired_i2s_slots);
    complete(&s,KWS_MB_ERR_ABORTED,KWS_STATUS_ABORTED);
    CHECK(kws_stream_poll(&s,&c)==1 && !c.control_valid && c.error==KWS_MB_ERR_ABORTED);
    complete(&s,KWS_MB_ERR_SOC_FAULT,KWS_STATUS_FAILED);
    CHECK(kws_stream_poll(&s,&c)==1 && !c.control_valid && c.error==KWS_MB_ERR_SOC_FAULT);
    CHECK(kws_stream_ack(&s)==0);
    CHECK(kws_stream_prepare_i2s(&host,5)==0);
    CHECK(kws_stream_submit(&s,&host,DESC,4,&cfg)==0);
    publish(&s,0); complete(&s,KWS_ERR_PROTOCOL,KWS_STATUS_FAILED);
    CHECK(kws_stream_poll(&s,&c)==1);
    CHECK(kws_stream_ack(&s)==KWS_HOST_BUSY);
    CHECK(kws_stream_discard_and_ack(&s)==0 && s.phase==KWS_SESSION_IDLE);
}
static void compact_record_boundaries(void) {
    struct kws_stream_session s={0}; struct kws_stream_record r;
    static const int8_t expected[12]={-128,-1,0,127,1,2,3,4,-1,-2,-3,-4};
    initialize();
    CHECK(KWS_RECORD_BYTES==16 && KWS_RECORD_LOGITS==0 && KWS_RECORD_META==12);
    CHECK(KWS_STR1_SESSION_ABI_VERSION==UINT32_C(0x00010002));
    CHECK(kws_stream_prepare_i2s(&host,5)==0);
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==0);
    publish(&s,0); *mem_ptr(RING+12)=UINT32_C(0xffffffff);
    m.memory_read_fail_at=RING+12;
    CHECK(kws_stream_pop(&s,&r)==KWS_HOST_IO && s.consumer==0 && !m.consumer_writes);
    CHECK(m.ring_reads==3);
    m.memory_read_fail_at=0;
    CHECK(kws_stream_pop(&s,&r)==1 && r.window_end==UINT32_C(0x7fffffff) && r.flags==1);
    CHECK(!memcmp(r.logits,expected,sizeof(expected)) && m.ring_reads==7);
    publish(&s,1); *mem_ptr(RING+16+12)=0;
    CHECK(kws_stream_pop(&s,&r)==1 && r.window_end==0 && r.flags==0);
    publish(&s,2); *mem_ptr(RING+32+12)=UINT32_C(0x80000000);
    CHECK(kws_stream_pop(&s,&r)==1 && r.window_end==0 && r.flags==1);
    CHECK(m.consumer_writes==3);
}
static void ambiguous_start_and_wrap(void) {
    struct kws_stream_session s={0}; struct kws_stream_record r; struct kws_stream_completion c;
    initialize(); CHECK(kws_stream_prepare_i2s(&host,5)==0);
    m.reject_start=1;
    CHECK(kws_stream_submit(&s,&host,DESC,1,&cfg)==KWS_HOST_REJECTED && s.phase==KWS_SESSION_IDLE);
    CHECK(m.mb[KWS_MB_SEQUENCE/4]==0 && !m.locked);
    m.reject_start=0; m.start_reply_error=1; m.mb[KWS_MB_SEQUENCE/4]=UINT32_MAX;
    CHECK(kws_stream_submit(&s,&host,DESC,2,&cfg)==KWS_HOST_UNCERTAIN);
    CHECK(s.phase==KWS_SESSION_UNCERTAIN && s.task_sequence==0 && m.starts==2);
    m.read_fail=0; m.start_reply_error=0;
    CHECK(kws_stream_resolve_submit(&s)==0 && m.starts==2);
    s.consumer=UINT32_MAX; *mem_ptr(CTRL+KWS_CTRL_CONSUMER)=UINT32_MAX;
    publish(&s,UINT32_MAX);
    CHECK(kws_stream_pop(&s,&r)==1 && s.consumer==0);
    CHECK(*mem_ptr(CTRL+KWS_CTRL_CONSUMER)==0);
    complete(&s,0,KWS_STATUS_STOPPED);
    CHECK(kws_stream_poll(&s,&c)==1 && c.task_sequence==0);
    m.ack_reply_error=1;
    CHECK(kws_stream_ack(&s)==KWS_HOST_IO && s.phase==KWS_SESSION_COMPLETE);
    CHECK(kws_stream_ack(&s)==0 && s.phase==KWS_SESSION_IDLE && m.acks==1);
}
static void resource_failures(void) {
    struct kws_stream_session s={0}; struct kws_stream_completion c;
    initialize(); m.rm[KWS_RM_FAULT_MASK/4]=0x10;
    CHECK(kws_stream_prepare_i2s(&host,3)==KWS_HOST_RESOURCE);
    CHECK(m.rm[KWS_RM_CPU_SEQUENCE/4]==0 && !m.locked);
    m.rm[KWS_RM_FAULT_MASK/4]=0; m.resource_stall=1;
    CHECK(kws_stream_prepare_i2s(&host,3)==KWS_HOST_TIMEOUT);
    CHECK(m.rm[KWS_RM_CPU_SEQUENCE/4]==1 && m.rm[KWS_RM_CPU_RESULT/4]==1);
    CHECK(kws_stream_prepare_i2s(&host,3)==KWS_HOST_BUSY && m.rm[KWS_RM_CPU_SEQUENCE/4]==1);
    initialize(); CHECK(kws_stream_prepare_i2s(&host,5)==0);
    CHECK(kws_stream_submit(&s,&host,DESC,3,&cfg)==0);
    m.resource_stall=1;
    CHECK(kws_stream_reclaim(&s,4)==KWS_HOST_TIMEOUT && s.phase==KWS_SESSION_ACTIVE);
    CHECK(kws_stream_poll(&s,&c)==0 && m.acks==0);
    CHECK(kws_stream_reclaim(&s,4)==KWS_HOST_BUSY);
    CHECK(!m.locked);
}
int main(void) {
    normal_flow(); validation_and_ownership(); compact_record_boundaries();
    ambiguous_start_and_wrap(); resource_failures();
    printf("PASS STR1 host driver: %u checks\n",checks);
    return 0;
}
