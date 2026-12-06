"""Reconstruct R3 paired first-keyword losses from its immutable score archives."""
import argparse
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.evaluate_kws_quiet_r2 import b_wake_index, EVENT_WINDOW_SECONDS
from scripts.research.sweep_kws_quiet_fixed_gate import fixed_mask, read_fold
from scripts.research.train_kws_quiet_h51 import sha
from tools.prepare_kws_fe_v1_indexes import LABELS


def frame(scores, index, target, times, wake):
    if index is None:
        return None
    column = scores[:, index].astype(int)
    order = np.argsort(-column, kind='stable')
    first, second = order[:2]
    return dict(frame=int(index), ms=round((times[index]-times[wake])*1000),
                top=LABELS[first], score=int(column[first]), second=LABELS[second],
                second_score=int(column[second]), margin=int(column[first]-column[second]),
                target_score=int(column[target]), scores=column.tolist())


def detect(scores, indices, target, times, wake):
    y = scores.argmax(axis=0)
    kw = indices[y[indices] >= 2]
    correct = indices[y[indices] == target]
    first = int(kw[0]) if kw.size else None
    unique = (scores == scores.max(axis=0)).sum(axis=0) == 1
    strict_kw = kw[unique[kw]]
    # Frame where a missed target comes closest to beating all competitors.
    runner = np.max(np.delete(scores.astype(int), target, axis=0), axis=0)
    gap = scores[target].astype(int)-runner
    best = int(indices[np.argmax(gap[indices])]) if indices.size else None
    return dict(first=frame(scores, first, target, times, wake),
                first_unique=frame(scores, strict_kw[0] if strict_kw.size else None, target, times, wake),
                correct=frame(scores, correct[0] if correct.size else None, target, times, wake),
                closest=frame(scores, best, target, times, wake),
                first_run=int(next((k for k, j in enumerate(kw) if first is not None and
                                    (j != first+k or y[j] != y[first])),len(kw))),
                valid_frames=int(indices.size))


def run(dataset, replay):
    report = json.loads((replay/'report.json').read_text())
    fold, rows, digest = read_fold(dataset, 'holdout')
    if digest != report['fold_sha256'] or sha(dataset/'holdout_manifest.json') != report['fold_manifest_sha256']:
        raise ValueError('Historical dataset differs from R3 scores')
    names = ['vq01','all_learned_s97']
    models = {}
    for name in names:
        path = replay / f'{name}.npz'
        if sha(path) != report['models'][name]['scores_sha256']:
            raise ValueError(f'{name} score archive differs from report')
        with np.load(path) as archive:
            models[name] = {k:archive[k] for k in ('logits','valid')}
            np.testing.assert_array_equal(archive['times'], fold['times'])
            np.testing.assert_array_equal(archive['lengths'], fold['lengths'])
    np.testing.assert_array_equal(models[names[0]]['valid'], models[names[1]]['valid'])
    lost, gained, wakes = [], 0, 0
    for i, row in enumerate(rows):
        target = row['b_label']
        if target < 2:
            continue
        n = int(fold['lengths'][i])
        times = fold['times'][:n]
        mask = fixed_mask(fold['features'][i,:,:n].sum(0,dtype=np.int16), -2200, -2240)
        wake = b_wake_index(row,times,mask)
        if wake is None:
            continue
        wakes += 1
        indices = np.flatnonzero(models[names[0]]['valid'][i,:n] & (times>=times[wake]) &
                                 (times < row['b_start_seconds']+EVENT_WINDOW_SECONDS))
        results = [detect(models[name]['logits'][i,:,:n],indices,target,times,wake) for name in names]
        good = [m['first'] is not None and m['first']['top'] == LABELS[target] for m in results]
        gained += int(good == [False, True])
        if good != [True,False]:
            continue
        stock, learned = results
        first_frame = learned['first']['frame'] if learned['first'] else learned['closest']['frame']
        lost.append(dict(id=row['id'], prior=row['a_source'].split('/')[0], target=LABELS[target],
                         b_source=row['b_source'], background=row['background_source'],
                         snr=row['b_actual_snr_db'], wake_seconds=float(times[wake]), gap=row['gap_seconds'],
                         wake_relative_to_support_ms=round((times[wake]-row['b_active_start_seconds'])*1000),
                         window_end_ms=round((row['b_start_seconds']+EVENT_WINDOW_SECONDS-times[wake])*1000),
                         baseline=stock, learned=learned, learned_at_baseline_correct=frame(
                             models[names[1]]['logits'][i],stock['correct']['frame'],target,times,wake),
                         baseline_same_frame=frame(
                             models[names[0]]['logits'][i],first_frame,target,times,wake)))
    if (wakes,len(lost),gained) != (113,10,3):
        raise AssertionError('Unexpected R3 paired cohort')
    return dict(report_sha256=sha(replay/'report.json'),fold_sha256=digest,wakes=wakes,gained=gained,
                model_score_sha256={n:report['models'][n]['scores_sha256'] for n in names}, labels=LABELS, lost=lost)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dataset',type=Path,default=ROOT/'build/kws_quiet_r3_data_v2_20261124')
    p.add_argument('--replay',type=Path,default=ROOT/'build/kws_quiet_r3_blind_20261124')
    p.add_argument('--output',type=Path,required=True)
    args = p.parse_args()
    evidence = run(args.dataset,args.replay)
    args.output.parent.mkdir(parents=True,exist_ok=True)
    args.output.write_text(json.dumps(evidence,indent=2)+'\n',encoding='utf-8')
