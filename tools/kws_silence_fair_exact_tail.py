"""Post-hoc timing-convention check: oracle H51 retains 50 low frames.

This is separate from the immutable R2 main H0/20/50/100 matrix. H51 was
chosen after observing a selected H50 boundary example, not preregistered as
a new blind-test operating point. Every original case and all three state
strategies are evaluated, and the original baseline is reused exactly.
"""
from __future__ import annotations

import argparse,json
from pathlib import Path
import sys,time

import numpy as np
import torch

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_silence_fair import BASE,STATES,dump,sha,gate_mask,make_masks,measure,summarize
from tools.kws_silence_stream import SilenceStreamEvaluator
from scripts.research.kws_silence_fe import extract


def protocol():
    out=BASE/'evaluator_exact_tail_protocol_r1'
    out.mkdir(parents=True,exist_ok=True)
    low=np.r_[1.,np.zeros(60)]
    h50=gate_mask(low,hold=50,on=.5,off=.5,warm=0)
    h51=gate_mask(low,hold=51,on=.5,off=.5,warm=0)
    assert int(h50[1:].sum())==49 and int(h51[1:].sum())==50
    assert h51[50] and not h51[51]
    record=dict(format='post_hoc_exact_tail_timing_convention_check',
        branch='oracle_clip',hold_parameter=51,low_frames_retained=50,
        states=list(STATES),warm_frames=217,
        original_h50_low_frames_retained=49,
        reason='After R2 H50 observations, a baseline first event at clip_start+1.494s fell on the first excluded low frame. H51 checks the 500ms tail-label convention on the complete corpus.',
        inference_limit='Post-hoc same-corpus timing check, no parameter search and no new blind-test or noninferiority claim. Main R2 H50 table remains unchanged.',
        original_protocol_sha256=sha(BASE/'evaluator_protocol_r3/protocol.json'),
        source_sha256=sha(Path(__file__)),
        matrix_source_sha256=sha(ROOT/'tools/kws_silence_fair.py'),
        integer_evaluator_source_sha256=sha(ROOT/'tools/kws_silence_stream.py'),
        baseline='Exact original per-case logits/valid/metrics via canonical source cases and trace-index hashes.',
        costs='Real new-input update frames plus wake/reset/snapshot counts. No hardware time/energy; do not count synthetic217 initialization as snapshot copy cost.',
        boundary_test=dict(status='PASS',h50_retained_low_frames=49,h51_retained_low_frames=50))
    p=out/'protocol.json'
    if p.exists():
        assert json.loads(p.read_text(encoding='utf-8'))==record,'Immutable post-hoc protocol changed'
    else:
        dump(p,record)
    return p


