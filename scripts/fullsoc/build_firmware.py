"""CPU model load, STR1 submit, golden ring checks, drain and ACK.
Only firmware/data is preloaded. All peripheral and shared-control writes
are executed by the real CPU, using a small auditable RV32I program.
"""
import argparse,json,re,struct,hashlib
from pathlib import Path
from rv32 import Asm
ROOT=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--fixture',required=True);p.add_argument('--out',required=True);p.add_argument('--samples',type=int,default=20000);p.add_argument('--stop-after',type=int,default=0);a=p.parse_args()
out=Path(a.out);out.mkdir(parents=True,exist_ok=True);fixture=Path(a.fixture)
h=(ROOT/'sw/include/kws_stream_soc_v1.h').read_text()
K={k:int(v,16) for k,v in re.findall(r'#define KWS_(\w+) UINT32_C\(0x([0-9a-fA-F]+)\)',h)}
sha=re.findall(r'#define KWS_MODEL_IMAGE_SHA256 "([0-9a-f]+)"',h)[-1]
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
for off,sel in [(0x18,21),(0x20,24),(0x28,22)]:put(0x1a121000+off,sel)
load_end=len(writes);d=[0]*32
for name,v in [('MAGIC',K['DESC_MAGIC']),('VERSION',K['STR1_SESSION_ABI_VERSION']),('BYTES',128),('MODEL',K['MODEL_ID']),('PROGRAM',K['PROGRAM_ID']),('GENERATION',1),('SAMPLE_RATE',16000),('RING_LO',RING),('RING_SLOTS',16),('CONTROL_LO',CTRL),('SAMPLE_LIMIT',0 if a.stop_after else a.samples),('I2S_CLKCFG',5)]:d[K['DESC_W_'+name]]=v
for i,v in enumerate(d):put(DESC+4*i,v)
for i in range(16):put(CTRL+4*i,1 if i<2 else 0)
for off,v in [('MODE',1),('INPUT_LO',0),('INPUT_HI',0),('OUTPUT_LO',0),('OUTPUT_HI',0),('INPUT_BYTES',0),('OUTPUT_CAPACITY',0),('TASK_ID',32),('RESOURCE_MASK',16),('FLAGS',1),('AUDIO_MODE',1),('AUDIO_DESC_LO',DESC),('AUDIO_DESC_HI',0),('AUDIO_DESC_BYTES',128)]:put(MB+K['MB_'+off],v)
setup_end=len(writes);gold=bytes(int(s,16) for s in (fixture/'pcm_fixture/logits.mem').read_text().split());goldaddr=(TABLE+len(writes)*8+63)&~63
s=Asm(ENTRY);checks=[]
def check_eq(r,val,why):
 code=len(checks)+1;checks.append({'failure_code':code,'condition':why});s.li(31,code);s.li(7,val);s.branch(r,7,'fail')
def readcheck(addr,val,why):s.li(5,addr);s.lw(6,5);check_eq(6,val,why)
def wr(addr,val):s.li(5,addr);s.li(6,val);s.sw(6,5);s.fence()
def stage(v):s.li(6,v);s.sw(6,27);s.fence()
def table(start,end):s.li(8,TABLE+start*8);s.li(9,TABLE+end*8);s.jump('write_table',1)
s.li(27,PROGRESS);stage(1)
readcheck(NPU+K['CSR_HW_PROFILE'],2,'N32M4 profile');readcheck(NPU+K['CSR_PRODUCT_VERSION'],0x30000,'V3 identity')
table(0,load_end);stage(2);
for off,sel in [(0x18,21),(0x20,24),(0x28,22)]:readcheck(0x1a121000+off,sel,'pad mux readback')
readcheck(NPU+K['CSR_GENERATION'],1,'model generation')
# Platform bootstrap: I2S core/peripheral gates reset closed. CPU owns the
# resource at reset and must clock it before supported/idle can synchronize.
wr(RM+0x400,1<<3)
s.label('clockwait');s.li(5,RM+0x40c);s.lw(6,5);s.andi(6,6,8);s.branch(6,0,'clockwait',0)
s.label('supportwait');s.li(5,RM+K['RM_SUPPORTED']);s.lw(6,5);s.andi(6,6,16);s.branch(6,0,'supportwait',0)
for idx,cmd in enumerate(['AUTHORIZE','OFFER']):
 wr(RM+K['RM_'+cmd],16);s.label('rmwait%d'%idx);s.li(5,RM+K['RM_CPU_RESULT']);s.lw(6,5);s.li(7,1);s.branch(6,7,'rmwait%d'%idx,0);check_eq(6,0,cmd+' completed')
