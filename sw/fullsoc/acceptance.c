/* Bare-metal acceptance firmware. MMIO ownership belongs to the real CPU.
 * Model/golden data is preloaded as read-only fixture data by the boot loader.
 * The CPU performs every peripheral write and validates every result record.
 */
#include <stdint.h>
#include "kws_stream_soc_v1.h"
#include "fixture_config.h"
#ifdef FIXTURE_VQ03
#include "kws_command.h"
#endif
#ifdef FIXTURE_UART_CSV
#include "str1_uart_csv.h"
#endif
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
#ifdef FIXTURE_UART_CSV
#define UART_L2_BUFFER 0x1c018000u
#define UART_WAIT_BOUND 1048576u
static void uart_poll(str1_uart_csv *uart){
 int rc=str1_uart_csv_poll(uart);
 if(rc<0)fail(80,(uint32_t)rc,0);
}
static void uart_wait_for_slots(str1_uart_csv *uart,unsigned count){
 for(uint32_t n=0;n<UART_WAIT_BOUND;n++){
  if(str1_uart_csv_free_slots(uart)>=count)return;
  uart_poll(uart);
 }
 fail(81,str1_uart_csv_free_slots(uart),count);
}
static void uart_begin_test(str1_uart_csv *uart,uint32_t seq){
 uart_wait_for_slots(uart,2);
 int rc=str1_uart_csv_begin(uart,seq,rd(CTRL+KWS_CTRL_GENERATION));
 if(rc!=STR1_UART_CSV_OK)fail(82,(uint32_t)rc,0);
}
static void uart_enqueue_result(str1_uart_csv *uart,const uint32_t words[4],uint32_t meta){
 int8_t scores[STR1_UART_CSV_CLASSES];
 for(unsigned j=0;j<STR1_UART_CSV_CLASSES;j++){
  unsigned byte=(words[KWS_RECORD_LOGITS/4+j/4]>>(8*(j%4)))&255u;
  scores[j]=(int8_t)(byte<128u?(int)byte:(int)byte-256);
 }
 uart_wait_for_slots(uart,1);
 int rc=str1_uart_csv_try_record(uart,meta&KWS_RECORD_FRAME_MASK,!!(meta&KWS_RECORD_STARTUP_MASK),scores);
 if(rc!=STR1_UART_CSV_OK)fail(83,(uint32_t)rc,0);
}
static void uart_enqueue_command(str1_uart_csv *uart,uint32_t seq,uint32_t label,uint32_t frame){
 uart_wait_for_slots(uart,1);
 int rc=str1_uart_csv_try_command(uart,seq,label,frame);
 if(rc!=STR1_UART_CSV_OK)fail(87,(uint32_t)rc,0);
}
static void uart_flush_test(str1_uart_csv *uart){
 int rc=str1_uart_csv_finish(uart);
 if(rc<0)fail(84,(uint32_t)rc,0);
 for(uint32_t n=0;n<UART_WAIT_BOUND && uart->state!=STR1_UART_CSV_CLOSED;n++)uart_poll(uart);
 if(uart->state!=STR1_UART_CSV_CLOSED || uart->records_retired!=uart->records_queued ||
    uart->bytes_retired!=uart->bytes_queued)fail(85,uart->state,STR1_UART_CSV_CLOSED);
#if FIXTURE_WAKE_PATTERN != 5
 wr(PROGRESS+60,uart->high_water);
 wr(PROGRESS+64,uart->bytes_retired);
 wr(PROGRESS+68,uart->actual_baud);
#else
 wr(PROGRESS+72,uart->high_water);
 wr(PROGRESS+76,uart->actual_baud);
#endif
}
#ifdef FIXTURE_VQ03
static void uart_send_command_wake(str1_uart_csv *uart,const str1_uart_csv_config *cfg,
                                   uint32_t seq,uint32_t label,uint32_t frame,uint32_t *total_bytes){
 if(str1_uart_csv_init(uart,cfg)!=STR1_UART_CSV_OK)fail(91,label,frame);
 uart_wait_for_slots(uart,1);
 if(str1_uart_csv_try_command(uart,seq,label,frame)!=STR1_UART_CSV_OK)fail(83,label,frame);
 int rc=str1_uart_csv_finish(uart);
 if(rc<0)fail(84,(uint32_t)rc,0);
 for(uint32_t n=0;n<UART_WAIT_BOUND && uart->state!=STR1_UART_CSV_CLOSED;n++)uart_poll(uart);
 if(uart->state!=STR1_UART_CSV_CLOSED || uart->records_retired!=uart->records_queued ||
    uart->bytes_retired!=uart->bytes_queued)fail(85,uart->state,STR1_UART_CSV_CLOSED);
 *total_bytes+=uart->bytes_retired;
 /* Store UART telemetry in non-overlapping progress slots (72/76/80) when VQ03 uses 60/64/68 for cmd count/label/frame */
 wr(PROGRESS+72,uart->high_water);
 wr(PROGRESS+76,*total_bytes);
 wr(PROGRESS+80,uart->actual_baud);
}
#endif
#endif
#if FIXTURE_WAKE_PATTERN == 4
/* Sweep the CPU issue gap with adjacent RV32 loads. Keep instruction-fetch
 * stalls in the observed system; the monitor records the actual gate state. */
