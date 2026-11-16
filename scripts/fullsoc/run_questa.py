"""Linux Questa full manifest + actual CPU STR1 runner (Python >=3.6)."""
import argparse,json,subprocess,time,hashlib,os,signal,shutil
from pathlib import Path
R=Path(__file__).resolve().parents[2]
os.environ['MTI_VCO_MODE']='64'
p=argparse.ArgumentParser();p.add_argument('--out',required=True);p.add_argument('--fixture',required=True);p.add_argument('--uvm-library',required=True);p.add_argument('--reuse-library');p.add_argument('--samples',type=int,default=20000);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--quiesce-bypassed-fll',action='store_true');p.add_argument('--timeout',type=int,default=1800);p.add_argument('--sessions',type=int,default=1);p.add_argument('--consumer-delay',type=int,default=0);p.add_argument('--gcc');p.add_argument('--bus-waits',action='store_true');p.add_argument('--reject-first',action='store_true');p.add_argument('--overflow-first',action='store_true');p.add_argument('--polling',action='store_true',help='C regression only: disable IRQ/WFI');p.add_argument('--irq-batch',type=int,default=10);p.add_argument('--irq-timeout',type=int,default=1228800);p.add_argument('--ring-slots',type=int,default=32);p.add_argument('--dynamic-clock',action='store_true');p.add_argument('--disable-per-gating',action='store_true');p.add_argument('--per-i2s',action='store_true');a=p.parse_args()
out=Path(a.out).resolve();out.mkdir(parents=True,exist_ok=False);fixture=Path(a.fixture).resolve()
report={'per_gating_enabled':not a.disable_per_gating and not a.per_i2s,'i2s_uses_sys':not a.per_i2s,'dynamic_clock':a.dynamic_clock,'notification_mode':('polling' if a.polling or not a.gcc else 'IRQ16 and WFI'),'overflow_first':a.overflow_first,'reject_first':a.reject_first,'bus_waits':a.bus_waits,'passed':False,'commands':[],'sessions':a.sessions,'consumer_delay':a.consumer_delay,'samples':a.samples,'stop_after':a.stop_after,'scope':'full pulpissimo real CPU, real I2S pads, behavioral Macro','excluded_defines':['CV32E40P_TRACE_EXECUTION','TRACE_EXECUTION']}
# Freeze validation inputs before generating firmware/TB; concurrent edits must
# not make a later checkout look like the source used by this particular run.
inputs=list((R/'scripts/fullsoc').glob('*.py'))+list((R/'sw/fullsoc').glob('*'))+[R/'sw/include/kws_stream_soc_v1.h',R/'tb/v1/soc/fullsoc/stream_monitors.svh',R/'tb/v1/soc/fullsoc/per_gate_monitors.svh',R/'soc/pulp_npu_v2/sim.json']
report['validation_input_sha256']={}
for f in inputs:
 if not f.is_file():continue
 relative=f.relative_to(R);dest=out/'validation_inputs'/relative;dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(str(f),str(dest))
 report['validation_input_sha256'][str(relative)]=hashlib.sha256(dest.read_bytes()).hexdigest()
