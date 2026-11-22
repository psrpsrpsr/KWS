"""Compare fixed INT8 feature-sum thresholds for a frozen VQ01 H51 model."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.train_kws_quiet_h51 import active_runs, case_performance, save_json, sha, summary
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_silence_fair import gate_mask


WARM_FRAMES = 217
RETAINED_LOW_FRAMES = 50
LONG_SLEEP_FRAMES = 50
ON_THRESHOLDS = (-4776, -4200, -3600, -3000, -2800, -2600, -2400, -2200,
                 -2000, -1900, -1800, -1700, -1600, -1400, -1200, -1000, -600, -200, 200)
HYSTERESIS = (0, 40, 120)
REPLAY_THRESHOLDS = ((-4776, -4816), (-3000, -3040), (-2600, -2640),
                     (-2200, -2240), (-1900, -1940), (-1600, -1640), (-1000, -1040))


def read_fold(path, split):
    manifest = path / f'{split}_manifest.json'
    archive = path / f'{split}.npz'
    meta = json.loads(manifest.read_text(encoding='utf-8'))
    digest = sha(archive)
    if meta['archive']['sha256'] != digest:
        raise ValueError(f'{split} archive differs from its manifest')
    with np.load(archive, allow_pickle=False) as data:
        arrays = {name: data[name] for name in ('features', 'lengths', 'times', 'fe_mask', 'oracle_mask')}
    cases = meta['cases']
    if [case['frames'] for case in cases] != arrays['lengths'].tolist() or any(
            case['split'] != split for case in cases):
        raise ValueError(f'{split} manifest does not match data order and split')
    return arrays, cases, digest


def clip_interval(times, case, clip):
    return (times >= case[f'{clip}_start_seconds']) & (times < case[f'{clip}_end_seconds'])


def long_runs(mask):
    return sum(1 for start, end in active_runs(mask) if end - start >= LONG_SLEEP_FRAMES)


def gate_metrics(fold, masks):
    arrays, cases, _ = fold
    metrics = {
        'all': dict(total_frames=0, skipped_frames=0, quiet_frames=0, quiet_skipped_frames=0,
                    wakes=0, quiet_sleep_runs_ge50=0, sessions_with_quiet_sleep_ge50=0,
                    keyword_cases=0, a_all_dropped=0, b_all_dropped=0, keyword_gaps_ge50=0),
    }
    for key in ('zero_background', 'recorded_background', 'background_only'):
        metrics[key] = dict.fromkeys(metrics['all'], 0)
    for n, case, mask in zip(arrays['lengths'], cases, masks):
        times = arrays['times'][:n]
        a = clip_interval(times, case, 'a')
        b = clip_interval(times, case, 'b')
        quiet = ~(a | b)
        dropped = ~mask
        quiet_runs = long_runs(dropped & quiet)
        wakes = int(np.count_nonzero(mask[1:] & dropped[:-1]))
        fields = dict(total_frames=int(n), skipped_frames=int(dropped.sum()), quiet_frames=int(quiet.sum()),
                      quiet_skipped_frames=int((quiet & dropped).sum()), wakes=wakes,
                      quiet_sleep_runs_ge50=quiet_runs, sessions_with_quiet_sleep_ge50=int(quiet_runs > 0))
        if case['kind'] == 'keywords':
            gap = (times >= case['a_end_seconds']) & (times < case['b_start_seconds'])
            fields.update(keyword_cases=1, a_all_dropped=int(not np.any(a & mask)),
                          b_all_dropped=int(not np.any(b & mask)),
                          keyword_gaps_ge50=int(long_runs(dropped & gap) > 0))
        cohort = 'recorded_background' if case['background_source'] else 'zero_background'
        for key in ('all', cohort, *(['background_only'] if case['kind'] == 'background_only' else [])):
            for field, count in fields.items():
                metrics[key][field] += count
    for row in metrics.values():
        row['skip_percent'] = 100 * row['skipped_frames'] / row['total_frames']
        row['quiet_skip_percent'] = 100 * row['quiet_skipped_frames'] / row['quiet_frames']
    return metrics


def overlap(fold, scores):
    arrays, cases, _ = fold
    values = {name: [] for name in ('speech_clip_recorded_background', 'quiet_clip_recorded_background',
                                    'speech_clip_zero_background', 'quiet_clip_zero_background')}
    for n, case, score in zip(arrays['lengths'], cases, scores):
        times = arrays['times'][:n]
        speech = clip_interval(times, case, 'a') | clip_interval(times, case, 'b')
        suffix = 'recorded_background' if case['background_source'] else 'zero_background'
        if case['kind'] == 'keywords':
            values[f'speech_clip_{suffix}'].append(score[speech])
        values[f'quiet_clip_{suffix}'].append(score[~speech])
    return {name: dict(zip(('q01', 'q10', 'median', 'q90', 'q99'),
                          np.quantile(np.concatenate(parts), [.01, .1, .5, .9, .99]).tolist()))
            for name, parts in values.items()}


def fixed_mask(scores, on, off):
    return gate_mask(scores, hold=RETAINED_LOW_FRAMES+1, warm=WARM_FRAMES, on=on, off=off)


def policy_name(on, off):
    return f'on_{on}_off_{off}'


def score_split(fold, policies, engine):
    arrays, _, _ = fold
    size, _, width = arrays['features'].shape
    logits = {name: np.zeros((size, 12, width), np.int8) for name in policies}
    active = {name: np.zeros((size, width), bool) for name in policies}
    valid = {name: np.zeros((size, width), bool) for name in policies}
    quiet = np.asarray(engine.template['fe_quiet_feature'], np.int8)
    unique_masks = 0
    for i, n in enumerate(arrays['lengths']):
        results = {}
        x = arrays['features'][i, :, :n]
        for name, batch in policies.items():
            mask = batch[i]
            key = mask.tobytes()
            if key not in results:
                results[key] = engine.evaluate(x, mask, strategy='template', template_feature=quiet)
            active[name][i, :n] = mask
            valid[name][i, :n] = results[key]['valid']
            logits[name][i, :, :n] = results[key]['logits']
        unique_masks += len(results)
        if (i+1) % 20 == 0 or i+1 == size:
            print(f'{i+1}/{size} sessions; {unique_masks} distinct masks', flush=True)
    return {name: case_performance(fold, {f'valid_{name}': valid[name], f'active_{name}': active[name]},
                                    name, logits[name]) for name in policies}


def main(args):
    engine = CandidateSilenceEvaluator(args.candidate)
    args.output.mkdir(parents=True, exist_ok=False)
    report = dict(model=engine.binding, warmup_frames=WARM_FRAMES, retained_low_frames=RETAINED_LOW_FRAMES,
                  score='signed sum of 40 A8 codes', wake='score >= on', low='score < off',
                  folds={}, source_sha256={str(Path(__file__).relative_to(ROOT)): sha(Path(__file__)),
                                           'rtl/kws/stream/kws_quiet_frame_gate.sv':
                                               sha(ROOT/'rtl/kws/stream/kws_quiet_frame_gate.sv')})
    for split in ('train', 'dev'):
        fold = read_fold(args.dataset, split)
        arrays, _, checksum = fold
        scores = [arrays['features'][i, :, :n].sum(axis=0, dtype=np.int16)
                  for i, n in enumerate(arrays['lengths'])]
        policies = {'always_on': [np.ones(len(score), bool) for score in scores],
                    'relative_h51': [arrays['fe_mask'][i, :n] for i, n in enumerate(arrays['lengths'])],
                    'oracle_h51': [arrays['oracle_mask'][i, :n] for i, n in enumerate(arrays['lengths'])]}
        grid = {}
        for on in ON_THRESHOLDS:
            for width in HYSTERESIS:
                off = on-width
                masks = [fixed_mask(score, on, off) for score in scores]
                name = policy_name(on, off)
                grid[name] = gate_metrics(fold, masks)
                if (on, off) in REPLAY_THRESHOLDS:
                    policies[name] = masks
        span = dict(dataset_sha256=checksum, score_quantiles=overlap(fold, scores), gate_grid=grid,
                    diagnostic_gate_stats={name: gate_metrics(fold, masks) for name, masks in policies.items()
                                           if name not in grid})
        report['folds'][split] = span
        save_json(args.output / 'report.json', report)
        print(f'{split} gate scan complete, beginning VQ01 replay', flush=True)
        rows = score_split(fold, policies, engine)
        span['events'] = {name: summary(result, rows['always_on']) for name, result in rows.items()}
        save_json(args.output / f'{split}_rows.json', rows)
        save_json(args.output / 'report.json', report)
    report['status'] = 'PASS'
    save_json(args.output / 'report.json', report)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset', type=Path, required=True)
    parser.add_argument('--candidate', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--threads', type=int, default=1)
    options = parser.parse_args()
    torch.set_num_threads(options.threads)
    main(options)
