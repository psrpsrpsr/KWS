"""CPU model load, STR1 submit, golden ring checks, drain and ACK.
Only firmware/data is preloaded. All peripheral and shared-control writes
are executed by the real CPU, using a small auditable RV32I program.
"""
import argparse,json,re,struct,hashlib
from pathlib import Path
from rv32 import Asm
ROOT=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--fixture',required=True);p.add_argument('--out',required=True);p.add_argument('--samples',type=int,default=20000);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--sessions',type=int,default=1);p.add_argument('--consumer-delay',type=int,default=0);p.add_argument('--flash',action='store_true');p.add_argument('--vq03-c-data',action='store_true',help='Emit VQ03/VQ04 load table and sparse expected records for the C firmware');p.add_argument('--profile',choices=('vq03','vq04'),default='vq03');a=p.parse_args()
out=Path(a.out);out.mkdir(parents=True,exist_ok=True);fixture=Path(a.fixture)
h=(ROOT/'sw/include/kws_stream_soc_v1.h').read_text()
K={k:int(v,16) for k,v in re.findall(r'#define KWS_(\w+) UINT32_C\(0x([0-9a-fA-F]+)\)',h)}
if K['STR1_SESSION_ABI_VERSION']!=0x00010002 or K['RECORD_BYTES']!=16:raise ValueError('Assembly acceptance requires compact STR1 1.2 bindings')
sha=re.findall(r'#define KWS_MODEL_IMAGE_SHA256 "([0-9a-f]+)"',h)[-1]
if a.vq03_c_data:
 profile=json.loads((ROOT/'spec/soc/kws_stream_soc_v1.json').read_text())['model_profiles'][a.profile]
 binding=json.loads((fixture/'quiet_pcm_manifest.json').read_text())['binding']
 sha=profile['MODEL_IMAGE_SHA256']
 if binding['image_sha256']!=sha or binding['schedule_sha256']!=profile['MODEL_SCHEDULE_SHA256']:
  raise ValueError('VQ03 fixture binding mismatch')
 K.update(profile)
NPU=0x10000000;MB=0x1a107800;RM=0x1a107000;DESC=0x1c010000;CTRL=DESC+128;RING=0x1c011000;PROGRESS=0x1c010100;TABLE=0x1c020000;ENTRY=0x1c008000
writes=[]
def put(addr,val):writes.append((addr,val&0xffffffff))
def csr(off,val):put(NPU+off,val)
def mem(name):return [int(s,16) for s in (fixture/'model'/name).read_text().split()]
w=[mem('weight_bank%d.mem'%i) for i in range(4)];pr=[mem('param_bank%d.mem'%i) for i in range(4)]
csr(0x800,1);csr(K['CSR_MODEL_CONTROL'],K['CSR_MODEL_BEGIN'])
for off,val in [(0x808,K['MODEL_ID']),(0x80c,2),(0x810,K['MODEL_PARAMETER_RECORDS']),(0x814,0),(0x828,15)]:csr(off,val)
for r in range(512):
 for b in range(4):
  for off,val in [(0x820,r*4+b),(0x824,w[b][r]),(0x82c,1)]:csr(off,val)
  if r*4+b<K['MODEL_PARAMETER_RECORDS']:
   csr(0x830,r*4+b)
   for j in range(4):csr(0x834+4*j,(pr[b][r]>>(32*j))&0xffffffff)
   csr(0x844,1)
csr(0x800,2)
for j in range(8):csr(K['CSR_IMAGE_SHA_BASE']+4*j,(int(sha,16)>>(32*j))&0xffffffff)
csr(K['CSR_MODEL_CONTROL'],K['CSR_MODEL_PUBLISH'])
# Padframe generated selections: pad2=SCK, pad3=WS, pad4=SD0.
for off,sel in [(0x18,21),(0x20,24),(0x28,22)]:put(0x1a121000+off+(32 if a.flash else 0),sel)
load_end=len(writes);d=[0]*32
for name,v in [('MAGIC',K['DESC_MAGIC']),('VERSION',K['STR1_SESSION_ABI_VERSION']),('BYTES',128),('MODEL',K['MODEL_ID']),('PROGRAM',K['PROGRAM_ID']),('GENERATION',1),('SAMPLE_RATE',16000),('RING_LO',RING),('RING_SLOTS',16),('CONTROL_LO',CTRL),('SAMPLE_LIMIT',0 if a.stop_after else a.samples),('I2S_CLKCFG',5)]:d[K['DESC_W_'+name]]=v
for i,v in enumerate(d):put(DESC+4*i,v)
for i in range(16):put(CTRL+4*i,1 if i<2 else 0)
for off,v in [('MODE',1),('INPUT_LO',0),('INPUT_HI',0),('OUTPUT_LO',0),('OUTPUT_HI',0),('INPUT_BYTES',0),('OUTPUT_CAPACITY',0),('TASK_ID',32),('RESOURCE_MASK',16),('FLAGS',1),('AUDIO_MODE',1),('AUDIO_DESC_LO',DESC),('AUDIO_DESC_HI',0),('AUDIO_DESC_BYTES',128)]:put(MB+K['MB_'+off],v)
def rec(kind,addr,data):
 body=bytes([len(data)+5])+struct.pack('>I',addr)+data;return 'S'+kind+(body+bytes([(~sum(body))&255])).hex().upper()
