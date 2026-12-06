"""Test acoustic pairing during full-network integer QAT with equal exposures."""
import argparse
from collections import Counter, defaultdict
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
from scripts.research.evaluate_kws_quiet_r2 import b_wake_index
from scripts.research.train_kws_quiet_r3 import (
    CandidateSilenceEvaluator, GATE_OFF, GATE_ON, LATE_NODES, QuietFineTuneModel,
    TEMPERATURE, batch_loss, export_candidate, finite_cache, fixed_mask,
    open_deployed_quiet, prepare, save_json, select_nodes, sha,
)
from scripts.research.train_kws_quiet_r4 import ANCHOR, BASE, INDEX, PARENT, PARENT_SHA

FOCUS = (6, 7)  # off, on in the deployed 12-class ABI
BLOCK = 40


def signature(row, wake_time):
    snr = row.get('b_actual_snr_db')
    rms = float(row['b_activity_rms_counts'])
    return dict(noise=row.get('background_source'), snr=0. if snr is None else float(snr),
                level=20*np.log10(max(1.,rms)), gap=float(row['gap_seconds']),
                duration=row['b_active_end_seconds']-row['b_active_start_seconds'],
                onset=row['b_active_start_seconds']-wake_time)


def distance(a, b):
    # Dimensionless distances in dB, seconds, and background-source identity.
    return float(3*(bool(a['noise'])!=bool(b['noise'])) + (a['noise']!=b['noise'])
                 + (abs(a['snr']-b['snr'])/12 if a['noise'] and b['noise'] else 0)
                 + abs(a['level']-b['level'])/6 + abs(a['onset']-b['onset'])/.12
                 + abs(a['duration']-b['duration'])/.3 + abs(a['gap']-b['gap'])/1.5)


def training_pool(dataset, cache):
    parent = CandidateSilenceEvaluator(PARENT,expected_image_sha256=PARENT_SHA)
    data, stock, pools, allowed, digest = prepare(dataset,parent,cache)
    rows = json.loads((dataset/'train_manifest.json').read_text(encoding='utf-8'))['cases']
    wake_crops = {(c.session,c.start):c for c in pools['wake_keyword']}
    cases = []
    for i,row in enumerate(rows):
        if row['b_label']<2:
            continue
        n = int(data['lengths'][i])
        times = data['times'][:n]
        active = fixed_mask(data['features'][i,:,:n].sum(0,dtype=np.int16),GATE_ON,GATE_OFF)
        frame = b_wake_index(row,times,active)
        if frame is None:
            continue
        crop = wake_crops[(i,frame)]
        label = row['b_label']
        valid = (times>=times[frame]) & (times<row['b_start_seconds']+1.5) & active
        choices = stock[i,:,:n].argmax(0)
        kw = np.flatnonzero(valid & (choices>=2))
        first = int(choices[kw[0]]) if len(kw) else None
        cases.append(dict(crop=crop,session=i,label=label,id=row['id'],speaker=row['b_speaker'],
                     source=row['b_source_sha256'],first=first,
                     first_in_crop=bool(len(kw) and kw[0]<crop.stop),
                     acoustics=signature(row,float(times[frame]))))
    return parent,data,stock,pools,allowed,digest,rows,cases


def cycling(values,rng):
    if not len(values):
        raise ValueError('Empty sampling stratum')
    while True:
        yield from map(int,rng.permutation(values))


