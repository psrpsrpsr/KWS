"""Event-margin fine-tuning with frozen VQ01 FE, quantization and decision rule."""
import argparse
from collections import defaultdict, Counter
import sys
from pathlib import Path
import numpy as np
import torch
import torch.nn.functional as F

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import sweep_vq01_three as sw
from scripts.research import train_kws_quiet_r3 as tr
from scripts.research.train_kws_quiet_r4 import ANCHOR,INDEX,BASE
from scripts.research.evaluate_kws_quiet_r2 import fixed_mask
from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator,export_candidate
from tools.kws_quiet_finetune_model import QuietFineTuneModel
from tools.kws_v3_model import cache

ev,f=sw.ev,sw.f
OUT=ROOT/'build/vq01_three27_tune_r1'
DOC=ROOT/'docs/verification/vq01_three27_tune_r1'
RULE=ev.dec.Rule('three',27)
SEED=2711
STEPS=(120,240)


def train():
    torch.set_num_threads(2)
    torch.manual_seed(SEED)
    rng=np.random.default_rng(SEED)
    teacher=CandidateSilenceEvaluator(BASE,expected_image_sha256=ev.MODELS['vq01'])
    fold,rows,identity=f.frames.read_fold(f.R5DATA,'train')
    times=fold['times']
    pools=defaultdict(list)
    for i,row in enumerate(rows):
        n=fold['lengths'][i]
        x=fold['features'][i,:,:n]
        runs=tr.active_runs(fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240))
        for start,stop in runs:
            for side in ('a','b'):
                label=row[side+'_label']
                if not label and side=='b':
                    continue
                low,high=(row[side+'_active_start_seconds'],row[side+'_active_end_seconds']+.5) if label else (times[start],times[stop-1])
                a=max(start if start else 100,int(np.searchsorted(times,low)))
                b=min(stop,int(np.searchsorted(times,high,side='right')))
                if b-a<3:
                    continue
                first=max(start,a-216)
                pools[label].append((i,first,a,min(b,a+150),bool(start and first==start)))
    finite,labels,meta=cache(ANCHOR,INDEX)
    assert meta['split']=='calibration'
    quiet=np.asarray(teacher.template['fe_quiet_feature'],np.int8)
    nodes=tr.select_nodes(teacher,'all')
    model=QuietFineTuneModel(bundle=BASE/'canonical',train_nodes=nodes,quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    weights=[p for p in model.parameters() if p is not model.quiet_delta and p.requires_grad]
    init=[w.detach().clone() for w in weights]
    optim=torch.optim.Adam([dict(params=weights,lr=.004),dict(params=[model.quiet_delta],lr=.04)])
    counts=Counter()
    visited=set()
    for step in range(1,max(STEPS)+1):
        optim.zero_grad(set_to_none=True)
        losses=[]
        for label in [2+(step%10),int(rng.integers(2,12)),1,0 if step%3==0 else 1]:
            i,first,a,b,restore=pools[label][rng.integers(len(pools[label]))]
            visited.add(i);counts[label]+=1
            x=fold['features'][i,:,first:b]
            logits=model(torch.from_numpy(x[None]),restore=restore)[0,:,a-first-(0 if restore else 100):].T
            # Each entry in evidence is the weakest lead during three adjacent valid frames.
            gaps=torch.stack([logits[:,k]-torch.cat((logits[:,:k],logits[:,k+1:]),1).amax(1) for k in range(2,12)],1)
            evidence=gaps.unfold(0,3,1).amin(-1)
            if label>=2:
                correct=evidence[:,label-2].amax()
                other=torch.cat((evidence[:,:label-2],evidence[:,label-1:]),1).amax()
                losses.append((F.relu(32-correct)+F.relu(other-21))/16)
            else:
                losses.append(F.relu(evidence.amax()-17)/10)
        idx=rng.integers(len(finite),size=8)
        finite_logits=model(torch.from_numpy(finite[idx,0]))[:,:,0]
        loss=torch.stack(losses).mean()+.5*F.cross_entropy(finite_logits/12,torch.from_numpy(labels[idx].astype(np.int64)))
        loss=loss+.04*sum((w-v).square().mean() for w,v in zip(weights,init))+.006*model.quiet_delta.square().mean()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(),8,error_if_nonfinite=True)
        optim.step()
        if step%40==0:
            print(step,float(loss.detach()),flush=True)
        if step in STEPS:
            dest=OUT/str(step)
            dest.mkdir(parents=True,exist_ok=False)
            np.savez(dest/'overrides.npz',**model.tensor_overrides())
            np.save(dest/'quiet.npy',model.quiet_template_codes())
            rec=dict(step=step,seed=SEED,nodes=list(nodes),train_fold=identity,sessions=len(visited),counts=dict(counts),
                     template_changed=int(np.sum(quiet!=model.quiet_template_codes())),parent=teacher.binding)
            export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=BASE,quiet_feature_path=dest/'quiet.npy',provenance=rec)
            ev.dump(DOC/f'training_{step}.json',rec)


