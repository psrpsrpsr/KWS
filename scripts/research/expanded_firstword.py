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
OUT=ROOT/'build/vq01_expanded_r5'
DOC=ROOT/'docs/verification/vq01_expanded_r5'
RULE=('delay',6,10)
STEPS=(100,300,600)
SEED=2915

def expand():
    rows=ev.read(f.CACHE/'inventory.json')['rows']
    seen=set();speakers=set()
    folds=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data')]
    for d,s in folds:
        for row in ev.read(d/(s+'_manifest.json'))['cases']:
            for side in ('a','b'):
                if row.get(side+'_source'):
                    seen.update([row[side+'_pcm_sha256'],row[side+'_source_sha256']])
                    if s=='train':speakers.add(row[side+'_speaker'])
    groups=defaultdict(list)
    for r in sorted(rows,key=lambda r:f.data.hashed_order('expand2915',r['relative_path'])):
        if r.get('speaker_id') not in speakers or not seen.isdisjoint(f.source_ids(r)):continue
        seen.update(f.source_ids(r));groups[r['label_index']].append(r)
    assert min(len(groups[k]) for k in range(2,12))>=240
    selected=[r for k in range(2,12) for r in groups[k][:240]]+groups[1][:300]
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

def dataset():
    seed='expanded-r5-unseen'
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data')]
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
    assert n>=20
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
    plan=[('holdout',f'expr5-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/'sources';f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels,post_clip_seconds=1.05)
    ev.dump(DOC/'data.json',dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))



def train():
    rng=np.random.default_rng(SEED);torch.manual_seed(SEED);torch.set_num_threads(3)
    x=np.load(OUT/'training.npz')['x'];rows=ev.read(DOC/'training_sources.json')
    teacher=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA)
    quiet=np.array(teacher.template['fe_quiet_feature'],np.int8)
    nodes=tr.select_nodes(teacher,'all')
    model=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=nodes,quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    weights=[p for p in model.parameters() if p.requires_grad and p is not model.quiet_delta]
    opt=torch.optim.Adam([dict(params=weights,lr=.003),dict(params=[model.quiet_delta],lr=.02)])
    positive=np.array([i for i,r in enumerate(rows) if r['label']>=2]);negative=np.array([i for i,r in enumerate(rows) if r['label']==1])
    pos=list(rng.permutation(positive));neg=list(rng.permutation(negative))
    seen=set()
    for step in range(1,STEPS[-1]+1):
        if len(pos)<8:pos=list(rng.permutation(positive))+pos
        if not neg:neg=list(rng.permutation(negative))
        ix=[pos.pop() for _ in range(8)]+[neg.pop()];seen.update(ix)
        q=model(torch.from_numpy(x[ix]),restore=True).unfold(2,10,1).mean(-1)
        losses=[]
        for j,i in enumerate(ix):
            r=rows[i];k=r['label'];length=r['length'];low=min(max(0,r['onset']-9),length-10)
            z=q[j,:,low:length-9].T
            if k==1:
                losses.append(.3*F.cross_entropy(z.mean(0,keepdim=True)/10,torch.tensor([1])));continue
            lead=z[:,k]-torch.cat((z[:,:k],z[:,k+1:]),1).amax(1)
            at=int(lead.detach().argmax());last=min(len(z)-1,max(0,r['end']-10-low))
            winners=z[:at+1].topk(2,dim=1)
            wrong=(winners.indices[:,0]>=2)&(winners.indices[:,0]!=k)
            premature=(winners.values[:,0]-winners.values[:,1])[wrong]
            wrong_loss=F.relu(premature.max()-2) if premature.numel() else lead.new_zeros(())
            losses.append(F.relu(19-lead[at])/12+.85*wrong_loss/10+.55*F.cross_entropy(z[last:last+1]/10,torch.tensor([k])))
        loss=torch.stack(losses).mean()+.003*model.quiet_delta.square().mean()
        opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(model.parameters(),8,error_if_nonfinite=True);opt.step()
        if step%50==0:print(step,float(loss.detach()),flush=True)
        if step in STEPS:
            dest=OUT/str(step);dest.mkdir();np.savez(dest/'overrides.npz',**model.tensor_overrides());np.save(dest/'quiet.npy',model.quiet_template_codes())
            rec=dict(parent=SHA,step=step,nodes=len(nodes),unique=len(seen),targets=sum(rows[i]['label']>=2 for i in seen),template_changed=int((model.quiet_template_codes()!=quiet).sum()))
            export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=prev.BASE,quiet_feature_path=dest/'quiet.npy',provenance=rec)
            ev.dump(DOC/f'train_{step}.json',rec)

def score(split,name):
    # Reuse the exact locked R4 evaluator with this iteration's artifact locations.
    r4.OUT=OUT;r4.DOC=DOC
    r4.extract(split,name)
    ev.dump(DOC/f'{split}_{name}.json',r4.assess(split,name,[RULE],detail=True)[0])
def lock():
    import time
    deadline=time.monotonic()+2400
    while not (DOC/'dev_220.json').exists():
        if time.monotonic()>deadline:raise TimeoutError('missing contextual arm')
        time.sleep(2)
    values=[(s,ev.read(DOC/f'dev_{s}.json')) for s in (*STEPS,220)]
    s,v=min(values,key=lambda item:(-item[1]['first_correct_ontime'],item[1]['latency_p95_ms'],item[0]))
    ev.dump(DOC/'lock.json',dict(step=s,dev_correct=v['first_correct_ontime'],parent=SHA,rule=RULE))
if __name__=='__main__':
    torch.set_num_threads(1);OUT.mkdir(exist_ok=True);DOC.mkdir(exist_ok=True)
    mode=sys.argv[1]
    if mode=='dev':score(mode,sys.argv[2])
    elif mode=='holdout':
        assert sys.argv[2] in ('parent',str(ev.read(DOC/'lock.json')['step']))
        score(mode,sys.argv[2])
    else:{'dataset':dataset,'expand':expand,'train':train,'lock':lock}[mode]()
