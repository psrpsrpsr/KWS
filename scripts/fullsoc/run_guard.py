"""Exercise debug fetch permissions, boundaries and stalled requests."""
from pathlib import Path
import argparse,subprocess,json,hashlib
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args();o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=False)
files=[R/'soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_access_guard.v',R/'tb/v1/soc/fullsoc/soc_debug_guard_tb.sv'];report={'passed':False,'source_sha256':{str(f.relative_to(R)):hashlib.sha256(f.read_bytes()).hexdigest() for f in files},'commands':[]}
for name,cmd in [('vlib',['vlib','work']),('compile',['vlog','-64','-sv','-work','work']+[str(f) for f in files]),('run',['vsim','-64','-c','-onfinish','exit','work.soc_debug_guard_tb','-do','run -all; quit -code 0'])]:
 with (o/(name+'.log')).open('w') as log:r=subprocess.run(cmd,cwd=str(o),stdout=log,stderr=subprocess.STDOUT,timeout=90)
 report['commands'].append({'command':cmd,'returncode':r.returncode});text=(o/(name+'.log')).read_text();print(text[-1500:])
 if r.returncode:break
 if name=='run':report['passed']='SOC_DEBUG_GUARD_PASS' in text and '** Error:' not in text and '** Fatal:' not in text
(o/'report.json').write_text(json.dumps(report,indent=2))
raise SystemExit(0 if report['passed'] else 1)