#define UART_READ_PAIR(gap) do {                                          \
 uint32_t a,b;                                                           \
 __asm__ volatile("lw %0,0(%2)\n.rept " #gap "\nnop\n.endr\nlw %1,0(%2)" \
   :"=&r"(a),"=&r"(b):"r"(0x1a1020a0u):"memory");                        \
 if(a || b)fail(90,a|b,0);                                               \
} while(0)
static void closing_sweep(void){
 UART_READ_PAIR(0);UART_READ_PAIR(1);UART_READ_PAIR(2);UART_READ_PAIR(3);
 UART_READ_PAIR(4);UART_READ_PAIR(5);UART_READ_PAIR(6);UART_READ_PAIR(7);
 UART_READ_PAIR(8);UART_READ_PAIR(9);UART_READ_PAIR(10);UART_READ_PAIR(12);
}
#endif
/* Keep the ISR short: acknowledge notification sources, then return to the
 * foreground ring drain. Records/producer are the authoritative work queue.
 * No BSS is needed: counters live in the acceptance progress block. */
void __attribute__((interrupt("machine"),aligned(256))) kws_irq_handler(void){
 uint32_t cause;
 __asm__ volatile("csrr %0,mcause":"=r"(cause));
 if(cause!=(0x80000000u|KWS_FC_IRQ_ID))fail(70,cause,0x80000000u|KWS_FC_IRQ_ID);
 uint32_t n=rd(NPU+KWS_CSR_IRQ_STATUS),m=rd(MB+KWS_MB_IRQ_STATUS);
 wr(NPU+KWS_CSR_IRQ_STATUS,n);wr(MB+KWS_MB_IRQ_STATUS,m);
 /* APB EU latches levels and may relatch before the peripheral W1C arrives.
  * Clear that copy after the sources. A newly asserted source relatches. */
 wr(KWS_FC_IRQ_CTRL_BASE+KWS_FC_IRQ_PENDING_CLEAR,KWS_FC_IRQ_MASK);
 wr(PROGRESS+44,rd(PROGRESS+44)+1);
 if(n&KWS_IRQ_STREAM_RESULT)wr(PROGRESS+52,rd(PROGRESS+52)+1);
 if(m)wr(PROGRESS+56,rd(PROGRESS+56)+1);
 if(rd(RM+0x014)&1)fail(73,rd(RM+0x304),rd(RM+0x300));
 if(rd(RM+KWS_RM_FAULT_MASK))fail(71,rd(RM+KWS_RM_FAULT_MASK),0);
}
static void irq_init(void){
 __asm__ volatile("csrci mstatus,8":::"memory");
 for(uint32_t off=44;off<=56;off+=4)wr(PROGRESS+off,0);
 __asm__ volatile("csrw mtvec,%0"::"r"((uint32_t)kws_irq_handler):"memory");
 wr(NPU+KWS_CSR_IRQ_STATUS,3);wr(MB+KWS_MB_IRQ_STATUS,3);
 wr(KWS_FC_IRQ_CTRL_BASE+KWS_FC_IRQ_PENDING_CLEAR,KWS_FC_IRQ_MASK);
 wr(NPU+KWS_CSR_IRQ_ENABLE,KWS_IRQ_STREAM_RESULT);wr(MB+KWS_MB_IRQ_ENABLE,3);
 wr(KWS_FC_IRQ_CTRL_BASE+KWS_FC_IRQ_MASK_SET,KWS_FC_IRQ_MASK);
 __asm__ volatile("csrs mie,%0"::"r"(KWS_FC_IRQ_MASK):"memory");
 __asm__ volatile("csrsi mstatus,8":::"memory");
}
static void await_work(uint32_t consumed,uint32_t completion_only){
 if(FIXTURE_POLLING)return;
 /* Disable global dispatch across check->WFI, but retain local mie enables.
  * CV32E40P wakes for locally enabled pending IRQ even with mstatus.MIE=0.
  * Thus an event in this interval either prevents sleep or wakes the core;
  * restoring MIE dispatches the ISR before the next foreground check. */
 __asm__ volatile("csrci mstatus,8":::"memory");
 fence();
 if(!(rd(MB+KWS_MB_STATUS)&2) && (completion_only || rd(CTRL+KWS_CTRL_PRODUCER)==consumed)){
  wr(PROGRESS+48,rd(PROGRESS+48)+1);
  __asm__ volatile("wfi":::"memory");
 }
 __asm__ volatile("csrsi mstatus,8":::"memory");
}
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
 check(NPU+KWS_CSR_VERSION,KWS_STR1_SESSION_ABI_VERSION,75);
 check(MB+KWS_MB_AUDIO_VERSION,KWS_STR1_SESSION_ABI_VERSION,76);
 if(!(rd(MB+KWS_MB_CAP)&KWS_MB_CAP_AUTONOMOUS))fail(77,rd(MB+KWS_MB_CAP),KWS_MB_CAP_AUTONOMOUS);
