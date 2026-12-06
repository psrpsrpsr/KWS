"""Continue from the R1 step-120 deployed weights and template at fixed three/27."""
import argparse
from collections import Counter,defaultdict
from pathlib import Path
import sys
import numpy as np
import torch
import torch.nn.functional as F

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import finetune_vq01_three27 as old
from scripts.research.finetune_vq01_three27 import ev,f,sw,tr,BASE,ANCHOR,INDEX,RULE,fixed_mask,cache,CandidateSilenceEvaluator,QuietFineTuneModel,export_candidate

OUT=ROOT/'build/vq01_three27_tune_r2'
DOC=ROOT/'docs/verification/vq01_three27_tune_r2'
PARENT=old.OUT/'120/candidate'
SHA='8949e2019d1639caf8aaedba0e8032be83372fee02b0d8324880b01d6716c3f4'
STAGES=(120,300,600)
SEED=2722


def pool():
    engine=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    fold,rows,identity=f.frames.read_fold(f.R5DATA,'train')
    quiet=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    entries=[]
    for i,row in enumerate(rows):
        n=fold['lengths'][i];times=fold['times'][:n];x=fold['features'][i,:,:n]
        mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        pred=engine.evaluate(x,mask,strategy='template',template_feature=quiet)
        events=ev.dec.decode(pred['logits'].T,pred['valid'],RULE,times)
        p=ev.sc.prepare_session(row,times)
        obs=ev.sc.score_prepared(p,events)
        runs=list(tr.active_runs(mask))
        targets={t['side']:t for t in obs['targets']}
        for word in p.words or [dict(side='a',label=0,start_frame=0,stop_frame=n,end_sample=int(n*160))]:
            side=word['side'];label=word['label']
            a=word['start_frame'];b=min(word['stop_frame'],np.searchsorted(times,word['end_sample']/16000+.5,'right'))
            first=next((idx for idx,k in events if a<=idx<b),None)
            status=targets[side]['status'] if label>=2 else ('hard' if first is not None else 'ordinary')
            eligible=[]
            for start,end in runs:
                low=max(start if start else 100,a);high=min(end,b)
                if high-low>=3:
                    eligible.append((first is not None and low<=first<high,high-low,int(start),int(low),int(high)))
            if not eligible: continue
            _,_,start,low,high=max(eligible)
            begin=max(start,low-216)
            entries.append(dict(i=i,side=side,label=label,status=status,begin=begin,low=low,high=high,restore=bool(begin==start and start)))
    ev.dump(OUT/'pools.json',entries)
    ev.dump(DOC/'mining.json',dict(image=SHA,train=identity,counts=dict(Counter(f"{e['label']}:{e['status']}" for e in entries))))