if a.vq03_c_data:
 counts=[int(x,16) for x in (fixture/'quiet_pcm_counts.mem').read_text().split()]
 if a.samples != counts[0]: raise ValueError('use complete VQ03 PCM stream')
 def words(kind): return [int(x,16) for x in (fixture/('quiet_pcm_'+kind+'.mem')).read_text().split()]
 frames,flags,logits=words('windows'),words('startup'),bytes(words('logits'))
 if len(frames)!=counts[3] or len(flags)!=len(frames) or len(logits)!=12*len(frames):
  raise ValueError('invalid sparse record counts')
 gold=b''.join(struct.pack('<II',frame,flag)+logits[12*i:12*i+12] for i,(frame,flag) in enumerate(zip(frames,flags)))
 goldaddr=(TABLE+len(writes)*8+63)&~63
 table=b''.join(struct.pack('<II',*pair) for pair in writes)
 lines=[rec('3',addr+i,data[i:i+16]) for addr,data in [(TABLE,table),(goldaddr,gold)] for i in range(0,len(data),16)]
 (out/'vq03_data.srec').write_text('\n'.join(lines)+'\n')
 (out/'fixture_config.h').write_text('\n'.join('#define FIXTURE_%s %du'%item for item in
  dict(VQ03=1,LOAD_END=load_end,WRITES=len(writes),GOLD=goldaddr,SAMPLES=a.samples,RECORDS=len(frames),
       SESSIONS=a.sessions,DELAY=0,STOP_AFTER=0,REJECT_FIRST=0,OVERFLOW_FIRST=0,POLLING=0,IRQ_BATCH=10,
       IRQ_TIMEOUT=1228800,RING_SLOTS=32).items())+'\n')
 raise SystemExit(0)
setup_end=len(writes);gold=bytes(int(s,16) for s in (fixture/'pcm_fixture/logits.mem').read_text().split());goldaddr=(TABLE+len(writes)*8+63)&~63
if a.sessions < 1 or a.consumer_delay < 0: raise ValueError('invalid sessions/delay')
expected_records=(a.samples-224)//160+1-100
if not 16224 <= a.samples <= 48000:
 raise ValueError('Current serial fixture monitor supports 16224..48000 samples')
if len(gold) < max(0,expected_records)*12:
 raise ValueError('Golden fixture is too short for requested sample count')
if len((fixture/'pcm_fixture/pcm.mem').read_text().split()) < a.samples:
 raise ValueError('PCM fixture is too short')
s=Asm(ENTRY);checks=[]
def check_eq(r,val,why):
 code=len(checks)+1;checks.append({'failure_code':code,'condition':why});s.li(31,code);s.li(7,val);s.branch(r,7,'fail')
def readcheck(addr,val,why):s.li(5,addr);s.lw(6,5);check_eq(6,val,why)
def wr(addr,val):s.li(5,addr);s.li(6,val);s.sw(6,5);s.fence()
def stage(v):s.li(6,v);s.sw(6,27);s.fence()
def table(start,end):s.li(8,TABLE+start*8);s.li(9,TABLE+end*8);s.jump('write_table',1)
s.li(27,PROGRESS);s.li(18,1);stage(1)
readcheck(NPU+K['CSR_HW_PROFILE'],2,'N32M4 profile');readcheck(NPU+K['CSR_PRODUCT_VERSION'],0x30000,'V3 identity')
readcheck(NPU+K['CSR_VERSION'],K['STR1_SESSION_ABI_VERSION'],'NPU compact session version')
readcheck(MB+K['MB_AUDIO_VERSION'],K['STR1_SESSION_ABI_VERSION'],'mailbox compact session version')
s.li(5,MB+K['MB_CAP']);s.lw(6,5);s.andi(6,6,K['MB_CAP_AUTONOMOUS']);check_eq(6,K['MB_CAP_AUTONOMOUS'],'mailbox autonomous capability')
table(0,load_end);stage(2);
for off,sel in [(0x18,21),(0x20,24),(0x28,22)]:readcheck(0x1a121000+off,sel,'pad mux readback')
readcheck(NPU+K['CSR_GENERATION'],1,'model generation')
# Platform bootstrap: I2S core/peripheral gates reset closed. CPU owns the
# resource at reset and must clock it before supported/idle can synchronize.
wr(RM+0x400,1<<3)
s.label('clockwait');s.li(5,RM+0x40c);s.lw(6,5);s.andi(6,6,8);s.branch(6,0,'clockwait',0)
s.label('supportwait');s.li(5,RM+K['RM_SUPPORTED']);s.lw(6,5);s.andi(6,6,16);s.branch(6,0,'supportwait',0)
s.li(5,MB+K['MB_AUDIO_CAP']);s.lw(6,5);s.andi(6,6,K['AUDIO_CAP_STREAM']);check_eq(6,K['AUDIO_CAP_STREAM'],'mailbox STREAM capability after I2S support')
s.label('session_begin')
def resource_command(cmd):
 wr(RM+K['RM_'+cmd],16);s.label('rmwait_'+cmd);s.li(5,RM+K['RM_CPU_RESULT']);s.lw(6,5);s.li(7,1);s.branch(6,7,'rmwait_'+cmd,0);check_eq(6,0,cmd+' completed')
