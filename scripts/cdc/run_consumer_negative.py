"""Complement structural CDC with a dynamic valid-guard mutation test (LSF)."""
import argparse,hashlib,json,subprocess,os
from pathlib import Path
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args()
o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=False);os.environ['MTI_VCO_MODE']='64'
files=['rtl/kws/soc/kws_pcm_format_adapter.sv','tb/v1/soc/kws_pcm_valid_guard_tb.sv']
j={'passed':False,'source_sha256':{}}
for f in files:
 d=o/'sources'/f;d.parent.mkdir(parents=True,exist_ok=True);d.write_bytes((R/f).read_bytes());j['source_sha256'][f]=hashlib.sha256(d.read_bytes()).hexdigest()
def run(cmd,name):
 with (o/(name+'.log')).open('w') as log:r=subprocess.run(cmd,cwd=o,stdout=log,stderr=subprocess.STDOUT,timeout=120)
 return r.returncode,(o/(name+'.log')).read_text()
try:
 assert run(['vlib','work'],'library')[0]==0
 for negative in [False,True]:
  name='negative' if negative else 'baseline';rtl=o/'sources'/files[0]
  if negative:
   text=rtl.read_text();assert 'if(valid_i&&ready_o)' in text
   rtl=o/'mutant.sv';rtl.write_text(text.replace('if(valid_i&&ready_o)','if(ready_o)'))
  rc,text=run(['vlog','-64','-sv',str(rtl),str(o/'sources'/files[1])],name+'_compile')
  assert rc==0 and '** Error:' not in text
  rc,text=run(['vsim','-64','-c','kws_pcm_valid_guard_tb','-do','run -all; quit -code 0'],name)
  if negative:assert '** Fatal: INVALID_FIFO_WORD_CONSUMED' in text and 'PCM_VALID_GUARD_PASS' not in text
  else:assert rc==0 and 'PCM_VALID_GUARD_PASS' in text and '** Fatal:' not in text and '** Error:' not in text
 j.update(passed=True,baseline_passed=True,negative_detected=True)
finally:(o/'report.json').write_text(json.dumps(j,indent=2)+'\n')
