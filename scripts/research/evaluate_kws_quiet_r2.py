"""Replay a fixed H51 gate and measure post-wake keyword events in ABI2."""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.research.kws_silence_experiment import events
from scripts.research.sweep_kws_quiet_fixed_gate import (
    RETAINED_LOW_FRAMES, WARM_FRAMES, fixed_mask, gate_metrics, read_fold,
)
from scripts.research.train_kws_quiet_h51 import save_json, sha, summary
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator
from tools.kws_stream_common import read_json


BASELINE_LABEL = 'vq01'
ON_SUM = -2200
OFF_SUM = -2240
EVENT_WINDOW_SECONDS = 1.5
GATE = dict(on_sum=ON_SUM, off_sum=OFF_SUM, warmup_frames=WARM_FRAMES,
            retained_low_frames=RETAINED_LOW_FRAMES)


def candidate_arg(value):
    label, separator, path = value.partition('=')
    if not separator or not path or not label.isidentifier() or label == BASELINE_LABEL:
        raise argparse.ArgumentTypeError('Candidate must be a unique NAME=EXPORT_PATH, excluding vq01')
    return label, Path(path)


def model_identity(engine, path):
    return dict(binding=engine.binding,
                template_manifest_sha256=sha(path / 'stream/quiet_template/manifest.json'),
                quiet_feature=engine.template['fe_quiet_feature'])


def event_window(found, start, end, label, onset):
    observed = [(time, word) for time, word in found if start <= time < end]
    correct = [time for time, word in observed if word == label]
    first = observed[0] if observed else None
    return dict(detected=bool(correct), wrong=sum(word != label for _, word in observed),
                delay_ms=(correct[0] - onset) * 1000 if correct else None,
                first='correct' if first and first[1] == label else 'wrong' if first else 'none',
                first_label=first[1] if first else None,
                first_delay_ms=(first[0] - onset) * 1000 if first else None)


def b_wake_index(row, times, active):
    """Use a common cohort for all models, defined by the FE gate alone."""
    onset = np.searchsorted(times, row['b_start_seconds'])
    stop = np.searchsorted(times, row['b_end_seconds'])
    if onset == 0 or active[onset - 1]:
        return None
    wakes = np.flatnonzero(~active[onset - 1:stop - 1] & active[onset:stop])
    return int(onset + wakes[0]) if len(wakes) else None


def measure_case(row, times, result, wake):
    found = events(result, times)
    measured = dict(id=row['id'], kind=row['kind'], condition=row.get('name', row['kind']),
                    processed=result['processed_frames'], total=result['total_frames'],
                    restores=result['template_restores'],
                    recorded_background=bool(row['background_source']))
    if row['kind'] != 'keywords':
        measured.update(negative_events=len(found), negative_seconds=float(times[-1]))
        return measured

    a_start, b_start = row['a_start_seconds'], row['b_start_seconds']
    b_stop = b_start + EVENT_WINDOW_SECONDS
    measured['a'] = event_window(found, a_start, min(a_start + EVENT_WINDOW_SECONDS, b_start),
                                 row['a_label'], a_start)
    measured['b'] = event_window(found, b_start, b_stop, row['b_label'], b_start)
    if wake is not None:
        wake_time = float(times[wake])
        measured['b_wake'] = event_window(found, wake_time, b_stop, row['b_label'], wake_time)
        measured['b_wake'].update(frame=wake, seconds=wake_time,
                                  onset_to_wake_ms=(wake_time - b_start) * 1000,
                                  raw_label=int(np.argmax(result['logits'][:, wake]))
                                  if result['valid'][wake] else None)
    return measured


def event_summary(rows, key, baseline):
    cohort = [row for row in rows if key in row]
    old = {row['id']: row[key] for row in baseline if key in row}
    if set(old) != {row['id'] for row in cohort}:
        raise AssertionError('Models do not share the same evaluation cohort')
    first = [row[key]['first'] for row in cohort]
    delays = [row[key]['delay_ms'] for row in cohort if row[key]['detected']]
    return dict(cases=len(cohort), recorded_background_cases=sum(row['recorded_background'] for row in cohort),
                first_correct=first.count('correct'), first_wrong=first.count('wrong'),
                first_none=first.count('none'), detected=len(delays),
                median_correct_ms=float(np.median(delays)) if delays else None,
                p95_correct_ms=float(np.quantile(delays, .95)) if delays else None,
                first_correct_lost=sum(old[row['id']]['first'] == 'correct' and row[key]['first'] != 'correct'
                                       for row in cohort),
                first_correct_gained=sum(old[row['id']]['first'] != 'correct' and row[key]['first'] == 'correct'
                                         for row in cohort),
                added_misses=sum(old[row['id']]['detected'] and not row[key]['detected'] for row in cohort),
                new_hits=sum(not old[row['id']]['detected'] and row[key]['detected'] for row in cohort))


def summarize(rows, baseline):
    result = summary(rows, baseline)
    result['b_first'] = event_summary(rows, 'b', baseline)
    result['b_wake'] = event_summary(rows, 'b_wake', baseline)
    result['restores'] = sum(row['restores'] for row in rows)
    return result


def evaluation_identity(dataset):
    return dict(dataset_manifest_sha256=sha(dataset / 'manifest.json'),
                script_sha256=sha(Path(__file__)), gate=GATE)


