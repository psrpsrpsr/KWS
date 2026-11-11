"""Numerical finite-history test; not a recognition-accuracy experiment."""
from pathlib import Path
import argparse
import hashlib
import json
import sys
import numpy as np
import torch

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from tools.kws_silence_stream import SilenceStreamEvaluator

torch.set_num_threads(2)
engine=SilenceStreamEvaluator()
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output',type=Path,required=True)
out=parser.parse_args().output
out.mkdir(exist_ok=False)
fixture=ROOT/'build/kws_v3/stream_r1/fixture'
def load(name):
    return np.frombuffer((fixture/name).read_bytes(),np.int8).reshape(-1,40).T.copy()
session0=load('session0_input.bin')
session1=load('session1_input.bin')
prefix_a=np.tile(session0,(1,2))[:,:240]
prefix_b=np.tile(session1,(1,2))[:,:240]
suffix=session0[:,:300]
cases=[('real_fixture_histories',prefix_a,prefix_b,suffix),
       ('opposite_rails_histories_real_suffix',np.full((40,240),127,np.int8),
        np.full((40,240),-128,np.int8),suffix),
       ('opposite_rails_histories_zero_suffix',np.full((40,240),127,np.int8),
        np.full((40,240),-128,np.int8),np.zeros_like(suffix))]
results=[]
arrays={}
for name,a,b,common in cases:
    la,_=engine.sequence(np.concatenate((a,common),axis=1))
    lb,_=engine.sequence(np.concatenate((b,common),axis=1))
    la=la[:,a.shape[1]-100:];lb=lb[:,b.shape[1]-100:]
    diff=np.abs(la.astype(np.int16)-lb.astype(np.int16))
    neq=(diff!=0).any(axis=0)
    last=int(np.flatnonzero(neq)[-1]) if neq.any() else -1
    assert not neq[216:].any()
    result=dict(case=name,previous_frames=240,common_new_frames=common.shape[1],
        first_new_frame_index=0,last_different_new_frame=last,
        permanently_equal_from_new_frame=last+1,
        differences_at_and_after_new_frame216=int(np.count_nonzero(diff[:,216:])),
        maximum_absolute_logit_delta_by_new_frame=diff.max(axis=0).tolist(),
        differing_logit_count_by_new_frame=(diff!=0).sum(axis=0).tolist(),
        differing_top_class_by_new_frame=(la.argmax(axis=0)!=lb.argmax(axis=0)).tolist())
    results.append(result)
    arrays.update({name+'_previous_a':a,name+'_previous_b':b,name+'_common':common,
                   name+'_logits_a':la,name+'_logits_b':lb})
np.savez_compressed(out/'traces.npz',**arrays)
report=dict(status='PASS',binding=engine.binding,cases=results,
    source_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
    evaluator_sha256=hashlib.sha256((ROOT/'tools/kws_silence_stream.py').read_bytes()).hexdigest(),
    feature_inputs='Frozen model-fixture A8 columns; rail/zero stress cases are synthetic, not PCM-derived speech',
    conclusion='Different old histories cease affecting logits after at most the finite 216-frame context boundary under identical subsequent processed inputs.',
    limitations=['This proves numerical forgetting for these cases, not short-keyword recall.',
                 'Silence frozen by the gate does not count as processed new frames.',
                 'No claim of equal logits before the finite-history boundary.'])
(out/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
print(json.dumps({k:v for k,v in report.items() if k!='cases'},indent=2))
for r in results: print(r['case'],r['last_different_new_frame'],r['permanently_equal_from_new_frame'])
