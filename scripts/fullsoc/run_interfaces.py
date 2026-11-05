"""Small real-I2S and STR1 regressions; invoke on an LSF compute node."""
from pathlib import Path
import subprocess,json,hashlib,time,argparse
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args();o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=False)
report={'passed':False,'runs':[],'source_sha256':{}}
try:
 for suite,fl,tops in [('i2s','str1_i2s_device_tb_files.f',['str1_i2s_device_tb']),('external','str1_i2s_external_files.f',['str1_i2s_external_tb']),('session','str1_unit_files.f',['kws_soc_io_tb','kws_soc_resource_tb','soc_str1_mailbox_tb'])]:
  d=o/suite;d.mkdir(); files=[R/x.strip() for x in (R/'tb/v1/soc'/fl).read_text().splitlines() if x.strip()]
  for f in files:report['source_sha256'][str(f.relative_to(R))]=hashlib.sha256(f.read_bytes()).hexdigest()
  commands=[('library',['vlib','work']),('compile',['vlog','-64','-sv','-mfcu','+define+XSIM','+incdir+'+str(R/'soc/pulp_npu_v2/rtl/common_cells/include'),'+incdir+'+str(R/'soc/pulp_npu_v2/rtl/uvm_1_2')]+[str(f) for f in files])]
  commands += [(top,['vsim','-64','-c','-t','1ps','-onfinish','exit','work.'+top,'+FIXTURE='+str(R/'build/kws_v3/stream_pcm_r2'),'-do','onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0']) for top in tops]
  for name,cmd in commands:
   t=time.time()
   with (d/(name+'.log')).open('w') as log:r=subprocess.run(cmd,cwd=str(d),stdout=log,stderr=subprocess.STDOUT,timeout=180)
   text=(d/(name+'.log')).read_text(errors='replace');report['runs'].append({'suite':suite,'name':name,'command':cmd,'returncode':r.returncode,'seconds':time.time()-t})
   if r.returncode or '** Error:' in text or '** Fatal:' in text or (name in tops and name+' PASS' not in text):raise RuntimeError(suite+'/'+name+' failed: '+text[-1500:])
 report['passed']=True
except Exception as e:report['error']=str(e)
(o/'report.json').write_text(json.dumps(report,indent=2));print(json.dumps(report,indent=2));raise SystemExit(0 if report['passed'] else 1)
