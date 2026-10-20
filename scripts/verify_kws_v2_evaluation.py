"""Recount saved predictions independently; never runs model inference."""
import argparse
from collections import Counter
import json
from pathlib import Path
import sys
import numpy as np
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT/'tools'))
from kws_independent_audit import sha

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--run',type=Path,required=True); args=ap.parse_args()
    run=args.run; out=run/'evaluation'; audit=run/'audit_complete_v2'
    freeze=json.loads((out/'freeze.json').read_text()); result=json.loads((out/'result.json').read_text())
    if not result['passed'] or sha(audit/'manifest.json')!=freeze['manifest_sha256']: raise ValueError('result/freeze mismatch')
    rows=json.loads((audit/'manifest.json').read_text())['rows']; truth=np.array([r['label'] for r in rows]); goods={}
    for info in freeze['models']:
        name=info['name']; r=result['models'][name]
        if sha(info['path'])!=info['sha256'] or sha(out/(name+'_logits.npy'))!=r['logits_sha256']: raise ValueError('model/logit drift')
        scores=np.load(out/(name+'_logits.npy'),allow_pickle=False); pred=scores.argmax(1)
        saved=[json.loads(line) for line in (out/(name+'_predictions.jsonl')).read_text().splitlines()]
        if len(saved)!=len(rows): raise ValueError('prediction count mismatch')
        for item,row,values,p in zip(saved,rows,scores,pred):
            if (item['relative_path'],item['label'],item['prediction'])!=(row['relative_path'],row['label'],int(p)):
                raise ValueError('prediction identity mismatch')
            if item['logits']!=values.tolist(): raise ValueError('saved logits mismatch')
        confusion=np.zeros((12,12),dtype=np.int64)
        for y,p in zip(truth,pred): confusion[y,p]+=1
        correct=int(np.trace(confusion))
        if confusion.tolist()!=r['confusion_matrix'] or correct!=r['correct'] or r['samples']!=len(rows):
            raise ValueError('independent recount mismatch')
        if abs(100*correct/len(rows)-r['accuracy_percent'])>1e-10: raise ValueError('rate mismatch')
        goods[name]=pred==truth
    old=goods['old_npu_w8a8']; new=goods['new_teacher_fp32']; groups={}
    for row,a,b in zip(rows,old,new):
        g=groups.setdefault(row['speaker'],[0,0,0]); g[0]+=int(a); g[1]+=int(b); g[2]+=1
    a=np.array(list(groups.values())); rng=np.random.default_rng(240925); differences=[]
    for _ in range(2000):
        old_good,new_good,n=a[rng.integers(len(a),size=len(a))].sum(0)
        differences.append(100*(new_good-old_good)/n)
    verification={'passed':True,'samples':len(rows),'speakers':len(groups),'models':list(goods),
      'manifest_sha256':sha(audit/'manifest.json'),'result_sha256':sha(out/'result.json'),
      'new_minus_old_npu_percentage_points':100*float(new.mean()-old.mean()),
      'paired_speaker_bootstrap95_difference_percentage_points':np.quantile(differences,[.025,.975]).tolist(),
      'bootstrap_replicates':2000,'bootstrap_seed':240925,'new_inference_runs':0,
      'class_counts':dict(Counter(int(x) for x in truth))}
    (out/'independent_recount.json').write_text(json.dumps(verification,indent=2)+'\n')
    print(json.dumps(verification,indent=2))

if __name__=='__main__': main()
