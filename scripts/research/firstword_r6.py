"""Expanded Speech Commands training at the locked R4 online decision rule."""
from pathlib import Path
from collections import Counter,defaultdict
import argparse,sys
import numpy as np
import torch
import torch.nn.functional as F
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import readout_one_second as r4
from scripts.research.readout_one_second import ev,f,r3,sw,old,prev,tr,fixed_mask,PARENT,SHA,CandidateSilenceEvaluator,QuietFineTuneModel,export_candidate
from scripts.research import expanded_firstword as r5
OUT=ROOT/'build/firstword_r6'
PARENT=r5.OUT/'220/candidate'
SHA='21e244211d863ea2d9826c98f5e77e7c0c7610579debfd0ed3c16c4138ffb85e'
DOC=ROOT/'docs/verification/firstword_r6'
RULE=('delay',6,10)
STEPS=(100,300,600)
SEED=2915

def expand():
    rows=ev.read(f.CACHE/'inventory.json')['rows']
    seen={r['pcm'] for r in ev.read(r5.DOC/'training_sources.json')};speakers=set()
    folds=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data',r5.OUT/'data')]
    for d,s in folds:
        for row in ev.read(d/(s+'_manifest.json'))['cases']:
            for side in ('a','b'):
                if row.get(side+'_source'):
                    seen.update([row[side+'_pcm_sha256'],row[side+'_source_sha256']])
                    if s=='train':speakers.add(row[side+'_speaker'])
    groups=defaultdict(list)
    for r in sorted(rows,key=lambda r:f.data.hashed_order('expandr6',r['relative_path'])):
        if r.get('speaker_id') not in speakers or not seen.isdisjoint(f.source_ids(r)):continue
        seen.update(f.source_ids(r));groups[r['label_index']].append(r)
    assert min(len(groups[k]) for k in range(2,12))>=300
    selected=[r for k in range(2,12) for r in groups[k][:300]]+groups[1][:300]
    folder=OUT/'training_sources';f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in selected})
    rng=np.random.default_rng(SEED);x=[];used=[]
    for i,r in enumerate(selected):
        clip=f.data.clip_second(f.data.checked_pcm(folder,r));act=f.data.activity(clip)
        level=(512,1024,1536)[i%3]
        pcm=np.pad(clip.astype(float)*level/max(act['rms'],1),(8000,11200))
        if i%3:pcm+=rng.normal(0,level/(10**((24 if i%3==1 else 36)/20)),len(pcm))
        feat=f.data.extract(np.clip(np.rint(pcm),-32768,32767).astype(np.int16))['features']
        mask=fixed_mask(feat.sum(0,dtype=np.int16),-2200,-2240)
        # Work from the first active frame around the annotated speech support.
        onset=50+int(np.flatnonzero(act['support'])[0]);end=51+int(np.flatnonzero(act['support'])[-1])
        runs=[(max(0,min(b,end)-max(a,onset)),int(a),int(b)) for a,b in tr.active_runs(mask)]
        overlap,a,b=max(runs,default=(0,0,0))
        if not overlap or b-a<10:continue
        n=min(145,b-a); window=np.tile(feat[:,a:a+1],(1,145));window[:,:n]=feat[:,a:a+n]
        x.append(window);used.append(dict(source=r['relative_path'],speaker=r['speaker_id'],label=r['label_index'],pcm=r['padded_pcm_sha256'],length=n,onset=max(0,onset-a),end=min(n,end-a)))
    np.savez_compressed(OUT/'training.npz',x=np.stack(x))
    ev.dump(DOC/'training_sources.json',used)
    print('prepared',Counter(z['label'] for z in used),flush=True)