def run(args):
    p=protocol()
    selected=json.loads(args.manifest.read_text(encoding='utf-8'))['cases']
    selected=[c for c in selected if c['split']==args.split]
    original=BASE/'results'/('test' if args.split=='test' else 'valid_complete')
    original_report=json.loads((original/'report.json').read_text(encoding='utf-8'))
    assert original_report['status']=='PASS'
    old_rows={r['id']:r for r in (json.loads(line) for line in (original/'cases.jsonl').read_text(encoding='utf-8').splitlines())}
    old_traces={r['id']:r for r in json.loads((original/'trace_index.json').read_text(encoding='utf-8'))}
    args.output.mkdir(parents=True,exist_ok=False)
    (args.output/'traces').mkdir()
    dump(args.output/'freeze.json',dict(protocol_sha256=sha(p),split=args.split,
        manifest_sha256=sha(args.manifest),original_report_sha256=sha(original/'report.json'),
        original_cases_sha256=sha(original/'cases.jsonl'),
        original_trace_index_sha256=sha(original/'trace_index.json'),
        selected_case_ids=[c['id'] for c in selected],selected_cases=len(selected)))
    torch.set_num_threads(2)
    engine=SilenceStreamEvaluator()
    assert engine.binding==original_report['binding']
    zero=extract(np.zeros(1600,np.int16))['features'][:,0]
    rows=[];started=time.monotonic()
    for number,case in enumerate(selected):
        old=old_rows[case['id']]
        feature_path=ROOT/case['feature_path']
        assert sha(feature_path)==case['feature_sha256']==old['source_feature_sha256']
        ref=old_traces[case['id']]
        source_trace=ROOT/ref['path']
        assert sha(source_trace)==ref['sha256']
        with np.load(feature_path,allow_pickle=False) as data:
            x=data['features'];times=data['times'];scores=x.astype(np.float64).mean(axis=0)
        with np.load(source_trace,allow_pickle=False) as data:
            np.testing.assert_array_equal(times,data['times'])
            baseline=dict(logits=data['baseline_logits'],valid=data['baseline_valid'],
                active=data['baseline_active'],strategy='baseline',
                processed_frames=x.shape[1],template_restores=0)
            h50=data['oracle_clip_hold50_freeze_active']
        recomputed=measure(case,baseline,baseline,times)
        assert recomputed==old['metrics']['baseline'],'Reused baseline metric mismatch'
        mask=make_masks(case,times,scores,51)['oracle_clip']
        assert np.all(mask|~h50),'H51 must retain every H50 active frame'
        new_metrics={'baseline':recomputed}
        trace=dict(times=times,baseline_logits=baseline['logits'],baseline_valid=baseline['valid'],
            baseline_active=baseline['active'],oracle_hold50_active=h50,oracle_hold51_active=mask)
        for state in STATES:
            result=engine.evaluate(x,mask,strategy=state,template_feature=zero)
            np.testing.assert_array_equal(mask,result['active'])
            name=f'oracle_clip_hold51_{state}'
            new_metrics[name]=measure(case,result,baseline,times)
            trace.update({name+'_logits':result['logits'],name+'_valid':result['valid'],name+'_active':result['active']})
        row=dict(id=case['id'],split=case['split'],group_id=case['group_id'],
            a_source=case['a_source'],b_source=case['b_source'],a_label=case['a_label'],b_label=case['b_label'],
            condition=case['condition'],source_feature_path=case['feature_path'],
            source_feature_sha256=case['feature_sha256'],
            original_trace_sha256=ref['sha256'],extra_active_frames_over_h50=int(np.count_nonzero(mask&~h50)),
            metrics=new_metrics)
        rows.append(row)
        np.savez_compressed(args.output/'traces'/f'{case["id"]}.npz',**trace)
        with (args.output/'cases.jsonl').open('a',encoding='utf-8') as f:
            f.write(json.dumps(row,ensure_ascii=False,allow_nan=False)+'\n')
        if number%20==0 or number+1==len(selected):
            print(f'{args.split}: exact-tail {number+1}/{len(selected)} elapsed={time.monotonic()-started:.1f}s',flush=True)
    report=dict(status='PASS',split=args.split,cases=len(rows),binding=engine.binding,
        protocol_sha256=sha(p),hold_parameter=51,retained_low_frames=50,
        original_baseline_metrics_exact=True,three_states_shared_mask=True,
        elapsed_seconds=time.monotonic()-started,summary=summarize(rows),
        extra_active_frames_over_h50=sum(r['extra_active_frames_over_h50'] for r in rows),
        limitations=['Post-hoc timing-convention check on the same complete data corpus, not a new blind test.',
            'H51 retains 50 low frames; it must not replace the original H50 results.',
            'Oracle clip boundaries are labelled information, not a deployable detector.',
            'No training, model edits, RTL or hardware timing/energy measurements.'])
    dump(args.output/'report.json',report)
    print(json.dumps(report['summary']['all'],indent=2),flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--manifest',type=Path)
    p.add_argument('--split',choices=['valid','test'])
    p.add_argument('--output',type=Path)
    p.add_argument('--protocol-only',action='store_true')
    args=p.parse_args()
    if args.protocol_only:
        print(protocol(),flush=True)
    else:
        if not args.manifest or not args.split or not args.output:
            p.error('--manifest --split --output required')
        run(args)
