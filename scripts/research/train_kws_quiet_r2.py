"""Fine-tune VQ01's deployed integer graph on fixed-gate wakeups."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import math
from pathlib import Path
import sys
import time

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from scripts.research.sweep_kws_quiet_fixed_gate import fixed_mask, read_fold
from scripts.research.train_kws_quiet_h51 import active_runs, save_json, sha
from tools.kws_quiet_candidate_export import open_deployed_quiet
from tools.kws_quiet_finetune_model import QuietFineTuneModel
from tools.kws_v3_model import cache as finite_cache


GATE_ON, GATE_OFF = -2200, -2240
LATE_NODES = ('classifier_depthwise', 'classifier_project', 'logits')
MAX_WAKE_FRAMES = 152
CONTINUOUS_TARGETS = 72
TEMPERATURE = 12.0


@dataclass(frozen=True)
class Wake:
    session: int
    start: int
    end: int
    word_side: str | None


def load_training(dataset):
    arrays, rows, digest = read_fold(dataset, 'train')
    with np.load(dataset/'train.npz', allow_pickle=False) as archive:
        arrays['labels'] = archive['labels']
    wakes = []
    for i, (length, row) in enumerate(zip(arrays['lengths'], rows, strict=True)):
        scores = arrays['features'][i, :, :length].sum(axis=0, dtype=np.int16)
        for start, end in active_runs(fixed_mask(scores, GATE_ON, GATE_OFF)):
            if start == 0:
                continue
            t = arrays['times'][start]
            side = next((key for key in ('b', 'a') if row['kind'] == 'keywords' and
                         row[f'{key}_start_seconds'] - .15 <= t < row[f'{key}_end_seconds']), None)
            wakes.append(Wake(i, int(start), min(int(end), int(start)+MAX_WAKE_FRAMES), side))
    b_wakes = [w for w in wakes if w.word_side == 'b']
    other_wakes = [w for w in wakes if w.word_side != 'b']
    anchor_pools = [np.argwhere((arrays['labels'] >= 2) & (np.arange(arrays['labels'].shape[1]) >= 100)),
                    np.argwhere((arrays['labels'] >= 0) & (arrays['labels'] < 2) &
                                (np.arange(arrays['labels'].shape[1]) >= 100))]
    if not b_wakes or not other_wakes or not all(len(pool) for pool in anchor_pools):
        raise ValueError('Training requires B wakeups, other wakeups and labeled continuous frames')
    return arrays, rows, digest, b_wakes, other_wakes, anchor_pools


def select_nodes(engine, scope):
    names = [node['name'] for node in engine.bundle.manifest['graph']['nodes'] if node['op'] == 'conv2d']
    if scope == 'all':
        return tuple(names)
    if scope == 'last-stage':
        return tuple(name for name in names if name.startswith('stages.3.') or name in LATE_NODES)
    return LATE_NODES


def teacher_arrays(engine, arrays, finite_inputs):
    teacher = np.zeros((len(arrays['lengths']), 12, arrays['features'].shape[2]), dtype=np.int8)
    for i, length in enumerate(arrays['lengths']):
        result = engine.evaluate(arrays['features'][i, :, :length])
        teacher[i, :, :length] = result['logits']
    finite_teacher = np.concatenate([engine.run(batch)[0] for batch in np.array_split(finite_inputs, 30)])
    return teacher, finite_teacher


def slice_batch(cases, arrays, teacher, rows, *, restore):
    # A continuous crop starts 216 frames before its first supervised frame.
    # A restored crop starts exactly at the admitted source frame and the model
    # inserts its current 217-frame template before processing the crop.
    width = max(end-start for _, start, end, _, _ in cases)
    inputs = np.zeros((len(cases), 40, width), np.int8)
    targets = np.full((len(cases), width), -100, np.int64)
    early_word = np.full_like(targets, -100)
    weights = np.ones_like(targets, dtype=np.float64)
    stock = np.zeros((len(cases), 12, width), np.int8)
    for j, (i, start, end, first, side) in enumerate(cases):
        width = end-start
        inputs[j, :, :width] = arrays['features'][i, :, start:end]
        targets[j, first-start:width] = arrays['labels'][i, first:end]
        stock[j, :, :width] = teacher[i, :, start:end]
        if restore and side is not None:
            times = arrays['times'][start:end]
            onset = rows[i][f'{side}_start_seconds']
            label = rows[i][f'{side}_label']
            early_word[j, :width][(times >= onset) & (times < onset+.45)] = label
            weights[j, :width][(times >= onset+.45) & (times < onset+.9)] = 1.8
    offset = 0 if restore else QuietFineTuneModel.window-1
    return tuple(torch.from_numpy(a) for a in (inputs, targets[:, offset:], early_word[:, offset:],
                                               weights[:, offset:], stock[:, :, offset:]))


def sequence_loss(model, batch, *, restore):
    codes, labels, early_word, weights, teacher = batch
    logits = model(codes, restore=restore).transpose(1, 2)/TEMPERATURE
    teacher = teacher.transpose(1, 2).to(logits.dtype)/TEMPERATURE
    valid = labels >= 0
    loss = logits.sum()*0
    if valid.any():
        ce = F.cross_entropy(logits[valid], labels[valid], reduction='none')
        loss = loss + (ce*weights[valid]).sum()/weights[valid].sum()
    # A confident wrong continuous prediction should not train the restored
    # network to emit a stale keyword. The continuous branch remains anchored.
    distill = valid & (teacher.argmax(dim=-1) == labels) if restore else valid
    if distill.any():
        loss = loss + .7 * F.kl_div(logits[distill].log_softmax(-1), teacher[distill].softmax(-1),
                                     reduction='batchmean')
    early = early_word >= 2
    if early.any():
        predictions = logits[early]
        target = early_word[early]
        allowed = (torch.arange(12)[None, :] < 2) | (torch.arange(12)[None, :] == target[:, None])
        best_allowed = predictions.masked_fill(~allowed, -torch.inf).amax(-1)
        best_other = predictions.masked_fill(allowed, -torch.inf).amax(-1)
        loss = loss + .35 * (best_other-best_allowed+.25).clamp_min(0).mean()
    return loss


def sampled_cases(rng, pools, wakes, lengths, batch_size):
    anchors = []
    for index in range(batch_size):
        pool = pools[index % 2]
        i, at = map(int, pool[rng.integers(len(pool))])
        anchors.append((i, max(0, at-216), min(int(lengths[i]), at+CONTINUOUS_TARGETS), at, None))
    restored = []
    for index in range(batch_size):
        pool = wakes[0 if index < (batch_size+1)//2 else 1]
        wake = pool[rng.integers(len(pool))]
        restored.append((wake.session, wake.start, wake.end, wake.start, wake.word_side))
    return anchors, restored


def run(args):
    if args.steps < 1 or args.batch_size < 2 or args.lr <= 0 or args.quiet_lr <= 0:
        raise ValueError('Expected positive steps/LRs and a minibatch of at least two')
    args.output.mkdir(parents=True, exist_ok=False)
    started = time.monotonic()
    engine = open_deployed_quiet(args.baseline)
    quiet = np.asarray(engine.template['fe_quiet_feature'], dtype=np.int8)
    nodes = select_nodes(engine, args.scope)
    arrays, rows, digest, b_wakes, other_wakes, pools = load_training(args.dataset)
    finite_x, finite_labels, meta = finite_cache(args.anchor_cache, args.anchor_index)
    if meta['split'] != 'calibration' or finite_x.dtype != np.int8 or len(finite_x) < 30:
        raise ValueError('The finite training anchor must be the calibration-only A8 cache')
    config = dict(arm=args.arm, scope=args.scope, nodes=nodes, seed=args.seed,
        steps=args.steps, batch_size=args.batch_size, learning_rate=args.lr, quiet_learning_rate=args.quiet_lr,
        quiet_max_delta=args.quiet_max_delta, gate_on=GATE_ON, gate_off=GATE_OFF, tail_frames=50,
        training_split='train', train_sha256=digest, b_wake_segments=len(b_wakes), other_wake_segments=len(other_wakes),
        anchor_cache_sha256=sha(args.anchor_cache), anchor_index_sha256=sha(args.anchor_index),
        baseline=engine.binding, baseline_template_sha256=sha(args.baseline/'stream/quiet_template/manifest.json'),
        source_sha256={Path(__file__).name: sha(Path(__file__)),
                       'kws_quiet_finetune_model.py': sha(ROOT/'tools/kws_quiet_finetune_model.py')},
        objectives=['fixed-gate wake classification and early wrong-keyword penalty',
                    'continuous classification and teacher distillation', 'finite training anchor'])
    save_json(args.output/'config.json', config)
    teacher, finite_teacher = teacher_arrays(engine, arrays, finite_x)
    print(f'{len(b_wakes)} training B wake segments, {len(other_wakes)} other wakes; teacher ready', flush=True)
    model = QuietFineTuneModel(bundle=args.baseline/'canonical', train_nodes=nodes, quiet_feature=quiet,
                               learn_quiet=args.arm == 'learned', quiet_max_delta=args.quiet_max_delta)
    weights = [p for name, p in model.named_parameters() if name != 'quiet_delta']
    original = [p.detach().clone() for p in weights]
    parameter_groups = [dict(params=weights, lr=args.lr)]
    if model.quiet_delta is not None:
        parameter_groups.append(dict(params=[model.quiet_delta], lr=args.quiet_lr))
    optimizer = torch.optim.Adam(parameter_groups)
    rng = np.random.default_rng(args.seed)
    trajectory = []
    for step in range(1, args.steps+1):
        anchors, restored = sampled_cases(rng, pools, (b_wakes, other_wakes), arrays['lengths'], args.batch_size)
        fixed = rng.integers(len(finite_x), size=args.batch_size)
        optimizer.zero_grad(set_to_none=True)
        wake_loss = sequence_loss(model, slice_batch(restored, arrays, teacher, rows, restore=True), restore=True)
        anchor_loss = sequence_loss(model, slice_batch(anchors, arrays, teacher, rows, restore=False), restore=False)
        logits = model(torch.from_numpy(finite_x[fixed, 0]))[:, :, 0]/TEMPERATURE
        target = torch.from_numpy(finite_labels[fixed].astype(np.int64))
        stock = (torch.from_numpy(finite_teacher[fixed]).to(torch.float64)/TEMPERATURE).softmax(1)
        clip_loss = F.cross_entropy(logits, target) + F.kl_div(logits.log_softmax(1), stock, reduction='batchmean')
        drift = sum((p-base).square().mean() for p, base in zip(weights, original, strict=True))
        loss = wake_loss + .65*anchor_loss + .5*clip_loss + .025*drift
        if model.quiet_delta is not None:
            loss = loss + .002*model.quiet_delta.square().mean()
        if not math.isfinite(loss.item()):
            raise ValueError(f'Nonfinite loss at step {step}')
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 8.0, error_if_nonfinite=True)
        optimizer.step()
        if step == 1 or step % 20 == 0 or step == args.steps:
            entry = dict(step=step, loss=loss.item(), wake=wake_loss.item(), continuous=anchor_loss.item(),
                         finite=clip_loss.item(), quiet_codes_changed=int(np.count_nonzero(model.quiet_template_codes()!=quiet)),
                         quiet_grad_norm=None if model.quiet_delta is None else model.quiet_delta.grad.norm().item())
            trajectory.append(entry)
            print(entry, flush=True)
    np.savez(args.output/'tensor_overrides.npz', **model.tensor_overrides())
    np.save(args.output/'quiet_feature.npy', model.quiet_template_codes(), allow_pickle=False)
    save_json(args.output/'training.json', dict(status='PASS', config=config, trajectory=trajectory,
        elapsed_seconds=time.monotonic()-started, overrides_sha256=sha(args.output/'tensor_overrides.npz'),
        quiet_feature_sha256=sha(args.output/'quiet_feature.npy')))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('dataset', 'baseline', 'anchor-cache', 'anchor-index', 'output'):
        parser.add_argument('--'+name, type=Path, required=True)
    parser.add_argument('--arm', choices=('fixed', 'learned'), required=True)
    parser.add_argument('--scope', choices=('late', 'last-stage', 'all'), default='late')
    parser.add_argument('--seed', type=int, required=True)
    parser.add_argument('--steps', type=int, default=160)
    parser.add_argument('--batch-size', type=int, default=4)
    parser.add_argument('--lr', type=float, default=.04)
    parser.add_argument('--quiet-lr', type=float, default=.22)
    parser.add_argument('--quiet-max-delta', type=int, default=32)
    parser.add_argument('--threads', type=int, default=2)
    options = parser.parse_args()
    torch.set_num_threads(options.threads)
    run(options)