table(load_end,setup_end);wr(MB+K['MB_COMMAND'],1);readcheck(MB+K['MB_SEQUENCE'],1,'task sequence')
s.li(20,CTRL);s.li(21,RING);s.li(22,goldaddr);s.li(23,0);s.li(26,MB);s.li(28,0);stage(3)
s.label('poll');s.lw(5,20,K['CTRL_PRODUCER']);s.fence();s.branch(23,5,'record')
s.lw(5,26,K['MB_STATUS']);s.andi(5,5,2);s.branch(5,0,'complete');s.jump('poll')
s.label('record');s.andi(5,23,15);s.slli(5,5,5);s.op(10,21,5)
for off,val,why in [(0,1,'record sequence'),(4,1,'record generation'),(28,0,'reserved word')]:s.lw(6,10,off);check_eq(6,val,why)
s.lw(6,10,8);s.addi(7,23,100);s.li(31,100);s.branch(6,7,'fail')
s.li(7,116);s.li(6,1);s.branch(23,7,'flag_ready',6);s.li(6,0);s.label('flag_ready');s.lw(5,10,12);s.li(31,101);s.branch(5,6,'fail')
for j in range(3):s.lw(5,10,16+4*j);s.lw(6,22,4*j);s.li(31,110+j);s.branch(5,6,'fail')
s.addi(22,22,12);s.addi(23,23,1);s.fence();s.sw(23,20,K['CTRL_CONSUMER']);s.sw(23,27,4)
if a.stop_after:
 s.li(7,a.stop_after);s.branch(23,7,'poll');s.li(6,1);s.sw(6,20,K['CTRL_STOP']);s.li(28,1);stage(4)
s.jump('poll');s.label('complete');s.fence();s.lw(5,20,K['CTRL_PRODUCER']);s.branch(23,5,'record')
for off,val,why in [('MB_COMPLETE_ERROR',0,'mailbox error'),('MB_COMPLETE_BYTES',0,'stream bytes'),('MB_COMPLETE_SEQUENCE',1,'complete sequence'),('MB_COMPLETE_ID',32,'complete id')]:s.lw(6,26,K[off]);check_eq(6,val,why)
for off,val,why in [('CTRL_STATUS',2,'STOPPED'),('CTRL_ERROR',0,'control error'),('CTRL_SAMPLES_HI',0,'sample count high')]:s.lw(6,20,K[off]);check_eq(6,val,why)
if not a.stop_after:
 s.lw(6,20,K['CTRL_SAMPLES']);check_eq(6,a.samples,'exact samples');check_eq(23,(a.samples-224)//160+1-100,'decisions')
else:check_eq(28,1,'CPU requested STOP')
s.lw(6,20,K['CTRL_I2S_SLOTS_HI']);check_eq(6,0,'slot count high')
s.lw(6,20,K['CTRL_I2S_SLOTS_LO']);s.sw(6,27,24)
s.lw(6,20,K['CTRL_SAMPLES']);s.sw(6,27,28)
readcheck(RM+K['RM_NPU_OWNED'],0,'resource release');readcheck(RM+K['RM_FAULT_MASK'],0,'no resource fault')
wr(MB+K['MB_ACK_SEQUENCE'],1);wr(MB+K['MB_COMMAND'],4);s.lw(6,26,K['MB_STATUS']);s.andi(6,6,3);check_eq(6,0,'mailbox idle')
stage(5);wr(0x1a1040a0,0x80000000);s.jump('hang')
s.label('fail');s.sw(5,27,12);s.sw(6,27,16);s.sw(7,27,20);s.sw(31,27,8);s.li(5,0x1a1040a0);s.li(6,0x80000000);s.op(6,6,31,6);s.sw(6,5);s.label('hang');s.jump('hang')
s.label('write_table');s.lw(10,8);s.lw(11,8,4);s.sw(11,10);s.addi(8,8,8);s.branch(8,9,'write_table');s.fence();s.emit(0x00008067,'ret')
code=s.finish();assert len(code)<32768
payload=b''.join(struct.pack('<II',*v) for v in writes)
def rec(kind,addr,data):
 body=bytes([len(data)+5])+struct.pack('>I',addr)+data;return 'S'+kind+(body+bytes([(~sum(body))&255])).hex().upper()
lines=[]
for addr,raw in [(ENTRY,code),(TABLE,payload),(goldaddr,gold)]:
 raw+=bytes((-len(raw))%8)
 for i in range(0,len(raw),16):lines.append(rec('3',addr+i,raw[i:i+16]))
lines.append(rec('7',ENTRY,b''));(out/'firmware.srec').write_text('\n'.join(lines)+'\n')
(out/'firmware.json').write_text(json.dumps({'entry':ENTRY,'samples':a.samples,'stop_after':a.stop_after,'writes':len(writes),'gold_address':goldaddr,'checks':checks,'listing':s.listing,'labels':s.labels,'fixture_sha256':{str(p.relative_to(fixture)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(fixture.rglob('*')) if p.is_file()}},indent=2))
print('Firmware:',len(code),'code bytes,',len(writes),'CPU writes')