def dataset():
    seed='vq01-three27-r2-unseen'
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data')]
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
    positives=[groups[w].pop() for w in f.r5.WORDS for _ in range(n)]
    positives.sort(key=lambda r:f.data.hashed_order(seed+'b',r['relative_path']))
    neg=sorted([r for w in f.r5.OOV for r in groups[w]],key=lambda r:f.data.hashed_order(seed+'a',r['relative_path']))
    pairs=[('keywords',neg.pop(),b) for b in positives]+[('unknown',neg.pop(),neg.pop()) for _ in range(200)]+[('background_only',None,None)]*20
    plan=[('holdout',f't27r2-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/'sources';f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels)
    ev.dump(DOC/'data.json',dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))


def stress():
    """Construct and verify training-only interrupted-word transitions, before taking gradients."""
    fold,rows,_=f.frames.read_fold(f.R5DATA,'train')
    engine=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    quiet=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    entries=ev.read(OUT/'pools.json')
    good=[e for e in entries if e['status']=='first_correct_ontime']
    rng=np.random.default_rng(SEED)
    rng.shuffle(good)
    prefixes=[]
    for e in good[:30]:
        i=e['i'];x=fold['features'][i,:,:fold['lengths'][i]]
        mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        y=engine.evaluate(x,mask,strategy='template',template_feature=quiet)
        es=ev.dec.decode(y['logits'].T,y['valid'],RULE,fold['times'][:x.shape[1]])
        idx=next((idx for idx,k in es if e['low']<=idx<e['high'] and k==e['label']),None)
        if idx: prefixes.append((i,e['label'],idx))
    tensors={}; examples=[]
    for label in range(2,12):
        found=0
        for e in [r for r in good if r['label']==label]:
            a,_,cut=next(z for z in rng.permutation(prefixes) if z[1]!=label and z[0]!=e['i'])
            i=e['i'];start=e['low'];stop=e['high']
            x=np.concatenate((fold['features'][a,:,:cut],fold['features'][i,:,start:stop]),axis=1)
            mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
            y=engine.evaluate(x,mask,strategy='template',template_feature=quiet)
            es=[(idx,k) for idx,k in ev.dec.decode(y['logits'].T,y['valid'],RULE,fold['times'][:x.shape[1]]) if idx>=cut]
            if not es or es[0][1]==label: continue
            run=next(((l,h) for l,h in tr.active_runs(mask) if l<=cut and h>=cut+3),None)
            if run is None: continue
            l,h=map(int,run);begin=max(l,int(cut)-216);key=str(len(examples))
            tensors[key]=x[:,begin:h]
            examples.append(dict(stress_key=key,i=i,side=e['side'],label=label,status='stress_wrong',low=int(cut)-begin,
                                 restore=bool(l and begin==l),prefix_id=rows[a]['id'],wrong=int(es[0][1])))
            found+=1
            if found==6: break
    assert {e['label'] for e in examples}==set(range(2,12))
    np.savez_compressed(OUT/'stress.npz',**tensors)
    ev.dump(DOC/'stress.json',examples)


def train(recall=False):
    torch.set_num_threads(2);torch.manual_seed(SEED)
    fold,_,_=f.frames.read_fold(f.R5DATA,'train')
    entries=ev.read(OUT/'pools.json')+ev.read(DOC/'stress.json')
    with np.load(OUT/'stress.npz') as z: sx={k:z[k] for k in z.files}
    bins=defaultdict(list)
    for e in entries:
        status='no_event' if e['status']=='first_correct_late' else e['status']
        bins[e['label'],status].append(e)
    rng=np.random.default_rng(SEED)
    checkpoints=(180,360) if recall else STAGES
    for items in bins.values(): rng.shuffle(items)
    visits=Counter();unique=defaultdict(set)
    def sample(label,status):
        key=label,status
        items=bins[key]
        e=items[visits[key]%len(items)];visits[key]+=1
        unique[key].add((e['i'],e['side'],e.get('stress_key')))
        return e
    teacher=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    quiet=np.asarray(teacher.template['fe_quiet_feature'],np.int8)
    nodes=tr.select_nodes(teacher,'all')
    model=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=nodes,quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    weights=[p for p in model.parameters() if p.requires_grad and p is not model.quiet_delta]
    initial=[p.detach().clone() for p in weights]
    optimizer=torch.optim.Adam([dict(params=weights,lr=.0035),dict(params=[model.quiet_delta],lr=.025)])
    finite,labels,meta=cache(ANCHOR,INDEX);assert meta['split']=='calibration'
    for step in range(1,max(checkpoints)+1):
        l=2+(step-1)%10;offset=(step-1)//10
        trouble='no_event' if offset%3!=2 else 'stress_wrong'
        if trouble=='stress_wrong' and bins[l,'first_wrong'] and offset%2==0: trouble='first_wrong'
        batch=[sample(l,trouble),sample(2+(l-2+5)%10,'first_correct_ontime'),
               sample(1,'hard') if bins[1,'hard'] and step%3!=0 else sample(1,'ordinary'),
               sample(0,'ordinary') if step%5==0 else sample(1,'ordinary')]
        losses=[]
        for e in batch:
            if 'stress_key' in e: x=sx[e['stress_key']];a=e['low']
            else: x=fold['features'][e['i'],:,e['begin']:e['high']];a=e['low']-e['begin']
            q=model(torch.from_numpy(x[None]),restore=e['restore'])[0,:,a-(0 if e['restore'] else 100):].T
            gaps=torch.stack([q[:,k]-torch.cat([q[:,:k],q[:,k+1:]],1).amax(1) for k in range(2,12)],1)
            v=gaps.unfold(0,3,1).amin(-1)
            if e['label']>=2:
                truth=v[:,e['label']-2]
                other=torch.cat((v[:,:e['label']-2],v[:,e['label']-1:]),1).amax(1)
                at=int(truth.detach().argmax())
                if recall:
                    loss=1.6*F.relu(48-truth.amax())/12+F.relu(other[:at+1].amax()-22)/16
                else: loss=F.relu(36-truth.amax())/14+F.relu(other[:at+1].amax()-18)/11
                if e['status']=='stress_wrong': loss=loss*.45
            else:
                loss=F.relu(v.amax()-20)/14 if recall else F.relu(v.amax()-13)/9
            losses.append(loss)
        idx=rng.integers(len(finite),size=8)
        loss=torch.stack(losses).mean()+.55*F.cross_entropy(model(torch.from_numpy(finite[idx,0]))[:,:,0]/12,torch.from_numpy(labels[idx].astype(np.int64)))
        loss=loss+.05*sum((w-v).square().mean() for w,v in zip(weights,initial))+.007*model.quiet_delta.square().mean()
        optimizer.zero_grad(set_to_none=True);loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(),8,error_if_nonfinite=True);optimizer.step()
        if step%60==0: print('additional',step,float(loss.detach()),flush=True)
        if step in checkpoints:
            folder=OUT/str(step);folder.mkdir(exist_ok=False)
            np.savez(folder/'overrides.npz',**model.tensor_overrides());np.save(folder/'quiet.npy',model.quiet_template_codes())
            rec=dict(additional=step,arm='recall' if recall else 'balanced',parent=SHA,learned_layers=len(nodes),seed=SEED,
                     changed_template=int((quiet!=model.quiet_template_codes()).sum()),
                     exposures={str(k):dict(draws=v,unique=len(unique[k])) for k,v in visits.items()})
            export_candidate(folder/'overrides.npz',folder/'candidate',baseline_dir=BASE,quiet_feature_path=folder/'quiet.npy',provenance=rec)
            ev.dump(DOC/f'train_{step}.json',rec)


