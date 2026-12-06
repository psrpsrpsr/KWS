"""Continue the R3 integer network and its template under paired frame/ranking objectives."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research.train_kws_quiet_r3 import (
    CandidateSilenceEvaluator, LATE_NODES, QuietFineTuneModel, TEMPERATURE,
    batch_loss, export_candidate, finite_cache, open_deployed_quiet, prepare,
    save_json, select_nodes, sha,
)

PARENT = ROOT/'build/kws_quiet_r3_training_20261124/all_learned_s97/candidate'
PARENT_SHA = 'f4f0cd809ee32f6b6f2aa7b3df6014868d85c48c3c2d28a21e02a705574abc50'
BASE = ROOT/'build/kws_quiet_h51_candidate_r1_20261122'
ANCHOR = ROOT/'build/kws_causal_fe_v1/calibration_r1/fixed_fe_features.npz'
INDEX = ROOT/'build/kws_causal_fe_v1/data_index/calibration.json'


def prepare_training(dataset, cache_dir):
    parent = CandidateSilenceEvaluator(PARENT, expected_image_sha256=PARENT_SHA)
    base = open_deployed_quiet(BASE)
    data, stock, pools, allowed, digest = prepare(dataset, parent, cache_dir)
    _, original, _, _, baseline_digest = prepare(dataset, base, cache_dir)
    if digest != baseline_digest:
        raise ValueError('Teachers were evaluated on different training data')
    rows = json.loads((dataset/'train_manifest.json').read_text(encoding='utf-8'))['cases']
    deadlines, hard = {}, []
    for crop in pools['wake_keyword']:
        if crop.first != crop.start:
            raise ValueError('Wake training must begin at the template restoration boundary')
        label = int(allowed[crop.session, crop.first])
        row = rows[crop.session]
        side = 'b' if data['times'][crop.first] >= row['b_start_seconds'] else 'a'
        if row[side+'_label'] != label or label < 2:
            raise ValueError('Inconsistent target at measured wake')
        end = min(crop.stop,int(np.searchsorted(data['times'],row[side+'_start_seconds'] + 1.5)))
        if end <= crop.first:
            continue
        pred = stock[crop.session,:,crop.first:end].argmax(0)
        reference = original[crop.session,:,crop.first:end].argmax(0)
        target_frames = np.flatnonzero((pred == label)|(reference == label))
        fallback = row[side+'_active_start_seconds'] + .65
        limit = int(target_frames[0])+1 if len(target_frames) else int(np.searchsorted(data['times'],fallback))-crop.first+1
        deadlines[crop] = (label, min(end-crop.first,max(1,limit)), end-crop.first)
        first_word = np.flatnonzero(pred >= 2)
        if not len(first_word) or pred[first_word[0]] != label:
            hard.append(crop)
    pools['wake_keyword'] = list(deadlines)
    if not hard:
        raise ValueError('No independently observed hard wake targets')
    pools['hard_wake'] = hard
    return parent, base, data, stock, pools, allowed, deadlines, digest


def first_word_loss(model, crops, data, deadlines):
    """Hinge on the worst pre-hit errors and evidence for a correct frame before deadline."""
    spans = [deadlines[c] for c in crops]
    max_width = max(span[2] for span in spans)
    codes = np.zeros((len(crops),40,max_width),np.int8)
    for i,(crop,(_,_,length)) in enumerate(zip(crops,spans,strict=True)):
        codes[i,:,:length] = data['features'][crop.session,:,crop.start:crop.start+length]
    scores = model(torch.from_numpy(codes), restore=True)
    prefix_loss, deadline_loss = [], []
    for sequence, (target,deadline,length) in zip(scores, spans, strict=True):
        q = sequence[:,:length]
        y = q[target]
        other_indices = [i for i in range(2,12) if i != target]
        competitor = q[other_indices].amax(0)
        reject = q[:2].amax(0)
        correct = (q.detach().argmax(0)==target).nonzero(as_tuple=True)[0]
        # The first correct frame ends the prefix. A missing hit exposes the whole window.
        stop = int(correct[0])+1 if len(correct) else length
        violation = F.relu(competitor[:stop] - torch.maximum(y[:stop],reject[:stop]) + 3.)
        prefix_loss.append(violation.topk(min(stop,5)).values.mean()/TEMPERATURE)
        # The earlier successful teacher supplies a measured latency target. Top-two
        # frames give a second opportunity for a usable quantized maximum without
        # forcing the new word to be known at the first acoustic frame.
        margin = (y-torch.maximum(reject,competitor))[:deadline]
        best = margin.topk(min(len(margin),2)).values
        deadline_loss.append(F.relu(3.-best).mean()/TEMPERATURE)
    return torch.stack(prefix_loss).mean(),torch.stack(deadline_loss).mean()


def run(args):
    torch.set_num_threads(args.threads)
    out = args.output
    out.mkdir(parents=True,exist_ok=False)
    parent,base,data,stock,pools,allowed,deadlines,digest = prepare_training(args.dataset,out.parent/'cache')
    nodes = select_nodes(parent,'all')
    initial = np.asarray(parent.template['fe_quiet_feature'],np.int8)
    model = QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=nodes,quiet_feature=initial,
                               learn_quiet=True,quiet_max_delta=8)
    np.testing.assert_array_equal(model.quiet_template_codes(),initial)
    finite,labels,meta = finite_cache(ANCHOR,INDEX)
    if meta['split'] != 'calibration' or finite.dtype != np.int8:
        raise ValueError('Expected calibration-only finite anchor')
    finite_teacher = np.concatenate([base.run(x)[0] for x in np.array_split(finite,30)])
    parameter_groups,weights = [],[]
    for (name,_),layer in zip(model.nodes,model.layers,strict=True):
        params = list(layer.parameters())
        if params:
            parameter_groups.append(dict(params=params,lr=args.lr if name in LATE_NODES else args.lr*.45))
            weights.extend(params)
    origin = [p.detach().clone() for p in weights]
    parameter_groups.append(dict(params=[model.quiet_delta], lr=.045))
    optimizer = torch.optim.Adam(parameter_groups)
    config = dict(objective=args.objective,seed=args.seed,steps=args.steps,checkpoints=args.checkpoints,
                  lr=args.lr, upstream_lr_factor=.45, template_lr=.045, max_template_delta=8,
                  weights=dict(prefix=2.0,deadline=1.3,finite=.75,drift=.04,template_drift=.006),
                  train_sha256=digest, parent=parent.binding, start=str(PARENT), baseline=base.binding,
                  quiet_initial=initial.tolist(), anchor_sha256=sha(ANCHOR),anchor_index_sha256=sha(INDEX),
                  pools={k:len(v) for k,v in pools.items()}, nodes=nodes,
                  sources={p.name:sha(p) for p in (Path(__file__),ROOT/'scripts/research/train_kws_quiet_r3.py',
                      ROOT/'tools/kws_quiet_finetune_model.py')})
    save_json(out/'config.json',config)
    print(config['pools'],flush=True)
    groups = ('wake_keyword','hard_wake','other_keyword','oov','background','oov')
    rng = np.random.default_rng(args.seed)
    trajectory = []
    draws_hash = hashlib.sha256()
    t0 = time.monotonic()
    for step in range(1,args.steps+1):
        picks = [int(rng.integers(len(pools[k]))) for k in groups]
        crops = [pools[k][i] for k,i in zip(groups,picks,strict=True)]
        anchors = rng.integers(len(finite),size=5)
        draws_hash.update(np.asarray([*picks,*anchors],dtype='<i4').tobytes())
        optimizer.zero_grad(set_to_none=True)
        frame = batch_loss(model,crops,data,stock,allowed,'frame')
        logits = model(torch.from_numpy(finite[anchors,0]))[:,:,0]/TEMPERATURE
        finite_loss = F.cross_entropy(logits,torch.from_numpy(labels[anchors].astype(np.int64))) + F.kl_div(
            logits.log_softmax(1),(torch.from_numpy(finite_teacher[anchors]).double()/TEMPERATURE).softmax(1),
            reduction='batchmean')
        loss = frame + .75*finite_loss + .04*sum((p-q).square().mean() for p,q in zip(weights,origin,strict=True))
        loss = loss + .006*model.quiet_delta.square().mean()
        if args.objective == 'rank':
            prefix, timely = first_word_loss(model,crops[:2],data,deadlines)
            loss = loss + 2.*prefix + 1.3*timely
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(),8.,error_if_nonfinite=True)
        optimizer.step()
        if step==1 or step%40==0 or step in args.checkpoints:
            entry = dict(step=step,loss=loss.item(),frame=frame.item(),anchor=finite_loss.item(),
                         prefix=prefix.item() if args.objective=='rank' else None,
                         deadline=timely.item() if args.objective=='rank' else None)
            trajectory.append(entry)
            print(entry,flush=True)
        if step in args.checkpoints:
            dest = out/f'step_{step}'
            dest.mkdir()
            quiet = model.quiet_template_codes()
            # All 44 parameterized convolutions are included, so cumulative export
            # retains all inherited and newly changed weights/biases against VQ01.
            np.savez(dest/'tensor_overrides.npz',**model.tensor_overrides())
            np.save(dest/'quiet_feature.npy',quiet,allow_pickle=False)
            record = dict(config=config,step=step,draws_sha256=draws_hash.hexdigest(),
                          trajectory=trajectory,elapsed_seconds=time.monotonic()-t0,
                          template_delta_from_start=(quiet.astype(int)-initial).tolist(),
                          overrides_sha256=sha(dest/'tensor_overrides.npz'),quiet_sha256=sha(dest/'quiet_feature.npy'))
            save_json(dest/'training.json',record)
            receipt = export_candidate(dest/'tensor_overrides.npz',dest/'candidate',baseline_dir=BASE,
                                       quiet_feature_path=dest/'quiet_feature.npy',provenance=record)
            print('PASS',dest,receipt['binding']['image_sha256'],flush=True)


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset',type=Path,default=ROOT/'build/kws_quiet_r4_data_20261124')
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--objective',choices=('frame','rank'),required=True)
    parser.add_argument('--seed',type=int,required=True)
    parser.add_argument('--steps',type=int,default=720)
    parser.add_argument('--checkpoints',type=int,nargs='+',default=[240,480,720])
    parser.add_argument('--lr',type=float,default=.008)
    parser.add_argument('--threads',type=int,default=2)
    run(parser.parse_args())
