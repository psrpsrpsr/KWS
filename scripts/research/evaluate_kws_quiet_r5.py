"""Compare acoustically matched and shuffled training on locked integer wake scores."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
import sys
from types import SimpleNamespace

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import evaluate_kws_quiet_r3 as frames
from scripts.research.evaluate_kws_quiet_r4 import BASES, latency
from scripts.research.train_kws_quiet_h51 import save_json, sha
from tools.kws_clean_dataset import LABELS

PROTOCOL = ROOT/'docs/verification/kws_quiet_r5_20261124/protocol.md'
ON, OFF = LABELS['on'], LABELS['off']
STEPS = (240,480)
SEEDS = (31,97)
BASE_IMAGE = 'f4f0cd809ee32f6b6f2aa7b3df6014868d85c48c3c2d28a21e02a705574abc50'


def paths(training):
    return {**BASES, **{f'{arm}_s{seed}_{step}':training/f'{arm}_s{seed}'/f'step_{step}'/'candidate'
            for arm in ('paired','unpaired') for seed in SEEDS for step in STEPS}}


def wake_pairs(old_rows, new_rows):
    pairs = []
    for old, new in zip(old_rows, new_rows, strict=True):
        if old['id'] != new['id'] or ('wake' in old) != ('wake' in new):
            raise ValueError('Sessions or wake cohort changed')
        if 'wake' in old:
            a,b = old['wake'],new['wake']
            if any(a[k]!=b[k] for k in ('wake_frame','label','speaker')):
                raise ValueError('Wake identity changed')
            pairs.append((old['id'],a,b))
    return pairs


def differences(pairs):
    transitions = Counter((a['first'],b['first']) for _,a,b in pairs)
    gained = transitions['wrong','correct'] + transitions['none','correct']
    lost = transitions['correct','wrong'] + transitions['correct','none']
    groups = defaultdict(lambda: [0,0])
    for key,a,b in pairs:
        acc = groups[a['speaker'] or key]
        acc[0] += int(b['first']=='correct')-int(a['first']=='correct')
        acc[1] += 1
    ci = None
    if groups:
        vals = np.array(list(groups.values()))
        rng = np.random.default_rng(20261124)
        boot = vals[rng.integers(0,len(vals),(2000,len(vals)))].sum(axis=1)
        ci = np.quantile(100*boot[:,0]/boot[:,1],[.025,.975]).tolist()
    actual = [b['correct_ms'] for _,a,b in pairs if b['correct_ms'] is not None]
    shared = [b['correct_ms']-a['correct_ms'] for _,a,b in pairs if b['correct_ms'] is not None and a['correct_ms'] is not None]
    return dict(cases=len(pairs), speakers=len(groups), gained=gained,lost=lost,net=gained-lost,
                initially_correct=sum(a['first']=='correct' for _,a,b in pairs),
                initially_wrong=sum(a['first']=='wrong' for _,a,b in pairs),
                initially_none=sum(a['first']=='none' for _,a,b in pairs),
                now_correct=sum(b['first']=='correct' for _,a,b in pairs),
                repaired_wrong=transitions['wrong','correct'],repaired_none=transitions['none','correct'],
                lost_wrong=transitions['correct','wrong'],lost_none=transitions['correct','none'],
                net_first_pp=100*(gained-lost)/len(pairs) if pairs else None,
                median_first_correct_ms=float(np.median(actual)) if actual else None,
                p95_first_correct_ms=float(np.percentile(actual,95)) if actual else None,
                common_hits=len(shared),median_common_change_ms=float(np.median(shared)) if shared else None,
                speaker_bootstrap95_pp=ci)


def compare(old, new):
    all_pairs = wake_pairs(old,new)
    def swapped(x):
        return (x['label'],x['first_label']) in ((ON,OFF),(OFF,ON))
    band = [(i,a,b) for i,a,b in all_pairs if a['label'] in (ON,OFF)]
    swaps = dict(before=sum(swapped(a) for _,a,b in band),after=sum(swapped(b) for _,a,b in band),
                 swap_to_correct=sum(swapped(a) and b['first']=='correct' for _,a,b in band),
                 correct_to_swap=sum(a['first']=='correct' and swapped(b) for _,a,b in band))
    bins = dict(all=all_pairs,on_off=band,on=[p for p in band if p[1]['label']==ON],
                off=[p for p in band if p[1]['label']==OFF],
                other=[p for p in all_pairs if p[1]['label'] not in (ON,OFF)])
    return dict(wake={k:differences(p) for k,p in bins.items()},direct_on_off=swaps,
                latency=latency(old,new),population=frames.paired(old,new),
                flips=[dict(id=i,label=a['label'],speaker=a['speaker'],before=a['first'],
                            before_label=a['first_label'],after=b['first'],after_label=b['first_label'])
                       for i,a,b in all_pairs if (a['first']=='correct')!=(b['first']=='correct')])


def replay(dataset,name,path,split,dest,lock=None):
    torch.set_num_threads(1)
    frames.PROTOCOL = PROTOCOL
    frames.run(SimpleNamespace(dataset=dataset,split=split,output=dest,
               model=[f'{name}={path}'],lock=lock,historical=False))


def meta(dataset,split):
    return dict(gate=frames.GATE,script_sha256=sha(Path(frames.__file__)),protocol_sha256=sha(PROTOCOL),
                fold_sha256=sha(dataset/f'{split}.npz'),
                fold_manifest_sha256=sha(dataset/f'{split}_manifest.json'))


def holdout_exposure(dataset):
    """Count distinct B speech sources waking the fixed FE without scoring a model."""
    fold, samples, digest = frames.read_fold(dataset,'holdout')
    sources, pcms, wakes = set(),set(),[]
    by_label = Counter()
    for i,(sample,n) in enumerate(zip(samples,fold['lengths'],strict=True)):
        if sample['b_label']<2:
            continue
        codes = fold['features'][i,:,:n]
        mask = frames.fixed_mask(codes.sum(0,dtype=np.int16),frames.ON_SUM,frames.OFF_SUM)
        at = frames.b_wake_index(sample,fold['times'][:n],mask)
        if at is not None:
            sources.add(sample['b_source_sha256'])
            pcms.add(sample['b_pcm_sha256'])
            wakes.append(sample['id'])
            by_label[int(sample['b_label'])] += 1
    if len(sources)!=len(wakes) or len(pcms)!=len(wakes) or len(wakes)<500:
        raise ValueError(f'Blind exposure: {len(wakes)} wakes, {len(sources)} B WAVs, {len(pcms)} B PCM')
    return dict(actual_b_wakes=len(wakes),unique_wake_source_wavs=len(sources),unique_wake_source_pcms=len(pcms),
                fold_sha256=digest,by_target_label=dict(by_label),case_ids=wakes)


def oov_predictions(path, samples, expected):
    """Recover which keyword led on OOV speech from the saved integer records."""
    with np.load(path,allow_pickle=False) as archive:
        labels = archive['logits'].argmax(axis=1)
        valid, times, lengths = archive['valid'],archive['times'],archive['lengths']
    counts = np.zeros(12,dtype=np.int64)
    for i,(row,n) in enumerate(zip(samples,lengths,strict=True)):
        for side in ('a','b'):
            if row[side+'_label']==1:
                start = row.get(side+'_active_start_seconds',row[side+'_start_seconds']+.45)
                stop = row.get(side+'_active_end_seconds',row[side+'_end_seconds'])
                mask = valid[i,:n] & (times[:n]>=start) & (times[:n]<stop)
                counts += np.bincount(labels[i,:n][mask],minlength=12)
    if counts.sum()!=expected['valid_frames'] or counts[2:].sum()!=expected['keyword_frames']:
        raise ValueError('OOV body count differs from raw replay')
    return {name:int(counts[k]) for name,k in LABELS.items()}


def lock_dev(args):
    identifiers,hashes,criteria,ranks = {},{},{},[]
    dev = args.output/'dev'
    expected = meta(args.dataset,'dev')
    reports = {}
    for name in paths(args.training):
        path = dev/name/'report.json'
        r = frames.read(path)
        if r['status']!='PASS' or r['split']!='dev' or set(r['models'])!={name} or any(r[k]!=v for k,v in expected.items()):
            raise ValueError(f'Stale dev evaluation {name}')
        reports[name] = r['models'][name]
        hashes[name] = sha(path)
        identifiers[name] = reports[name]['identity']
    if identifiers['r3']['binding']['image_sha256']!=BASE_IMAGE:
        raise ValueError('Starting model image changed')
    parent = reports['r3']['metrics']
    original = frames.read(dev/'r3'/'r3.json')
    for name,receipt in reports.items():
        values = frames.read(dev/name/f'{name}.json')
        comparison = compare(original,values)
        met = receipt['metrics']
        total, onoff = comparison['wake']['all'],comparison['wake']['on_off']
        misses = met['targets']['missed']
        errors = met['oov_body']['keyword_frames']
        if met['oov_body']['valid_frames']!=parent['oov_body']['valid_frames'] or met['targets']['cases']!=parent['targets']['cases']:
            raise ValueError('Development denominators changed')
        passed = [onoff['net']>0,misses<=parent['targets']['missed'],errors<=parent['oov_body']['keyword_frames']]
        criteria[name] = dict(metrics=met,comparison=comparison,passed=passed)
        if name.startswith('paired_'):
            _,seed,step = name.split('_')
            p95 = met['wake']['p95_correct_ms']
            ranks.append((-sum(passed),-onoff['net'],onoff['lost'],-total['net'],misses,errors,
                          p95 if p95 is not None else float('inf'),int(step),int(seed[1:])))
    step,seed = min(ranks)[-2:]
    primary,control = (f'{arm}_s{seed}_{step}' for arm in ('paired','unpaired'))
    chosen = ['vq01','r3',primary,control]
    exposure = holdout_exposure(args.dataset)
    dest = args.output/'selection'
    dest.mkdir(parents=True,exist_ok=False)
    save_json(dest/'decision.json',dict(primary=primary,control=control,chosen=chosen,criteria=criteria,
                                         dev_sha256=hashes,exposure=exposure,selection_sha256=sha(Path(__file__))))
    save_json(dest/'lock.json',dict(models={k:identifiers[k] for k in chosen},**meta(args.dataset,'holdout')))
    print('LOCK',primary,control,flush=True)


def blind(args):
    source = args.output/'selection'
    decision = frames.read(source/'decision.json')
    lock = frames.read(source/'lock.json')
    chosen = decision['chosen']
    if decision['selection_sha256']!=sha(Path(__file__)) or set(chosen)!=set(lock['models']):
        raise ValueError('Lock or evaluator changed')
    dest = args.output/'blind'
    dest.mkdir(parents=True,exist_ok=False)
    models = paths(args.training)
    splits = {}
    with ProcessPoolExecutor(max_workers=args.workers) as pool:
        jobs = []
        for name in chosen:
            split_lock = dict(lock, models={name:lock['models'][name]})
            file = dest/f'{name}_lock.json'
            save_json(file,split_lock)
            splits[name] = dest/name
            jobs.append(pool.submit(replay,args.dataset,name,models[name],'holdout',splits[name],file))
        for j in jobs:
            j.result()
    results,rows,receipts,case_hashes = {},{},{},{}
    for name,folder in splits.items():
        r = frames.read(folder/'report.json')
        results[name] = r['models'][name]
        rows[name] = frames.read(folder/f'{name}.json')
        receipts[name] = sha(folder/'report.json')
        case_hashes[name] = sha(folder/f'{name}.json')
        for ext in ('.json','.npz'):
            (folder/(name+ext)).replace(dest/(name+ext))
    comparison = {name:{base:compare(rows[base],values) for base in ('r3','vq01') if base!=name}
                  for name,values in rows.items()}
    comparison[decision['primary']][decision['control']] = compare(rows[decision['control']],rows[decision['primary']])
    samples = frames.read(args.dataset/'holdout_manifest.json')['cases']
    wake_samples = [r for r,m in zip(samples,rows['r3'],strict=True) if 'wake' in m]
    if [r['id'] for r in wake_samples]!=decision['exposure']['case_ids']:
        raise ValueError('Scored wake cohort differs from pre-lock FE exposure')
    source_hashes = [r['b_source_sha256'] for r in wake_samples]
    save_json(dest/'report.json',dict(status='PASS', split='holdout', models=results,
              **{k:v for k,v in lock.items() if k!='models'},lock_sha256=sha(source/'lock.json'),
              model_report_sha256=receipts,case_rows_sha256=case_hashes))
    oov = {name:oov_predictions(dest/f'{name}.npz',samples,results[name]['metrics']['oov_body']) for name in chosen}
    save_json(dest/'paired.json',dict(primary=decision['primary'],control=decision['control'],
              actual_b_wakes=len(source_hashes),distinct_wake_sources=len(set(source_hashes)),
              paired=comparison,oov_predictions=oov,report_sha256=sha(dest/'report.json')))
    print('BLIND',len(source_hashes),'wakes,',len(set(source_hashes)),'unique B recordings',flush=True)


if __name__=='__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('action',choices=('dev','lock','blind'))
    cli.add_argument('--name')
    cli.add_argument('--workers',type=int,default=2)
    for opt,directory in [('dataset','data'),('training','training'),('output','eval')]:
        cli.add_argument('--'+opt,type=Path,default=ROOT/'build'/f'kws_quiet_r5_{directory}_20261124')
    args = cli.parse_args()
    if args.action=='dev':
        replay(args.dataset,args.name,paths(args.training)[args.name],'dev',args.output/'dev'/args.name)
    elif args.action=='lock':
        lock_dev(args)
    else:
        blind(args)
