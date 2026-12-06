"""Stagewise integer fine-tuning using frame scores at the deployed H51 boundary."""
from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import dataclass
import json
import os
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
from scripts.research.train_kws_quiet_r2 import GATE_ON, GATE_OFF, LATE_NODES, TEMPERATURE, select_nodes, sequence_loss
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator, export_candidate, open_deployed_quiet, tensor_arrays
from tools.kws_quiet_finetune_model import QuietFineTuneModel
from tools.kws_v3_model import cache as finite_cache

INITIAL_SHA = '5875f79cef946eba374be77e99edfd00e3410bbca35f70596285f497c391d102'


@dataclass(frozen=True)
class Crop:
    session: int
    start: int
    stop: int
    first: int
    restore: bool


def prepare(dataset, teacher, cache_dir):
    arrays, rows, digest = read_fold(dataset, 'train')
    with np.load(dataset/'train.npz', allow_pickle=False) as f:
        arrays['labels'] = f['labels']
    cache_dir.mkdir(parents=True,exist_ok=True)
    score_file = cache_dir/f'{digest}-{teacher.binding["image_sha256"]}-h51-v1.npy'
    cached = score_file.exists()
    pools = defaultdict(list)
    scores = np.zeros((len(rows), 12, arrays['features'].shape[-1]), np.int8)
    if cached:
        scores = np.load(score_file,allow_pickle=False)
        if scores.shape != (len(rows),12,arrays['features'].shape[-1]) or scores.dtype != np.int8:
            raise ValueError('Invalid teacher score cache')
    allowed = np.full(arrays['labels'].shape, -100, np.int64)
    for i, (row, length) in enumerate(zip(rows, arrays['lengths'], strict=True)):
        x = arrays['features'][i, :, :length]
        times = arrays['times'][:length]
        active = fixed_mask(x.sum(axis=0, dtype=np.int16), GATE_ON, GATE_OFF)
        if not cached:
            result = teacher.evaluate(x, active, strategy='template',
                                      template_feature=np.asarray(teacher.template['fe_quiet_feature'], np.int8))
            scores[i, :, :length] = result['logits']
        for start, end in active_runs(active):
            first = start if start else 100
            if end <= first:
                continue
            if row['kind'] == 'background_only':
                for center in range(first, end, 100):
                    begin = max(start, center-216)
                    pools['background'].append(Crop(i, begin, min(end, center+100), center,
                                                    bool(start and begin == start)))
                continue
            for side in ('a', 'b'):
                t0, t1 = (row[f'{side}_{field}_seconds'] for field in ('start','end'))
                label = row[f'{side}_label']
                word = int(np.searchsorted(times, t0))
                stop = min(end, int(np.searchsorted(times, t1+.55)))
                onset = max(first, word)
                if onset >= min(stop, np.searchsorted(times, t1)):
                    continue
                begin = max(start, onset-216)
                restore = bool(start and begin == start)
                group = 'oov' if label == 1 else ('wake_keyword' if restore and start >= word else 'other_keyword')
                pools[group].append(Crop(i, begin, stop, onset, restore))
        if row['kind'] != 'background_only':
            for side in ('a', 'b'):
                t0, t1 = (row[f'{side}_{field}_seconds'] for field in ('start','end'))
                allowed[i, :length][(times>=t0)&(times<t1+.60)] = row[f'{side}_label']
    if not all(pools[group] for group in ('wake_keyword','other_keyword','oov','background')):
        raise ValueError(f'Missing training stratum: {[(k,len(v)) for k,v in pools.items()]}')
    if not cached:
        pending = score_file.with_name(f'{score_file.stem}-{os.getpid()}.npy')
        np.save(pending,scores,allow_pickle=False)
        os.replace(pending,score_file)
    return arrays, scores, pools, allowed, digest


