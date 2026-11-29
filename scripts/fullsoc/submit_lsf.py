"""Site-specific LSF submission; actual EDA runs only on a compute node."""
import argparse,subprocess,json,re
from pathlib import Path
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--name',required=True);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--host',default='asicskl33');p.add_argument('--reuse-library');p.add_argument('--samples',type=int,default=20000);p.add_argument('--timeout',type=int,default=3300);p.add_argument('--wall-minutes',type=int,default=60)
p.add_argument('--fixture',default=str(R/'build/kws_v3/stream_pcm_r2'));p.add_argument('--sessions',type=int,default=1);p.add_argument('--consumer-delay',type=int,default=0);p.add_argument('--gcc');p.add_argument('--bus-waits',action='store_true');p.add_argument('--reject-first',action='store_true');p.add_argument('--overflow-first',action='store_true');p.add_argument('--polling',action='store_true',help='C regression only: disable IRQ/WFI');p.add_argument('--irq-batch',type=int,default=10);p.add_argument('--irq-timeout',type=int,default=1228800);p.add_argument('--ring-slots',type=int,default=32);p.add_argument('--dynamic-clock',action='store_true');p.add_argument('--disable-per-gating',action='store_true');p.add_argument('--per-i2s',action='store_true')
p.add_argument('--uart-csv',action='store_true');p.add_argument('--coverage',action='store_true');p.add_argument('--boots',type=int,default=1);p.add_argument('--flash',action='store_true');p.add_argument('--wake-pattern',type=int,choices=range(1,5));a=p.parse_args()
if not re.fullmatch(r'[a-zA-Z0-9_-]+',a.name):raise ValueError('invalid output name')
out=R/'build'/a.name
if out.exists() or (R/'build'/(a.name+'_submission.json')).exists():raise ValueError('output/submission already exists')
if a.bus_waits and a.reuse_library:raise ValueError('bus waits require a fresh compile')
if (a.reject_first or a.overflow_first) and not a.gcc:raise ValueError('reject-first requires C firmware')
cmd=['bsub','-q','normal','-m',a.host,'-n','1','-R','rusage[mem=8192]','-W',str(a.wall_minutes),'-J',a.name,'-oo',str(R/'build'/(a.name+'_lsf.log')),'/bin/csh',str(R/'scripts/fullsoc/run_lsf.csh'),str(R),'--out',str(out),'--fixture',str(Path(a.fixture).resolve()),'--uvm-library','/apps/EDAs/mentor/questa/questasim2021.4_2p/questasim/uvm-1.2','--timeout',str(a.timeout),'--samples',str(a.samples),'--quiesce-bypassed-fll','--stop-after',str(a.stop_after),'--sessions',str(a.sessions),'--consumer-delay',str(a.consumer_delay)]
if a.gcc:cmd+=['--gcc',str(Path(a.gcc).resolve()),'--irq-batch',str(a.irq_batch),'--irq-timeout',str(a.irq_timeout),'--ring-slots',str(a.ring_slots)]
if a.dynamic_clock:cmd+=['--dynamic-clock']
if a.disable_per_gating:cmd+=['--disable-per-gating']
if a.per_i2s:cmd+=['--per-i2s']
if a.polling:cmd+=['--polling']
if a.bus_waits:cmd+=['--bus-waits']
if a.reject_first:cmd+=['--reject-first']
if a.overflow_first:cmd+=['--overflow-first']
if a.uart_csv:cmd+=['--uart-csv']
if a.coverage:cmd+=['--coverage']
if a.boots!=1:cmd+=['--boots',str(a.boots)]
if a.flash:cmd.append('--flash')
if a.wake_pattern:cmd+=['--wake-pattern',str(a.wake_pattern)]
if a.reuse_library:cmd+=['--reuse-library',str(Path(a.reuse_library).resolve())]
r=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,universal_newlines=True);print(r.stdout)
(R/'build'/(a.name+'_submission.json')).write_text(json.dumps({'command':cmd,'returncode':r.returncode,'response':r.stdout},indent=2))
raise SystemExit(r.returncode)
