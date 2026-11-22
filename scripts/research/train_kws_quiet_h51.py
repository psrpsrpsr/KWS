"""Train ABI2 classifier weights with the exact streaming H51 policy.

The graph through GAP is frozen. Causal integer-valued GAP codes are cached for
each policy, so template state is unchanged by the trainable final classifier.
The training fold drives SGD and the dev fold selects operating points.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import sys

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.kws_silence_experiment import events
from scripts.research.kws_silence_fe import extract
from tools.kws_quiet_finetune_model import QuietFineTuneModel
from tools.kws_silence_fair import gate_mask, relative_threshold

POLICIES = ('continuous', 'template_fe', 'template_oracle', 'freeze_fe', 'freeze_long')
FINAL_TEST = ROOT / 'build/kws_causal_fe_v1/test_cache_r1/fixed_fe_features.npz'


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def save_json(path, data):
    Path(path).write_text(json.dumps(data, indent=2, ensure_ascii=False)+'\n', encoding='utf-8')


def load_split(data_dir, split):
    path = data_dir / f'{split}.npz'
    manifest = json.loads((data_dir/'manifest.json').read_text(encoding='utf-8'))
    arrays = dict(np.load(path, allow_pickle=False))
    rows = manifest['split_cases'][split]
    if [row['frames'] for row in rows] != arrays['lengths'].tolist():
        raise ValueError(f'{split}: manifest/order differs')
    return arrays, rows, sha(path)


def active_runs(mask):
    edges = np.diff(np.r_[False, mask, False].astype(np.int8))
    return zip(np.flatnonzero(edges == 1), np.flatnonzero(edges == -1))


def make_pool_cache(model, fold, out, policies=POLICIES):
    arrays, _, source_hash = fold
    cfg = dict(input_sha256=source_hash, bundle_sha256=model.bundle_sha256,
               policies=list(policies), prefill_frames=model.prefill_frames,
               window=model.window, frontend_silence='integer FE of zero PCM')
    cache = out.with_suffix('.npz')
    meta = out.with_suffix('.json')
    if cache.exists() and meta.exists():
        prior = json.loads(meta.read_text(encoding='utf-8'))
        if prior != dict(cfg, cache_sha256=sha(cache)):
            raise ValueError('Cache identity differs')
        return dict(np.load(cache, allow_pickle=False))

    x = arrays['features']
    pool = {name: np.zeros((x.shape[0], 32, x.shape[2]), np.int8) for name in policies}
    valid = {name: np.zeros((x.shape[0], x.shape[2]), bool) for name in policies}
    masks = {name: np.zeros((x.shape[0], x.shape[2]), bool) for name in policies}
    quiet = extract(np.zeros(1600, np.int16))['features'][:, :1]
    prefix = np.repeat(quiet, model.prefill_frames, axis=1)
    work = []
    for i, length in enumerate(arrays['lengths']):
        features = x[i, :, :length]
        on = relative_threshold(features.astype(np.float64).mean(axis=0))
        active = dict(continuous=np.ones(length, bool),
                      template_fe=arrays['fe_mask'][i, :length],
                      template_oracle=arrays['oracle_mask'][i, :length],
                      freeze_fe=arrays['fe_mask'][i, :length],
                      freeze_long=gate_mask(features.astype(np.float64).mean(axis=0), hold=100, on=on, off=on-1.))
        for name in policies:
            mask = active[name]
            masks[name][i, :length] = mask
            if name.startswith('template'):
                for start, end in active_runs(mask):
                    real = features[:, start:end]
                    pad = prefix.shape[1] if start > 0 else 0
                    seq = np.concatenate((prefix, real), axis=1) if pad else real
                    first = max(model.window-1-pad, 0)
                    positions = np.arange(start+first, end)
                    if positions.size:
                        work.append((i, name, seq, pad+first-model.window+1, positions))
            else:
                positions = np.flatnonzero(mask)
                if positions.size >= model.window:
                    work.append((i, name, features[:, positions], 0, positions[model.window-1:]))

    # Batch sequences of similar length. Right padding cannot reach a causal output.
    # Equal sequences in different arms share a single inference.
    unique = {}
    for i, name, seq, offset, positions in work:
        key = (i, seq.shape[1], hashlib.sha256(seq.tobytes()).digest())
        if key not in unique:
            unique[key] = (seq, [])
        unique[key][1].append((i, name, offset, positions))
    batches = sorted(unique.values(), key=lambda item: item[0].shape[1])
    with torch.no_grad():
        for start in range(0, len(batches), 4):
            batch = batches[start:start+4]
            width = max(seq.shape[1] for seq, _ in batch)
            values = np.zeros((len(batch), 40, width), np.int8)
            for j, (seq, _) in enumerate(batch):
                values[j, :, :seq.shape[1]] = seq
            outputs = model.classifier_input(torch.from_numpy(values)).numpy().astype(np.int8)
            for j, (_, destinations) in enumerate(batch):
                for i, name, offset, positions in destinations:
                    pool[name][i][:, positions] = outputs[j, :, offset:offset+len(positions)]
                    valid[name][i, positions] = True
            if start % 80 == 0 or start+4 >= len(batches):
                print(f'{out.name}: {min(start+4,len(batches))}/{len(batches)} distinct segments', flush=True)
    cached = {f'{prefix}_{policy}': group[policy]
              for prefix, group in (('pool', pool), ('valid', valid), ('active', masks)) for policy in policies}
    np.savez_compressed(cache, **cached)
    save_json(meta, dict(cfg, cache_sha256=sha(cache)))
    return cached


def label_sample(array, mask, rng, budget):
    indices = np.argwhere(mask & (array >= 0))
    positive = indices[array[tuple(indices.T)] >= 2]
    negative = indices[array[tuple(indices.T)] < 2]
    if not positive.size or not negative.size:
        raise ValueError('Training fold must contain both keyword and negative outputs')
    return np.concatenate((positive[rng.integers(len(positive), size=budget//2)],
                           negative[rng.integers(len(negative), size=budget-budget//2)]))


def pooled_logits(model, cache, policy):
    with torch.no_grad():
        return model.classify(torch.from_numpy(cache[f'pool_{policy}'])).numpy().astype(np.int8)


def case_performance(fold, cache, policy, logits):
    data, rows, _ = fold
    case_metrics = []
    for i, (length, row) in enumerate(zip(data['lengths'], rows)):
        times = data['times'][:length]
        found = events(dict(logits=logits[i, :, :length], valid=cache[f'valid_{policy}'][i, :length]), times)
        metric = dict(id=row['id'], kind=row['kind'], condition=row.get('name', row['kind']),
                      processed=int(cache[f'active_{policy}'][i, :length].sum()), total=int(length))
        if row['kind'] == 'keywords':
            for word in ('a', 'b'):
                start = row[f'{word}_start_seconds']
                end = start+1.5 if word == 'b' else min(start+1.5, row['b_start_seconds'])
                observed = [(t, k) for t, k in found if start <= t < end]
                correct = [t-start for t, k in observed if k == row[f'{word}_label']]
                metric[word] = dict(detected=bool(correct), wrong=sum(k != row[f'{word}_label'] for _, k in observed),
                                    delay_ms=correct[0]*1000 if correct else None)
        else:
            metric['negative_events'] = len(found)
            metric['negative_seconds'] = float(times[-1])
        case_metrics.append(metric)
    return case_metrics


def summary(rows, baseline=None):
    keywords = [r for r in rows if r['kind'] == 'keywords']
    negatives = [r for r in rows if r['kind'] != 'keywords']
    lengths = sum(row['total'] for row in rows)
    result = dict(cases=len(rows), keyword_cases=len(keywords), negative_cases=len(negatives),
                  negative_events=sum(r['negative_events'] for r in negatives),
                  negative_seconds=sum(r['negative_seconds'] for r in negatives),
                  processed_frames=sum(r['processed'] for r in rows), total_frames=lengths)
    old = {r['id']:r for r in baseline} if baseline else None
    for word in ('a', 'b'):
        delays = [r[word]['delay_ms'] for r in keywords if r[word]['detected']]
        measures = dict(detected=sum(r[word]['detected'] for r in keywords),
                        wrong=sum(r[word]['wrong'] for r in keywords),
                        p95_ms=float(np.quantile(delays,.95)) if delays else None)
        if old is not None:
            measures.update(added_misses=sum(old[r['id']][word]['detected'] and not r[word]['detected'] for r in keywords),
                            new_hits=sum(not old[r['id']][word]['detected'] and r[word]['detected'] for r in keywords))
        result[word] = measures
    return result


def train_head(model, train, cache, teacher, policies, *, seed, lr, steps):
    rng = np.random.default_rng(seed)
    parameters = [p for p in model.parameters() if p.requires_grad]
    initial = [p.detach().clone() for p in parameters]
    optimizer = torch.optim.Adam(parameters, lr=lr)
    labels = train[0]['labels']
    trajectory = []
    for step in range(steps):
        optimizer.zero_grad(set_to_none=True)
        losses = []
        for name in policies:
            i, t = label_sample(labels, cache[f'valid_{name}'], rng, 128).T
            codes = torch.from_numpy(cache[f'pool_{name}'][i, :, t].copy()).unsqueeze(-1)
            logits = model.classify(codes).squeeze(-1)/12.
            target = torch.from_numpy(labels[i,t].astype(np.int64))
            ce = F.cross_entropy(logits, target)
            soft = torch.from_numpy(teacher[i,:,t].astype(np.float64))/12.
            # A strong teacher anchors the original model when frame alignment
            # makes the categorical speech/silence boundaries uncertain.
            kl = F.kl_div(F.log_softmax(logits,dim=1), F.softmax(soft,dim=1), reduction='batchmean')
            losses.append(ce + 0.7 * kl)
        regularizer = sum((now-then).square().mean() for now,then in zip(parameters,initial))
        loss = sum(losses)/len(losses) + 0.0125 * regularizer
        if not math.isfinite(loss.item()):
            raise ValueError('Nonfinite training objective')
        loss.backward()
        optimizer.step()
        if step % 20 == 0 or step+1 == steps:
            trajectory.append(dict(step=step+1, loss=float(loss.item())))
    return trajectory


def rank(result):
    fe, oracle = result['template_fe'], result['template_oracle']
    return (fe['b']['detected'], fe['a']['detected'], -fe['negative_events'],
            oracle['b']['detected'], -fe['b']['wrong']-fe['a']['wrong'], -oracle['b']['wrong'])


def train(args):
    train_data, dev = (load_split(args.dataset, split) for split in ('train','dev'))
    args.cache_dir.mkdir(parents=True, exist_ok=True)
    args.output.mkdir(parents=True, exist_ok=False)
    baseline = QuietFineTuneModel(train_nodes=('logits',))
    train_pool = make_pool_cache(baseline, train_data, args.cache_dir/'train')
    dev_pool = make_pool_cache(baseline, dev, args.cache_dir/'dev')
    teacher = pooled_logits(baseline, train_pool, 'continuous')
    def score(model, fold, cache):
        return {p: summary(case_performance(fold,cache,p,pooled_logits(model,cache,p))) for p in POLICIES}
    original = score(baseline, dev, dev_pool)
    attempts = []
    config = dict(steps=args.steps, learning_rates=args.lr, seeds=args.seeds, optimizer='Adam in deployed code units',
                  trainable_nodes=['logits'], joint_objective=['classification','continuous teacher','parameter drift'],
                  selection_order=['FE B hits','FE A hits','FE negative events inverse','oracle B hits','FE wrong inverse','oracle B wrong inverse'],
                  data_sha256={'train':train_data[2], 'dev':dev[2]}, bundle_sha256=baseline.bundle_sha256)
    save_json(args.output/'config.json',config)
    for arm, policies in [('template',('continuous','template_fe','template_oracle')),
                          ('freeze',('continuous','freeze_fe','freeze_long'))]:
        for lr in args.lr:
            for seed in args.seeds:
                model = QuietFineTuneModel(train_nodes=('logits',))
                name = f'{arm}_lr{lr:g}_s{seed}'
                trajectory = train_head(model, train_data, train_pool, teacher, policies, seed=seed, lr=lr, steps=args.steps)
                metrics = score(model, dev, dev_pool)
                result = dict(name=name, arm=arm, learning_rate=lr, seed=seed, trajectory=trajectory, dev=metrics)
                attempts.append(result)
                np.savez(args.output/(name+'.npz'), **model.tensor_overrides())
                save_json(args.output/(name+'.json'),result)
                ordered = rank(metrics)
                print(f'{name}: dev rank={ordered}, final loss={trajectory[-1]["loss"]:.5f}',flush=True)
    best = max((row for row in attempts if row['arm']=='template'), key=lambda r:rank(r['dev']))
    selected = dict(selected=best['name'], selected_dev=best['dev'], original_dev=original,
                    original_rank=list(rank(original)), best_template_rank=list(rank(best['dev'])), config=config,
                    not_a_global_optimum=True, training_folds=['train'], selection_fold='dev')
    save_json(args.output/'selection.json',selected)
    print('SELECTED',best['name'],'original',rank(original),'candidate',rank(best['dev']),flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset', type=Path, required=True)
    parser.add_argument('--cache-dir', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--steps', type=int, default=240)
    parser.add_argument('--lr', type=float, nargs='+', default=[.02,.06,.12])
    parser.add_argument('--seeds', type=int, nargs='+', default=[31,59,97])
    parser.add_argument('--threads', type=int, default=3)
    args = parser.parse_args()
    torch.set_num_threads(args.threads)
    train(args)