def build_schedule(cases,pools,seed,steps,finite_count):
    if steps % BLOCK:
        raise ValueError('A run must finish a matched-exposure block')
    rng = np.random.default_rng(seed)
    swap_rng = np.random.default_rng(seed+100000)
    good = defaultdict(list)
    hard = []
    for i,c in enumerate(cases):
        if not c['first_in_crop']:
            continue
        if c['first']==c['label']:
            good[c['label']].append(i)
        elif c['first'] is not None:
            hard.append(i)
    nearest = {}
    for i in hard:
        a = cases[i]
        candidates = [j for j in good[a['label']] if cases[j]['speaker']!=a['speaker']]
        if candidates:
            nearest[i] = sorted(candidates,key=lambda j:distance(a['acoustics'],cases[j]['acoustics']))[:5]
    focus = {k:[i for i in nearest if cases[i]['label']==k] for k in FOCUS}
    other = [i for i in nearest if cases[i]['label'] not in FOCUS]
    if not all(focus.values()) or not other:
        raise ValueError('Need independent first-wrong and first-correct examples for on, off, and other words')
    off_draw,on_draw,other_draw = [cycling(group,rng) for group in (focus[6],focus[7],other)]
    all_draw = cycling(np.arange(len(cases)),rng)
    schedule = []
    for step in range(steps):
        draw = (off_draw,on_draw,other_draw,off_draw,on_draw)[step%5]
        h = next(draw)
        p = int(rng.choice(nearest[h]))
        schedule.append(dict(hard=h,matched=p,control=p,
            regular=[next(all_draw),next(all_draw)],
            auxiliary=[int(rng.integers(len(pools[k]))) for k in ('other_keyword','oov','background','oov')],
            finite=list(map(int,rng.integers(finite_count,size=5)))))
    # Permute *across optimizer updates*, within target label. The positive
    # multiset at each checkpoint, hard order and all other draws stay identical.
    for begin in range(0,steps,BLOCK):
        groups = defaultdict(list)
        for i in range(begin,begin+BLOCK):
            groups[cases[schedule[i]['hard']]['label']].append(i)
        for indices in groups.values():
            original = [schedule[i]['matched'] for i in indices]
            for _ in range(250):
                shuffled = [original[j] for j in swap_rng.permutation(len(original))]
                if all(cases[schedule[i]['hard']]['speaker']!=cases[p]['speaker']
                       for i,p in zip(indices,shuffled,strict=True)):
                    for i,p in zip(indices,shuffled,strict=True):
                        schedule[i]['control'] = p
                    break
    return schedule


def exposure(cases, schedule, role):
    hard = [s['hard'] for s in schedule]
    positive = [s[role] for s in schedule]
    diff = [distance(cases[h]['acoustics'],cases[p]['acoustics']) for h,p in zip(hard,positive)]
    source_indices = set(hard+positive+[i for s in schedule for i in s['regular']])
    score = hashlib.sha256()
    for block in range(0,len(schedule),BLOCK):
        group = schedule[block:block+BLOCK]
        common = [{k:v for k,v in s.items() if k not in ('control','matched')} for s in group]
        score.update(json.dumps([common,sorted(s[role] for s in group)],sort_keys=True).encode())
    return dict(equivalent_exposure_sha256=score.hexdigest(),
                first_wrong_draws=len(hard), distinct_first_wrong=len(set(hard)),
                focus_draws=sum(cases[i]['label'] in FOCUS for i in hard),
                distinct_first_correct_positives=len(set(positive)),
                distinct_actual_B_sources=len({cases[i]['source'] for i in source_indices}),
                distinct_actual_B_sessions=len({cases[i]['id'] for i in source_indices}),
                permuted_positive_changed=sum(s['matched']!=s['control'] for s in schedule),
                mean_acoustic_distance=float(np.mean(diff)),median_acoustic_distance=float(np.median(diff)),
                same_speaker_pairs=sum(cases[h]['speaker']==cases[p]['speaker'] for h,p in zip(hard,positive)),
                same_noise_pairs=sum(cases[h]['acoustics']['noise']==cases[p]['acoustics']['noise']
                                     for h,p in zip(hard,positive)))