def dataset(kind):
    seed='r6-'+kind
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data',r5.OUT/'data')]
    for d,s in folders:
        for item in ev.read(d/(s+'_manifest.json'))['cases']:
            for side in ('a','b'):
                name=item.get(side+'_source')
                if name:
                    forbid.update(f.source_ids(lookup[name]))
                    if s in ('dev','train'): blocked.add(item[side+'_speaker'])
    seen=set(forbid);groups=defaultdict(list)
    for r in sorted(inv['rows'],key=lambda r:f.data.hashed_order(seed,r['relative_path'])):
        if 'speaker_id' in r and r['speaker_id'] not in blocked and ((int(f.data.hashed_order('r6split',r['speaker_id'])[:8],16)%5==0)==(kind=='balanced')) and seen.isdisjoint(f.source_ids(r)):
            groups[r['source_word']].append(r);seen.update(f.source_ids(r))
    n=min(20 if kind=='balanced' else 100,min(len(groups[w]) for w in f.r5.WORDS))
    assert n>=10
    words=list(f.r5.WORDS)
    pos={w:[groups[w].pop() for _ in range(n)] for w in words}
    neg=sorted([r for w in f.r5.OOV for r in groups[w]],key=lambda r:f.data.hashed_order(seed+'a',r['relative_path']))
    pairs=[]
    for j,w in enumerate(words):
        for _ in range(2):pairs.append(('keywords',pos[w].pop(),pos[w].pop()))
        for _ in range(3):pairs.append(('keywords',pos[w].pop(),pos[words[(j+1)%len(words)]].pop()))
    pairs.extend(('keywords',neg.pop(),b) for w in words for b in pos[w])
    pairs.extend(('unknown',neg.pop(),neg.pop()) for _ in range(35 if kind=='balanced' else 130))
    pairs.extend([('background_only',None,None)]*20)
    np.random.default_rng(2804).shuffle(pairs)
    plan=[('holdout',f'r6-{kind}-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/(kind+'_sources');f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/kind,seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels,post_clip_seconds=1.05)
    ev.dump(DOC/(kind+'.json'),dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))



def trace(s,v):
    # Enumerate the actual causal ten-frame attempts, including failed attempts.
    top,gap=ev.dec._winner_and_gap(s.astype(np.int32))
    start=None;held=False;quiet=0;attempts=[]
    for j in range(len(v)):
        cue=bool(v[j] and top[j]>=2 and gap[j]>=3)
        if held:
            quiet=0 if cue else quiet+1
            if quiet>=15:held=False
            continue
        if not v[j]:start=None;continue
        if start is None and cue:start=j
        if start is None or j-start<9:continue
        total=s[start:j+1].astype(int).sum(0);k=int(total.argmax())
        held=k>=2 and total[k]-np.delete(total,k).max()>=60
        attempts.append((start,j,k if held else -1));start=None;quiet=0
    return attempts

def classify(s,v,k,a,b):
    attempts=[w for w in trace(s,v) if a<=w[1]<b]
    event=next((w for w in attempts if w[2]>=0),None)
    if event:return ('correct' if event[2]==k else 'wrong'),event[0],event[2]
    gap=s[:,k].astype(int)-np.delete(s.astype(int),k,axis=1).max(1)
    valid=np.flatnonzero(v[a:b])+a
    if len(valid)<10 or not np.any(np.convolve(v[a:b].astype(int),np.ones(10,int),'valid')==10):return 'no_frames',a,k
    if not np.any(gap[valid]>=3):return 'no_cue',int(valid[gap[valid].argmax()]),k
    if attempts:return 'low_sum',max(attempts,key=lambda w:gap[w[0]:w[1]+1].sum())[0],k
    return 'incomplete_window',int(valid[gap[valid].argmax()]),k

def engine(folder):
    return CandidateSilenceEvaluator(folder,expected_image_sha256=SHA) if folder==PARENT else CandidateSilenceEvaluator(folder)
def assess(folder,kind,name):
    fold,rows,_=f.frames.read_fold(OUT/kind,'holdout') if kind in ('balanced','blind') else f.frames.read_fold(f.R5DATA,kind)
    model=engine(folder);quiet=np.array(model.template['fe_quiet_feature'],np.int8);sessions=[];records=[];cnt=Counter();delays=[]
    for i,row in enumerate(rows):
        n=fold['lengths'][i];t=fold['times'][:n];x=fold['features'][i,:,:n]
        y=model.evaluate(x,fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240),strategy='template',template_feature=quiet)
        s=y['logits'].T;v=y['valid'];events=r4.decode(s,v,t,RULE)
        assert events==[(j,k) for _,j,k in trace(s,v) if k>=0]
        res=ev.sc.score_prepared(ev.sc.prepare_session(row,t,1000),events);sessions.append(res)
        for w in res['targets']:
            if kind=='train':
                status,at,k=classify(s,v,w['label'],w['start_frame'],w['stop_frame']);cnt[status]+=1
            records.append(dict(id=row['id'],**w))
            if w['first_frame'] is not None and w['status']=='first_correct_ontime':
                ix=[j for j in np.flatnonzero(v)];rank=ix.index(w['first_frame'])
                end=ix[min((rank//10+1)*10-1,len(ix)-1)]
                delays.append(float(t[end]-t[w['first_frame']])*1000)
    res=ev.sc.summarize(sessions)
    res.update(reasons=dict(cnt),image=model.binding['image_sha256'],once=sum(w['status']=='first_correct_ontime' and w['events']==1 for w in records),ideal_batch10_p95_ms=float(np.percentile(delays,95)) if delays else None)
    ev.dump(DOC/f'{kind}_{name}_cases.json',records);ev.dump(DOC/f'{kind}_{name}.json',res)
    print(kind,name,res['first_correct_ontime'],res['targets'],dict(cnt),flush=True)
def network():
    e=engine(PARENT);q=np.asarray(e.template['fe_quiet_feature'],np.int8)
    net=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=tr.select_nodes(e,'all'),quiet_feature=q,learn_quiet=True,quiet_max_delta=8)
    return net
def examples():
    x=np.load(OUT/'training.npz')['x'];rows=ev.read(DOC/'training_sources.json');model=network();entries=[]
    with torch.no_grad():
        for i in range(0,len(rows),16):
            q=model(torch.from_numpy(x[i:i+16]),restore=True).numpy().transpose(0,2,1).astype(np.int16)
            for j,r in enumerate(rows[i:i+16]):
                n=r['length'];k=r['label'];s=q[j,:n];v=np.ones(n,bool)
                typ,t,w=classify(s,v,k,r['onset'],n);t=min(t,n-10)
                avg=s[t:t+10].mean(0);strength=avg[k]-np.delete(avg,k).max()
                entries.append(dict(kind=typ,at=t,competitor=w,strength=float(strength)))
    ev.dump(OUT/'examples.json',entries)
def fit(arm):
    torch.set_num_threads(2);rng=np.random.default_rng(6301);torch.manual_seed(6301)
    x=np.load(OUT/'training.npz')['x'];rows=ev.read(DOC/'training_sources.json');entries=ev.read(OUT/'examples.json')
    labels=np.array([r['label'] for r in rows]);pos=np.flatnonzero(labels>=2);neg=np.flatnonzero(labels==1)
    good={k:sorted([i for i in pos if labels[i]==k and entries[i]['kind']=='correct'],key=lambda i:entries[i]['strength']) for k in range(2,12)}
    hard=[i for i in pos if entries[i]['kind']!='correct' and entries[i]['kind']!='no_frames'];rng.shuffle(hard)
    m=network();opt=torch.optim.Adam([dict(params=[p for p in m.parameters() if p.requires_grad and p is not m.quiet_delta],lr=.0015),dict(params=[m.quiet_delta],lr=.012)])
    steps=(150,300,600);orders=np.concatenate([rng.permutation(pos) for _ in range(2)])
    for step in range(1,601):
        h=hard[(step-1)%len(hard)];g=good[labels[h]];anchor=g[int(rng.integers(max(1,len(g)//3)))]
        ix=list(orders[(step-1)*10:step*10])+[h,anchor,int(neg[(step-1)%len(neg)])]
        logits=m(torch.from_numpy(x[ix]),restore=True);mov=logits.unfold(2,10,1).mean(-1)
        loss=0
        for j,i in enumerate(ix):
            k=int(labels[i]);r=rows[i];e=entries[i];t=e['at'];n=r['length']
            end=int(np.clip(r['end']-10+rng.integers(-5,15),0,n-10))
            val=mov[j,:,end];loss+=F.cross_entropy(val[None]/10,torch.tensor([k]))*(.3 if k==1 else 1)/len(ix)
            if k==1:continue
            val=mov[j,:,t];other=torch.cat((val[:k],val[k+1:])).amax();typ=e['kind']
            if typ=='wrong':
                w=e['competitor'];loss+=F.relu(val[w]-torch.cat((val[:w],val[w+1:])).amax()-1)/len(ix)/10
            elif typ=='correct':loss+=.2*F.relu(10-val[k]+other)/len(ix)/12
            if arm=='B' and typ in ('no_cue','incomplete_window','low_sum','wrong'):
                if typ in ('no_cue','incomplete_window'):
                    raw=logits[j,:,t];loss+=F.relu(6-raw[k]+torch.cat((raw[:k],raw[k+1:])).amax())/len(ix)/8
                if typ=='wrong':val=mov[j,:,max(t,end)];other=torch.cat((val[:k],val[k+1:])).amax()
                loss+=F.relu(13-val[k]+other)/len(ix)/9
        opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(m.parameters(),8,error_if_nonfinite=True);opt.step()
        if step in steps:
            name=f'{arm}{step}';dest=OUT/name;dest.mkdir();np.savez(dest/'overrides.npz',**m.tensor_overrides());np.save(dest/'quiet.npy',m.quiet_template_codes())
            export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=prev.BASE,quiet_feature_path=dest/'quiet.npy',provenance=dict(parent=SHA,arm=arm,step=step,seed=6301))
            ev.dump(DOC/f'train_{name}.json',dict(step=step,arm=arm,distinct_regular_targets=len(set(orders[:step*10]))))
            print(name,flush=True)
def select():
    names=[f'{a}{s}' for a in 'AB' for s in (150,300,600)]
    def rank(n):
        d=ev.read(DOC/f'balanced_{n}.json');return (-d['first_correct_ontime'],d['latency_p95_ms'],n)
    lock=dict(main=min(names,key=rank),A=min(names[:3],key=rank),B=min(names[3:],key=rank))
    ev.dump(DOC/'lock.json',lock)
if __name__=='__main__':
    torch.set_num_threads(2);OUT.mkdir(exist_ok=True);DOC.mkdir(exist_ok=True)
    args=sys.argv[1:];mode=args[0]
    if mode=='examples':examples()
    elif mode=='fit':fit(args[1])
    elif mode=='select':select()
    elif mode=='expand':expand()
    elif mode=='data':dataset(args[1])
    elif mode=='score':
        kind,name=args[1:];torch.set_num_threads(1)
        if kind=='blind':
            selected=ev.read(DOC/'lock.json')
            assert name in ('220','60','A'+selected['main'][1:],*selected.values())
        folder={'220':PARENT,'60':r5.PARENT}.get(name,OUT/name/'candidate')
        assess(folder,kind,name)
