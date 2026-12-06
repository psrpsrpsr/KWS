"""Paired margin training and held-out event audit, starting from R2 recall step 360."""
import argparse
from collections import Counter, defaultdict
from pathlib import Path
import sys
import numpy as np
import torch
import torch.nn.functional as F
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import continue_vq01_three27 as prev
from scripts.research.continue_vq01_three27 import ev,f,sw,old,tr,RULE,fixed_mask,CandidateSilenceEvaluator,QuietFineTuneModel,export_candidate
PARENT=prev.OUT/'360/candidate'
SHA='7043bf168ab5b379effac58b2e01c5973e3f19a0ca56adb3f7aba148828f51b0'
OUT=ROOT/'build/vq01_margin_pairs_r3'
DOC=ROOT/'docs/verification/vq01_margin_pairs_r3'
STEPS=(60,150,300)
SEED=2733

def replay(mode,name='parent'):
    mining=mode=='train'
    engine=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA) if name=='parent' else CandidateSilenceEvaluator(OUT/name/'candidate')
    quiet=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    fold,rows,identity=f.frames.read_fold(OUT/'data' if mode=='holdout' else f.R5DATA,mode)
    sessions=[]; records=[]; pools=[]
    for i,row in enumerate(rows):
        n=fold['lengths'][i]; times=fold['times'][:n]; x=fold['features'][i,:,:n]
        mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        y=engine.evaluate(x,mask,strategy='template',template_feature=quiet)
        scores=y['logits'].T.astype(int)
        events=ev.dec.decode(scores,y['valid'],RULE,times)
        prep=ev.sc.prepare_session(row,times)
        result=ev.sc.score_prepared(prep,events); sessions.append(result)
        for w in result['targets']+result['oov']:
            w={**next(word for word in prep.words if word['side']==w['side']),**w}
            label=w['label']; a=w['start_frame']; b=w['stop_frame']
            if label>=2: b=min(b,int(np.searchsorted(prep.samples,w['end_sample']+8000,'right')))
            valid=y['valid'][a:b].astype(bool)
            strongest=scores[a:b,label]-np.delete(scores[a:b],label,axis=1).max(1)
            peak=int(strongest[valid].max()) if valid.any() else -999
            status=w.get('status','oov')
            records.append(dict(source=w['source'],id=row['id'],side=w['side'],label=label,status=status,events=w['events'],peak=peak))
            if not mining:continue
            if status=='no_event' and 1<=peak<=26: kind='miss'
            elif status=='first_correct_ontime':kind='anchor'
            elif label==1:kind='negative'
            else:continue
            best=None
            for start,end in tr.active_runs(mask):
                lo=max(a,start if start else 100); hi=min(end,b)
                if hi-lo<3:continue
                q=scores[lo:hi]
                choices=[label] if label>=2 else range(2,12)
                for kw in choices:
                    g=q[:,kw]-np.delete(q,kw,axis=1).max(1)
                    evidence=np.lib.stride_tricks.sliding_window_view(g,3).min(1)
                    j=int(evidence.argmax()); strength=int(evidence[j])
                    if best is None or strength>best[0]:best=(strength,int(kw),int(start),int(lo+j))
            if best is None:continue
            strength,kw,start,t=best
            if kind=='negative' and strength<12:continue
            begin=max(start,t-216)
            pools.append(dict(i=i,kind=kind,kw=kw,begin=begin,t=t,restore=bool(start and begin==start),strength=strength,source=w['source'],trigger=bool(w['events'])))
    if mining:
        ev.dump(OUT/'pool.json',pools)
        print(Counter(p['kind'] for p in pools),flush=True)
    ev.write_csv(DOC/f'{mode}_{name}_cases.csv',records)
    ev.dump(DOC/f'{mode}_{name}.json',dict(image=engine.binding['image_sha256'],fold=identity,**ev.sc.summarize(sessions)))