def run(args):
    torch.set_num_threads(args.threads)
    out=args.output
    out.mkdir(exist_ok=False,parents=True)
    parent,data,stock,pools,allowed,digest,rows,cases=training_pool(args.dataset,out.parent/'cache')
    base = open_deployed_quiet(BASE)
    finite,labels,metadata=finite_cache(ANCHOR,INDEX)
    if metadata['split']!='calibration' or finite.dtype!=np.int8:
        raise ValueError('Invalid finite training anchor')
    teacher = np.concatenate([base.run(x)[0] for x in np.array_split(finite,30)])
    schedule=build_schedule(cases,pools,args.seed,args.steps,len(finite))
    save_json(out/'schedule.json',dict(cases=[{k:v for k,v in c.items() if k!='crop'} for c in cases],
                                        updates=schedule))
    nodes=select_nodes(parent,'all')
    initial=np.asarray(parent.template['fe_quiet_feature'],np.int8)
    model=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=nodes,
                             quiet_feature=initial,learn_quiet=True,quiet_max_delta=8)
    groups,weights=[],[]
    for (name,_),layer in zip(model.nodes,model.layers,strict=True):
        params=list(layer.parameters())
        if params:
            weights.extend(params)
            groups.append(dict(params=params,lr=args.lr if name in LATE_NODES else .45*args.lr))
    origin=[p.detach().clone() for p in weights]
    groups.append(dict(params=[model.quiet_delta],lr=.045))
    optimizer=torch.optim.Adam(groups)
    role='matched' if args.arm=='paired' else 'control'
    config=dict(parent=parent.binding,baseline=base.binding,quiet_initial=initial.tolist(),train_sha256=digest,
                seed=args.seed,arm=args.arm,steps=args.steps,checkpoint_steps=args.checkpoints,nodes=nodes,
                lr=args.lr,upstream_factor=.45,quiet_lr=.045,quiet_bound=8,finite_weight=.75,drift=.04,
                quiet_drift=.006,finite_anchor_sha256=sha(ANCHOR),index_sha256=sha(INDEX),
                schedule_sha256=sha(out/'schedule.json'),source_sha256=sha(Path(__file__)),
                frame_loss_source_sha256=sha(ROOT/'scripts/research/train_kws_quiet_r3.py'),
                cases=len(cases),first_outcomes=dict(Counter(
                    'correct' if c['first']==c['label'] else 'none' if c['first'] is None else 'wrong' for c in cases)))
    save_json(out/'config.json',config)
    trajectory=[]
    print('schedule',config['first_outcomes'],exposure(cases,schedule,role),flush=True)
    t=time.monotonic()
    for step,s in enumerate(schedule,1):
        crops=[cases[i]['crop'] for i in [s['hard'],s[role],*s['regular']]]
        crops.extend(pools[k][i] for k,i in zip(('other_keyword','oov','background','oov'),s['auxiliary']))
        anc=s['finite']
        optimizer.zero_grad(set_to_none=True)
        frame=batch_loss(model,crops,data,stock,allowed,'frame')
        logits=model(torch.from_numpy(finite[anc,0]))[:,:,0]/TEMPERATURE
        finite_loss=F.cross_entropy(logits,torch.from_numpy(labels[anc].astype(np.int64)))+F.kl_div(
            logits.log_softmax(1),(torch.from_numpy(teacher[anc]).double()/TEMPERATURE).softmax(1),
            reduction='batchmean')
        loss=frame+.75*finite_loss+.04*sum((p-q).square().mean() for p,q in zip(weights,origin,strict=True))
        loss=loss+.006*model.quiet_delta.square().mean()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(),8.,error_if_nonfinite=True)
        optimizer.step()
        if step==1 or step%40==0:
            trajectory.append(dict(step=step,loss=loss.item(),frame=frame.item(),finite=finite_loss.item()))
            print(trajectory[-1],flush=True)
        if step in args.checkpoints:
            dest=out/f'step_{step}'
            dest.mkdir()
            np.savez(dest/'tensor_overrides.npz',**model.tensor_overrides())
            quiet=model.quiet_template_codes()
            np.save(dest/'quiet_feature.npy',quiet,allow_pickle=False)
            summary=exposure(cases,schedule[:step],role)
            selected={i for s in schedule[:step] for i in [s['hard'],s[role],*s['regular']]}
            target_sources={cases[i]['source'] for i in selected}
            target_sessions={cases[i]['id'] for i in selected}
            for s in schedule[:step]:
                crop=pools['other_keyword'][s['auxiliary'][0]]
                row=rows[crop.session]
                side='b' if data['times'][crop.first]>=row['b_start_seconds'] else 'a'
                target_sources.add(row[side+'_source_sha256'])
                target_sessions.add(row['id'])
            summary.update(distinct_target_recordings=len(target_sources),distinct_target_sessions=len(target_sessions))
            if step==args.steps and summary['distinct_actual_B_sources']<500:
                raise ValueError('Fewer than 500 distinct target B recordings actually seen')
            record=dict(config=config,step=step,elapsed_seconds=time.monotonic()-t,
                        exposure=summary,trajectory=trajectory,quiet_changed=int(np.count_nonzero(quiet!=initial)),
                        overrides_sha256=sha(dest/'tensor_overrides.npz'),quiet_sha256=sha(dest/'quiet_feature.npy'))
            save_json(dest/'training.json',record)
            receipt=export_candidate(dest/'tensor_overrides.npz',dest/'candidate',baseline_dir=BASE,
                                     quiet_feature_path=dest/'quiet_feature.npy',provenance=record)
            print('PASS',dest,receipt['binding']['image_sha256'],flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dataset',type=Path,default=ROOT/'build/kws_quiet_r5_data_20261124')
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--arm',choices=('paired','unpaired'),required=True)
    parser.add_argument('--seed',type=int,required=True)
    parser.add_argument('--steps',type=int,default=480)
    parser.add_argument('--checkpoints',type=int,nargs='+',default=[240,480])
    parser.add_argument('--lr',type=float,default=.008)
    parser.add_argument('--threads',type=int,default=2)
    run(parser.parse_args())
