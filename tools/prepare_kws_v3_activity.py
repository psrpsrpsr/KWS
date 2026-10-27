"""Freeze equal-duration silence/speech inputs for CAF1 versus VB31 activity runs.

Each session has 17,600 PCM samples and 109 fixed-FE frames. The keyword is
the first full-length 'down' validation WAV, followed by 1,600 zero samples.
This is functional/activity evidence, not continuous recognition accuracy.
"""
from pathlib import Path
import argparse, hashlib, json, shutil, sys, wave
import numpy as np
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_fe_contract import load_tables
from tools.kws_continuous_fe_reference import ContinuousFrontend
from tools.kws_stream_reference import PackedStream,execute_stream
from tools.kws_stream_fixture import export_session,compare_continuous
from tools.kws_stream_assets import export_columns

def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('--index',type=Path,default=ROOT/'build/kws_causal_fe_v1/data_index/validation.json')
 p.add_argument('--out',type=Path,required=True);a=p.parse_args()
 if a.out.exists():raise ValueError('Use a fresh output directory')
 a.out.mkdir(parents=True)
 idx=json.loads(a.index.read_bytes())
 row=next(r for r in idx['samples'] if r['kind']=='speech' and r['label']=='down' and r['num_samples']==16000)
 wav=Path(idx['data_root'])/row['relative_path'];raw=wav.read_bytes()
 assert hashlib.sha256(raw).hexdigest()==row['sha256']
 with wave.open(str(wav),'rb') as w:
  assert (w.getnchannels(),w.getsampwidth(),w.getframerate())==(1,2,16000)
  speech=np.frombuffer(w.readframes(16000),dtype='<i2').copy()
 inputs=[np.zeros(17600,dtype='<i2'),np.concatenate([speech,np.zeros(1600,dtype='<i2')])]
 tables,hashes=load_tables(ROOT/'kws-stream-eval-20261013/bundle/frontend_alternate/frontend')
 features=[np.asarray(ContinuousFrontend(tables).run(x),dtype=np.int8).T.copy() for x in inputs]
 provenance=[]
 for i,(pcm,f) in enumerate(zip(inputs,features)):
  with wave.open(str(a.out/f'session{i}.wav'),'wb') as w:
   w.setnchannels(1);w.setsampwidth(2);w.setframerate(16000);w.writeframes(pcm.tobytes())
  provenance.append(dict(kind=['silence','validation_down_then_1600_zero_samples'][i],samples=len(pcm),
   pcm_sha256=hashlib.sha256(pcm.tobytes()).hexdigest(),feature_sha256=hashlib.sha256(f.T.tobytes()).hexdigest(),
   source_wav_sha256=row['sha256'] if i else None,index_sha256=hashlib.sha256(a.index.read_bytes()).hexdigest(),
   frontend_table_sha256=hashes))
 configs={
  'caf1':('build/kws_causal_fe_v1/bundle_r1','build/kws_causal_fe_v1/program_r1','build/kws_causal_fe_v1/stream_r1'),
  'vb31':('build/kws_v3/model_r1/canonical','build/kws_v3/compile_r2/image','build/kws_v3/stream_r1')}
 for name,(bundle,image,stream) in configs.items():
  out=a.out/name;out.mkdir();fixture=out/'fixture';fixture.mkdir()
  shutil.copytree(ROOT/stream/'model',out/'model')
  shutil.copy2(ROOT/stream/'stream_schedule.json',out/'stream_schedule.json')
  schedule=json.loads((out/'stream_schedule.json').read_bytes())
  machine=PackedStream.from_files(ROOT/image/'model_image.bin',ROOT/image/'manifest.json',out/'stream_schedule.json')
  sessions=[]
  for i,f in enumerate(features):
   results,terminal=execute_stream(machine,f,epoch=i,capture=True)
   comparison=compare_continuous(schedule,f,results,ROOT/bundle)
   sessions.append(export_session(fixture,i,f,results,terminal,provenance[i],comparison))
  report=dict(format='kws_npu_stream_fixture',version=1,status='PASS',schedule_sha256=schedule['schedule_sha256'],
   source=schedule['source'],sessions=sessions,limitations=['Equal-duration activity inputs; not FAR/FRR or physical power.'])
  (fixture/'fixture_manifest.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
  export_columns(fixture)
  print('PASS',name,'silence and speech', [f.shape[1] for f in features],flush=True)
 (a.out/'source.json').write_text(json.dumps(dict(sessions=provenance,source_path=row['relative_path'],
  script_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest()),indent=2)+'\n',encoding='utf-8')
if __name__=='__main__':main()