def evaluate(name,split):
    folder={'vq01':BASE,'parent':PARENT}.get(name,OUT/name/'candidate')
    engine=CandidateSilenceEvaluator(folder)
    if name in ('vq01','parent'): assert engine.binding['image_sha256']==(SHA if name=='parent' else ev.MODELS['vq01'])
    quiet=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    data=f.R5DATA if split=='dev' else OUT/'data'
    fold,rows,identity=f.frames.read_fold(data,split)
    sessions=[];targets=[]
    for i,row in enumerate(rows):
        n=fold['lengths'][i];x=fold['features'][i,:,:n];times=fold['times'][:n]
        y=engine.evaluate(x,fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240),strategy='template',template_feature=quiet)
        events=ev.dec.decode(y['logits'].T,y['valid'],RULE,times)
        session=ev.sc.score_prepared(ev.sc.prepare_session(row,times),events)
        sessions.append(session);targets.extend(dict(id=row['id'],**t) for t in session['targets'])
    ev.write_csv(DOC/f'{split}_{name}_cases.csv',targets)
    result=dict(model=name,image=engine.binding['image_sha256'],fold=identity,**ev.sc.summarize(sessions))
    ev.dump(DOC/f'{split}_{name}.json',result)
    print(name,split,result['first_correct_ontime'],result['negative_events'],flush=True)
    return result


def lock():
    import csv
    base=next(r for r in csv.DictReader((sw.DOC/'dev.csv').open(encoding='utf-8-sig')) if r['margin']=='27')
    rows=[ev.read(DOC/f'dev_{s}.json') for s in (*STAGES,180,360)]
    def rank(r):
        over=[max(0,r[k]-int(base[k])) for k in ('negative_events','first_wrong','oov_with_event')]
        return (any(over),-r['first_correct_ontime'],*over,r['duplicate_target_events'],r['latency_p95_ms'],int(r['model']))
    best=min(rows,key=rank)
    efficacy=min(rows,key=lambda r:(-r['first_correct_ontime'],r['negative_events'],r['first_wrong'],r['oov_with_event'],int(r['model'])))
    ev.dump(DOC/'lock.json',dict(chosen=best,efficacy=efficacy,baseline=base,code=ev.digest(Path(__file__))))
    print(best['model'],flush=True)


if __name__=='__main__':
    torch.set_num_threads(1)
    DOC.mkdir(parents=True,exist_ok=True);OUT.mkdir(parents=True,exist_ok=True)
    mode=sys.argv[1]
    if mode=='dev':evaluate(sys.argv[2],'dev')
    elif mode=='test':
        receipt=ev.read(DOC/'lock.json')
        assert receipt['code']==ev.digest(Path(__file__)) and sys.argv[2] in ('vq01','parent',receipt['chosen']['model'],receipt['efficacy']['model'])
        evaluate(sys.argv[2],'holdout')
    else: {'mine':pool,'data':dataset,'stress':stress,'train':train,'train_recall':lambda:train(True),'lock':lock}[mode]()