def dataset():
    seed='vq01-margin-pairs-r3-unseen'
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data')]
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
    plan=[('holdout',f'pairr3-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/'sources';f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels)
    ev.dump(DOC/'data.json',dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))



def train():
    rng=np.random.default_rng(SEED);torch.manual_seed(SEED);torch.set_num_threads(2)
    teacher=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    quiet=np.array(teacher.template['fe_quiet_feature'],np.int8)
    net=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=tr.select_nodes(teacher,'all'),quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    weights=[p for p in net.parameters() if p.requires_grad and p is not net.quiet_delta]
    optim=torch.optim.Adam([dict(params=weights,lr=.0025),dict(params=[net.quiet_delta],lr=.018)])
    fold,_,_=f.frames.read_fold(f.R5DATA,'train')
    pools=ev.read(OUT/'pool.json')
    groups=defaultdict(list)
    for row in pools:groups[row['kind'],row['kw']].append(row)
    for items in groups.values(): rng.shuffle(items)
    misses=[r for r in pools if r['kind']=='miss'];rng.shuffle(misses)
    finite,labels,meta=prev.cache(prev.ANCHOR,prev.INDEX);assert meta['split']=='calibration'
    def margin(e):
        first=e['begin'];t=e['t']
        x=torch.from_numpy(fold['features'][e['i']:e['i']+1,:,first:t+3])
        q=net(x,restore=e['restore'])[0,:,-3:].T
        k=e['kw']
        return (q[:,k]-torch.cat((q[:,:k],q[:,k+1:]),1).amax(1)).amin()
    seen=[]; visits=Counter()
    for step in range(1,STEPS[-1]+1):
        pos=misses[(step-1)%len(misses)];k=pos['kw']
        selection=groups['negative',k]
        assert selection
        # Alternate real false triggers and close negatives for the same keyword.
        hard=[e for e in selection if e['trigger'] and e['strength']>=27]
        choices=hard if step%2 and hard else selection
        key=(k,choices is hard)
        neg=choices[visits[key]%len(choices)];visits[key]+=1
        anchors=groups['anchor',2+step%10];anchor=anchors[(step//10)%len(anchors)]
        pm,nm,am=[margin(e) for e in (pos,neg,anchor)]
        if step==1:
            for val,e in zip((pm,nm,am),(pos,neg,anchor)):
                assert int(val.detach())==e['strength'],(val,e)
        contrast=F.relu(18-pm+nm)
        loss=(1.5*F.relu(38-pm)+1.3*F.relu(nm-19)+.55*contrast+F.relu(min(42,anchor['strength'])-am))/24
        ix=rng.integers(len(finite),size=8)
        loss=loss+.45*F.cross_entropy(net(torch.from_numpy(finite[ix,0]))[:,:,0]/12,torch.from_numpy(labels[ix].astype(np.int64)))+.006*net.quiet_delta.square().mean()
        optim.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(net.parameters(),8,error_if_nonfinite=True);optim.step()
        seen.append(dict(step=step,kw=k,target=pos['source'],negative=neg['source'],negative_margin=neg['strength'],anchor=anchor['source']))
        if step in STEPS:
            folder=OUT/str(step);folder.mkdir(exist_ok=False)
            np.savez(folder/'overrides.npz',**net.tensor_overrides());np.save(folder/'quiet.npy',net.quiet_template_codes())
            rec=dict(step=step,seed=SEED,parent=SHA,changed_template=int((quiet!=net.quiet_template_codes()).sum()))
            export_candidate(folder/'overrides.npz',folder/'candidate',baseline_dir=prev.BASE,quiet_feature_path=folder/'quiet.npy',provenance=rec)
            ev.write_csv(DOC/f'pairs_{step}.csv',seen)
            print(step,flush=True)

def select():
    base=ev.read(prev.DOC/'dev_360.json')
    rows=[(s,ev.read(DOC/f'dev_{s}.json')) for s in STEPS]
    def rank(item):
        s,v=item
        return (max(0,v['oov_with_event']-base['oov_with_event']),-v['first_correct_ontime'],v['first_wrong'],v['oov_with_event'],s)
    s,v=min(rows,key=rank)
    ev.dump(DOC/'lock.json',dict(step=s,image=v['image'],code=ev.digest(Path(__file__)),parent=SHA))
    print('locked',s,flush=True)

if __name__=='__main__':
    torch.set_num_threads(1);OUT.mkdir(exist_ok=True);DOC.mkdir(exist_ok=True)
    mode=sys.argv[1]
    if mode=='mine':replay('train')
    elif mode=='data':dataset()
    elif mode=='train':train()
    elif mode=='dev':replay('dev',sys.argv[2])
    elif mode=='lock':select()
    elif mode=='holdout':
        lock=ev.read(DOC/'lock.json')
        assert lock['code']==ev.digest(Path(__file__)) and sys.argv[2] in ('parent',str(lock['step']))
        replay('holdout',sys.argv[2])
