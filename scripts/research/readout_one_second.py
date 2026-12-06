"""One-second causal readout study. Inference uses signed A8, FE validity and elapsed frames."""
from collections import Counter,defaultdict
from pathlib import Path
import sys,argparse
import numpy as np
import torch
import torch.nn.functional as F
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import train_vq01_margin_pairs as r3
from scripts.research.train_vq01_margin_pairs import ev,f,sw,old,prev,tr,fixed_mask,CandidateSilenceEvaluator,QuietFineTuneModel,export_candidate
OUT=ROOT/'build/vq01_readout_r4'
DOC=ROOT/'docs/verification/vq01_readout_r4'
PARENT=r3.OUT/'60/candidate'
SHA='179f98fa0afaca2b480b3b8692ca6a38e3713dc54ad3cabd2b1a4b0a160ffa18'
STEPS=(60,180)
def extract(split,name):
    fold,rows,identity=f.frames.read_fold(OUT/'data' if split=='holdout' else f.R5DATA,split)
    engine=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA) if name=='parent' else CandidateSilenceEvaluator(OUT/name/'candidate')
    q=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    scores=np.zeros((len(rows),fold['features'].shape[-1],12),np.int8)
    valid=np.zeros(scores.shape[:2],bool);active=np.zeros_like(valid)
    for i,row in enumerate(rows):
        n=fold['lengths'][i];x=fold['features'][i,:,:n]
        mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        res=engine.evaluate(x,mask,strategy='template',template_feature=q)
        scores[i,:n]=res['logits'].T;valid[i,:n]=res['valid'];active[i,:n]=mask
    np.savez_compressed(OUT/f'{split}_{name}.npz',scores=scores,valid=valid,active=active,times=fold['times'],lengths=fold['lengths'],fold=identity)

