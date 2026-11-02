"""Linux Questa full manifest + actual CPU STR1 runner (Python >=3.6)."""
import argparse,json,subprocess,time,hashlib,os,signal
from pathlib import Path
R=Path(__file__).resolve().parents[2]
os.environ['MTI_VCO_MODE']='64'
p=argparse.ArgumentParser();p.add_argument('--out',required=True);p.add_argument('--fixture',required=True);p.add_argument('--uvm-library',required=True);p.add_argument('--reuse-library');p.add_argument('--samples',type=int,default=20000);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--quiesce-bypassed-fll',action='store_true');p.add_argument('--timeout',type=int,default=1800);a=p.parse_args()
out=Path(a.out).resolve();out.mkdir(parents=True,exist_ok=False);fixture=Path(a.fixture).resolve()
report={'passed':False,'commands':[],'scope':'full pulpissimo real CPU, real I2S pads, behavioral Macro','excluded_defines':['CV32E40P_TRACE_EXECUTION','TRACE_EXECUTION']}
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
 if a.reuse_library:
  import shutil
  shutil.copytree(str(Path(a.reuse_library)/'work'),str(out/'work'),ignore=shutil.ignore_patterns('_lock*'))
 else:run(['vlib','work'],'vlib')
 run(['vmap','work','work'],'vmap');run(['vmap','mtiUvm',a.uvm_library],'uvm')
 groups=json.loads((R/'soc/pulp_npu_v2/sim.json').read_text());hashes={}
 for i,g in enumerate(groups):
  base=R/'soc/pulp_npu_v2';files=[str((base/f).resolve()) for f in g['files']]
  for f in files:hashes[str(Path(f).relative_to(R))]=hashlib.sha256(Path(f).read_bytes()).hexdigest()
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
 run(['python3',str(R/'scripts/fullsoc/build_firmware.py'),'--fixture',str(fixture),'--out',str(out),'--samples',str(a.samples),'--stop-after',str(a.stop_after)],'firmware')
 run(['python3',str(R/'scripts/fullsoc/build_testbench.py'),'--out',str(out)],'testbench')
 run(['vlog','-64','-sv','-mfcu','-work','work',str(R/'tb/v1/models/abi2_cim_macro_model.sv'),str(out/'tb_kws_fullsoc_stream.sv')],'tb_compile')
 do='onerror {quit -code 1}; onbreak {quit -code 2}; '
 if a.quiesce_bypassed_fll:
  report['clock_model']='external pad bypass; unused behavioral FLL RET inputs held in retention'
  for fll in ['soc','per']:
   do+='force -freeze /tb_kws_fullsoc_stream/i_dut/i_clock_gen/i_fll_'+fll+'/RET 1; '
 do+='run -all; quit -code 0'
 text=run(['vsim','-64','-c','-t','1ps','-onfinish','exit','work.tb_kws_fullsoc_stream','+BOOTMODE=fastboot','+BINARY_SREC_PATH='+str(out/'firmware.srec'),'+FIXTURE='+str(fixture),'-do',do],'run',a.timeout)
 report['passed']='FULLSOC_STREAM_CPU_PASS' in text and '** Error:' not in text and '** Fatal:' not in text
except Exception as e:report['error']=str(e);print(str(e),flush=True)
finally:
 report['artifact_sha256']={str(p.relative_to(out)):hashlib.sha256(p.read_bytes()).hexdigest() for p in out.iterdir() if p.is_file() and p.suffix in ('.sv','.srec')};save();print('PASS',report['passed'],flush=True)

raise SystemExit(0 if report["passed"] else 1)
