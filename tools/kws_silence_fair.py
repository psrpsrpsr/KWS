"""Software-only R2 factorial comparison of gate tail and NN state policy.

All policies use the frozen VB31 integer evaluator. A template means a logical
precomputed-state snapshot: 217 synthetic prefill frames are an implementation
of the software state initializer, not the assumed runtime snapshot cost.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from tools.kws_silence_stream import SilenceStreamEvaluator
from scripts.research.kws_silence_experiment import events, gate as original_gate
from scripts.research.kws_silence_fe import extract

BASE=ROOT/'build/silence_gate_fair_r2_20261116'
HOLDS=(0,20,50,100)
STATES=('freeze','reset','template')


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def dump(path,value):
    Path(path).write_text(json.dumps(value,indent=2,ensure_ascii=False,allow_nan=False)+'\n',encoding='utf-8')


def gate_mask(scores,*,hold,on=-119.4,off=-121.4,warm=217):
    """Causal gate. hold0 skips the very first low frame (no extra tail).

    Positive holds retain the R1 convention: the hold-th consecutive low frame
    is already asleep. Sleeping wakes on the same frame with score >= on.
    The hysteresis band resets a running low counter while awake.
    """
    if hold<0 or int(hold)!=hold or off>on:
        raise ValueError('Invalid gate parameters')
    scores=np.asarray(scores)
    active=np.empty(len(scores),bool)
    awake=True;quiet=0
    for n,value in enumerate(scores):
        if n<warm:
            active[n]=True
            continue
        if value>=on:
            awake=True;quiet=0
        elif awake:
            quiet=quiet+1 if value<off else 0
            if value<off and quiet>=max(1,hold):
                awake=False
        active[n]=awake
    return active


def relative_threshold(scores):
    """R1 rule, frozen before R2 tests; initial 2.4s is assumed quiet."""
    if len(scores)<217:
        raise ValueError('Relative-gate study requires the initial quiet context')
    return max(float(np.quantile(np.asarray(scores)[:217],.99)),-119.4)


def make_masks(case,times,scores,hold):
    support=((times>=case['a_start_seconds'])&(times<case['a_end_seconds']))
    support|=(times>=case['b_start_seconds'])&(times<case['b_end_seconds'])
    on=relative_threshold(scores)
    return dict(fe_relative=gate_mask(scores,hold=hold,on=on,off=on-1.),
        oracle_clip=gate_mask(support.astype(np.float64),hold=hold,on=.5,off=.5))


def activity_counts(result):
    active=np.asarray(result['active'],bool)
    edge=np.diff(np.r_[False,active,False].astype(np.int8))
    starts=np.flatnonzero(edge==1);ends=np.flatnonzero(edge==-1)
    low=np.diff(np.r_[False,~active,False].astype(np.int8))
    sleep_start=np.flatnonzero(low==1);sleep_end=np.flatnonzero(low==-1)
    sleeps=(sleep_end-sleep_start).tolist()
    wakes=int(np.count_nonzero(starts>0))
    return dict(total_frames=len(active),processed_frames=int(result['processed_frames']),
        wake_count=wakes,reset_count=wakes if result['strategy']=='reset' else 0,
        template_restores=int(result['template_restores']),
        sleep_durations_frames=sleeps,sleep_durations_seconds=[n*.01 for n in sleeps],
        active_run_starts=starts.tolist(),active_run_ends=ends.tolist(),
        sleep_run_starts=sleep_start.tolist(),sleep_run_ends=sleep_end.tolist())


def one_window(result,times,event_list,start,clip_end,end,label,*,end_exclusive=False):
    in_window=lambda t:start<=t<end if end_exclusive else start<=t<=end
    observed=[(t,k) for t,k in event_list if in_window(t)]
    correct=[t for t,k in observed if k==label]
    valid=(times>=start)&((times<end) if end_exclusive else (times<=end))&result['valid']
    first=correct[0] if correct else None
    return dict(detected=bool(correct),first_correct_seconds=first-start if first is not None else None,
        first_correct_relative_to_clip_end_seconds=first-clip_end if first is not None else None,
        first_correct_is_tail=bool(first is not None and first>=clip_end),
        wrong_keyword_events=sum(k!=label for _,k in observed),
        correct_keyword_events=len(correct),valid_frames=int(valid.sum()),
        total_window_frames=int(np.count_nonzero((times>=start)&((times<end) if end_exclusive else (times<=end)))),
        window_start_seconds=start,window_end_seconds=end,
        window_end_exclusive=end_exclusive)


def measure(case,result,baseline,times):
    ev=events(result,times,margin=4,stable=3,refractory=.5)
    a_start,a_end=case['a_start_seconds'],case['a_end_seconds']
    b_start,b_end=case['b_start_seconds'],case['b_end_seconds']
    a_limit=min(a_start+1.5,b_start)
    a=one_window(result,times,ev,a_start,a_end,a_limit,case['a_label'],end_exclusive=a_limit==b_start)
    b=one_window(result,times,ev,b_start,b_end,b_start+1.5,case['b_label'])
    shared=baseline['valid']&result['valid']&(times>=b_start)
    bvalid=result['valid']&(times>=b_start)&(times<=b_start+1.5)
    pred=result['logits'].argmax(axis=0)
    old=int(np.count_nonzero(bvalid&(pred==case['a_label'])))
    active=result['active']
    bframes=(times>=b_start)&(times<b_end)
    return dict(a=a,b=b,counts=activity_counts(result),
        old_a_top1_b_window_frames=old,old_a_top1_b_window_valid_frames=int(bvalid.sum()),
        old_a_top1_b_window_fraction=old/int(bvalid.sum()) if bvalid.any() else None,
        b_active_fraction=float(active[bframes].mean()) if bframes.any() else None,
        compared_logit_values=int(shared.sum()*12),
        differing_logit_values=int(np.count_nonzero(result['logits'][:,shared]!=baseline['logits'][:,shared])),
        events=[[float(t),int(k)] for t,k in ev])


def summarize(rows):
    groups={}
    for row in rows:
        condition=row['condition']['name']
        for group in ('all',condition):
            for policy,metric in row['metrics'].items():
                groups.setdefault(group,{}).setdefault(policy,[]).append((row,metric))
    answer={}
    for group,policies in groups.items():
        answer[group]={}
        for policy,items in policies.items():
            target={}
            for word in ('a','b'):
                lost=sum(row['metrics']['baseline'][word]['detected'] and not m[word]['detected'] for row,m in items)
                gained=sum(not row['metrics']['baseline'][word]['detected'] and m[word]['detected'] for row,m in items)
                delays=[m[word]['first_correct_seconds']-row['metrics']['baseline'][word]['first_correct_seconds']
                    for row,m in items if m[word]['detected'] and row['metrics']['baseline'][word]['detected']]
                target[word]=dict(cases=len(items),detected=sum(m[word]['detected'] for _,m in items),
                    recall_percent=100*sum(m[word]['detected'] for _,m in items)/len(items),
                    baseline_detected_lost=lost,baseline_missed_gained=gained,
                    wrong_keyword_events=sum(m[word]['wrong_keyword_events'] for _,m in items),
                    first_correct_in_tail=sum(m[word]['first_correct_is_tail'] for _,m in items),
                    valid_frames=sum(m[word]['valid_frames'] for _,m in items),
                    total_window_frames=sum(m[word]['total_window_frames'] for _,m in items),
                    added_latency_p50_ms=float(np.median(delays)*1000) if delays else None,
                    added_latency_p95_ms=float(np.quantile(delays,.95)*1000) if delays else None)
            total=sum(m['counts']['total_frames'] for _,m in items)
            work=sum(m['counts']['processed_frames'] for _,m in items)
            old=sum(m['old_a_top1_b_window_frames'] for _,m in items)
            valid=sum(m['old_a_top1_b_window_valid_frames'] for _,m in items)
            target.update(cases=len(items),unique_b_sources=len({r['b_source'] for r,_ in items}),
                processed_frames=work,total_frames=total,
                real_nn_update_reduction_percent=100*(1-work/total),
                wake_count=sum(m['counts']['wake_count'] for _,m in items),
                reset_count=sum(m['counts']['reset_count'] for _,m in items),
                template_restores=sum(m['counts']['template_restores'] for _,m in items),
                old_a_top1_fraction_of_b_valid=old/valid if valid else None)
            answer[group][policy]=target
    return answer


def protocol(output):
    output.mkdir(parents=True,exist_ok=True)
    record=dict(format='kws_silence_fair_software_protocol_r2',
        holds=list(HOLDS),states=list(STATES),branches=['fe_relative','oracle_clip'],
        relative_gate=dict(score='a8_mean',on='max(q99(first217),-119.4)',off='on-1',warm=217,
            assumption='The initial 2.4s contains background only; reused R1 rule, no R2 threshold tuning'),
        static_appendix=dict(score='a8_mean',on=-119.4,off=-121.4,warm=217,
            scope='mask statistics only; all-awake masks imply exact baseline semantics'),
        oracle='complete labelled A/B clip intervals on the FE available-time timeline, with the same column hold; not phoneme VAD',
        hold_definition='hold0: first low frame sleeps; positive H: H-th consecutive below-off frame already sleeps; hysteresis band clears low count; same-frame on wake',
        event_rule=dict(margin=4,stable=3,refractory_seconds=.5),
        word_windows='A=[a_start,min(a_start+1.5,b_start)), except nontruncated upper endpoint inclusive; B=[b_start,b_start+1.5]',
        template='logical precomputed zero-PCM steady-state snapshot; software prefill is not runtime work or 217 hardware clocks',
        reported_cost='real input update frames, wake/reset/template count, exact sleep runs; no hardware cycles, access energy or mW',
        quality_reporting='Always report both A/B paired losses/gains, wrong events, old-A top1 and latency; retain every cell. Any filter for observed zero extra A/B misses and no excess wrong events is descriptive, not proof of noninferiority.',
        data_requirement='Use data_r2: A/B each calibrated to active-support RMS1024 PCM counts; shared target-SNR background; if necessary scale the entire stream uniformly to prevent clipping. Dataset protocol supplies exact gains.',
        source_sha256=sha(Path(__file__)),
        integer_evaluator_sha256=sha(ROOT/'tools/kws_silence_stream.py'),
        original_event_source_sha256=sha(ROOT/'scripts/research/kws_silence_experiment.py'),
        selection='No fitting, no test parameter selection, all predeclared policies reported. R1-informed development follow-up, not an independent new blind test.')
    path=output/'protocol.json'
    if path.exists():
        if json.loads(path.read_text(encoding='utf-8'))!=record:
            raise ValueError('Protocol is immutable; use a new protocol output')
    else:
        dump(path,record)
    return record


def run(args):
    protocol_dir=BASE/'evaluator_protocol_r3'
    protocol(protocol_dir)
    manifest=json.loads(args.manifest.read_text(encoding='utf-8'))
    selected=[c for c in manifest['cases'] if c['split']==args.split]
    if args.limit:
        selected=selected[:args.limit]
    if not selected:
        raise ValueError('No selected cases')
    out=args.output
    out.mkdir(parents=True,exist_ok=False)
    (out/'traces').mkdir()
    dump(out/'freeze.json',dict(protocol_sha256=sha(protocol_dir/'protocol.json'),
        data_manifest_sha256=sha(args.manifest),split=args.split,selected_cases=len(selected),
        limit=args.limit,selected_case_ids=[c['id'] for c in selected]))
    torch.set_num_threads(2)
    engine=SilenceStreamEvaluator()
    zero=extract(np.zeros(1600,np.int16))['features'][:,0]
    rows=[];started=time.monotonic()
    engine_calls=0
    for index,case in enumerate(selected):
        tracepath=ROOT/case['feature_path']
        actual_feature_sha256=sha(tracepath)
        if case.get('feature_sha256',actual_feature_sha256)!=actual_feature_sha256:
            raise ValueError('Feature trace differs from frozen data manifest')
        with np.load(tracepath,allow_pickle=False) as data:
            features=data['features'];times=data['times']
            scores=features.astype(np.float64).mean(axis=0)
            if 'score_a8_mean' in data:
                np.testing.assert_array_equal(scores,data['score_a8_mean'])
        baseline=engine.evaluate(features)
        engine_calls+=1
        metrics={'baseline':measure(case,baseline,baseline,times)}
        trace=dict(times=times,score_a8_mean=scores,
            baseline_logits=baseline['logits'],baseline_valid=baseline['valid'],baseline_active=baseline['active'])
        static_appendix={}
        cache={}
        for hold in HOLDS:
            masks=make_masks(case,times,scores,hold)
            static=gate_mask(scores,hold=hold)
            static_appendix[str(hold)]=dict(all_awake=bool(static.all()),
                counts=activity_counts(dict(active=static,processed_frames=int(static.sum()),strategy='freeze',template_restores=0)),
                classification_evaluated=False,
                all_awake_baseline_equivalence=bool(static.all()))
            trace[f'static_hold{hold}_active']=static
            if hold:
                on=relative_threshold(scores)
                np.testing.assert_array_equal(masks['fe_relative'],original_gate(scores,on,1.,hold))
                np.testing.assert_array_equal(static,original_gate(scores,-119.4,2.,hold))
            for branch,mask in masks.items():
                for state in STATES:
                    key=(state,mask.tobytes())
                    if mask.all():
                        result=dict(baseline,strategy=state)
                    elif key in cache:
                        result=cache[key]
                    else:
                        result=engine.evaluate(features,mask,strategy=state,template_feature=zero)
                        cache[key]=result;engine_calls+=1
                    np.testing.assert_array_equal(mask,result['active'])
                    name=f'{branch}_hold{hold}_{state}'
                    metrics[name]=measure(case,result,baseline,times)
                    trace.update({name+'_logits':result['logits'],name+'_valid':result['valid'],name+'_active':result['active']})
                # The same object mask and equality check above ensure no
                # state policy silently obtains a different gate decision.
        np.savez_compressed(out/'traces'/f'{case["id"]}.npz',**trace)
        row=dict(id=case['id'],split=case['split'],group_id=case['group_id'],
            a_source=case['a_source'],b_source=case['b_source'],a_label=case['a_label'],b_label=case['b_label'],
            condition=case['condition'],source_feature_path=case['feature_path'],
            source_feature_sha256=actual_feature_sha256,
            relative_on=relative_threshold(scores),relative_off=relative_threshold(scores)-1.,
            static_appendix=static_appendix,metrics=metrics)
        rows.append(row)
        with (out/'cases.jsonl').open('a',encoding='utf-8') as f:
            f.write(json.dumps(row,ensure_ascii=False,allow_nan=False)+'\n')
        if index%10==0 or index+1==len(selected):
            print(f'{args.split}: cases {index+1}/{len(selected)}, integer calls={engine_calls}, elapsed={time.monotonic()-started:.1f}s',flush=True)
    report=dict(status='PASS',protocol_sha256=sha(protocol_dir/'protocol.json'),
        binding=engine.binding,split=args.split,cases=len(rows),
        unique_b_sources=len({r['b_source'] for r in rows}),
        identical_gate_masks_for_three_states=True,positive_holds_reproduce_r1_gate=True,
        integer_evaluator_calls=engine_calls,elapsed_seconds=time.monotonic()-started,
        summary=summarize(rows),
        limitations=['Software comparison only; no training or hardware modifications.',
            'Snapshot initialization is a mathematical state operation; its transfer cost is not claimed zero.',
            'Event clocks exclude compute and restore time; reset cold-start invalid frames are included.',
            'Clip-boundary oracle is not a deployable voice detector.',
            'Relative gate assumes the initial quiet prefix and reuses a previously studied rule; this is not a new independent blind-test claim.',
            'Wrong events are window counts, not product FAR.',
            'Related variants share B sources and preceding words; cases are not independent.',
            'History checkpoint training overlap is unresolved; consult data manifest for new source overlap.'])
    dump(out/'report.json',report)
    print(json.dumps({p:dict(b_detected=m['b']['detected'],b_lost=m['b']['baseline_detected_lost'],
        b_wrong=m['b']['wrong_keyword_events'],update_reduction=m['real_nn_update_reduction_percent'])
        for p,m in report['summary']['all'].items()},indent=2),flush=True)


def benchmark(output):
    protocol(BASE/'evaluator_protocol_r3')
    output.mkdir(parents=True,exist_ok=False)
    torch.set_num_threads(2)
    engine=SilenceStreamEvaluator()
    features=np.frombuffer((ROOT/'build/kws_v3/stream_r1/fixture/session0_input.bin').read_bytes(),np.int8).reshape(-1,40).T
    x=np.tile(features,(1,3))[:,:900].copy()
    times=np.arange(x.shape[1])*.01+.014
    case=dict(a_start_seconds=2.4,a_end_seconds=3.4,b_start_seconds=6.4,b_end_seconds=7.4,
        a_label=2,b_label=3)
    scores=x.astype(np.float64).mean(axis=0)
    zero=extract(np.zeros(1600,np.int16))['features'][:,0]
    started=time.monotonic()
    baseline=engine.evaluate(x)
    measurements={}
    for hold in HOLDS:
        for branch,mask in make_masks(case,times,scores,hold).items():
            for state in STATES:
                r=engine.evaluate(x,mask,strategy=state,template_feature=zero)
                measurements[f'{branch}_hold{hold}_{state}']=measure(case,r,baseline,times)
    report=dict(status='PASS',frames=x.shape[1],policies=len(measurements),
        elapsed_seconds=time.monotonic()-started,binding=engine.binding,
        scope='Numerical-interface benchmark, synthetic joined A8 inputs; no recognition or hardware claim')
    dump(output/'report.json',report)
    print(json.dumps(report,indent=2),flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--manifest',type=Path,default=BASE/'data_r2/manifest.json')
    p.add_argument('--split',choices=['valid','test'])
    p.add_argument('--output',type=Path)
    p.add_argument('--limit',type=int,default=0)
    p.add_argument('--benchmark',type=Path)
    args=p.parse_args()
    if args.benchmark:
        benchmark(args.benchmark)
    else:
        if not args.split or not args.output:
            p.error('--split and --output are required for an evaluation run')
        run(args)