def save():(out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
def run(cmd,name,timeout=240):
 t=time.time()
 with (out/(name+'.log')).open('w') as f:
  proc=subprocess.Popen(cmd,cwd=str(out),stdout=f,stderr=subprocess.STDOUT,start_new_session=True)
  try:rc=proc.wait(timeout=timeout)
  except subprocess.TimeoutExpired:os.killpg(proc.pid,signal.SIGTERM);proc.wait();rc=124
 report['commands'].append({'command':cmd,'returncode':rc,'seconds':time.time()-t,'log':name+'.log'});save();print(name,rc,flush=True)
 text=(out/(name+'.log')).read_text(errors='replace')
 if rc:raise RuntimeError(name+' rc='+str(rc)+' '+text[-1500:])
 return text
try:
 run(['vsim','-64','-c','-version'],'version')
 if (a.reject_first or a.overflow_first or a.polling) and not a.gcc: raise ValueError('Reject/recovery test requires C firmware')
 if a.bus_waits and a.reuse_library: raise ValueError('Bus wait overlay requires fresh compile')
 if a.reuse_library:
  shutil.copytree(str(Path(a.reuse_library)/'work'),str(out/'work'),ignore=shutil.ignore_patterns('_lock*'))
 else:run(['vlib','work'],'vlib')
 run(['vmap','work','work'],'vmap');run(['vmap','mtiUvm',a.uvm_library],'uvm')
 groups=json.loads((R/'soc/pulp_npu_v2/sim.json').read_text());hashes={}
 for i,g in enumerate(groups):
  base=R/'soc/pulp_npu_v2';files=[str((base/f).resolve()) for f in g['files']]
  for f in files:hashes[str(Path(f).relative_to(R))]=hashlib.sha256(Path(f).read_bytes()).hexdigest()
  if a.bus_waits:
   from axi_wait_overlay import insert_waits
   for j,f in enumerate(files):
    if f.endswith('/abi2_kws_pulp_adapter.sv'):
     overlay=out/'abi2_kws_pulp_adapter_wait.sv';overlay.write_text(insert_waits(Path(f).read_text()))
     files[j]=str(overlay);report['bus_wait_overlay_sha256']=hashlib.sha256(overlay.read_bytes()).hexdigest()
  if a.reuse_library:continue
  if g['file_type']=='vhdl':cmd=['vcom','-64','-2008','-work','work']+files
  else:
   cmd=['vlog','-64','-sv','-mfcu','-work','work']
   if any(f.endswith('/cv32e40p_wrapper.sv') for f in files):cmd+=['-timescale','1ns/1ps']
   for k,v in g['defines']:
    if k not in report['excluded_defines']:cmd+=['+define+'+k+('='+str(v) if v is not None else '')]
   cmd+=['+incdir+'+str((base/f).resolve()) for f in g['incdirs']]+files
  run(cmd,'group_%02d'%(i+1))
 if a.reuse_library:
  previous=json.loads((Path(a.reuse_library)/'report.json').read_text())
  if hashes!=previous.get('source_sha256'):raise RuntimeError('reused library source hashes differ')
 report['source_sha256']=hashes
 run(['python3',str(R/'scripts/fullsoc'/('build_firmware_c.py' if a.gcc else 'build_firmware.py')),'--fixture',str(fixture),'--out',str(out),'--samples',str(a.samples),'--stop-after',str(a.stop_after),'--sessions',str(a.sessions),'--consumer-delay',str(a.consumer_delay)]+(['--gcc',a.gcc,'--irq-batch',str(a.irq_batch),'--irq-timeout',str(a.irq_timeout),'--ring-slots',str(a.ring_slots)] if a.gcc else [])+(['--reject-first'] if a.reject_first else [])+(['--overflow-first'] if a.overflow_first else [])+(['--polling'] if a.polling else []),'firmware')
 run(['python3',str(R/'scripts/fullsoc/build_testbench.py'),'--out',str(out),'--samples',str(a.samples),'--sessions',str(a.sessions+int(a.reject_first)+int(a.overflow_first))]+(['--require-irq'] if a.gcc and not a.polling else [])+(['--dynamic-clock'] if a.dynamic_clock else [])+(['--disable-per-gating'] if a.disable_per_gating else [])+(['--per-i2s'] if a.per_i2s else []),'testbench')
 run(['vlog','-64','-sv','-mfcu','-work','work',str(R/'tb/v1/models/abi2_cim_macro_model.sv'),str(out/'tb_kws_fullsoc_stream.sv')],'tb_compile')
 do='onerror {quit -code 1}; onbreak {quit -code 2}; '
 if a.quiesce_bypassed_fll:
  report['clock_model']='external pad bypass; unused behavioral FLL RET inputs held in retention'
  for fll in ['soc','per']:
   do+='force -freeze /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_'+fll+'/RET 1; '
 do+='run -all; quit -code 0'
 text=run(['vsim','-64','-c','-t','1ps','-onfinish','exit','work.tb_kws_fullsoc_stream','+BOOTMODE=fastboot','+BINARY_SREC_PATH='+str(out/'firmware.srec'),'+FIXTURE='+str(fixture),'-do',do],'run',a.timeout)
 report['passed']='FULLSOC_PER_GATE_PASS' in text and 'FULLSOC_STREAM_CPU_PASS' in text and '** Error:' not in text and '** Fatal:' not in text
 if a.gcc and not a.polling:
  report['passed']=report['passed'] and 'FULLSOC_IRQ_PASS' in text
 if a.bus_waits:
  import re
  stalls=re.findall(r'FULLSOC_AXI_WAIT_CYCLES (\d+)',text);report['axi_wait_cycles']=[int(v) for v in stalls];report['passed']=report['passed'] and bool(stalls) and all(int(v)>0 for v in stalls)
except Exception as e:report['error']=str(e);print(str(e),flush=True)
finally:
 report['validation_inputs_unchanged']=all((R/k).is_file() and hashlib.sha256((R/k).read_bytes()).hexdigest()==v for k,v in report['validation_input_sha256'].items())
 if not report['validation_inputs_unchanged']:
  report['passed']=False;report['error']='Validation inputs changed during run; preserve artifacts and rerun with frozen sources'
 report['artifact_sha256']={str(p.relative_to(out)):hashlib.sha256(p.read_bytes()).hexdigest() for p in out.iterdir() if p.is_file() and p.suffix in ('.sv','.srec')};save();print('PASS',report['passed'],flush=True)

raise SystemExit(0 if report["passed"] else 1)
