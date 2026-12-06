"""Paired first-command acceptance and finite 12-class reference measurements."""
import sys
from pathlib import Path
from collections import Counter,defaultdict
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.expanded_firstword import ROOT,OUT,DOC,PARENT,ev,r4,f,sw,old,prev,r3
def finite():
    from tools.kws_quiet_candidate_export import evaluate_finite
    root=ROOT/'build/kws_causal_fe_v1'
    s=ev.read(DOC/'lock.json')['step']
    both={}
    for name,folder in [('baseline',PARENT),('candidate',OUT/str(s)/'candidate')]:
        r=evaluate_finite(folder,root/'test_cache_r1/fixed_fe_features.npz',root/'data_index/official_test.json',OUT/'finite'/name,split='official_test',baseline_dir=prev.BASE)
        both[name]=r
    ev.dump(DOC/'finite.json',dict(samples=both['baseline']['samples'],quality={k:r['quality']['candidate'] for k,r in both.items()},binding={k:r['binding']['candidate'] for k,r in both.items()}))
def report():
    step=ev.read(DOC/'lock.json')['step'];new=ev.read(DOC/f'holdout_{step}.json');base=ev.read(DOC/'holdout_parent.json')
    current=ev.read(OUT/'data/holdout_manifest.json')['cases']
    def keys(rows,prop):
        return {row[s+'_'+prop] for row in rows for s in 'ab' if row.get(s+'_'+prop)}
    training=ev.read(DOC/'training_sources.json')
    assert keys(current,'speaker').isdisjoint(r['speaker'] for r in training) and keys(current,'pcm_sha256').isdisjoint(r['pcm'] for r in training)
    for path,split in [(f.R5DATA,s) for s in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data',r4.OUT/'data')]:
        prior=ev.read(path/(split+'_manifest.json'))['cases']
        assert keys(current,'pcm_sha256').isdisjoint(keys(prior,'pcm_sha256'))
        assert keys(prior,'pcm_sha256').isdisjoint(r['pcm'] for r in training)
    def cases(name):
        return {r['source']:r for r in ev.read(DOC/f'holdout_{name}_delay_6_10_cases.json') if 'status' in r}
    a,b=cases('parent'),cases(step);assert a.keys()==b.keys()
    clusters=defaultdict(lambda:np.zeros(3,int));word=defaultdict(lambda:[0,0,0]);changes=[]
    for source,u in a.items():
        x=int(u['status']=='first_correct_ontime');y=int(b[source]['status']=='first_correct_ontime')
        clusters[u['speaker']]+=[1,x,y]
        w=word[source.split('/')[0]];w[0]+=1;w[1]+=x;w[2]+=y
        if x!=y:changes.append(dict(source=source,parent=u['status'],candidate=b[source]['status']))
    v=np.stack(list(clusters.values()));rng=np.random.default_rng(2915)
    totals=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
    ci=np.percentile(100*totals[:,2]/totals[:,0],[2.5,97.5]).round(2).tolist()
    diff=np.percentile(100*(totals[:,2]-totals[:,1])/totals[:,0],[2.5,97.5]).round(2).tolist()
    gain=sum(r['candidate']=='first_correct_ontime' for r in changes);loss=len(changes)-gain
    ev.dump(DOC/'paired.json',dict(ci=ci,difference_ci=diff,gains=gain,losses=loss,words=word))
    if changes:ev.write_csv(DOC/'changes.csv',changes)
    rows=[('开发 起点',next(r for r in ev.read(r4.DOC/'sweep.json') if r['rule']==['delay',6,10]))]
    rows += [(f'开发 +{s}',ev.read(DOC/f'dev_{s}.json')) for s in (100,300,600,220)]
    rows += [('独立 起点',base),(f'独立 +{step}',new)]
    rec=ev.read(DOC/f'train_{step}.json')
    lines=['# 扩充训练录音后的流式首次认对率','',f"从配对 +60 步整数权重和静音模板继续全网训练。新增可用录音 {len(training)} 条，来自 {len({r['speaker'] for r in training})} 名训练说话人；开发集锁定追加 {step} 步，该点训练已覆盖 {rec['unique']} 条不同录音。十词、每词 240 条的计划另含 300 条词表外人声；无可用唤醒训练窗的录音在收录前排除。训练模拟模板恢复，主分支监督正确词十帧平均分差、首个有利窗口前错词领先及词尾分类；220 步对照另外使用历史训练折的真实首次错误提交窗口。两个分支都从同一父模型起步，不含重复事件损失。整数部署回放沿用实际 FE、门控和跨词状态。",'',
    '|折和模型|首次按时正确|首报错词|无报|词尾 P50/P95 ms|词表外误触发段|重复事件|','|---|---:|---:|---:|---:|---:|---:|']
    for title,r in rows:lines.append(f"|{title}|{r['first_correct_ontime']}/{r['targets']}|{r['first_wrong']}|{r['no_event']}|{r['latency_p50_ms']:.0f}/{r['latency_p95_ms']:.0f}|{r['oov_with_event']}/{r['oov_utterances']}|{r['duplicate_target_events']}|")
    lines+=['',f"独立集按目标说话人聚类重采样，候选 95% 区间 {ci}%，变化区间 {diff} 个百分点；同录音挽回 {gain} 条，损失 {loss} 条。开发锁定后一次检验，独立新录音构造的会话在第二个词后保留 1.05 秒。",'','|词|条数|父模型首对|候选首对|','|---|---:|---:|---:|']
    for w,(n,x,y) in sorted(word.items()):lines.append(f'|{w}|{n}|{x}|{y}|')
    finite_result=ev.read(DOC/'finite.json')['quality']
    lines+=['',f"本地 v0.01 官方单段 12 类整数 Top-1：父模型 {finite_result['baseline']['correct']}/3081，候选 {finite_result['candidate']['correct']}/3081。该表与新集流式首报分别计分。",'','[公开基准及可比性](benchmarks.md)']
    (DOC/'README.md').write_text('\n'.join(lines)+'\n',encoding='utf8')
if __name__=='__main__':
    if sys.argv[1]=='finite':finite()
    else:report()