def dataset():
    seed='vq01-readout-r4-unseen'
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data')]
    for d,s in folders:
        for item in ev.read(d/(s+'_manifest.json'))['cases']:
            for side in ('a','b'):
                name=item.get(side+'_source')
                if name:
                    forbid.update(f.source_ids(lookup[name]))
                    if s in ('dev','train'): blocked.add(item[side+'_speaker'])
    seen=set(forbid);groups=defaultdict(list)
    for r in sorted(inv['rows'],key=lambda r:f.data.hashed_order(seed,r['relative_path'])):
        if 'speaker_id' in r and r['speaker_id'] not in blocked and seen.isdisjoint(f.source_ids(r)):
            groups[r['source_word']].append(r);seen.update(f.source_ids(r))
    n=min(40,min(len(groups[w]) for w in f.r5.WORDS))
    assert n>=25
    words=list(f.r5.WORDS)
    pos={w:[groups[w].pop() for _ in range(n)] for w in words}
    neg=sorted([r for w in f.r5.OOV for r in groups[w]],key=lambda r:f.data.hashed_order(seed+'a',r['relative_path']))
    pairs=[]
    for j,w in enumerate(words):
        for _ in range(2):pairs.append(('keywords',pos[w].pop(),pos[w].pop()))
        for _ in range(3):pairs.append(('keywords',pos[w].pop(),pos[words[(j+1)%len(words)]].pop()))
    pairs.extend(('keywords',neg.pop(),b) for w in words for b in pos[w])
    pairs.extend(('unknown',neg.pop(),neg.pop()) for _ in range(250))
    pairs.extend([('background_only',None,None)]*20)
    np.random.default_rng(2804).shuffle(pairs)
    plan=[('holdout',f'readr4-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/'sources';f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels)
    ev.dump(DOC/'data.json',dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))



# (family, per-frame margin, window); the delayed family takes one decision
# after a keyword first leads by 3. Rearm after 15 consecutive nonkeyword/invalid frames.
RULES=[('three',m,3) for m in (27,10,4)]+[(k,m,w) for k in ('sum','delay') for m in (3,6,10,16,27) for w in ((10,25,45) if k=='delay' else (8,20))]
def decode(s,v,t,rule):
    family,m,w=rule
    if family!='delay':return ev.dec.decode(s,v,ev.dec.Rule(family,m,w),t)
    top,gap=ev.dec._winner_and_gap(s.astype(np.int32))
    out=[]; start=None; held=False;quiet=0
    for j in range(len(v)):
        cue=v[j] and top[j]>=2 and gap[j]>=3
        if held:
            quiet=0 if cue else quiet+1
            if quiet>=15:held=False;quiet=0
            continue
        if not v[j]:start=None;continue
        if start is None and cue:start=j
        if start is None or j-start+1<w:continue
        total=s[start:j+1].sum(0,dtype=np.int32)
        k=int(total.argmax())
        if k>=2 and total[k]-np.delete(total,k).max()>=w*m:
            out.append((j,k));held=True
        start=None
    return out

def cached(split,name):
    z=np.load(OUT/f'{split}_{name}.npz')
    rows=ev.read((OUT/'data' if split=='holdout' else f.R5DATA)/(split+'_manifest.json'))['cases']
    return {k:z[k] for k in z.files},rows

def assess(split,name,rules,detail=False,phase=False):
    z,rows=cached(split,name); groups=defaultdict(list); periods=defaultdict(Counter); details=defaultdict(list)
    for i,row in enumerate(rows):
        n=z['lengths'][i];s=z['scores'][i,:n];v=z['valid'][i,:n];t=z['times'][:n]
        prep=ev.sc.prepare_session(row,t,deadline_ms=1000)
        if phase:
            for word in prep.words:
                k=word['label']
                if k<2:continue
                a=word['onset_sample'];b=word['end_sample'];samples=prep.samples
                bounds=[a,a+(b-a)//3,a+2*(b-a)//3,b,b+4000,b+8000,b+16001]
                for ix,(lo,hi) in enumerate(zip(bounds,bounds[1:])):
                    mask=(samples>=lo)&(samples<hi)&(np.arange(n)<word['stop_frame'])&v
                    q=s[mask].astype(int);c=periods[ix];c['targets']+=1
                    if not len(q):continue
                    g=q[:,k]-np.delete(q,k,axis=1).max(1)
                    c['available']+=1;c['frames']+=len(g);c['correct_frames']+=int((g>0).sum());c['any']+=int(g.max()>0)
                    c['middle_correct']+=int(g[len(g)//2]>0)
        for rule in rules:
            events=decode(s,v,t,rule);r=ev.sc.score_prepared(prep,events);groups[rule].append(r)
            if detail:
                for word in r['targets']+r['oov']:
                    details[rule].append(dict(id=row['id'],**word))
    results=[]
    for rule,group in groups.items():
        summary=ev.sc.summarize(group)
        targets=[w for r in group for w in r['targets']]
        lat=[(w['first_correct_frame'],w) for w in targets if w['status']=='first_correct_ontime']
        onset=[(z['times'][j]-w['onset_sample']/16000)*1000 for j,w in lat]
        summary.update(rule=list(rule),once=sum(w['events']==1 and w['status']=='first_correct_ontime' for w in targets),
            after500=sum(w['status']=='first_correct_ontime' and w['first_end_ms']>500 for w in targets),
            onset_p50=float(np.median(onset)) if onset else None,onset_p95=float(np.percentile(onset,95)) if onset else None)
        results.append(summary)
        if detail:ev.dump(DOC/f'{split}_{name}_{rule[0]}_{rule[1]}_{rule[2]}_cases.json',details[rule])
    if phase:ev.dump(DOC/'phases.json',dict(periods))
    return results

def rank(r):
    return (-r['first_correct_ontime'],-r['once'],r['oov_with_event'],r['latency_p95_ms'])
def sweep():
    rows=assess('dev','parent',RULES,phase=True)
    base=rows[0]; assert base['oov_with_event']==11 and base['targets']==225
    best=min(rows,key=rank)
    safe=min((r for r in rows if r['oov_with_event']<=base['oov_with_event'] and r['negative_events']<=base['negative_events']),key=rank)
    ev.dump(DOC/'sweep.json',rows)
    ev.dump(DOC/'rules.json',dict(main=best['rule'],budget=safe['rule']))
    print(best['rule'],best['first_correct_ontime'],best['once'],best['oov_with_event'],flush=True)
def mine(rule):
    family,m,w=rule
    z,rows=cached('train','parent');pools=defaultdict(list)
    for i,row in enumerate(rows):
        n=z['lengths'][i];s=z['scores'][i,:n].astype(int);v=z['valid'][i,:n];t=z['times'][:n]
        events=decode(s,v,t,rule);prep=ev.sc.prepare_session(row,t,1000)
        for word in prep.words:
            a=word['start_frame'];b=word['stop_frame'];truth=word['label']
            first=next(((j,k) for j,k in events if a<=j<b),None)
            kind='negative' if truth==1 else ('anchor' if first and first[1]==truth else 'miss')
            if kind=='negative' and first is None:continue
            best=None
            for start,end in tr.active_runs(z['active'][i,:n]):
                lo=max(start if start else 100,a-w+1);hi=min(end,b)
                if hi-lo<w:continue
                ids=np.arange(lo+w-1,hi)
                if family=='three':
                    q=s[lo:hi];g=q[:,truth]-np.delete(q,truth,axis=1).max(1)
                    strength=np.lib.stride_tricks.sliding_window_view(g,w).min(1)
                else:
                    prefix=np.vstack((np.zeros(12,int),s[lo:hi])).cumsum(0)
                    q=(prefix[w:]-prefix[:-w])/w
                    strength=q[:,truth]-np.delete(q,truth,axis=1).max(1)
                if kind in ('negative','anchor'):
                    if not (ids[0]<=first[0]<=ids[-1]):continue
                    at=int(first[0]-ids[0])
                else:at=int(strength.argmax())
                candidate=(float(strength[at]),int(start),int(ids[at]))
                if best is None or candidate[0]>best[0]:best=candidate
            if best is None:continue
            _,start,j=best;begin=max(start,j-w+1-216)
            k=first[1] if kind=='negative' else truth
            pools[kind].append(dict(i=i,k=k,begin=begin,end=j+1,restore=bool(start and begin==start),source=word['source']))
    ev.dump(OUT/'training_pool.json',dict(pools));return pools

def train():
    rule=tuple(ev.read(DOC/'rules.json')['main']);family,m,w=rule
    pools=mine(rule);rng=np.random.default_rng(2804);torch.manual_seed(2804);torch.set_num_threads(2)
    for group in pools.values():rng.shuffle(group)
    fold,_,_=f.frames.read_fold(f.R5DATA,'train')
    teacher=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    quiet=np.asarray(teacher.template['fe_quiet_feature'],np.int8)
    model=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=tr.select_nodes(teacher,'all'),quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    params=[p for p in model.parameters() if p.requires_grad and p is not model.quiet_delta]
    opt=torch.optim.Adam([dict(params=params,lr=.002),dict(params=[model.quiet_delta],lr=.018)])
    finite,labs,meta=prev.cache(prev.ANCHOR,prev.INDEX);assert meta['split']=='calibration'
    for step in range(1,STEPS[-1]+1):
        loss=0
        for kind in ('miss','anchor','negative'):
            pool=pools[kind];e=pool[(step-1)%len(pool)];k=e['k']
            x=torch.from_numpy(fold['features'][e['i']:e['i']+1,:,e['begin']:e['end']])
            q=model(x,restore=e['restore'])[0,:,-w:].T
            if family!='three':q=q.mean(0,keepdim=True)
            lead=(q[:,k]-torch.cat((q[:,:k],q[:,k+1:]),1).amax(1)).amin()
            if kind=='negative':loss=loss+.7*F.relu(lead-(m-4))
            else:loss=loss+(1.2 if kind=='miss' else .8)*F.relu(m+9-lead)
        ix=rng.integers(len(finite),size=8)
        loss=loss/18+.45*F.cross_entropy(model(torch.from_numpy(finite[ix,0]))[:,:,0]/12,torch.from_numpy(labs[ix].astype(np.int64)))+.005*model.quiet_delta.square().mean()
        opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(model.parameters(),8,error_if_nonfinite=True);opt.step()
        if step in STEPS:
            dest=OUT/str(step);dest.mkdir();np.savez(dest/'overrides.npz',**model.tensor_overrides());np.save(dest/'quiet.npy',model.quiet_template_codes())
            export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=prev.BASE,quiet_feature_path=dest/'quiet.npy',provenance=dict(parent=SHA,rule=rule,step=step))
            ev.dump(DOC/f'train_{step}.json',dict(step=step,counts={k:len(v) for k,v in pools.items()},changed_template=int((model.quiet_template_codes()!=quiet).sum())))
def stage(name):
    extract('dev',name)
    r=tuple(ev.read(DOC/'rules.json')['main'])
    ev.dump(DOC/f'dev_{name}.json',assess('dev',name,[r])[0])
def lock():
    rules=ev.read(DOC/'rules.json')
    base=next(r for r in ev.read(DOC/'sweep.json') if r['rule']==rules['main'])
    tuned=min([(str(s),ev.read(DOC/f'dev_{s}.json')) for s in STEPS],key=lambda e:rank(e[1]))
    ev.dump(DOC/'lock.json',dict(tuned=tuned[0],preferred='parent' if rank(base)<=rank(tuned[1]) else tuned[0],**rules))
def test(name):
    lock=ev.read(DOC/'lock.json');assert name in ('parent',lock['tuned'])
    extract('holdout',name)
    rules=list(dict.fromkeys([tuple(lock['main']),tuple(lock['budget']),('three',27,3),('three',10,3)])) if name=='parent' else [tuple(lock['main'])]
    ev.dump(DOC/f'holdout_{name}.json',assess('holdout',name,rules,detail=True))
if __name__=='__main__':
    torch.set_num_threads(1);OUT.mkdir(exist_ok=True);DOC.mkdir(exist_ok=True)
    cmd=sys.argv[1]
    if cmd=='extract':extract(sys.argv[2],'parent')
    elif cmd=='stage':stage(sys.argv[2])
    elif cmd=='test':test(sys.argv[2])
    else:{'data':dataset,'sweep':sweep,'train':train,'lock':lock}[cmd]()
