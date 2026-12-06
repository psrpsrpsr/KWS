"""Expanded positive recordings plus actual first mistaken decisions on historical training streams."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.expanded_firstword import OUT,DOC,PARENT,SHA,RULE,SEED,r4,f,tr,prev,ev,CandidateSilenceEvaluator,QuietFineTuneModel,export_candidate,torch,F,np,score

def run():
    torch.set_num_threads(2);torch.manual_seed(SEED)
    z,meta=r4.cached('train','parent');fold,_,_=f.frames.read_fold(f.R5DATA,'train')
    mistakes=[];anchors=[]
    for i,row in enumerate(meta):
        n=z['lengths'][i];times=z['times'][:n];prep=ev.sc.prepare_session(row,times,1000)
        events=r4.decode(z['scores'][i,:n],z['valid'][i,:n],times,RULE)
        res=ev.sc.score_prepared(prep,events)
        for w in res['targets']:
            j=w['first_frame']
            if j is None:continue
            start=next(a for a,b in tr.active_runs(z['active'][i,:n]) if a<=j<b)
            begin=max(start,j-9-216);first=w['first_label'];k=w['label']
            (anchors if first==k else mistakes).append((i,begin,j+1,bool(start and begin==start),k,first))
    rng=np.random.default_rng(SEED);rng.shuffle(mistakes);rng.shuffle(anchors)
    e=CandidateSilenceEvaluator(PARENT,expected_image_sha256=SHA);quiet=np.array(e.template['fe_quiet_feature'],np.int8)
    nodes=tr.select_nodes(e,'all')
    m=QuietFineTuneModel(bundle=PARENT/'canonical',train_nodes=nodes,quiet_feature=quiet,learn_quiet=True,quiet_max_delta=8)
    weights=[p for p in m.parameters() if p.requires_grad and p is not m.quiet_delta]
    opt=torch.optim.Adam([dict(params=weights,lr=.0018),dict(params=[m.quiet_delta],lr=.014)])
    x=np.load(OUT/'training.npz')['x'];rows=ev.read(DOC/'training_sources.json');ids=rng.permutation([i for i,r in enumerate(rows) if r['label']>=2])
    seen=set()
    for step in range(220):
        ix=ids[step*10:step*10+10];seen.update(ix);q=m(torch.from_numpy(x[ix]),restore=True).unfold(2,10,1).mean(-1)
        terms=[]
        for j,i in enumerate(ix):
            r=rows[i];k=r['label'];n=r['length'];t=min(max(0,r['end']-10+int(rng.integers(-5,15))),n-10)
            terms.append(F.cross_entropy(q[j,:,t][None]/10,torch.tensor([k])))
        loss=torch.stack(terms).mean()
        for group,scale in ((mistakes,1.),(anchors,.2)):
            i,a,b,restore,k,first=group[step%len(group)]
            h=m(torch.from_numpy(fold['features'][i:i+1,:,a:b]),restore=restore)[0,:,-10:].mean(1)
            if k!=first:
                # During onset an uncertain output is acceptable: lower the wrong keyword
                # below its competing class so the decoder can reconsider at the next window.
                other=torch.cat((h[:first],h[first+1:])).amax()
                cost=F.relu(h[first]-other-1)/12
            else:cost=F.relu(10-h[k]+torch.cat((h[:k],h[k+1:])).amax())/12
            loss=loss+scale*cost
        opt.zero_grad(set_to_none=True);loss.backward();torch.nn.utils.clip_grad_norm_(m.parameters(),8,error_if_nonfinite=True);opt.step()
    dest=OUT/'220';dest.mkdir();np.savez(dest/'overrides.npz',**m.tensor_overrides());np.save(dest/'quiet.npy',m.quiet_template_codes())
    rec=dict(parent=SHA,step=220,nodes=len(nodes),unique=len(seen),targets=len(seen),training_first_wrong=len(mistakes),training_correct_anchors=min(220,len(anchors)),template_changed=int((quiet!=m.quiet_template_codes()).sum()))
    export_candidate(dest/'overrides.npz',dest/'candidate',baseline_dir=prev.BASE,quiet_feature_path=dest/'quiet.npy',provenance=rec)
    ev.dump(DOC/'train_220.json',rec);torch.set_num_threads(1);score('dev','220')
if __name__=='__main__':run()
