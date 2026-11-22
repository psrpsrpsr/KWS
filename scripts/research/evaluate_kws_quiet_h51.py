"""Evaluate a frozen H51 candidate using authenticated ABI2 integer inference."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_fe import extract
from scripts.research.train_kws_quiet_h51 import case_performance, load_split, save_json, summary
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_silence_fair import gate_mask, relative_threshold
from tools.kws_silence_stream import SilenceStreamEvaluator


def run(args):
    fold = load_split(args.dataset, args.split)
    data, _, digest = fold
    baseline = SilenceStreamEvaluator()
    candidate = CandidateSilenceEvaluator(args.candidate)
    quiet = extract(np.zeros(1600, np.int16))['features'][:,0]
    policies = dict(stock_always=(baseline,'baseline','all'),
                    tuned_always=(candidate,'baseline','all'),
                    stock_template_fe=(baseline,'template','fe'),
                    tuned_template_fe=(candidate,'template','fe'),
                    stock_template_oracle=(baseline,'template','oracle'),
                    tuned_template_oracle=(candidate,'template','oracle'),
                    stock_freeze_fe=(baseline,'freeze','fe'),
                    stock_freeze_long=(baseline,'freeze','long'),
                    stock_reset_fe=(baseline,'reset','fe'))
    if args.freeze_candidate:
        policies['tuned_freeze_long'] = (CandidateSilenceEvaluator(args.freeze_candidate),'freeze','long')
    size, _, width = data['features'].shape
    logits = {name:np.zeros((size,12,width),np.int8) for name in policies}
    cache = {f'{prefix}_{name}':np.zeros((size,width),bool) for prefix in ('active','valid') for name in policies}
    args.output.mkdir(parents=True, exist_ok=False)
    for i, length in enumerate(data['lengths']):
        x = data['features'][i,:,:length]
        scores = x.mean(axis=0,dtype=np.float64)
        on = relative_threshold(scores)
        masks = dict(all=np.ones(length,bool), fe=data['fe_mask'][i,:length], oracle=data['oracle_mask'][i,:length],
                     long=gate_mask(scores,hold=100,on=on,off=on-1.))
        for name, (engine, strategy, mask) in policies.items():
            result = engine.evaluate(x,masks[mask],strategy=strategy,template_feature=quiet)
            logits[name][i,:,:length] = result['logits']
            for field in ('active','valid'):
                cache[f'{field}_{name}'][i,:length] = result[field]
        if i % 16 == 0 or i+1 == size:
            print(f'{args.split}: {i+1}/{size}',flush=True)
    rows = {name:case_performance(fold,cache,name,logits[name]) for name in policies}
    by_policy = {name:summary(result,rows['stock_always']) for name,result in rows.items()}
    comparative = {branch:summary(rows['tuned_template_'+branch],rows['stock_template_'+branch])
                   for branch in ('fe','oracle')}
    np.savez_compressed(args.output/'traces.npz', **cache, **{f'logits_{n}':v for n,v in logits.items()})
    save_json(args.output/'rows.json',rows)
    report = dict(status='PASS', split=args.split, dataset_sha256=digest, baseline=baseline.binding,
                  candidate=candidate.binding, metrics=by_policy, paired_candidate_vs_stock_template=comparative,
                  experimental_gate='R2 relative FE threshold; needs quiet initial calibration',
                  interpretation='Integer evaluation of a frozen candidate. Historical GSC validation speakers are not newly recorded audio.')
    save_json(args.output/'report.json',report)
    for name, m in by_policy.items():
        print(name,'A/B',m['a']['detected'],m['b']['detected'],'wrong',m['a']['wrong'],m['b']['wrong'],
              'negative',m['negative_events'],'used',m['processed_frames'],flush=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dataset',type=Path,required=True)
    p.add_argument('--candidate',type=Path,required=True)
    p.add_argument('--freeze-candidate',type=Path)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--split',choices=('dev','holdout'),required=True)
    p.add_argument('--threads',type=int,default=2)
    ns = p.parse_args()
    torch.set_num_threads(ns.threads)
    run(ns)
