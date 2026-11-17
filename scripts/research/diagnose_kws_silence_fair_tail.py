"""Post-hoc timing-boundary diagnostic; does not replace the registered matrix."""
from pathlib import Path
import hashlib,json,sys
import numpy as np
import torch
ROOT=Path(__file__).resolve().parents[2];sys.path.insert(0,str(ROOT))
from tools.kws_silence_fair import make_masks,measure
from tools.kws_silence_stream import SilenceStreamEvaluator
from scripts.research.kws_silence_fe import extract


def main():
    base=ROOT/'build/silence_gate_fair_r2_20261116';out=base/'tail_diagnostic';out.mkdir(exist_ok=False)
    rows=[json.loads(s) for s in (base/'results/test/cases.jsonl').read_text().splitlines()]
    manifest=json.loads((base/'data_r2/manifest.json').read_text());cases={c['id']:c for c in manifest['cases']}
    chosen=[]
    for word in ('a','b'):
        row=next(r for r in rows if r['condition']['name']=='zero_gap3' and r['metrics']['baseline'][word]['detected'] and not r['metrics']['oracle_clip_hold50_template'][word]['detected'])
        if row['id'] not in chosen:chosen.append(row['id'])
    engine=SilenceStreamEvaluator();torch.set_num_threads(2)
    zero=extract(np.zeros(1600,np.int16))['features'][:,0];answer=[]
    for cid in chosen:
        case=cases[cid]
        with np.load(ROOT/case['feature_path']) as z:x=z['features'];t=z['times'];scores=z['score_a8_mean']
        baseline=engine.evaluate(x);results={}
        for hold in (50,51):
            mask=make_masks(case,t,scores,hold)['oracle_clip']
            for state in ('freeze','reset','template'):
                r=engine.evaluate(x,mask,strategy=state,template_feature=zero)
                results[f'hold{hold}_{state}']=measure(case,r,baseline,t)
        answer.append(dict(id=cid,baseline=measure(case,baseline,baseline,t),results=results))
    report=dict(scope='Post-hoc selected boundary examples only, not new full-grid results or parameter selection',
        reason='Positive hold H stops on H-th low frame, retaining H-1 low frames. Inspect one extra frame near 500ms label.',
        selected_case_ids=chosen,cases=answer,binding=engine.binding,
        source_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest())
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    for row in answer:
        print(row['id'],'baseline',[row['baseline'][w]['first_correct_seconds'] for w in ('a','b')])
        for k,m in row['results'].items():print(k,m['a']['detected'],m['b']['detected'])


if __name__=='__main__':main()