#ifdef FIXTURE_UART_CSV
 str1_uart_csv uart;
 static const str1_uart_csv_config uart_config={12288000u,STR1_UART_CSV_DEFAULT_ERROR_PPM,
   (uint8_t *)UART_L2_BUFFER,UART_L2_BUFFER,STR1_UART_CSV_MAX_SLOTS*STR1_UART_CSV_SLOT_BYTES,
   STR1_UART_CSV_MAX_SLOTS};
#if FIXTURE_WAKE_PATTERN
 uint32_t pending_scores[10][4], printed_bytes=0;
 if(str1_uart_csv_configure_pad()!=STR1_UART_CSV_OK)fail(92,0,57);
#else
 int uart_init_result=str1_uart_csv_init(&uart,&uart_config);
 if(uart_init_result!=STR1_UART_CSV_OK)fail(86,(uint32_t)uart_init_result,0);
 uart_wait_for_slots(&uart,2);
#endif
#endif
 table(0,FIXTURE_LOAD_END);wr(PROGRESS,2);check(NPU+KWS_CSR_GENERATION,1,3);
 wr(RM+0x400,8);while(!(rd(RM+0x40c)&8)){}while(!(rd(RM+KWS_RM_SUPPORTED)&16)){}
 /* The mailbox advertises available audio only after I2S support is live. */
 if(!(rd(MB+KWS_MB_AUDIO_CAP)&KWS_AUDIO_CAP_STREAM))fail(78,rd(MB+KWS_MB_AUDIO_CAP),KWS_AUDIO_CAP_STREAM);
 wr(NPU+KWS_CSR_IRQ_BATCH,FIXTURE_IRQ_BATCH);
 wr(NPU+KWS_CSR_IRQ_TIMEOUT,FIXTURE_IRQ_TIMEOUT);
 if(!FIXTURE_POLLING)irq_init();
 for(uint32_t seq=1;seq<=FIXTURE_SESSIONS+FIXTURE_REJECT_FIRST+FIXTURE_OVERFLOW_FIRST;seq++){
  uint32_t overflow=FIXTURE_OVERFLOW_FIRST && seq==1+FIXTURE_REJECT_FIRST;
  prepare_i2s();
  table(FIXTURE_LOAD_END,FIXTURE_WRITES);
  wr(0x1c010000+4*KWS_DESC_W_RING_SLOTS,FIXTURE_RING_SLOTS);wr(CTRL+KWS_CTRL_TASK_SEQ,seq);
#ifdef KWS_COMMAND_LIVE
  /* Continue listening until the session is explicitly stopped. */
  wr(0x1c010000+4*KWS_DESC_W_SAMPLE_LIMIT,0);
#else
  if(overflow)wr(0x1c010000+4*KWS_DESC_W_SAMPLE_LIMIT,0);
#endif
  if(FIXTURE_REJECT_FIRST && seq==1)wr(0x1c010000,0); /* intentionally bad descriptor magic */
  if(!(rd(MB+KWS_MB_DIAGNOSTIC)&KWS_MB_DIAG_AUDIO_READY))fail(79,rd(MB+KWS_MB_DIAGNOSTIC),KWS_MB_DIAG_AUDIO_READY);
  wr(MB+KWS_MB_COMMAND,1);
  if(FIXTURE_REJECT_FIRST && seq==1){
   while(!(rd(MB+KWS_MB_STATUS)&2))await_work(0,1);
   check(MB+KWS_MB_COMPLETE_ERROR,KWS_ERR_DESCRIPTOR,50);
   check(MB+KWS_MB_COMPLETE_SEQUENCE,seq,51);
   check(RM+KWS_RM_NPU_OWNED,0,52);check(RM+KWS_RM_FAULT_MASK,0,53);
   wr(MB+KWS_MB_ACK_SEQUENCE,seq);wr(MB+KWS_MB_COMMAND,4);
   if(rd(MB+KWS_MB_STATUS)&3)fail(54,rd(MB+KWS_MB_STATUS),0);
   wr(PROGRESS+36,KWS_ERR_DESCRIPTOR);wr(PROGRESS+32,seq);continue;
  }
  check(MB+KWS_MB_SEQUENCE,seq,6);wr(PROGRESS,3);
#if defined(FIXTURE_UART_CSV) && !FIXTURE_WAKE_PATTERN
  uart_begin_test(&uart,seq);
#endif
  uint32_t consumed=0,stop_sent=0;const uint32_t *gold=(const uint32_t *)FIXTURE_GOLD;
#ifdef FIXTURE_VQ03
  struct kws_command_state decoder;
  /* The FC data guard requires aligned word transactions, including stack
   * initialization. A compiler-generated byte memset trips the guard. */
  volatile struct kws_command_state *init = &decoder;
  init->seen=0; init->count=0; init->held=0; init->quiet=0;
  /* The first cue overwrites the sums. seen guards the previous frame. */
  wr(PROGRESS+60,0);
#endif
  for(;;){
#if defined(FIXTURE_UART_CSV) && !FIXTURE_WAKE_PATTERN
   uart_poll(&uart);
#endif
   uint32_t producer=rd(CTRL+KWS_CTRL_PRODUCER);fence();
   if(consumed==producer){
    if(rd(MB+KWS_MB_STATUS)&2){
     /* Completion can race the earlier producer read. Drain after acquiring
      * completion, just as the assembly acceptance program does. */
     fence();if(rd(CTRL+KWS_CTRL_PRODUCER)==consumed)break;
    }
#if defined(FIXTURE_UART_CSV) && !FIXTURE_WAKE_PATTERN
    if(uart.count || uart.dma_active)continue;
#endif
    await_work(consumed,0);continue;
   }
   if(producer-consumed>FIXTURE_RING_SLOTS)fail(62,producer,consumed);
#ifndef KWS_COMMAND_LIVE
   if(consumed>=FIXTURE_RECORDS)fail(62,producer,consumed);
#endif
   check(MB+KWS_MB_SEQUENCE,seq,10);
   check(CTRL+KWS_CTRL_GENERATION,1,11);check(CTRL+KWS_CTRL_TASK_SEQ,seq,14);
   uint32_t rec=RING+(consumed&(FIXTURE_RING_SLOTS-1))*KWS_RECORD_BYTES,words[4];
   for(uint32_t j=0;j<4;j++)words[j]=rd(rec+4*j);
   uint32_t meta=words[KWS_RECORD_META/4];
#ifdef FIXTURE_VQ03
   uint32_t frame=meta&KWS_RECORD_FRAME_MASK;
#ifndef KWS_COMMAND_LIVE
   const uint32_t *row = gold + consumed*5;
   if(frame!=row[0])fail(12,frame,row[0]);
   if(!!(meta&KWS_RECORD_STARTUP_MASK)!=row[1])fail(13,!!(meta&KWS_RECORD_STARTUP_MASK),row[1]);
#endif
   int32_t scores[12];
   for(uint32_t j=0;j<3;++j){
    uint32_t word=words[KWS_RECORD_LOGITS/4+j];
#ifndef KWS_COMMAND_LIVE
    if(word!=row[2+j])fail(20+j,word,row[2+j]);
#endif
    for(uint32_t k=0;k<4;++k)scores[4*j+k]=(int8_t)(word>>(8*k));
   }
   int label=kws_command_step_words(&decoder,frame,scores);
   if(label>=0){
    wr(PROGRESS+64,(uint32_t)label);wr(PROGRESS+68,frame);
    wr(PROGRESS+60,rd(PROGRESS+60)+1);
#if defined(FIXTURE_UART_CSV) && FIXTURE_WAKE_PATTERN == 5
    /* SCN-SOC-01: Wake gated PER on keyword confirmation, transmit CMD line over UART0, then re-close PER! */
    if(str1_uart_csv_init(&uart,&uart_config)!=STR1_UART_CSV_OK)fail(91,consumed,0);
    uart_enqueue_command(&uart,seq,(uint32_t)label,frame);
    uart_flush_test(&uart);
    printed_bytes+=uart.bytes_retired;
    wr(PROGRESS+80,printed_bytes);
#endif
   }
#else
   if((meta&KWS_RECORD_FRAME_MASK)!=100+consumed)fail(12,meta&KWS_RECORD_FRAME_MASK,100+consumed);
   if(!!(meta&KWS_RECORD_STARTUP_MASK)!=(consumed<116))fail(13,!!(meta&KWS_RECORD_STARTUP_MASK),consumed<116);
   for(uint32_t j=0;j<3;j++)if(words[KWS_RECORD_LOGITS/4+j]!=gold[consumed*3+j])fail(20+j,words[KWS_RECORD_LOGITS/4+j],gold[consumed*3+j]);
#endif
   if((FIXTURE_DELAY || overflow) && consumed==8){
    /* Deliberately withhold consumer until the ring-full terminal response.
     * Normal slow-consumer sessions use a bounded delay below ring capacity. */
    if(overflow){while(!(rd(MB+KWS_MB_STATUS)&2))await_work(consumed,1);}
    else {
     /* Deliberately mask CPU dispatch during the slow-consumer interval:
      * the hardware pending bit must survive and coalesce new records. */
     if(!FIXTURE_POLLING)__asm__ volatile("csrci mstatus,8":::"memory");
     for(volatile uint32_t wait=FIXTURE_DELAY;wait;--wait){}
     if(!FIXTURE_POLLING)__asm__ volatile("csrsi mstatus,8":::"memory");
    }
    uint32_t delayed_producer=rd(CTRL+KWS_CTRL_PRODUCER);
    wr(PROGRESS+40,delayed_producer);
    if(delayed_producer-consumed<2)fail(63,delayed_producer-consumed,2);
    if(overflow && delayed_producer-consumed!=FIXTURE_RING_SLOTS)fail(64,delayed_producer-consumed,FIXTURE_RING_SLOTS);
   }
   /* Release the copied and checked record before making its slot reusable. */
   fence();consumed++;wr(CTRL+KWS_CTRL_CONSUMER,consumed);wr(PROGRESS+4,consumed);
#if FIXTURE_WAKE_PATTERN == 1 || FIXTURE_WAKE_PATTERN == 4
   if(consumed==10){
#if FIXTURE_WAKE_PATTERN == 4
    closing_sweep();
#endif
    volatile uint32_t *status=(volatile uint32_t *)0x1a1020a0u;
    unsigned attempts=FIXTURE_WAKE_PATTERN==4 ? 256 : 1;
    for(unsigned trial=0;trial<attempts;trial++){
     uint32_t first=*status;
     for(unsigned delay=0;delay<(trial&7);delay++)__asm__ volatile("nop");
     if(first || (FIXTURE_WAKE_PATTERN==4 && *status))fail(90,first,0);
    }
   }
#elif FIXTURE_WAKE_PATTERN == 2 || FIXTURE_WAKE_PATTERN == 3
   if(consumed<=10 || (FIXTURE_WAKE_PATTERN==3 && consumed>20 && consumed<=30)){
    for(unsigned j=0;j<4;j++) pending_scores[(consumed-1)%10][j]=words[j];
    if(consumed%10==0){
     if(str1_uart_csv_init(&uart,&uart_config)!=STR1_UART_CSV_OK)fail(91,consumed,0);
     uart_begin_test(&uart,seq);
     for(unsigned k=0;k<10;k++)
      uart_enqueue_result(&uart,pending_scores[k],pending_scores[k][KWS_RECORD_META/4]);
     uart_flush_test(&uart);
     printed_bytes+=uart.bytes_retired;
     wr(PROGRESS+64,printed_bytes);
    }
   }
#elif defined(FIXTURE_UART_CSV) && FIXTURE_WAKE_PATTERN == 0
   uart_enqueue_result(&uart,words,meta);
#endif
   if(!overflow && FIXTURE_STOP_AFTER && consumed==FIXTURE_STOP_AFTER){
    wr(CTRL+KWS_CTRL_STOP,1);stop_sent=1;wr(PROGRESS,4);
   }
  }
  check(CTRL+KWS_CTRL_PRODUCER,consumed,25);
#ifndef KWS_COMMAND_LIVE
  if(overflow){if(consumed!=8+FIXTURE_RING_SLOTS)fail(26,consumed,8+FIXTURE_RING_SLOTS);}
  else if(FIXTURE_STOP_AFTER){
   if(!stop_sent || consumed<FIXTURE_STOP_AFTER)fail(26,consumed,FIXTURE_STOP_AFTER);
  }else if(consumed!=FIXTURE_RECORDS)fail(26,consumed,FIXTURE_RECORDS);
#endif
  uint32_t expected_error=overflow?KWS_ERR_RING_FULL:0;
  check(MB+KWS_MB_COMPLETE_ERROR,expected_error,30);check(MB+KWS_MB_COMPLETE_BYTES,0,31);
  check(MB+KWS_MB_COMPLETE_SEQUENCE,seq,32);check(MB+KWS_MB_COMPLETE_ID,32,33);
  check(CTRL+KWS_CTRL_STATUS,overflow?KWS_STATUS_FAILED:KWS_STATUS_STOPPED,34);check(CTRL+KWS_CTRL_ERROR,expected_error,35);
#ifndef KWS_COMMAND_LIVE
  if(!overflow && !FIXTURE_STOP_AFTER)check(CTRL+KWS_CTRL_SAMPLES,FIXTURE_SAMPLES,36);
  else if(rd(CTRL+KWS_CTRL_SAMPLES)>=FIXTURE_SAMPLES)fail(36,rd(CTRL+KWS_CTRL_SAMPLES),FIXTURE_SAMPLES-1);
#endif
  check(CTRL+KWS_CTRL_SAMPLES_HI,0,37);
  check(CTRL+KWS_CTRL_I2S_SLOTS_HI,0,38);wr(PROGRESS+24,rd(CTRL+KWS_CTRL_I2S_SLOTS_LO));wr(PROGRESS+28,rd(CTRL+KWS_CTRL_SAMPLES));
  check(RM+KWS_RM_NPU_OWNED,0,40);check(RM+KWS_RM_FAULT_MASK,0,41);
  wr(MB+KWS_MB_ACK_SEQUENCE,seq);wr(MB+KWS_MB_COMMAND,4);
  if(rd(MB+KWS_MB_STATUS)&3)fail(42,rd(MB+KWS_MB_STATUS),0);
  if(overflow)wr(PROGRESS+36,expected_error);
  wr(PROGRESS+32,seq);
 }
#if defined(FIXTURE_UART_CSV) && !FIXTURE_WAKE_PATTERN
 uart_flush_test(&uart);
#endif
 if(!FIXTURE_POLLING){
#ifndef KWS_COMMAND_LIVE
  if(!rd(PROGRESS+44)||!rd(PROGRESS+48)||!rd(PROGRESS+52)||!rd(PROGRESS+56))fail(72,rd(PROGRESS+44),1);
#endif
  __asm__ volatile("csrci mstatus,8":::"memory");
  wr(NPU+KWS_CSR_IRQ_ENABLE,0);wr(MB+KWS_MB_IRQ_ENABLE,0);
 }
 wr(PROGRESS,5);wr(0x1a1040a0,0x80000000u);for(;;)__asm__ volatile("nop");
}