def freeze_selection(args):
    report = read_json(args.lock_from)
    if report['status'] != 'PASS' or report['split'] != 'dev' or not set(args.select) <= set(report['models']):
        raise ValueError('Choose models from a completed development report')
    if len(set(args.select)) != len(args.select):
        raise ValueError('Selected model labels must be unique')
    if report['evaluation']['script_sha256'] != sha(Path(__file__)) or report['evaluation']['gate'] != GATE:
        raise ValueError('Development report uses a different evaluation script or gate')
    models = {label: report['models'][label] for label in (BASELINE_LABEL, *args.select)}
    evaluation = evaluation_identity(args.holdout_dataset) if args.holdout_dataset else report['evaluation']
    args.output.mkdir(parents=True, exist_ok=False)
    save_json(args.output / 'selection.json', dict(status='LOCKED', selected=args.select, models=models,
              development_report_sha256=sha(args.lock_from), development_fold_sha256=report['dataset_sha256'],
              development_evaluation=report['evaluation'], evaluation=evaluation))


def replay(args):
    paths = {BASELINE_LABEL: args.baseline, **dict(args.candidate)}
    if len(paths) != len(args.candidate) + 1:
        raise ValueError('Candidate labels must be unique')
    engines = {label: CandidateSilenceEvaluator(path) for label, path in paths.items()}
    models = {label: model_identity(engine, paths[label]) for label, engine in engines.items()}
    identity = evaluation_identity(args.dataset)
    if args.split == 'holdout':
        selection = read_json(args.selection)
        if (selection['status'] != 'LOCKED' or selection['evaluation'] != identity
                or selection['models'] != models or set(models) != {BASELINE_LABEL, *selection['selected']}):
            raise ValueError('Holdout requires the locked models, baseline, data, and gate')

    fold = read_fold(args.dataset, args.split)
    data, samples, digest = fold
    manifest = read_json(args.dataset / 'manifest.json')
    if digest != manifest['archives'][args.split]['sha256']:
        raise ValueError('Replay fold differs from the bound dataset manifest')
    masks = [fixed_mask(data['features'][i, :, :length].sum(axis=0, dtype=np.int16), ON_SUM, OFF_SUM)
             for i, length in enumerate(data['lengths'])]
    quiet = {label: np.asarray(engine.template['fe_quiet_feature'], dtype=np.int8)
             for label, engine in engines.items()}
    profiles = {'fixed_template': 'template', 'continuous': 'baseline'}
    rows = {label: {profile: [] for profile in profiles} for label in engines}
    args.output.mkdir(parents=True, exist_ok=False)
    for i, (sample, length, mask) in enumerate(zip(samples, data['lengths'], masks, strict=True)):
        features, times = data['features'][i, :, :length], data['times'][:length]
        wake = b_wake_index(sample, times, mask) if sample['kind'] == 'keywords' else None
        expected_restores = int(np.count_nonzero(~mask[:-1] & mask[1:]))
        for label, engine in engines.items():
            for profile, strategy in profiles.items():
                result = engine.evaluate(features, mask, strategy=strategy, template_feature=quiet[label])
                if strategy == 'template' and (not np.array_equal(result['active'], mask)
                        or result['template_restores'] != expected_restores):
                    raise AssertionError('Template replay differs from the fixed gate trace')
                rows[label][profile].append(measure_case(sample, times, result, wake))
        if (i + 1) % 12 == 0 or i + 1 == len(samples):
            print(f'{args.split} {i + 1}/{len(samples)} sessions', flush=True)

    metrics = {label: {profile: summarize(values, rows[BASELINE_LABEL][profile])
                       for profile, values in branches.items()} for label, branches in rows.items()}
    save_json(args.output / 'rows.json', rows)
    save_json(args.output / 'report.json', dict(status='PASS', split=args.split, dataset_sha256=digest,
              evaluation=identity, models=models, gate=gate_metrics(fold, masks), metrics=metrics,
              selection_sha256=sha(args.selection) if args.selection else None,
              definitions=dict(b_first='Earliest confirmed keyword from B onset through the next 1.5 s.',
              b_wake='B started while the fixed gate was asleep and caused wake within the B clip. '
                     'Count from that shared wake to B onset plus 1.5 s and measure latency from wake.')))
    for label, branches in metrics.items():
        observed = branches['fixed_template']
        wake = observed['b_wake']
        print(f"{label} first after wake {wake['first_correct']}/{wake['first_wrong']}/{wake['first_none']} "
              f"B detected {observed['b']['detected']}/{observed['keyword_cases']} "
              f"negative events {observed['negative_events']}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset', type=Path)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--candidate', type=candidate_arg, action='append', default=[])
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--split', choices=('dev', 'holdout'), default='dev')
    parser.add_argument('--lock-from', type=Path)
    parser.add_argument('--select', action='append')
    parser.add_argument('--holdout-dataset', type=Path)
    parser.add_argument('--selection', type=Path)
    parser.add_argument('--threads', type=int, default=1)
    args = parser.parse_args()
    if args.lock_from:
        if not args.select or args.selection or args.candidate:
            parser.error('--lock-from needs --select and a fresh --output directory')
        freeze_selection(args)
        return
    if (not args.dataset or not args.baseline or args.select or args.holdout_dataset
            or (args.split == 'holdout') != bool(args.selection)):
        parser.error('Replay needs --dataset and --baseline. Only holdout needs --selection.')
    torch.set_num_threads(args.threads)
    replay(args)


if __name__ == '__main__':
    main()
