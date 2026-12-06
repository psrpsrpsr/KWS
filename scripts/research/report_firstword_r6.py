"""Verify source separation, compute paired rates and compare fixed-cache top-1."""
from pathlib import Path
import sys
from collections import defaultdict
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.firstword_r6 import DOC,OUT,ROOT,PARENT,r5,f,ev,prev
from tools.kws_quiet_candidate_export import evaluate_finite

def audit():
    train=ev.read(DOC/'training_sources.json');t={r['pcm'] for r in train};speakers={r['speaker'] for r in train}
    assert t.isdisjoint(r['pcm'] for r in ev.read(r5.DOC/'training_sources.json'))
    for kind in ('balanced','blind'):
        rows=ev.read(OUT/kind/'holdout_manifest.json')['cases']
        pcm={r[s+'_pcm_sha256'] for r in rows for s in 'ab' if r.get(s+'_source')}
        sp={r[s+'_speaker'] for r in rows for s in 'ab' if r.get(s+'_source')}
        assert t.isdisjoint(pcm) and speakers.isdisjoint(sp);t.update(pcm);speakers.update(sp)
    ev.dump(DOC/'audit.json',dict(training=len(train),distinct_pcm=len({r['pcm'] for r in train}),speaker_and_pcm_check=True))
def report():
    lock=ev.read(DOC/'lock.json');name=lock['main'];rows=[]
    for fold,names in [('balanced',['60','220']+[a+str(n) for a in 'AB' for n in (150,300,600)]),('blind',list(dict.fromkeys(['60','220',lock['A'],'A'+name[1:],lock['B']])))]:
        for n in names:
            r=ev.read(DOC/f'{fold}_{n}.json');rows.append((fold,n,r))
    def cases(n):
        return {w['source']:w for w in ev.read(DOC/f'blind_{n}_cases.json')}
    parent=cases('220');cand=cases(name);assert parent.keys()==cand.keys()
    counts=defaultdict(lambda:np.zeros(3,int));words=defaultdict(lambda:np.zeros(3,int));changes=[]
    for src,w in parent.items():
        x=int(w['status']=='first_correct_ontime');y=int(cand[src]['status']=='first_correct_ontime')
        words[src.split('/')[0]]+=[1,x,y];counts[w['speaker']]+=[1,x,y]
        if x!=y:changes.append(dict(source=src,parent=w['status'],selected=cand[src]['status']))
    v=np.stack(list(counts.values()));rng=np.random.default_rng(631)
    b=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
    ci=np.percentile(b[:,2]/b[:,0]*100,[2.5,97.5]).round(2).tolist();diff=np.percentile((b[:,2]-b[:,1])/b[:,0]*100,[2.5,97.5]).round(2).tolist()
    if changes:ev.write_csv(DOC/'changes.csv',changes)
    result=dict(lock=lock,ci95_pp=ci,diff_ci_pp=diff,gained=sum(z['selected']=='first_correct_ontime' for z in changes),lost=sum(z['parent']=='first_correct_ontime' for z in changes),words={k:a.tolist() for k,a in words.items()})
    ev.dump(DOC/'paired.json',result)
    lines=['# 220 步模型续训与独立录音验收','','固定 R4 十帧规则，半轮、一轮、两轮检查点仅按等量开发集首次正确数选点，平手取较低 P95。两组同种子、同样本、同预算；A 组沿用词尾分类、首错抑制和正确窗保护，B 组另为漏报类别增加启动与累计分差损失。训练均包含同词近门限正例。','','|折|模型|按时首次正确|首次报错|无报|词表外误触发|重复事件|词尾 P95 ms|','|---|---|---:|---:|---:|---:|---:|---:|']
    for fold,n,r in rows:lines.append(f"|{fold}|{n}|{r['first_correct_ontime']}/{r['targets']}|{r['first_wrong']}|{r['no_event']}|{r['oov_with_event']}/{r['oov_utterances']}|{r['duplicate_target_events']}|{r['latency_p95_ms']:.1f}|")
    lines+=['',f"主候选 {name}，聚类 95% 区间 {ci}%，相对 220 步的变化区间 {diff} 个百分点。挽回 {result['gained']}，损失 {result['lost']}。",'','|词|分母|220 步|候选|','|---|---:|---:|---:|']
    for k,a in sorted(words.items()):lines.append(f'|{k}|{a[0]}|{a[1]}|{a[2]}|')
    (DOC/'README.md').write_text('\n'.join(lines)+'\n',encoding='utf8')
def finite():
    name=ev.read(DOC/'lock.json')['main'];root=ROOT/'build/kws_causal_fe_v1'
    result=evaluate_finite(OUT/name/'candidate',root/'test_cache_r1/fixed_fe_features.npz',root/'data_index/official_test.json',OUT/'finite',split='official_test',baseline_dir=prev.BASE)
    ev.dump(DOC/'finite.json',dict(samples=result['samples'],correct=result['quality']['candidate']['correct'],binding=result['binding']['candidate']))
if __name__=='__main__':{'audit':audit,'report':report,'finite':finite}[sys.argv[1]]()
