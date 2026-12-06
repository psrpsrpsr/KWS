"""Evaluate actual signed-A8 output columns under H51; legacy events are secondary."""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.evaluate_kws_quiet_r2 import (
    EVENT_WINDOW_SECONDS, GATE, OFF_SUM, ON_SUM, b_wake_index, event_window, model_identity,
)
from scripts.research.kws_silence_experiment import events
from scripts.research.sweep_kws_quiet_fixed_gate import fixed_mask, read_fold
from scripts.research.train_kws_quiet_h51 import save_json, sha
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator

HISTORICAL_SHA = '5d0a186b816c076df2eb0e2bbda53c34ee41607422a4cdbe075df49597fd4f9a'
PROTOCOL = ROOT / 'docs/verification/kws_quiet_r3_20261124/protocol.md'


def read(path):
    return json.loads(path.read_text(encoding='utf-8'))


def counts(pred, valid, region):
    observed = pred[region & valid]
    return dict(total_frames=int(region.sum()), valid_frames=len(observed),
                keyword_frames=int((observed >= 2).sum()), unknown_frames=int((observed == 1).sum()),
                silence_frames=int((observed == 0).sum()))


def positions(pred, tied, valid, times, start, stop, label):
    region = valid & (times >= start) & (times < stop)
    observed = np.flatnonzero(region)
    keywords = np.flatnonzero(region & (pred >= 2))
    correct = np.flatnonzero(region & (pred == label))
    first = int(keywords[0]) if len(keywords) else None
    strict = np.flatnonzero(region & (pred >= 2) & ~tied)
    return dict(first='none' if first is None else 'correct' if pred[first] == label else 'wrong',
                strict_first='none' if not len(strict) else 'correct' if pred[strict[0]] == label else 'wrong',
                raw_label=int(pred[observed[0]]) if len(observed) else None,
                first_label=int(pred[first]) if first is not None else None,
                first_tied=bool(tied[first]) if first is not None else None,
                ever_correct=bool(len(correct)), valid_frames=len(observed),
                correct_ms=round(float(times[correct[0]] - start)*1000, 3) if len(correct) else None)


def measure(row, times, result, mask):
    scores, valid = result['logits'], result['valid']
    pred = np.argmax(scores, axis=0)
    tied = (scores == np.max(scores, axis=0)).sum(axis=0) > 1
    found = events(result, times)
    out = dict(id=row['id'], background=bool(row.get('background_source')), kind=row['kind'],
               valid_frames=int(valid.sum()), total_frames=len(times), active_frames=int(mask.sum()),
               tied_frames=int((valid & tied).sum()), targets=[], oov_body=[], oov_tail=[])
    for side in ('a', 'b'):
        label = int(row[side + '_label'])
        if label == 0:
            continue
        onset, end = row[side+'_start_seconds'], row[side+'_end_seconds']
        next_onset = row['b_start_seconds'] if side == 'a' else np.inf
        stop = min(onset + EVENT_WINDOW_SECONDS, next_onset)
        if label >= 2:
            target = positions(pred, tied, valid, times, onset, stop, label)
            target.update(side=side, label=label, speaker=row.get(side+'_speaker'))
            out['targets'].append(target)
            if side == 'b':
                wake = b_wake_index(row, times, mask)
                if wake is not None:
                    start = float(times[wake])
                    out['wake'] = positions(pred, tied, valid, times, start, stop, label)
                    out['wake'].update(label=label, speaker=row.get('b_speaker'), wake_frame=wake)
                    out['historical_wake'] = event_window(found, start, stop, label, start)['first']
                clip = (times >= onset) & (times < end)
                out['b_active_in_clip'] = bool(mask[clip].any())
        elif label == 1:
            body_start = row.get(side+'_active_start_seconds', onset+.45)
            body_end = row.get(side+'_active_end_seconds', end)
            body = counts(pred, valid, (times >= body_start) & (times < body_end))
            body.update(side=side, speaker=row.get(side+'_speaker'))
            out['oov_body'].append(body)
            out['oov_tail'].append(counts(pred, valid, (times >= end) & (times < min(end+.60, next_onset))))
    if not out['targets']:
        out['negative_events'] = len(found)
        out['seconds'] = row['pcm_samples']/16000 if 'pcm_samples' in row else float(times[-1])
        out['negative'] = counts(pred, valid, np.ones(len(times), dtype=bool))
    return out


