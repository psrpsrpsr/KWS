"""Dynamic I2S clock-ratio checks, not static CDC or metastability signoff."""
from pathlib import Path
import argparse, subprocess, json, hashlib, os
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args()
out=Path(a.out).resolve();out.mkdir(parents=True,exist_ok=False)
os.environ['MTI_VCO_MODE']='64'
report={'passed':False,'scope':'dynamic clock ratios; no static CDC signoff','sources':{},'runs':[]}
files=[]
for line in (R/'tb/v1/soc/str1_i2s_external_files.f').read_text().splitlines():
 if not line.strip():continue
 f=R/line.strip();data=f.read_bytes();report['sources'][line]=hashlib.sha256(data).hexdigest()
 dest=out/'sources'/line;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data)
 if f.name=='str1_i2s_device.sv':
  text=dest.read_text().replace('parameter real PERIPH_HALF_NS=', 'parameter real EXT_HALF_NS=488.28125,\n  parameter real PERIPH_HALF_NS=').replace('always #488.28125','always #(EXT_HALF_NS)')
  dest.write_text(text)
 if f.name=='str1_i2s_external_tb.sv':
  text=dest.read_text().replace('module str1_i2s_external_tb;','module str1_i2s_external_tb #(parameter real SYS_HALF=20, EXT_HALF=488.28125);').replace('always #20','always #(SYS_HALF)').replace('.EXTERNAL_CLOCK(1)', '.EXT_HALF_NS(EXT_HALF),.EXTERNAL_CLOCK(1)')
  dest.write_text(text)
 files.append(str(dest))
def run(cmd,name):
 with (out/(name+'.log')).open('w') as log:subprocess.run(cmd,cwd=out,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=180)
 text=(out/(name+'.log')).read_text()
 assert '** Error:' not in text and '** Fatal:' not in text,name
 return text
try:
 run(['vlib','work'],'library')
 run(['vlog','-64','-sv','-mfcu','+define+XSIM','+incdir+'+str(R/'soc/pulp_npu_v2/rtl/common_cells/include'),'+incdir+'+str(R/'soc/pulp_npu_v2/rtl/uvm_1_2')]+files,'compile')
 for i,(sys,ext) in enumerate([(20,488.28125),(40,333),(37,488.28125),(60,700)]):
  text=run(['vsim','-64','-c','-t','1ps','str1_i2s_external_tb',f'-gSYS_HALF={sys}',f'-gEXT_HALF={ext}','+FIXTURE='+str(R/'build/kws_v3/stream_pcm_r2'),'-do','onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'],f'ratio_{i}')
  assert 'str1_i2s_external_tb PASS' in text
  report['runs'].append({'sys_half_ns':sys,'bclk_half_ns':ext,'passed':True})
 report['passed']=True
finally:(out/'report.json').write_text(json.dumps(report,indent=2))