def batch_loss(model, crops, arrays, teacher, allowed, objective):
    # Keep input prefixes from the real active run. Causal padding is never supervised.
    all_losses = []
    for restore in (False, True):
        group = [c for c in crops if c.restore == restore]
        if not group:
            continue
        width = max(c.stop-c.start for c in group)
        x = np.zeros((len(group),40,width),np.int8)
        labels = np.full((len(group),width), -100, np.int64)
        region = labels.copy()
        stock = np.zeros((len(group),12,width),np.int8)
        for j,c in enumerate(group):
            n = c.stop-c.start
            k = c.first-c.start
            x[j,:,:n] = arrays['features'][c.session,:,c.start:c.stop]
            labels[j,k:n] = arrays['labels'][c.session,c.first:c.stop]
            region[j,k:n] = allowed[c.session,c.first:c.stop]
            stock[j,:,:n] = teacher[c.session,:,c.start:c.stop]
        offset = 0 if restore else 100
        y = torch.from_numpy(labels[:,offset:])
        region = torch.from_numpy(region[:,offset:])
        stock = torch.from_numpy(stock[:,:,offset:]).transpose(1,2).double()/TEMPERATURE
        inputs = torch.from_numpy(x)
        if objective == 'reference':
            # Same frame CE, teacher KL and early wrong-keyword hinge family as R2;
            # use R3's identical sampled contexts, teacher and equal frame weights.
            early = torch.where((region>=2)&(y<0),region,-100)
            loss = sequence_loss(model,(inputs,y,early,torch.ones_like(y,dtype=torch.float64),
                                       stock.transpose(1,2)*TEMPERATURE),restore=restore)
        else:
            logits = model(inputs, restore=restore).transpose(1,2)/TEMPERATURE
            valid = y>=0
            loss = logits.sum()*0
            if valid.any():
                loss = F.cross_entropy(logits[valid],y[valid])
            # The two rejection classes compete with all ten keywords on every
            # clear negative frame, and throughout OOV onsets / trailing context.
            negative = (region==1)|((region<2)&(y==0))
            if negative.any():
                q = logits[negative]
                gap = q[:,2:].amax(1)-q[:,:2].amax(1)
                loss = loss + .65*F.relu(gap+.25).mean()
            word = region>=2
            if word.any():
                q = logits[word]
                target = region[word]
                correct = q.gather(1,target[:,None]).squeeze(1)
                classes = torch.arange(12)[None,:]
                other = q.masked_fill((classes<2)|(classes==target[:,None]),-torch.inf).amax(1)
                loss = loss + .65*F.relu(other-torch.maximum(correct,q[:,:2].amax(1))+.18).mean()
                # Preserve positive top-1 evidence from the fixed-template teacher
                # even in ambiguous early frames. Never distill its false keywords.
                clear = stock[word].argmax(1)==target
                if clear.any():
                    competitors = q.masked_fill(classes==target[:,None],-torch.inf).amax(1)
                    loss = loss + .85*F.relu(competitors[clear]-correct[clear]+.25).mean()
            trusted = valid & (stock.argmax(2)==y)
            if trusted.any():
                loss = loss + .8*F.kl_div(logits[trusted].log_softmax(1),
                                          stock[trusted].softmax(1), reduction='batchmean')
        all_losses.append(loss*len(group))
    return sum(all_losses)/len(crops)