def combine(elems):
    keys = ['total_frames', 'valid_frames', 'keyword_frames', 'unknown_frames', 'silence_frames']
    result = {k: sum(v[k] for v in elems) for k in keys}
    result['windows'] = len(elems)
    result['windows_with_keyword'] = sum(v['keyword_frames'] > 0 for v in elems)
    return result


def summarize(rows):
    w = [r['wake'] for r in rows if 'wake' in r]
    d = [x['correct_ms'] for x in w if x['ever_correct']]
    first = {f'first_{k}':sum(x['first']==k for x in w) for k in ('correct','wrong','none')}
    targets = [t for r in rows for t in r['targets']]
    neg = [r for r in rows if 'negative' in r]
    bg = [r for r in neg if r['kind']=='background_only']
    return dict(wake=dict(**first, cases=len(w), missed=sum(not v['ever_correct'] for v in w),
                raw_first_label_histogram=dict(Counter(str(v['raw_label']) for v in w)),
                first_tied=sum(v['first_tied'] is True for v in w),
                unique_top_first_correct=sum(v['strict_first']=='correct' for v in w),
                median_correct_ms=float(np.median(d)) if d else None,
                p95_correct_ms=float(np.quantile(d,.95)) if d else None),
                targets=dict(cases=len(targets), missed=sum(not t['ever_correct'] for t in targets),
                             without_valid_frames=sum(t['valid_frames']==0 for t in targets),
                             b_no_active_in_clip=sum(r.get('b_active_in_clip') is False for r in rows)),
                gate=dict(active_frames=sum(r['active_frames'] for r in rows),total_frames=sum(r['total_frames'] for r in rows)),
                output=dict(valid_frames=sum(r['valid_frames'] for r in rows),top_tied_frames=sum(r['tied_frames'] for r in rows)),
                oov_body=combine([t for r in rows for t in r['oov_body']]),
                oov_tail=combine([t for r in rows for t in r['oov_tail']]),
                negative=combine([r['negative'] for r in neg]), background=combine([r['negative'] for r in bg]),
                history=dict(negative_events=sum(r['negative_events'] for r in neg),
                    negative_seconds=sum(r['seconds'] for r in neg),
                    background_events=sum(r['negative_events'] for r in bg),
                    wake_first_counts=dict(Counter(r['historical_wake'] for r in rows if 'wake' in r))))


def paired(a, b):
    """Pair sessions; bootstrap B-speakers for wake and OOV speakers for body."""
    if [r['id'] for r in a] != [r['id'] for r in b]:
        raise ValueError('Pairing requires identical sessions')
    wake = []
    target = []
    groups = {k:{} for k in ('wake_first_correct','target_hit','oov_keyword')}
    def add(k, group, num, den):
        if group not in groups[k]:
            groups[k][group] = [0,0]
        groups[k][group][0] += num
        groups[k][group][1] += den
    for x,y in zip(a,b,strict=True):
        if ('wake' in x) != ('wake' in y):
            raise AssertionError('Wake cohort changed')
        if 'wake' in x:
            old,new = x['wake'],y['wake']
            if old['wake_frame'] != new['wake_frame']:
                raise AssertionError('Gate changed')
            pair = (old['first']=='correct', new['first']=='correct')
            wake.append(pair)
            add('wake_first_correct',old['speaker'] or x['id'],int(pair[1])-int(pair[0]),1)
        for old,new in zip(x['targets'],y['targets'],strict=True):
            pair = (old['ever_correct'],new['ever_correct'])
            target.append(pair)
            add('target_hit',old['speaker'] or x['id'],int(pair[1])-int(pair[0]),1)
        for old,new in zip(x['oov_body'],y['oov_body'],strict=True):
            if new['valid_frames'] != old['valid_frames']:
                raise AssertionError('OOV exposure changed')
            add('oov_keyword',old['speaker'] or x['id'],new['keyword_frames']-old['keyword_frames'],old['valid_frames'])
    def flips(pairs):
        return dict(lost=sum(v and not w for v,w in pairs), gained=sum(w and not v for v,w in pairs))
    rng = np.random.default_rng(20261124)
    ci = {}
    for key, values in groups.items():
        data = np.array(list(values.values()),np.int64)
        if not len(data):
            continue
        sample = data[rng.integers(0,len(data),(2000,len(data)))].sum(axis=1)
        nonzero = sample[:,1]>0
        if nonzero.any():
            dif = 100*sample[nonzero,0]/sample[nonzero,1]
            ci[key] = dict(speakers=len(data), delta_pp=100*float(data[:,0].sum())/data[:,1].sum(),
                           interval95_pp=np.quantile(dif,[.025,.975]).tolist())
    return dict(wake_first=flips(wake), target_hit=flips(target), speaker_bootstrap=ci)