i2s=RM+K['RM_RESOURCE_BASE']+4*K['RM_RESOURCE_STRIDE']
s.li(5,i2s+4);s.lw(6,5);s.andi(6,6,7);check_eq(6,2,'I2S idle and healthy')
readcheck(i2s+8,0,'I2S no guard');readcheck(i2s+12,0,'I2S no pending event')
resource_command('AUTHORIZE')
s.li(5,i2s+4);s.lw(6,5);s.andi(6,6,8);s.branch(6,0,'resource_ready')
s.li(5,i2s);s.lw(6,5);s.branch(6,0,'resource_cpu_owned')
resource_command('RECLAIM')
s.label('resource_cpu_owned');readcheck(i2s,1,'CPU owns before offer');resource_command('OFFER')
s.label('resource_ready');readcheck(i2s,0,'offered owner NONE')
s.li(5,i2s+4);s.lw(6,5);s.andi(6,6,15);check_eq(6,10,'offered idle resource')
s.li(5,MB+K['MB_DIAGNOSTIC']);s.lw(6,5);s.andi(6,6,K['MB_DIAG_AUDIO_READY']);check_eq(6,K['MB_DIAG_AUDIO_READY'],'STR1 model ready')
table(load_end,setup_end);s.li(5,CTRL+K['CTRL_TASK_SEQ']);s.sw(18,5);s.fence();wr(MB+K['MB_COMMAND'],1);s.li(5,MB+K['MB_SEQUENCE']);s.lw(6,5);s.li(31,120);s.branch(6,18,'fail')
s.li(20,CTRL);s.li(21,RING);s.li(22,goldaddr);s.li(23,0);s.li(26,MB);s.li(28,0);stage(3)
s.label('poll');s.lw(5,20,K['CTRL_PRODUCER']);s.fence();s.branch(23,5,'record')
s.lw(5,26,K['MB_STATUS']);s.andi(5,5,2);s.branch(5,0,'complete');s.jump('poll')
s.label('record')
s.lw(6,26,K['MB_SEQUENCE']);s.li(31,121);s.branch(6,18,'fail')
s.lw(6,20,K['CTRL_TASK_SEQ']);s.li(31,124);s.branch(6,18,'fail')
s.lw(6,20,K['CTRL_GENERATION']);check_eq(6,1,'control model generation')
s.andi(5,23,15);s.slli(5,5,4);s.op(10,21,5)
# Copy all four compact words before returning the slot. The metadata is
# validated independently from the three golden logit words.
for j in range(4):s.lw(11+j,10,4*j)
s.li(15,K['RECORD_FRAME_MASK']);s.op(6,14,15,7);s.addi(7,23,100);s.li(31,100);s.branch(6,7,'fail')
s.li(15,K['RECORD_STARTUP_MASK']);s.op(6,14,15,7)
s.li(5,116);s.li(7,K['RECORD_STARTUP_MASK']);s.branch(23,5,'flag_ready',6);s.li(7,0);s.label('flag_ready');s.li(31,101);s.branch(6,7,'fail')
for j in range(3):s.addi(6,11+j,0);s.lw(7,22,4*j);s.li(31,110+j);s.branch(6,7,'fail')
if a.consumer_delay:
 s.li(7,8);s.branch(23,7,'no_delay');s.li(17,a.consumer_delay);s.label('consume_delay');s.addi(17,17,-1);s.branch(17,0,'consume_delay')
 s.lw(6,20,K['CTRL_PRODUCER']);s.sw(6,27,40);s.addi(7,23,2);s.li(31,123);s.branch(6,7,'fail',6)
 s.label('no_delay')