def train(args):
    out = args.output
    out.mkdir(parents=True, exist_ok=False)
    started = time.monotonic()
    torch.set_num_threads(args.threads)
    initial = CandidateSilenceEvaluator(args.teacher,expected_image_sha256=INITIAL_SHA)
    parent = CandidateSilenceEvaluator(args.start)
    base = open_deployed_quiet(args.baseline)
    if args.start.resolve() != args.teacher.resolve():
        cfg = json.loads((args.start.parent/'training.json').read_text())['config']
        if cfg['teacher']['image_sha256'] != INITIAL_SHA:
            raise ValueError('Parent lineage differs from the fixed late checkpoint')
    arrays, scores, pools, allowed, digest = prepare(args.dataset,initial,out.parent/'teacher_cache')
    finite, labels, meta = finite_cache(args.anchor_cache,args.anchor_index)
    if meta['split']!='calibration' or finite.dtype!=np.int8:
        raise ValueError('Expected calibration-only finite anchors')
    target_scores = np.concatenate([base.run(batch)[0] for batch in np.array_split(finite,30)])
    nodes = ('logits',) if args.scope=='head' else select_nodes(parent,args.scope)
    quiet = np.asarray(initial.template['fe_quiet_feature'],np.int8)
    model = QuietFineTuneModel(bundle=args.start/'canonical', train_nodes=nodes, quiet_feature=quiet,
                               learn_quiet=args.learn_template,quiet_max_delta=8)
    # Derive the inherited tensors from authenticated canonical bundles. This
    # preserves earlier-stage changes when the new optimizer touches a subset.
    parent_arrays, base_arrays = tensor_arrays(parent.bundle), tensor_arrays(base.bundle)
    inherited = {k:v for k,v in parent_arrays.items() if not np.array_equal(v,base_arrays[k])}
    groups, weights = [], []
    for (name,_),layer in zip(model.nodes,model.layers):
        params = list(layer.parameters())
        if params:
            groups.append(dict(params=params,lr=args.lr if name in LATE_NODES else args.lr*.45))
            weights.extend(params)
    original = [p.detach().clone() for p in weights]
    if model.quiet_delta is not None:
        groups.append(dict(params=[model.quiet_delta],lr=.085))
    optimizer = torch.optim.Adam(groups)
    rng = np.random.default_rng(args.seed)
    config = dict(scope=args.scope,objective=args.objective,learn_template=args.learn_template,steps=args.steps,
                  seed=args.seed,lr=args.lr,upstream_lr_factor=.45,template_lr=.085,template_bound=8,
                  start=parent.binding,teacher=initial.binding,finite_teacher=base.binding,
                  gate=[GATE_ON,GATE_OFF,50],train_sha256=digest,anchor_sha256=sha(args.anchor_cache),
                  anchor_index_sha256=sha(args.anchor_index),nodes=nodes,pools={k:len(v) for k,v in pools.items()},
                  script_sha256=sha(Path(__file__)), started_from=str(args.start))
    save_json(out/'config.json',config)
    print(config['pools'],flush=True)
    curve = []
    for step in range(1,args.steps+1):
        crops = [pools[k][rng.integers(len(pools[k]))] for k in ('wake_keyword','other_keyword','oov','background','oov')]
        sample = rng.integers(len(finite),size=5)
        optimizer.zero_grad(set_to_none=True)
        frame_loss = batch_loss(model,crops,arrays,scores,allowed,args.objective)
        pred = model(torch.from_numpy(finite[sample,0]))[:,:,0]/TEMPERATURE
        target = torch.from_numpy(labels[sample].astype(np.int64))
        anchor = F.cross_entropy(pred,target) + F.kl_div(pred.log_softmax(1),
                (torch.from_numpy(target_scores[sample]).double()/TEMPERATURE).softmax(1),reduction='batchmean')
        loss = frame_loss + .75*anchor + .04*sum((p-z).square().mean() for p,z in zip(weights,original,strict=True))
        if model.quiet_delta is not None:
            loss = loss + .006*model.quiet_delta.square().mean()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(),8.,error_if_nonfinite=True)
        optimizer.step()
        if step==1 or step%20==0 or step==args.steps:
            entry = dict(step=step,loss=loss.item(),frame=frame_loss.item(),finite=anchor.item(),
                         changed_quiet=int(np.count_nonzero(model.quiet_template_codes()!=quiet)))
            curve.append(entry)
            print(entry,flush=True)
        if step in (args.intermediate,args.steps):
            dest = out if step==args.steps else out/f'step_{step}'
            dest.mkdir(exist_ok=True)
            overrides = dict(inherited)
            overrides.update(model.tensor_overrides())
            np.savez(dest/'tensor_overrides.npz',**overrides)
            np.save(dest/'quiet_feature.npy',model.quiet_template_codes(),allow_pickle=False)
            record = dict(status='PASS',config=config,step=step,trajectory=curve,elapsed_seconds=time.monotonic()-started,
                          overrides_sha256=sha(dest/'tensor_overrides.npz'),quiet_sha256=sha(dest/'quiet_feature.npy'))
            save_json(dest/'training.json',record)
            reply = export_candidate(dest/'tensor_overrides.npz',dest/'candidate', baseline_dir=args.baseline,
                                     quiet_feature_path=dest/'quiet_feature.npy',provenance=record)
            print('PASS',dest,reply['binding']['image_sha256'],flush=True)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name, path in dict(dataset='kws_quiet_r3_data_v2_20261124',baseline='kws_quiet_h51_candidate_r1_20261122',
        teacher='kws_quiet_r2_export_v2_20261123/fixed_s97',anchor_cache='kws_causal_fe_v1/calibration_r1/fixed_fe_features.npz',
        anchor_index='kws_causal_fe_v1/data_index/calibration.json').items():
        parser.add_argument('--'+name.replace('_','-'),type=Path,default=ROOT/'build'/path)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--start',type=Path,required=True)
    parser.add_argument('--scope',choices=('head','late','all'),required=True)
    parser.add_argument('--objective',choices=('frame','reference'),default='frame')
    parser.add_argument('--learn-template',action='store_true')
    parser.add_argument('--steps',type=int,required=True)
    parser.add_argument('--intermediate',type=int,default=0)
    parser.add_argument('--seed',type=int,default=31)
    parser.add_argument('--lr',type=float,required=True)
    parser.add_argument('--threads',type=int,default=2)
    train(parser.parse_args())
