"""Build C acceptance with an explicit RISC-V GCC, preserving authenticated data."""
import argparse,json,subprocess,sys,hashlib
from pathlib import Path
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--fixture',required=True);p.add_argument('--out',required=True);p.add_argument('--samples',type=int,default=20000);p.add_argument('--sessions',type=int,default=1);p.add_argument('--consumer-delay',type=int,default=0);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--gcc',required=True);p.add_argument('--reject-first',action='store_true');p.add_argument('--overflow-first',action='store_true');p.add_argument('--polling',action='store_true',help='C regression only: disable IRQ/WFI');p.add_argument('--irq-batch',type=int,default=10);p.add_argument('--irq-timeout',type=int,default=1228800);p.add_argument('--ring-slots',type=int,default=32);a=p.parse_args()
if not (1 <= a.irq_batch < a.ring_slots and a.ring_slots in (16,32,64) and 0 <= a.irq_timeout < 2**32):raise ValueError('invalid batch/ring/timeout')
if a.overflow_first and a.samples<24000:raise ValueError('overflow-first requires at least 24000 samples of fixture budget')
if a.stop_after < 0 or a.stop_after > (a.samples-224)//160+1-100:raise ValueError('STOP must fit the fixture')
o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=True)
subprocess.check_call([sys.executable,str(R/'scripts/fullsoc/build_firmware.py'),'--fixture',a.fixture,'--out',str(o),'--samples',str(a.samples),'--sessions',str(a.sessions),'--stop-after',str(a.stop_after)])
m=json.loads((o/'firmware.json').read_text());data=[s for s in (o/'firmware.srec').read_text().splitlines() if s.startswith('S3') and int(s[4:12],16)>=0x1c020000]
# The assembly builder publishes only data-table boundaries, not C instructions.
(o/'fixture_config.h').write_text('\n'.join('#define FIXTURE_%s %du'%(k,v) for k,v in dict(LOAD_END=m['load_end'],WRITES=m['writes'],GOLD=m['gold_address'],SAMPLES=a.samples,RECORDS=(a.samples-224)//160+1-100,SESSIONS=a.sessions,DELAY=a.consumer_delay,STOP_AFTER=a.stop_after,REJECT_FIRST=int(a.reject_first),OVERFLOW_FIRST=int(a.overflow_first),POLLING=int(a.polling),IRQ_BATCH=a.irq_batch,IRQ_TIMEOUT=a.irq_timeout,RING_SLOTS=a.ring_slots).items())+'\n')
gcc=str(Path(a.gcc).resolve());objcopy=gcc[:-3]+'objcopy';objdump=gcc[:-3]+'objdump'
cmd=[gcc,'-march=rv32imc','-mabi=ilp32','-Os','-g','-ffreestanding','-fno-builtin','-msmall-data-limit=0','-nostdlib','-nostartfiles','-Wl,--no-relax','-T',str(R/'sw/fullsoc/link.ld'),'-I'+str(R/'sw/include'),'-I'+str(o),str(R/'sw/fullsoc/start.S'),str(R/'sw/fullsoc/acceptance.c'),'-o',str(o/'firmware.elf')]
subprocess.check_call(cmd);subprocess.check_call([objcopy,'-O','srec','--srec-forceS3',str(o/'firmware.elf'),str(o/'c_code.srec')])
code=(o/'c_code.srec').read_text().splitlines();ending=[s for s in code if s.startswith('S7')];assert len(ending)==1
(o/'firmware.srec').write_text('\n'.join([s for s in code if s.startswith('S3')]+data+ending)+'\n')
with (o/'firmware.dis').open('w') as f:subprocess.check_call([objdump,'-d',str(o/'firmware.elf')],stdout=f)
m['implementation']='C bare metal RV32IMC/ILP32; validation MMIO driver';m['compiler_command']=cmd;m['compiler_version']=subprocess.check_output([gcc,'--version']).decode();m['compiler_sha256']=hashlib.sha256(Path(gcc).read_bytes()).hexdigest()
# The assembly instructions were discarded. Do not label that listing or its
# failure codes as the executed C program; firmware.dis/ELF describe that code.
for key in ['checks','listing','labels']:m.pop(key,None)
m['data_generator']='build_firmware.py; only write table and integer golden retained'
m['firmware_srec_sha256']=hashlib.sha256((o/'firmware.srec').read_bytes()).hexdigest()
m['notification_mode']='polling' if a.polling else 'IRQ16 and WFI'
m.update(consumer_delay=a.consumer_delay,reject_first=a.reject_first,overflow_first=a.overflow_first)
m['firmware_source_sha256']={str(f.relative_to(R)):hashlib.sha256(f.read_bytes()).hexdigest() for f in [R/'sw/fullsoc/acceptance.c',R/'sw/fullsoc/start.S',R/'sw/fullsoc/link.ld',R/'sw/include/kws_stream_soc_v1.h']}
(o/'firmware.json').write_text(json.dumps(m,indent=2))
