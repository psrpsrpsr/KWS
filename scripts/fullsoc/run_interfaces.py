"""Small real-I2S and STR1 regressions; invoke on an LSF compute node."""
from pathlib import Path
import subprocess,json,hashlib,time,argparse
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True)
p.add_argument('--fixture',type=Path,default=R/'build/kws_v3/stream_pcm_r2')
a=p.parse_args();o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=False)
report={'passed':False,'runs':[],'source_sha256':{}}
suites = [
 ('i2s', R/'tb/v1/soc/str1_i2s_device_tb_files.f', [], [
  ('str1_i2s_device_tb', 'str1_i2s_device_tb', [], ['str1_i2s_device_tb PASS']),
  ('i2s_seq_wrap', 'str1_i2s_device_tb', ['+SEQ_WRAP'], ['STR1_I2S_SEQ_WRAP_PASS']),
 ]),
 ('external', R/'tb/v1/soc/str1_i2s_external_files.f', [], [
  ('str1_i2s_external_tb', 'str1_i2s_external_tb', [], ['str1_i2s_external_tb PASS']),
 ]),
 ('session', R/'tb/v1/soc/str1_unit_files.f', ['tb/v1/soc/kws_fifo_cdc_boundary_tb.sv'], [
  ('kws_soc_io_tb', 'kws_soc_io_tb', [], ['kws_soc_io_tb PASS', 'FIFO_TAG_WRAP_PASS']),
  ('str1_lifecycle_tb', 'str1_lifecycle_tb', [], ['str1_lifecycle_tb PASS']),
  ('kws_soc_resource_tb', 'kws_soc_resource_tb', [], ['kws_soc_resource_tb PASS']),
  ('soc_str1_mailbox_tb', 'soc_str1_mailbox_tb', [], ['soc_str1_mailbox_tb PASS']),
  ('kws_fifo_cdc_boundary_tb', 'kws_fifo_cdc_boundary_tb', [], ['FIFO_CDC_BOUNDARY_PASS']),
 ]),
 ('start_guard', R/'rtl/kws/soc/files.f', ['tb/v1/soc/kws_str1_seq_payload_tb.sv'], [
  ('kws_str1_seq_payload_tb', 'kws_str1_seq_payload_tb', [], ['KWS_STR1_SEQ_PAYLOAD_PASS']),
 ]),
]
try:
 fixture = a.fixture.resolve()
 pcm = fixture/'pcm_fixture/pcm.mem'
 report['fixture'] = {'path':str(pcm),'sha256':hashlib.sha256(pcm.read_bytes()).hexdigest()}
 for suite,fl,extra,tests in suites:
  d=o/suite;d.mkdir()
  files=[R/x.strip() for x in fl.read_text().splitlines() if x.strip()]+[R/x for x in extra]
  headers=list((R/'rtl/kws').rglob('*.svh'))+list((R/'soc/pulp_npu_v2/rtl/common_cells/include').rglob('*.svh'))
  for f in files+[fl,Path(__file__).resolve()]+headers:
   report['source_sha256'][str(f.relative_to(R))]=hashlib.sha256(f.read_bytes()).hexdigest()
  commands=[('library',['vlib','work'],[]),('compile',['vlog','-64','-sv','-mfcu','+define+XSIM','+incdir+'+str(R),'+incdir+'+str(R/'soc/pulp_npu_v2/rtl/common_cells/include'),'+incdir+'+str(R/'soc/pulp_npu_v2/rtl/uvm_1_2')]+[str(f) for f in files],[])]
  commands += [(name,['vsim','-64','-c','-t','1ps','-onfinish','exit','work.'+top,'+FIXTURE='+str(fixture)]+args+['-do','onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'],markers) for name,top,args,markers in tests]
  for name,cmd,markers in commands:
   t=time.time()
   with (d/(name+'.log')).open('w') as log:r=subprocess.run(cmd,cwd=str(d),stdout=log,stderr=subprocess.STDOUT,timeout=180)
   text=(d/(name+'.log')).read_text(errors='replace');report['runs'].append({'suite':suite,'name':name,'command':cmd,'returncode':r.returncode,'seconds':time.time()-t})
   if r.returncode or '** Error:' in text or '** Fatal:' in text or not all(marker in text for marker in markers):raise RuntimeError(suite+'/'+name+' failed: '+text[-1500:])
 for rel,expected in report['source_sha256'].items():
  if hashlib.sha256((R/rel).read_bytes()).hexdigest()!=expected:raise RuntimeError('input changed: '+rel)
 if hashlib.sha256(pcm.read_bytes()).hexdigest()!=report['fixture']['sha256']:raise RuntimeError('PCM fixture changed')
 report['passed']=True
except Exception as e:report['error']=str(e)
(o/'report.json').write_text(json.dumps(report,indent=2));print(json.dumps(report,indent=2));raise SystemExit(0 if report['passed'] else 1)