def run(args):
    data, rows, digest = read_fold(args.dataset,args.split)
    paths = dict(item.split('=',1) for item in args.model)
    if len(paths)!=len(args.model) or not all(name.isidentifier() for name in paths):
        raise ValueError('Expected unique model identifiers')
    engines = {k:CandidateSilenceEvaluator(Path(v)) for k,v in paths.items()}
    identity = {k:model_identity(e,Path(paths[k])) for k,e in engines.items()}
    meta = dict(fold_sha256=digest,fold_manifest_sha256=sha(args.dataset/f'{args.split}_manifest.json'),
                gate=GATE, script_sha256=sha(Path(__file__)),protocol_sha256=sha(PROTOCOL))
    if args.split == 'holdout':
        if args.historical:
            if digest!=HISTORICAL_SHA:
                raise ValueError('Diagnostic replay restricted to the opened R2 holdout')
        elif not args.lock or read(args.lock)!=dict(models=identity,**meta):
            raise ValueError('Holdout model, inputs or protocol differ from lock')
    args.output.mkdir(parents=True,exist_ok=False)
    results,model_rows = {},{}
    for name,engine in engines.items():
        scores = np.zeros((len(rows),12,len(data['times'])),np.int8)
        valid = np.zeros((len(rows),len(data['times'])),bool)
        cases = []
        for i,(row,length) in enumerate(zip(rows,data['lengths'],strict=True)):
            codes = data['features'][i,:,:length]
            mask = fixed_mask(codes.sum(axis=0,dtype=np.int16),ON_SUM,OFF_SUM)
            result = engine.evaluate(codes,mask,strategy='template',
                        template_feature=np.asarray(engine.template['fe_quiet_feature'],np.int8))
            if not np.array_equal(mask,result['active']) or result['logits'].dtype!=np.int8:
                raise ValueError('Replay gate or score type changed')
            scores[i,:,:length],valid[i,:length] = result['logits'],result['valid']
            cases.append(measure(row,data['times'][:length],result,mask))
        score_path = args.output/f'{name}.npz'
        np.savez_compressed(score_path,logits=scores,valid=valid,lengths=data['lengths'],times=data['times'])
        save_json(args.output/f'{name}.json',cases)
        results[name]=dict(identity=identity[name],metrics=summarize(cases),scores_sha256=sha(score_path))
        model_rows[name]=cases
        print(name,results[name]['metrics'],flush=True)
    comparisons = {name:{base:paired(model_rows[base],values) for base in ('vq01','late_fixed_s97')
                         if base in model_rows and name!=base} for name,values in model_rows.items()}
    save_json(args.output/'report.json', dict(status='PASS',split=args.split,models=results,paired=comparisons,
              lock_sha256=sha(args.lock) if args.lock else None,**meta))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset',type=Path,required=True)
    parser.add_argument('--model',action='append',required=True)
    parser.add_argument('--split',choices=['dev','holdout'],required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--historical',action='store_true')
    parser.add_argument('--lock',type=Path)
    args=parser.parse_args()
    torch.set_num_threads(1)
    run(args)
