"""Frozen software-only PCM-stream study of quiet gating for VB31.

No training, production-model edits, RTL changes, or power signoff. Thresholds
come from the separately frozen validation FE study, never from these test cases.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import soundfile as sf
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_fe import extract
from tools.kws_silence_stream import SilenceStreamEvaluator

DATA = ROOT / 'build/silence_gate_r1_20261111/data/selection_r1/manifest.json'
RATE = 16000


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def dump(path, value):
    Path(path).write_text(json.dumps(value, indent=2, ensure_ascii=False, allow_nan=False)+'\n', encoding='utf-8')


def pcm(row):
    x, sr = sf.read(ROOT / row['local_path'], dtype='int16')
    if sr != RATE or x.ndim != 1:
        raise ValueError('Not mono PCM16/16k')
    return x


def gate(scores, threshold, off_delta, hold=20, warm=217):
    """Causal hysteresis: immediate activity, hangover after lower threshold.

    The initial 217 updates form a shared cold-start baseline; they are included
    in all work counts. No labels, future samples or NN scores drive this gate.
    """
    active = np.empty(len(scores), bool)
    awake, quiet = True, 0
    for n, value in enumerate(scores):
        if n < warm:
            active[n] = True
            continue
        if value >= threshold:
            awake, quiet = True, 0
        elif awake:
            quiet = quiet+1 if value < threshold-off_delta else 0
            if quiet >= hold:
                awake = False
        active[n] = awake
    return active


def voiced_intervals(mask, minimum=3):
    changes = np.diff(np.r_[False, mask, False].astype(np.int8))
    return [(int(a), int(b)) for a,b in zip(np.flatnonzero(changes==1), np.flatnonzero(changes==-1)) if b-a>=minimum]


def events(result, times, margin=4, stable=3, refractory=.5):
    """Research event rule, shared by baseline and gated paths; not firmware.

    A gap in valid outputs breaks stability. Per-label refractory allows repeat
    events only after 0.5 s; no cached logits are issued while the NN is asleep.
    """
    logits = result['logits'].astype(np.int16)
    predicted = logits.argmax(axis=0)
    sorted_scores = np.sort(logits, axis=0)
    confident = sorted_scores[-1]-sorted_scores[-2] >= margin
    run, last, last_wall = 0, -1, -2
    emitted, last_emitted = [], {}
    for t in range(len(times)):
        label = int(predicted[t])
        if not result['valid'][t] or not confident[t] or label<2:
            run, last = 0, -1
            continue
        run = run+1 if label==last and t==last_wall+1 else 1
        last, last_wall = label, t
        if run>=stable and times[t]-last_emitted.get(label, -1e9)>=refractory:
            emitted.append((float(times[t]), label))
            last_emitted[label] = float(times[t])
    return emitted


def case_metrics(result, baseline, times, active, start, label, margin=4):
    target_end = start+1.5
    ev = events(result, times, margin)
    target = [(t,k) for t,k in ev if start<=t<=target_end]
    correct = [t for t,k in target if k==label]
    window = (times>=start)&(times<=target_end)&result['valid']
    old = baseline['valid']&result['valid']&(times>=start)
    # Deterministic point 200 ms after clip end, with at most 50 ms staleness.
    point = np.flatnonzero(result['valid']&(times<=start+1.2)&(times>=start+1.15))
    final = int(result['logits'][:,point[-1]].argmax()) if len(point) else -1
    return dict(detected=bool(correct), first_correct_seconds=(correct[0]-start if correct else None),
        wrong_keyword_events=sum(k!=label for _,k in target), point_prediction=final,
        point_correct=final==label, window_decisions=int(window.sum()),
        active_frames=int(active.sum()), total_frames=len(active),
        processed_frames=result['processed_frames'], template_restores=result['template_restores'],
        compared_logits=int(old.sum()*12), logit_differences=int(np.count_nonzero(result['logits'][:,old]!=baseline['logits'][:,old])),
        b_active_fraction=float(active[(times>=start)&(times<start+1)].mean()))


def conditions(index):
    # Predeclared balanced core plus a small stress grid, no accuracy filtering.
    values=[('zero_gap1',1.,0.,1.,False,False),
            ('noise32_gap1',1.,32.,1.,False,False),
            ('weak_noise8',1.,8.,.0625,False,False)]
    if index%10<2:
        values += [('short_gap',.1,0.,1.,False,False),
                   ('long_gap',3.,0.,1.,False,False),
                   ('same_word',1.,0.,1.,True,False),
                   ('no_previous',1.,0.,1.,False,True)]
    return values


def make_stream(a, b, noise, index, condition):
    name, gap, noise_rms, gain, same, no_previous = condition
    lead, clip, tail = int(2.4*RATE), RATE, int(1.2*RATE)
    start_a, start_b = lead, lead+clip+int(gap*RATE)
    length=start_b+clip+tail
    background=np.resize(np.roll(noise, (index*7193)%len(noise)), length).astype(np.float64)
    rms=np.sqrt(np.mean(background**2))
    background *= noise_rms/max(rms,1)
    signal=np.zeros(length, np.float64)
    def add(x, at, scale):
        n=min(len(x),clip)
        signal[at:at+n]+=x[:n].astype(np.float64)*scale
    if not no_previous:
        add(b if same else a,start_a,1.)
    add(b,start_b,gain)
    out=np.clip(np.rint(signal+background),-32768,32767).astype(np.int16)
    return out, dict(name=name,gap_seconds=gap,noise_rms_counts=noise_rms,b_gain=gain,
        same_word=same,no_previous=no_previous,start_a=start_a/RATE,start_b=start_b/RATE,
        pcm_sha256=hashlib.sha256(out.astype('<i2').tobytes()).hexdigest())


def summarize(rows):
    groups={}
    for row in rows:
        for name, m in row['metrics'].items():
            buckets=['all',row['condition']['name']]
            if row['condition']['name'] in ('zero_gap1','noise32_gap1','weak_noise8'):
                buckets.append('core')
            for condition in buckets:
                v=groups.setdefault(condition,{}).setdefault(name,[])
                v.append((row,m))
    answer={}
    for condition, strategies in groups.items():
        answer[condition]={}
        for strategy,items in strategies.items():
            n=len(items)
            lost=sum(r['metrics']['baseline']['detected'] and not m['detected'] for r,m in items)
            gained=sum(not r['metrics']['baseline']['detected'] and m['detected'] for r,m in items)
            delays=[m['first_correct_seconds']-r['metrics']['baseline']['first_correct_seconds'] for r,m in items
                    if m['detected'] and r['metrics']['baseline']['detected']]
            total=sum(m['total_frames'] for _,m in items)
            work=sum(m['processed_frames'] for _,m in items)
            wakes=sum(m['template_restores'] for _,m in items)
            answer[condition][strategy]=dict(cases=n,detected=sum(m['detected'] for _,m in items),
                recall_percent=100*sum(m['detected'] for _,m in items)/n,
                baseline_detected_lost=lost,baseline_missed_gained=gained,
                point_correct=sum(m['point_correct'] for _,m in items),
                point_accuracy_percent=100*sum(m['point_correct'] for _,m in items)/n,
                wrong_keyword_events=sum(m['wrong_keyword_events'] for _,m in items),
                real_nn_update_reduction_percent=100*(1-work/total),
                synthetic_template_prefill_frames=217*wakes,
                naive_prefill_inclusive_reduction_percent=100*(1-(work+217*wakes)/total),
                added_latency_p50_ms=float(np.median(delays)*1000) if delays else None,
                added_latency_p95_ms=float(np.quantile(delays,.95)*1000) if delays else None)
    return answer


def run(args):
    out=args.output;out.mkdir(parents=True,exist_ok=False)
    torch.set_num_threads(2)
    data=json.loads(DATA.read_text(encoding='utf-8'))
    # Root supplies an explicit validation-frozen threshold, not test tuning.
    config=json.loads(args.config.read_text(encoding='utf-8'))
    freeze=dict(kind='VB31 software quiet gating; no training/RTL/power measurement',
        data_manifest_sha256=sha(DATA),config=config,config_sha256=sha(args.config),
        evaluator_sha256=sha(Path(__file__)),fe_sha256=sha(ROOT/'scripts/research/kws_silence_fe.py'),
        model_evaluator_sha256=sha(ROOT/'tools/kws_silence_stream.py'),split=args.split,
        conditions_description='three core conditions per B; extra gap/same/no-previous grid for index%10<2',
        event_rule=dict(margin=config.get('margin',4),stable_frames=3,refractory_seconds=.5,
                        b_window_seconds=[0,1.5],point_seconds=1.2,point_max_age_seconds=.05),
        warning='historical model training overlap unresolved; related variants are not independent samples')
    dump(out/'freeze.json',freeze)
    engine=SilenceStreamEvaluator()
    source=data.get('speech',data.get('samples'))
    selected=[r for r in source if r['split']==args.split and r['label']>=2]
    if args.limit: selected=selected[:args.limit]
    all_speech=[r for r in source if r['split']==args.split and r['label']>=2]
    noises=[r for r in data.get('noise',data.get('background',[])) if r['split']==args.split]
    if not selected or not noises: raise ValueError('No selected keyword/noise records')
    noise_audio=[pcm(r) for r in noises]
    zero=extract(np.zeros(1600,np.int16))['features'][:,0]
    rows=[]; started=time.monotonic()
    (out/'traces').mkdir()
    for index,brow in enumerate(selected):
        # Fixed different-class predecessor where possible; no model filtering.
        candidates=[r for r in all_speech if r['label']!=brow['label']]
        arow=candidates[(index*17)%len(candidates)]
        a,b=pcm(arow),pcm(brow)
        for condition in conditions(index):
            wave,meta=make_stream(a,b,noise_audio[index%len(noises)],index,condition)
            fe=extract(wave); x=fe['features'];times=fe['available_sample']/RATE
            oracle=((times>=meta['start_a'])&(times<meta['start_a']+1.2) if not meta['no_previous'] else np.zeros(len(times),bool))
            oracle|=(times>=meta['start_b'])&(times<meta['start_b']+1.2)
            oracle[:217]=True
            real=gate(fe['scores'][config['score']],config['threshold'],config['off_delta'],config['hold_frames'])
            baseline=engine.evaluate(x)
            results={'baseline':baseline}
            for mode,mask in [('ideal',oracle),('fe',real)]:
                for strategy in ['freeze','reset','template']:
                    results[mode+'_'+strategy]=engine.evaluate(x,mask,strategy=strategy,template_feature=zero)
            metrics={name:case_metrics(r,baseline,times,r['active'],meta['start_b'],brow['label'],config.get('margin',4)) for name,r in results.items()}
            cid=f'{index:04d}_{meta["name"]}'
            row=dict(id=cid,b_label=brow['label'],b_word=brow['word'],b_source=brow['relative_path'],
                b_speaker=brow['speaker'],a_source=(None if meta['no_previous'] else brow['relative_path'] if meta['same_word'] else arow['relative_path']),condition=meta,metrics=metrics)
            rows.append(row)
            # Preserve every generated feature and all predictions for replay.
            np.savez_compressed(out/'traces'/f'{cid}.npz',features=x,times=times,ideal_active=oracle,fe_active=real,
                **{name+'_logits':r['logits'] for name,r in results.items()},
                **{name+'_valid':r['valid'] for name,r in results.items()})
            with (out/'cases.jsonl').open('a',encoding='utf-8') as f:
                f.write(json.dumps(row,ensure_ascii=False)+'\n')
        if (index+1)%10==0 or index==0:
            print(f'{args.split} B={index+1}/{len(selected)} cases={len(rows)} elapsed={time.monotonic()-started:.1f}s',flush=True)
    summary=summarize(rows)
    report=dict(freeze=freeze,binding=engine.binding,unique_b_utterances=len(selected),cases=len(rows),
        elapsed_seconds=time.monotonic()-started,summary=summary,
        limitations=['constructed GSC single-word streams, not natural conversational speech',
                    'ideal gate is an annotated full-clip boundary plus 200ms hangover, not phoneme-perfect VAD',
                    'same_word events can reflect old-word persistence; report separately, not independent recognition proof',
                    'no new microphone quiet-room recordings; noise sources limited',
                    'template uses a zero-PCM steady history, no storage/write-energy claim',
                    'NN updates are work proxies; no SRAM access or physical power measurement',
                    'event policy is research-only; no deployed firmware wake policy',
                    'historical checkpoint training overlap unresolved'])
    dump(out/'report.json',report)
    print(json.dumps(summary['all'],indent=2),flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--split',choices=['valid','test'],required=True)
    p.add_argument('--config',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--limit',type=int,default=0)
    run(p.parse_args())