def dataset():
    seed='three27-finetune-independent-v1'
    old,forbid,_=f.r5.old_sources()
    inv=f.r5.inventory(f.ARCHIVE,f.CACHE,old,forbid)
    lookup={r['relative_path']:r for r in inv['rows']}
    for folder,k in [(f.R5DATA,k) for k in ('train','dev','holdout')]+[(f.OUTPUT/'data','holdout'),(sw.OUT/'data','holdout')]:
        for row in ev.read(folder/(k+'_manifest.json'))['cases']:
            for side in ('a','b'):
                name=row.get(side+'_source')
                if name:
                    forbid.update(f.source_ids(lookup[name]))
                    if k in ('dev','train'):
                        old.add(row[side+'_speaker'])
    seen=set(forbid);pools=defaultdict(list)
    for r in sorted(inv['rows'],key=lambda r:f.data.hashed_order(seed,r['relative_path'])):
        if 'speaker_id' in r and r['speaker_id'] not in old and seen.isdisjoint(f.source_ids(r)):
            pools[r['source_word']].append(r);seen.update(f.source_ids(r))
    targets=[pools[w].pop() for w in f.r5.WORDS for _ in range(25)]
    targets.sort(key=lambda r:f.data.hashed_order(seed+'target',r['relative_path']))
    neg=sorted([r for w in f.r5.OOV for r in pools[w]],key=lambda r:f.data.hashed_order(seed+'neg',r['relative_path']))
    pairs=[('keywords',neg.pop(),b) for b in targets]+[('unknown',neg.pop(),neg.pop()) for _ in range(125)]+[('background_only',None,None)]*12
    plan=[('holdout',f'tune27-{i:04d}',k,a,b,f.r5.GAPS[(i+i//10)%5],f.r5.SNRS[(i+i//7)%5]) for i,(k,a,b) in enumerate(pairs)]
    folder=OUT/'sources'
    selected=[r for _,a,b in pairs for r in (a,b) if r]
    assert len({r['pcm_sha256'] for r in selected})==len(selected)
    f.r5.materialize(f.ARCHIVE,folder,{r['relative_path'] for r in selected})
    noise=f.seeded_noise(folder);lookup[noise['relative_path']]=noise
    args=argparse.Namespace(output=OUT/'data',seed=seed,index=f.data.INDEX,clean=f.data.CLEAN,r1=f.data.R1,r2=f.data.R2)
    f.data.write_dataset(args,folder,lookup,forbid,set(),plan,{'holdout':dict(Counter(k for k,_,_ in pairs))},
        {'holdout':(f.NOISE,)},f.r5.GAPS,f.r5.SNRS,protocol_updates={'source':f.r5.URL,'seed':seed},annotate_activity=True,label_frames=f.frame_labels)


def evaluate(name,split):
    engine=CandidateSilenceEvaluator(BASE if name=='vq01' else OUT/name/'candidate')
    dataset=f.R5DATA if split=='dev' else OUT/'data'
    fold,rows,digest=f.frames.read_fold(dataset,split)
    quiet=np.asarray(engine.template['fe_quiet_feature'],np.int8)
    sessions=[]; cases=[]
    for i,row in enumerate(rows):
        n=fold['lengths'][i];x=fold['features'][i,:,:n];times=fold['times'][:n]
        mask=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        pred=engine.evaluate(x,mask,strategy='template',template_feature=quiet)
        events=ev.dec.decode(pred['logits'].T,pred['valid'],RULE,times)
        session=ev.sc.score_prepared(ev.sc.prepare_session(row,times),events)
        sessions.append(session)
        for t in session['targets']:
            cases.append(dict(id=row['id'],**t))
    ev.write_csv(DOC/f'{split}_{name}_cases.csv',cases)
    result=dict(model=name,split=split,fold=digest,image=engine.binding['image_sha256'],**ev.sc.summarize(sessions))
    ev.dump(DOC/f'{split}_{name}.json',result)
    print(name,split,result['first_correct_ontime'],result['first_wrong'],result['negative_events'],flush=True)
    return result


if __name__=='__main__':
    torch.set_num_threads(1)
    DOC.mkdir(parents=True,exist_ok=True);OUT.mkdir(parents=True,exist_ok=True)
    mode=sys.argv[1]
    if mode=='train': train()
    elif mode=='data': dataset()
    elif mode=='dev':
        rows=[evaluate(str(s),'dev') for s in STEPS]
        base=next(r for r in __import__('csv').DictReader((sw.DOC/'dev.csv').open(encoding='utf-8-sig')) if r['margin']=='27')
        def rank(r):
            return (max(0,r['negative_events']-int(base['negative_events'])),max(0,r['first_wrong']-int(base['first_wrong'])),
                    max(0,r['oov_with_event']-int(base['oov_with_event'])),-r['first_correct_ontime'],r['latency_p95_ms'],int(r['model']))
        chosen=min(rows,key=rank)
        ev.dump(DOC/'lock.json',dict(chosen=chosen,baseline=base,source=ev.digest(Path(__file__))))
    elif mode=='test':
        lock=ev.read(DOC/'lock.json')
        assert lock['source']==ev.digest(Path(__file__))
        for name in ('vq01',lock['chosen']['model']): evaluate(name,'holdout')
