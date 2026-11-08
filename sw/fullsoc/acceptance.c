/* Bare-metal acceptance firmware. MMIO ownership belongs to the real CPU.
 * Model/golden data is preloaded as read-only fixture data by the boot loader.
 * The CPU performs every peripheral write and validates every result record.
 */
#include <stdint.h>
#include "kws_stream_soc_v1.h"
#include "fixture_config.h"
#define NPU 0x10000000u
#define MB 0x1a107800u
#define RM 0x1a107000u
#define CTRL 0x1c010080u
#define RING 0x1c011000u
#define PROGRESS 0x1c010100u
static inline void fence(void){__asm__ volatile("fence iorw,iorw":::"memory");}
static inline uint32_t rd(uint32_t a){return *(volatile uint32_t *)a;}
static inline void wr(uint32_t a,uint32_t v){*(volatile uint32_t *)a=v;fence();}
__attribute__((noreturn)) static void fail(uint32_t code,uint32_t got,uint32_t want){
 wr(PROGRESS+16,got);wr(PROGRESS+20,want);wr(PROGRESS+8,code);
 wr(0x1a1040a0,0x80000000u|code);for(;;)__asm__ volatile("nop");
}
static void check(uint32_t a,uint32_t want,uint32_t code){uint32_t got=rd(a);if(got!=want)fail(code,got,want);}
static void table(uint32_t start,uint32_t end){
 const uint32_t *p=(const uint32_t *)0x1c020000u;
 for(uint32_t i=start;i<end;i++)wr(p[2*i],p[2*i+1]);
}
static void resource_command(uint32_t command){
 wr(RM+command,16);while(rd(RM+KWS_RM_CPU_RESULT)==1){}
 check(RM+KWS_RM_CPU_RESULT,0,5);
}
static void prepare_i2s(void){
 const uint32_t base=RM+KWS_RM_RESOURCE_BASE+4*KWS_RM_RESOURCE_STRIDE;
 uint32_t owner=rd(base),state=rd(base+4);
 if((state&7)!=2 || owner==2)fail(55,state,2);
 check(base+8,0,56);check(base+12,0,57);
 check(RM+KWS_RM_FAULT_MASK,0,58);
 resource_command(KWS_RM_AUTHORIZE);
 /* RELEASE keeps an idle resource offered. A second OFFER requires CPU
  * ownership and would be rejected. Follow kws_stream_prepare_i2s(). */
 if(!(state&8)){
  if(owner==0)resource_command(KWS_RM_RECLAIM);
  else if(owner!=1)fail(59,owner,1);
  resource_command(KWS_RM_OFFER);
 }
 check(base,0,60);
 if((rd(base+4)&15)!=10)fail(61,rd(base+4),10);
}
int main(void){
 wr(PROGRESS,1);check(NPU+KWS_CSR_HW_PROFILE,2,1);check(NPU+KWS_CSR_PRODUCT_VERSION,0x30000,2);
 table(0,FIXTURE_LOAD_END);wr(PROGRESS,2);check(NPU+KWS_CSR_GENERATION,1,3);
 wr(RM+0x400,8);while(!(rd(RM+0x40c)&8)){}while(!(rd(RM+KWS_RM_SUPPORTED)&16)){}
 for(uint32_t seq=1;seq<=FIXTURE_SESSIONS+FIXTURE_REJECT_FIRST+FIXTURE_OVERFLOW_FIRST;seq++){
  uint32_t overflow=FIXTURE_OVERFLOW_FIRST && seq==1+FIXTURE_REJECT_FIRST;
  prepare_i2s();
  table(FIXTURE_LOAD_END,FIXTURE_WRITES);wr(CTRL+KWS_CTRL_TASK_SEQ,seq);
  if(overflow)wr(0x1c010000+4*KWS_DESC_W_SAMPLE_LIMIT,0);
  if(FIXTURE_REJECT_FIRST && seq==1)wr(0x1c010000,0); /* intentionally bad descriptor magic */
  wr(MB+KWS_MB_COMMAND,1);
  if(FIXTURE_REJECT_FIRST && seq==1){
   while(!(rd(MB+KWS_MB_STATUS)&2)){}
   check(MB+KWS_MB_COMPLETE_ERROR,KWS_ERR_DESCRIPTOR,50);
   check(MB+KWS_MB_COMPLETE_SEQUENCE,seq,51);
   check(RM+KWS_RM_NPU_OWNED,0,52);check(RM+KWS_RM_FAULT_MASK,0,53);
   wr(MB+KWS_MB_ACK_SEQUENCE,seq);wr(MB+KWS_MB_COMMAND,4);
   if(rd(MB+KWS_MB_STATUS)&3)fail(54,rd(MB+KWS_MB_STATUS),0);
   wr(PROGRESS+36,KWS_ERR_DESCRIPTOR);wr(PROGRESS+32,seq);continue;
  }
  check(MB+KWS_MB_SEQUENCE,seq,6);wr(PROGRESS,3);
  uint32_t consumed=0,stop_sent=0;const uint32_t *gold=(const uint32_t *)FIXTURE_GOLD;
  for(;;){
   uint32_t producer=rd(CTRL+KWS_CTRL_PRODUCER);fence();
   if(consumed==producer){
    if(rd(MB+KWS_MB_STATUS)&2){
     /* Completion can race the earlier producer read. Drain after acquiring
      * completion, just as the assembly acceptance program does. */
     fence();if(rd(CTRL+KWS_CTRL_PRODUCER)==consumed)break;
    }
    continue;
   }
   if(producer-consumed>16 || consumed>=FIXTURE_RECORDS)fail(62,producer,consumed);
   uint32_t rec=RING+(consumed&15)*32;
   check(rec,seq,10);check(rec+4,1,11);check(rec+8,100+consumed,12);
   check(rec+12,consumed<116?1:0,13);check(rec+28,0,14);
   for(uint32_t j=0;j<3;j++)check(rec+16+4*j,gold[consumed*3+j],20+j);
   if((FIXTURE_DELAY || overflow) && consumed==8){
    /* Deliberately withhold consumer until the ring-full terminal response.
     * Normal slow-consumer sessions use a bounded delay below ring capacity. */
    if(overflow){while(!(rd(MB+KWS_MB_STATUS)&2)){}}
    else for(volatile uint32_t wait=FIXTURE_DELAY;wait;--wait){}
    uint32_t delayed_producer=rd(CTRL+KWS_CTRL_PRODUCER);
    wr(PROGRESS+40,delayed_producer);
    if(delayed_producer-consumed<2)fail(63,delayed_producer-consumed,2);
    if(overflow && delayed_producer-consumed!=16)fail(64,delayed_producer-consumed,16);
   }
   consumed++;wr(CTRL+KWS_CTRL_CONSUMER,consumed);wr(PROGRESS+4,consumed);
   if(!overflow && FIXTURE_STOP_AFTER && consumed==FIXTURE_STOP_AFTER){
    wr(CTRL+KWS_CTRL_STOP,1);stop_sent=1;wr(PROGRESS,4);
   }
  }
  check(CTRL+KWS_CTRL_PRODUCER,consumed,25);
  if(overflow){if(consumed!=24)fail(26,consumed,24);}
  else if(FIXTURE_STOP_AFTER){
   if(!stop_sent || consumed<FIXTURE_STOP_AFTER)fail(26,consumed,FIXTURE_STOP_AFTER);
  }else if(consumed!=FIXTURE_RECORDS)fail(26,consumed,FIXTURE_RECORDS);
  uint32_t expected_error=overflow?KWS_ERR_RING_FULL:0;
  check(MB+KWS_MB_COMPLETE_ERROR,expected_error,30);check(MB+KWS_MB_COMPLETE_BYTES,0,31);
  check(MB+KWS_MB_COMPLETE_SEQUENCE,seq,32);check(MB+KWS_MB_COMPLETE_ID,32,33);
  check(CTRL+KWS_CTRL_STATUS,overflow?KWS_STATUS_FAILED:KWS_STATUS_STOPPED,34);check(CTRL+KWS_CTRL_ERROR,expected_error,35);
  if(!overflow && !FIXTURE_STOP_AFTER)check(CTRL+KWS_CTRL_SAMPLES,FIXTURE_SAMPLES,36);
  else if(rd(CTRL+KWS_CTRL_SAMPLES)>=FIXTURE_SAMPLES)fail(36,rd(CTRL+KWS_CTRL_SAMPLES),FIXTURE_SAMPLES-1);
  check(CTRL+KWS_CTRL_SAMPLES_HI,0,37);
  check(CTRL+KWS_CTRL_I2S_SLOTS_HI,0,38);wr(PROGRESS+24,rd(CTRL+KWS_CTRL_I2S_SLOTS_LO));wr(PROGRESS+28,rd(CTRL+KWS_CTRL_SAMPLES));
  check(RM+KWS_RM_NPU_OWNED,0,40);check(RM+KWS_RM_FAULT_MASK,0,41);
  wr(MB+KWS_MB_ACK_SEQUENCE,seq);wr(MB+KWS_MB_COMMAND,4);
  if(rd(MB+KWS_MB_STATUS)&3)fail(42,rd(MB+KWS_MB_STATUS),0);
  if(overflow)wr(PROGRESS+36,expected_error);
  wr(PROGRESS+32,seq);
 }
 wr(PROGRESS,5);wr(0x1a1040a0,0x80000000u);for(;;)__asm__ volatile("nop");
}
