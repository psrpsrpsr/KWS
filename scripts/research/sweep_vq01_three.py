"""Development-selected VQ01 three-frame margins on recording-disjoint continuous speech."""
from pathlib import Path
import argparse
from collections import defaultdict, Counter
import sys
import json

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from scripts.research import evaluate_kws_quiet_events as ev
from scripts.research import prepare_kws_quiet_event_holdout as f

OUT = ROOT/'build/kws_vq01_three_sweep'
DOC = ROOT/'docs/verification/kws_vq01_three_sweep'
RULES = [ev.dec.Rule('three', i) for i in range(4,33)]
SEED = 'vq01-three-new-recordings-01'


def sweep(split):
    rows, _, _, identity = ev.run_model(split,'vq01',RULES,False)
    prev = None
    for row in reversed(rows):
        for key in ('first_correct_ontime','first_wrong','negative_events','oov_with_event','latency_p95_ms'):
            row['delta_vs_next_higher_'+key] = row[key]-prev[key] if prev else None
        prev = row
    ev.write_csv(DOC/(split+'.csv'),rows)
    return rows, identity


def development():
    rows, ident = sweep('dev')
    points = {}
    for cap in (0,1,2,4):
        eligible = [r for r in rows if r['first_wrong']*100 <= r['targets'] and r['negative_events']<=cap]
        best = min(eligible,key=lambda r:(-r['first_correct_ontime'],r['negative_events'],r['first_wrong'],r['latency_p95_ms'],r['margin']),default=None)
        points[str(cap)] = best['margin'] if best else None
    ev.dump(DOC/'lock.json',dict(points=points,primary_cap=2,identity=ident,script=ev.digest(Path(__file__)),
                                 grid=ev.digest(DOC/'dev.csv')))
    print(points,flush=True)


def prepare():
    old_sp, forbidden, _ = f.r5.old_sources()
    inv = f.r5.inventory(f.ARCHIVE,f.CACHE,old_sp,forbidden)
    lookup = {r['relative_path']:r for r in inv['rows']}
    blocked = set(old_sp)
    evaluated = set()
    for group in ('train','dev','holdout','previous'):
        path = f.R5DATA/(group+'_manifest.json') if group!='previous' else f.OUTPUT/'data/holdout_manifest.json'
        for case in ev.read(path)['cases']:
            for side in ('a','b'):
                name=case.get(side+'_source')
                if name:
                    (blocked if group in ('train','dev','previous') else evaluated).add(case[side+'_speaker'])
                    forbidden.update(f.source_ids(lookup[name]))
    pools=defaultdict(list)
    seen=set(forbidden)
    for r in sorted(inv['rows'],key=lambda r:f.data.hashed_order(SEED,r['relative_path'])):
        if 'speaker_id' in r and r['speaker_id'] not in blocked and seen.isdisjoint(f.source_ids(r)):
            pools[r['source_word']].append(r)
            seen.update(f.source_ids(r))
    n=min(50,min(len(pools[w]) for w in f.r5.WORDS))
    targets=[pools[w].pop() for w in f.r5.WORDS for _ in range(n)]
    targets.sort(key=lambda r:f.data.hashed_order(SEED+'order',r['relative_path']))
    neg=[r for w in f.r5.OOV for r in pools[w]]
    neg.sort(key=lambda r:f.data.hashed_order(SEED+'neg',r['relative_path']))
    pairs=[('keywords',neg.pop(),b) for b in targets]
    pairs.extend(('unknown',neg.pop(),neg.pop()) for _ in range(min(250,len(neg)//2)))
    pairs.extend([('background_only',None,None)]*24)
    plan=[('holdout',f'sweep-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    selected=[r for _,a,b in pairs for r in (a,b) if r]
    speakers={r['speaker_id'] for r in selected}
    assert not speakers & blocked and all(forbidden.isdisjoint(f.source_ids(r)) for r in selected)
    names={r['relative_path'] for r in selected}
    assert len(names)==len(selected)
    OUT.mkdir(exist_ok=True)
    folder=OUT/'sources'
    ev.dump(DOC/'selection.json',dict(seed=SEED,speakers=len(speakers),shared_with_historical_holdout=len(speakers & evaluated),
        clips=len(names),targets_per_word=n,excluded_train_dev_and_previous_fresh_speakers=True,
        sources=[(k,a and a['relative_path'],b and b['relative_path']) for k,a,b in pairs]))
    (OUT/'selection.json').write_bytes((DOC/'selection.json').read_bytes())
    f.r5.materialize(f.ARCHIVE,folder,names)
    noise=f.seeded_noise(folder)
    lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=SEED,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbidden,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':SEED},annotate_activity=True,label_frames=f.frame_labels)
    f.score(OUT,'vq01')
    f.NAMES=('vq01',)
    f.verify_scores(OUT)


if __name__=='__main__':
    mode=sys.argv[1]
    DOC.mkdir(exist_ok=True)
    if mode=='dev':
        development()
    else:
        lock=ev.read(DOC/'lock.json')
        assert lock['script']==ev.digest(Path(__file__)) and lock['grid']==ev.digest(DOC/'dev.csv')
        if mode=='data':
            prepare()
        elif mode=='validate':
            ev.FRESH=OUT
            rows, identity=sweep('fresh')
            ev.dump(DOC/'validation.json',dict(identity=identity,lock=ev.digest(DOC/'lock.json')))
        else:
            raise ValueError(mode)
