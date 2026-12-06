"""Twenty full epochs of sequence-level first-command training on the frozen R6 split."""
from pathlib import Path
import sys
import numpy as np
import torch
import torch.nn.functional as F
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import firstword_r6 as r
OUT=ROOT/'build/firstword_epoch20'
DOC=ROOT/'docs/verification/firstword_epoch20'

def objective(q, labels, lengths, onset):
    # Smooth the decision to start or accept. Skip the other nine frame positions
    # after a start, matching non-overlapping ten-frame attempts.
    raw=q.transpose(1,2)
    avg=raw.unfold(1,10,1).mean(-1)
    def probs(z,threshold):
        top,idx=z.topk(2,dim=-1)
        lead=z-torch.where(torch.arange(12)==idx[:,:,:1],top[:,:,1:2],top[:,:,:1])
        return torch.softmax(z/3,dim=-1)*torch.sigmoid((lead-threshold+.5)/2)
    cue=probs(raw[:,:avg.shape[1]],3)[:,:,2:].sum(-1)
    commit=probs(avg,6)[:,:,2:]
    wanted=commit.gather(2,(labels-2).clamp_min(0)[:,None,None].expand(-1,avg.shape[1],1)).squeeze(-1)
    pos=torch.arange(avg.shape[1])[None,:]
    valid=pos+9<lengths[:,None]
    # Replay before annotated onset as context. Training on isolated restored
    # commands conditions on being available at onset; dev uses full sessions.
    cue=cue*valid*(pos+9>=onset[:,None])
    accept=commit.sum(-1)
    available=torch.ones_like(cue[:,0]);failed=[];returns=[]
    for t in range(avg.shape[1]):
        if t>=10:available=available+failed[t-10]
        start=available*cue[:,t]
        returns.append(start*wanted[:,t])
        failed.append(start*(1-accept[:,t]))
        available=available-start
    success=torch.stack(returns,1).sum(1)
    loss=-torch.log(success.clamp_min(1e-8))
    return loss[labels>=2].mean()

def train():
    OUT.mkdir(exist_ok=True);DOC.mkdir(exist_ok=True)
    torch.set_num_threads(3);torch.manual_seed(6301);rng=np.random.default_rng(6301)
    rows=r.ev.read(r.DOC/'training_sources.json');x=np.load(r.OUT/'training.npz')['x']
    lab=np.array([e['label'] for e in rows]);length=np.array([e['length'] for e in rows]);on=np.array([e['onset'] for e in rows]);end=np.array([e['end'] for e in rows])
    targets=np.flatnonzero(lab>=2);neg=np.flatnonzero(lab==1)
    model=r.network()
    opt=torch.optim.Adam([dict(params=[p for p in model.parameters() if p.requires_grad and p is not model.quiet_delta],lr=.0008),dict(params=[model.quiet_delta],lr=.006)])
    resume=OUT/'resume.pt';first=1
    if resume.exists():
        ck=torch.load(resume,weights_only=False);model.load_state_dict(ck['model']);opt.load_state_dict(ck['opt']);rng.bit_generator.state=ck['rng'];first=ck['epoch']+1
    for epoch in range(first,21):
        perm=rng.permutation(targets);total=0.
        for ids in np.array_split(perm,100):
            ix=np.r_[ids,rng.choice(neg,3,replace=False)];q=model(torch.from_numpy(x[ix]),restore=True)
            labels=torch.tensor(lab[ix]);cost=objective(q,labels,torch.tensor(length[ix]),torch.tensor(on[ix]))
            last=np.clip(end[ix]-10,0,length[ix]-10)
            at_end=q.unfold(2,10,1).mean(-1)[torch.arange(len(ix)),:,torch.from_numpy(last)]
            loss=cost+.25*F.cross_entropy(at_end/10,labels)+.003*model.quiet_delta.square().mean()
            opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(model.parameters(),5,error_if_nonfinite=True);opt.step();total+=float(loss.detach())
        dest=OUT/f'e{epoch:02}';dest.mkdir(exist_ok=True);np.savez(dest/'overrides.npz',**model.tensor_overrides());np.save(dest/'quiet.npy',model.quiet_template_codes())
        r.export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=r.prev.BASE,quiet_feature_path=dest/'quiet.npy',provenance=dict(parent=r.SHA,epoch=epoch,loss=total/100))
        tmp=OUT/'resume.tmp';torch.save(dict(model=model.state_dict(),opt=opt.state_dict(),rng=rng.bit_generator.state,epoch=epoch),tmp);tmp.replace(resume)
        print(epoch,total/100,flush=True)

def dataset(kind):
    from scripts.research.firstword_r6 import f,ev,sw,old,prev,r3,r4,r5
    from collections import defaultdict,Counter
    import argparse
    r6out=ROOT/'build/firstword_r6'
    seed='epoch20-fresh'
    blocked,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,blocked,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    folders=[(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data',r5.OUT/'data')]
    for d,s in folders+[(r6out/'balanced','holdout'),(r6out/'blind','holdout')]:
        for item in ev.read(d/(s+'_manifest.json'))['cases']:
            for side in ('a','b'):
                name=item.get(side+'_source')
                if name:
                    forbid.update(f.source_ids(lookup[name]))
                    if s in ('dev','train') or d==r6out/'balanced': blocked.add(item[side+'_speaker'])
    seen=set(forbid);groups=defaultdict(list)
    for r in sorted(inv['rows'],key=lambda r:f.data.hashed_order(seed,r['relative_path'])):
        if 'speaker_id' in r and r['speaker_id'] not in blocked and seen.isdisjoint(f.source_ids(r)):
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
    pairs.extend(('unknown',neg.pop(),neg.pop()) for _ in range(min(len(neg)//2,35 if kind=='balanced' else 130)))
    pairs.extend([('background_only',None,None)]*20)
    np.random.default_rng(2804).shuffle(pairs)
    plan=[('holdout',f'e20-{kind}-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    chosen=[r for _,a,b in pairs for r in (a,b) if r]
    assert len(chosen)==len({r['pcm_sha256'] for r in chosen})
    folder=OUT/(kind+'_sources');f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in chosen})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/kind,seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels,post_clip_seconds=1.05)
    ev.dump(DOC/(kind+'.json'),dict(speakers=len({r['speaker_id'] for r in chosen}),recordings=len(chosen),targets_per_word=n))




def validate():
    import json
    import time
    r.torch.set_num_threads(1); r.DOC=DOC
    for epoch in range(1,21):
        name=f'e{epoch:02}';folder=OUT/name/'candidate'
        if (DOC/f'balanced_{name}.json').exists():continue
        while True:
            try:
                status=r.ev.read(folder/'candidate.json').get('status')
            except (FileNotFoundError,json.JSONDecodeError):
                status=None
            if status=='PASS':break
            if status=='FAIL':raise RuntimeError(f"Candidate export failed for {name}")
            time.sleep(2)
        r.assess(folder,'balanced',name)

if __name__=='__main__':
    if sys.argv[1:]==['validate']:validate()
    elif sys.argv[1:]==['data']:dataset('blind')
    else:train()
