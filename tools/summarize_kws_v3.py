"""Bind V3 acceptance metrics to frozen simulator reports and raw logs."""
from pathlib import Path
import argparse,hashlib,json,re
ROOT=Path(__file__).resolve().parents[1]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--selection',type=Path,required=True)
 p.add_argument('--out',type=Path,required=True);a=p.parse_args()
 if a.out.exists():raise ValueError('Immutable evidence: choose new output')
 chosen=json.loads(a.selection.read_bytes());rows=[]
 for label,path in chosen.items():
  report_path=ROOT/path;report=json.loads(report_path.read_bytes());base=report_path.parent
  logs=sorted(base.glob('*-xsim.log'));text='\n'.join(f.read_text(errors='replace') for f in logs)
  if report.get('passed') is not True:raise ValueError('Non-passing acceptance run: '+label)
  for kind,subdir in (('source_hashes','source'),('fixture_hashes','fixture')):
   for name,digest in report[kind].items():
    if sha(base/subdir/name)!=digest:raise ValueError('Changed snapshot '+name)
  def records(prefix):
   return [{k:int(v) for k,v in re.findall(r'(\w+)=(-?\d+)',line)}
    for line in text.splitlines() if line.startswith(prefix)]
  intervals=[int(x) for x in re.findall(r'LOGIT_INTERVAL cycles=(\d+)',text)]
  macro=report.get('macro_profile')
  if macro is None:
   engine=(base/'source/rtl/v1/abi2/abi2_cim_dense_engine.sv').read_text()
   if not all(re.search(r'localparam\s+int\s+unsigned\s+'+k+r'\s*=\s*'+str(v)+r'\s*;',engine) for k,v in [('CIM_N',64),('CIM_M',8)]):
    raise ValueError('Historical run lacks authenticated fixed N64/M8 constants')
   macro='n64_m8 (pre-profile fixed RTL)'
  rows.append(dict(label=label,report=path,report_sha256=sha(report_path),
   logs={f.name:sha(f) for f in logs},macro_profile=macro,
   schedule_selection=report['schedule_selection'],feature_sessions=records('STREAM_SESSION'),
   activity=records('STREAM_ACTIVITY'),soc_sessions=records('SESSION PASS'),
   intervals_cycles=dict(count=len(intervals),minimum=min(intervals),maximum=max(intervals)) if intervals else None))
 by_name={r['label']:r for r in rows}
 pcm=by_name['soc_continuous_48k']['soc_sessions']
 if len(pcm)!=1 or (pcm[0]['samples'],pcm[0]['features'],pcm[0]['records'])!=(48000,11960,199):
  raise ValueError('48k continuous nonvacuity gate')
 for label in ('vb31_n64','vb31_n32','caf1_n64','caf1_n32'):
  sessions=by_name[label]['feature_sessions']
  if [s['frames'] for s in sessions]!=[360,173,8] or sum(s['decisions'] for s in sessions)!=333:
   raise ValueError('Four-way feature gate '+label)
  if max(s['max_frame_cycles'] for s in sessions)>=250000:raise ValueError('25MHz frame budget')
 for label in ('vb31_silence_keyword','caf1_silence_keyword'):
  if [x['frames'] for x in by_name[label]['activity']]!=[109,109,8]:raise ValueError('Activity duration gate')
 if any(x['lut_reads'] for x in by_name['vb31_silence_keyword']['activity']):raise ValueError('Unexpected V3 LUT access')
 result=dict(format='kws_v3_acceptance_metrics_v1',passed=True,runs=rows,
  limitations=['Functional behavioral Macro evidence; no physical mW or routed timing claim.',
   'Activity counters count accepted requests and logical lane bytes, not transistor toggles.',
   'Feature benchmark sends the next frame after commit; use I2S SoC tests for wall-time pacing.'])
 a.out.parent.mkdir(parents=True,exist_ok=True);a.out.write_text(json.dumps(result,indent=2)+'\n')
 print('PASS',len(rows),'hash-bound RTL reports',a.out)
if __name__=='__main__':main()
