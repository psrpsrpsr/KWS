"""Lock two fixed H51 policies, then replay them once on the VQ01 holdout."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.sweep_kws_quiet_fixed_gate import fixed_mask, gate_metrics, read_fold, score_split
from scripts.research.train_kws_quiet_h51 import save_json, sha, summary
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator


POLICIES = {'legacy_fixed': [-4776, -4816], 'debug_fixed': [-2200, -2240]}
SWEEP_SOURCE = 'scripts/research/sweep_kws_quiet_fixed_gate.py'


def read_json(path):
    return json.loads(path.read_text(encoding='utf-8'))


def lock(args):
    sweep = read_json(args.sweep)
    if sweep['status'] != 'PASS' or set(sweep['folds']) != {'train', 'dev'}:
        raise ValueError('Threshold selection requires a completed train/dev-only sweep')
    dev = sweep['folds']['dev']
    pair = 'on_-2200_off_-2240'
    gate = dev['gate_grid'][pair]
    result = dev['events'][pair]
    if any(result[word]['added_misses'] for word in ('a', 'b')):
        raise ValueError('Development condition for the fixed debug threshold differs')
    source_hashes = {name.replace('\\', '/'): value for name, value in sweep['source_sha256'].items()}
    if source_hashes[SWEEP_SOURCE] != sha(ROOT/SWEEP_SOURCE):
        raise ValueError('Sweep source differs from the authenticated train/dev report')
    args.output.mkdir(parents=True, exist_ok=False)
    save_json(args.output/'preholdout_selection.json', dict(
        status='LOCKED', fixed_policies=POLICIES, comparator='always_on',
        candidate=sweep['model'], warmup_frames=sweep['warmup_frames'],
        retained_low_frames=sweep['retained_low_frames'],
        evidence=dict(report=str(args.sweep), sha256=sha(args.sweep),
                      train_sha256=sweep['folds']['train']['dataset_sha256'],
                      dev_sha256=dev['dataset_sha256'],
                      sweep_source_sha256=source_hashes[SWEEP_SOURCE]),
        debug_dev_metrics=result, debug_dev_gate=gate,
        decision='Debug pair improves observed skip over legacy with zero paired dev A/B misses. '
                 'Train has paired misses, so keep it an integration-debug setting.',
        rule='Exactly one evaluation of these frozen policies plus always-on. Do not select on holdout. '
             'An earlier relative-H51 result may be compared after the fixed run if its binding matches.',
        source_sha256=sha(Path(__file__))))


def replay(args):
    selection_path = args.output/'preholdout_selection.json'
    selection = read_json(selection_path)
    if (selection['status'] != 'LOCKED' or selection['fixed_policies'] != POLICIES or
            selection['source_sha256'] != sha(Path(__file__)) or
            selection['evidence']['sweep_source_sha256'] != sha(ROOT/SWEEP_SOURCE)):
        raise ValueError('Holdout policies or replay source differ from the selection record')
    engine = CandidateSilenceEvaluator(args.candidate)
    if engine.binding != selection['candidate']:
        raise ValueError('VQ01 differs from the selected candidate')
    report_path = args.output/'report.json'
    with report_path.open('x', encoding='utf-8') as pending:
        pending.write('{"status":"STARTED"}\n')
    fold = read_fold(args.dataset, 'holdout')
    data, _, digest = fold
    scores = [data['features'][i, :, :n].sum(axis=0, dtype=np.int16)
              for i, n in enumerate(data['lengths'])]
    masks = {'always_on': [np.ones(len(score), bool) for score in scores]}
    masks.update({name: [fixed_mask(score, on, off) for score in scores]
                  for name, (on, off) in POLICIES.items()})
    rows = score_split(fold, masks, engine)
    save_json(args.output/'holdout_rows.json', rows)
    report = dict(status='PASS', split='holdout', dataset_sha256=digest, candidate=engine.binding,
                  selection_sha256=sha(selection_path), fixed_policies=POLICIES,
                  gate={name: gate_metrics(fold, mask) for name, mask in masks.items()},
                  metrics={name: summary(value, rows['always_on']) for name, value in rows.items()})
    save_json(report_path, report)
    if args.relative_report:
        relative = read_json(args.relative_report)
        if (relative['status'] != 'PASS' or relative['split'] != 'holdout' or
                relative['dataset_sha256'] != digest or relative['candidate'] != engine.binding):
            raise ValueError('Earlier relative-H51 report uses different holdout data or candidate')
        previous_rows_path = args.relative_report.with_name('rows.json')
        previous_rows = read_json(previous_rows_path)
        if previous_rows['tuned_always'] != rows['always_on']:
            raise ValueError('Earlier relative-H51 replay uses a different VQ01 always-on baseline')
        report['previous_relative_h51'] = dict(report=str(args.relative_report),
            sha256=sha(args.relative_report), rows_sha256=sha(previous_rows_path),
            metrics=summary(previous_rows['tuned_template_fe'], rows['always_on']))
        save_json(report_path, report)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_subparsers(dest='action', required=True)
    lock_args = action.add_parser('lock')
    lock_args.add_argument('--sweep', type=Path, required=True)
    lock_args.add_argument('--output', type=Path, required=True)
    replay_args = action.add_parser('replay')
    replay_args.add_argument('--dataset', type=Path, required=True)
    replay_args.add_argument('--candidate', type=Path, required=True)
    replay_args.add_argument('--output', type=Path, required=True)
    replay_args.add_argument('--relative-report', type=Path)
    replay_args.add_argument('--threads', type=int, default=1)
    args = parser.parse_args()
    if args.action == 'lock':
        lock(args)
    else:
        torch.set_num_threads(args.threads)
        replay(args)
