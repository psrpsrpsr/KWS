"""Replay R4 with the R3 frame decoder, lock on development, and audit latency."""
import argparse
from pathlib import Path
import sys
from types import SimpleNamespace

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import evaluate_kws_quiet_r3 as frames
from scripts.research.train_kws_quiet_h51 import save_json, sha

PROTOCOL = ROOT/'docs/verification/kws_quiet_r4_20261124/protocol.md'
BASES = {
    'vq01': ROOT/'build/kws_quiet_h51_candidate_r1_20261122',
    'r3': ROOT/'build/kws_quiet_r3_training_20261124/all_learned_s97/candidate',
}
SEEDS = (31, 97)
STEPS = (240, 480, 720)


def paths(training):
    candidates = dict(BASES)
    for objective in ('frame', 'rank'):
        for seed in SEEDS:
            arm = f'{objective}_s{seed}'
            for step in STEPS:
                candidates[f'{arm}_{step}'] = training/arm/f'step_{step}'/'candidate'
    return candidates


def latency(reference, candidate):
    old = {r['id']:r['wake']['correct_ms'] for r in reference if 'wake' in r}
    new = {r['id']:r['wake']['correct_ms'] for r in candidate if 'wake' in r}
    if old.keys() != new.keys():
        raise ValueError('Wake cohort changed')
    common = [new[k]-old[k] for k in old if old[k] is not None and new[k] is not None]
    return dict(wakes=len(old), shared_hits=len(common),
                median_paired_change_ms=float(np.median(common)) if common else None,
                faster=sum(d<0 for d in common), slower=sum(d>0 for d in common),
                correct_by_ms={str(ms):sum(v is not None and v <= ms for v in new.values()) for ms in (300,500)})


def replay(args, split, names, dest, lock=None):
    models = paths(args.training)
    # Reuse the exact integer replay/decoder, binding this round's protocol.
    frames.PROTOCOL = PROTOCOL
    frames.run(SimpleNamespace(dataset=args.dataset,split=split,output=dest,
        model=[f'{name}={models[name]}' for name in names],lock=lock,historical=False))


def lock_from_dev(args):
    models, hashes, ranking, criteria = {}, {}, [], {}
    for name in paths(args.training):
        path = args.output/'dev'/name/'report.json'
        r = frames.read(path)
        if (r['split'] != 'dev' or r['status'] != 'PASS' or r['protocol_sha256'] != sha(PROTOCOL)
                or r['script_sha256'] != sha(Path(frames.__file__)) or r['gate'] != frames.GATE
                or r['fold_sha256'] != sha(args.dataset/'dev.npz') or set(r['models']) != {name}):
            raise ValueError(f'Stale/incomplete dev evaluation {name}')
        models[name] = r['models'][name]
        hashes[name] = sha(path)
    parent = models['r3']['metrics']
    for seed in SEEDS:
        for step in STEPS:
            name = f'rank_s{seed}_{step}'
            m = models[name]['metrics']
            f, misses, oov = m['wake']['first_correct'], m['targets']['missed'], m['oov_body']['keyword_frames']
            if (m['wake']['cases'],m['targets']['cases'],m['oov_body']['valid_frames']) != (
                    parent['wake']['cases'],parent['targets']['cases'],parent['oov_body']['valid_frames']):
                raise ValueError('Development denominators changed')
            passed = [f>parent['wake']['first_correct'], misses<parent['targets']['missed'],
                      oov<=parent['oov_body']['keyword_frames']]
            criteria[name] = dict(first=f,misses=misses,oov=oov,passed=passed)
            ranking.append((-sum(passed),-f,misses,oov,m['wake']['p95_correct_ms'],
                            m['wake']['median_correct_ms'],step,seed))
    step, seed = min(ranking)[-2:]
    primary = f'rank_s{seed}_{step}'
    chosen = [*BASES, *(f'{obj}_s{seed}_{n}' for obj in ('frame','rank') for n in STEPS)]
    # Preserve a separately nominated development control as secondary evidence.
    nomination = args.output/'secondary_dev_nomination.json'
    if nomination.is_file():
        extra = frames.read(nomination)['candidate']
        if extra not in models or not extra.startswith('frame_'):
            raise ValueError('Supplementary nominee must be a scored frame-loss control')
        if extra not in chosen:
            chosen.append(extra)
    dest = args.output/'selection'
    dest.mkdir(exist_ok=False,parents=True)
    save_json(dest/'decision.json',dict(primary=primary,chosen=chosen,criteria=criteria,dev_sha256=hashes,
                                         supplemental_sha256=sha(nomination) if nomination.is_file() else None,
                                         selection_source_sha256=sha(Path(__file__))))
    save_json(dest/'lock.json', dict(models={k:models[k]['identity'] for k in chosen},
             gate=frames.GATE,fold_sha256=sha(args.dataset/'holdout.npz'),
             fold_manifest_sha256=sha(args.dataset/'holdout_manifest.json'),
             protocol_sha256=sha(PROTOCOL),script_sha256=sha(Path(frames.__file__))))
    print(primary, criteria, flush=True)


def run(args):
    torch.set_num_threads(1)
    if args.action == 'dev':
        if args.name not in paths(args.training):
            raise ValueError('Choose a known R4 candidate')
        replay(args,'dev',[args.name],args.output/'dev'/args.name)
    elif args.action == 'lock':
        lock_from_dev(args)
    else:
        selection = args.output/'selection'
        decision = frames.read(selection/'decision.json')
        if decision['selection_source_sha256'] != sha(Path(__file__)):
            raise ValueError('Selection source changed')
        dest = args.output/'blind'
        replay(args,'holdout',decision['chosen'],dest,selection/'lock.json')
        rows = {name:frames.read(dest/f'{name}.json') for name in decision['chosen']}
        comparisons = {name:{base:dict(**frames.paired(rows[base],values),latency=latency(rows[base],values))
                             for base in BASES} for name,values in rows.items()}
        save_json(dest/'paired.json',dict(primary=decision['primary'],paired=comparisons))


if __name__=='__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('action',choices=('dev','lock','blind'))
    cli.add_argument('--name')
    for opt,directory in [('dataset','data'),('training','training'),('output','eval')]:
        cli.add_argument('--'+opt,type=Path,default=ROOT/'build'/f'kws_quiet_r4_{directory}_20261124')
    run(cli.parse_args())