s.addi(22,22,12);s.addi(23,23,1);s.fence();s.sw(23,20,K['CTRL_CONSUMER']);s.sw(23,27,4)
if a.stop_after:
 s.li(7,a.stop_after);s.branch(23,7,'poll');s.li(6,1);s.sw(6,20,K['CTRL_STOP']);s.li(28,1);stage(4)
s.jump('poll');s.label('complete');s.fence();s.lw(5,20,K['CTRL_PRODUCER']);s.branch(23,5,'record')
for off,val,why in [('MB_COMPLETE_ERROR',0,'mailbox error'),('MB_COMPLETE_BYTES',0,'stream bytes'),('MB_COMPLETE_ID',32,'complete id')]:s.lw(6,26,K[off]);check_eq(6,val,why)
s.lw(6,26,K['MB_COMPLETE_SEQUENCE']);s.li(31,122);s.branch(6,18,'fail')
for off,val,why in [('CTRL_STATUS',2,'STOPPED'),('CTRL_ERROR',0,'control error'),('CTRL_SAMPLES_HI',0,'sample count high')]:s.lw(6,20,K[off]);check_eq(6,val,why)
if not a.stop_after:
 s.lw(6,20,K['CTRL_SAMPLES']);check_eq(6,a.samples,'exact samples');check_eq(23,(a.samples-224)//160+1-100,'decisions')
else:check_eq(28,1,'CPU requested STOP')
s.lw(6,20,K['CTRL_I2S_SLOTS_HI']);check_eq(6,0,'slot count high')
s.lw(6,20,K['CTRL_I2S_SLOTS_LO']);s.sw(6,27,24)
s.lw(6,20,K['CTRL_SAMPLES']);s.sw(6,27,28)
readcheck(RM+K['RM_NPU_OWNED'],0,'resource release');readcheck(RM+K['RM_FAULT_MASK'],0,'no resource fault')
s.li(5,MB+K['MB_ACK_SEQUENCE']);s.sw(18,5);s.fence();wr(MB+K['MB_COMMAND'],4);s.lw(6,26,K['MB_STATUS']);s.andi(6,6,3);check_eq(6,0,'mailbox idle')
s.sw(18,27,32);s.fence();s.li(7,a.sessions);s.branch(18,7,'all_sessions_done',0);s.addi(18,18,1);s.jump('session_begin');s.label('all_sessions_done')
stage(5);wr(0x1a1040a0,0x80000000);s.jump('hang')
s.label('fail');s.sw(5,27,12);s.sw(6,27,16);s.sw(7,27,20);s.sw(31,27,8);s.li(5,0x1a1040a0);s.li(6,0x80000000);s.op(6,6,31,6);s.sw(6,5);s.label('hang');s.jump('hang')
s.label('write_table');s.lw(10,8);s.lw(11,8,4);s.sw(11,10);s.addi(8,8,8);s.branch(8,9,'write_table');s.fence();s.emit(0x00008067,'ret')
code=s.finish();assert len(code)<32768
payload=b''.join(struct.pack('<II',*v) for v in writes)
lines=[]
for addr,raw in [(ENTRY,code),(TABLE,payload),(goldaddr,gold)]:
 raw+=bytes((-len(raw))%8)
 for i in range(0,len(raw),16):lines.append(rec('3',addr+i,raw[i:i+16]))
lines.append(rec('7',ENTRY,b''));(out/'firmware.srec').write_text('\n'.join(lines)+'\n')
(out/'firmware.json').write_text(json.dumps({'sessions':a.sessions,'consumer_delay':a.consumer_delay,'entry':ENTRY,'samples':a.samples,'stop_after':a.stop_after,'load_end':load_end,'writes':len(writes),'gold_address':goldaddr,'session_abi_version':K['STR1_SESSION_ABI_VERSION'],'record_bytes':K['RECORD_BYTES'],'record_layout':{'logits':K['RECORD_LOGITS'],'meta':K['RECORD_META'],'frame_mask':K['RECORD_FRAME_MASK'],'startup_mask':K['RECORD_STARTUP_MASK']},'record_identity':'live mailbox ticket and immutable control header; compact slots have no identity words','golden_format':'12 signed INT8 logits per dense VB31 output; frame 100+ordinal, startup for first 116 outputs','checks':checks,'listing':s.listing,'labels':s.labels,'fixture_sha256':{str(p.relative_to(fixture)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(fixture.rglob('*')) if p.is_file()}},indent=2))
print('Firmware:',len(code),'code bytes,',len(writes),'CPU writes')
