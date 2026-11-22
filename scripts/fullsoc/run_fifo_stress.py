"""LSF/Questa FIFO protocol matrix; mutations must fail, not formal/MTBF proof."""
import argparse, hashlib, json, os, subprocess
from pathlib import Path
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args()
out=Path(a.out).resolve();out.mkdir(parents=True,exist_ok=False)
os.environ['MTI_VCO_MODE']='64'
files=['rtl/kws/soc/kws_i2s_async_fifo.sv','tb/v1/soc/kws_fifo_cdc_stress_tb.sv','scripts/fullsoc/run_fifo_stress.py']
report={'passed':False,'scope':'digital FIFO protocol, not formal or physical CDC signoff','source_sha256':{},'runs':[]}
for f in files:
 d=out/'sources'/f;d.parent.mkdir(parents=True,exist_ok=True);d.write_bytes((R/f).read_bytes())
 report['source_sha256'][f]=hashlib.sha256(d.read_bytes()).hexdigest()
def run(cmd,name,check=True):
 with (out/(name+'.log')).open('w') as log:
  r=subprocess.run(cmd,cwd=out,stdout=log,stderr=subprocess.STDOUT,timeout=180)
 text=(out/(name+'.log')).read_text()
 if check and (r.returncode or '** Error:' in text or '** Fatal:' in text):raise RuntimeError(name)
 return r.returncode,text
try:
 run(['vlib','work'],'library')
 rtl=out/'sources'/files[0];tb=out/'sources'/files[1]
 run(['vlog','-64','-sv',str(rtl),str(tb)],'compile')
 for bits in [2,3,9]:
  for seed in [1,17,101,20261111]:
   name=f'depth{1<<bits}_seed{seed}'
   _,text=run(['vsim','-64','-c','-t','1ps','kws_fifo_cdc_stress_tb',f'-gADDR_BITS={bits}',f'-gSEED={seed}','-do','onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'],name)
   assert 'FIFO_STRESS_PASS' in text,name
   report['runs'].append({'case':name,'passed':True,'summary':next(x for x in text.splitlines() if 'FIFO_STRESS_PASS' in x)})
 # Independently corrupt payload and advance read pointer without handshake.
 for name,old,new in [('payload','assign dst_data_o=mem[rbin[ADDR_BITS-1:0]];','assign dst_data_o=mem[rbin[ADDR_BITS-1:0]] ^ 49\'d1;'),('read_pointer','(dst_valid_o&&dst_ready_i)','(dst_valid_o)')]:
  text=rtl.read_text();assert old in text
  mutant=out/f'mutant_{name}.sv';mutant.write_text(text.replace(old,new))
  run(['vlog','-64','-sv',str(mutant),str(tb)],'compile_mutant_'+name)
  rc,text=run(['vsim','-64','-c','-t','1ps','kws_fifo_cdc_stress_tb','-gADDR_BITS=3','-do','onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'],'mutant_'+name,False)
  expected='FIFO data/order mismatch' if name=='payload' else 'accepted write into full FIFO'
  assert '** Fatal: '+expected in text and 'FIFO_STRESS_PASS' not in text,name
  report['runs'].append({'case':'negative_'+name,'detected':True,'simulator_returncode':rc,'diagnostic':expected})
 report['passed']=True
finally:(out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
print('FIFO_MATRIX_PASS')
