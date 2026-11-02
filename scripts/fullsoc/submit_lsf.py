"""Site-specific LSF submission; actual EDA runs only on a compute node."""
import argparse,subprocess,json,re
from pathlib import Path
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--name',required=True);p.add_argument('--stop-after',type=int,default=0);p.add_argument('--host',default='asicskl33');p.add_argument('--reuse-library');a=p.parse_args()
if not re.fullmatch(r'[a-zA-Z0-9_-]+',a.name):raise ValueError('invalid output name')
out=R/'build'/a.name
cmd=['bsub','-q','normal','-m',a.host,'-n','1','-R','rusage[mem=8192]','-W','60','-J',a.name,'-oo',str(R/'build'/(a.name+'_lsf.log')),'/bin/csh',str(R/'scripts/fullsoc/run_lsf.csh'),str(R),'--out',str(out),'--fixture',str(R/'build/kws_v3/stream_pcm_r2'),'--uvm-library','/apps/EDAs/mentor/questa/questasim2021.4_2p/questasim/uvm-1.2','--timeout','3300','--quiesce-bypassed-fll','--stop-after',str(a.stop_after)]
if a.reuse_library:cmd+=['--reuse-library',str(Path(a.reuse_library).resolve())]
r=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,universal_newlines=True);print(r.stdout)
(R/'build'/(a.name+'_submission.json')).write_text(json.dumps({'command':cmd,'returncode':r.returncode,'response':r.stdout},indent=2))
raise SystemExit(r.returncode)
