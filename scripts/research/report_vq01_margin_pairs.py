"""Compute paired transitions for target and OOV recordings in the sealed holdout."""
import csv
from pathlib import Path
from collections import Counter
import sys
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.train_vq01_margin_pairs import DOC,OUT,ev,f,prev,sw,old,STEPS
def records(name):
    with (DOC/f'holdout_{name}_cases.csv').open(encoding='utf-8-sig') as fp:
        return {(r['id'],r['side']):r for r in csv.DictReader(fp)}
def main():
    lock=ev.read(DOC/'lock.json');step=str(lock['step'])
    refs=records('parent');cand=records(step)
    assert refs.keys()==cand.keys()
    data=ev.read(OUT/'data/holdout_manifest.json')['cases']
    def props(rows,key):
        return {r[s+'_'+key] for r in rows for s in ('a','b') if r.get(s+'_'+key)}
    for path,split in [(f.R5DATA,k) for k in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data')]:
        prior=ev.read(path/(split+'_manifest.json'))['cases']
        assert props(data,'pcm_sha256').isdisjoint(props(prior,'pcm_sha256'))
        if split in ('train','dev'):assert props(data,'speaker').isdisjoint(props(prior,'speaker'))
    counts=Counter(); swaps=[]
    speakers={r['id']:r for r in data}
    clusters={}
    for key,a in refs.items():
        b=cand[key];assert a['source']==b['source']
        if a['status']=='oov':
            p,q=[int(z['events'])>0 for z in (a,b)]
            counts['oov_new']+=q and not p;counts['oov_removed']+=p and not q
        else:
            p,q=[z['status']=='first_correct_ontime' for z in (a,b)]
            counts['rescued']+=q and not p;counts['lost']+=p and not q
            if a['status']=='no_event':
                counts['misses']+=1;counts['miss_to_correct']+=q
                if 1<=int(a['peak'])<=26:
                    counts['weak_misses']+=1;counts['weak_to_correct']+=q
        speaker=speakers[key[0]][key[1]+'_speaker']
        group=clusters.setdefault(speaker,np.zeros(4,dtype=int))
        col=2 if a['status']=='oov' else 0
        group[col]+=int(q)-int(p);group[col+1]+=1
        if a['status']!=b['status'] or (a['status']=='oov' and p!=q):
            swaps.append(dict(id=key[0],side=key[1],source=a['source'],parent_status=a['status'],candidate_status=b['status'],parent_events=a['events'],candidate_events=b['events'],parent_peak=a['peak']))
    v=np.array(list(clusters.values()));rng=np.random.default_rng(2733)
    totals=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
    intervals=[np.percentile(100*totals[:,i]/totals[:,i+1],[2.5,97.5]).round(2).tolist() for i in (0,2)]
    ev.write_csv(DOC/'changes.csv',swaps);ev.dump(DOC/'paired.json',dict(counts,ci95_target_pp=intervals[0],ci95_oov_pp=intervals[1]))
    pool=ev.read(OUT/'pool.json');neg=[e for e in pool if e['kind']=='negative']
    tr=Counter(e['kind'] for e in pool)
    parent=ev.read(DOC/'holdout_parent.json');new=ev.read(DOC/f'holdout_{step}.json')
    dev=ev.read(prev.DOC/'dev_360.json')
    with (DOC/f'pairs_{step}.csv').open(encoding='utf-8-sig') as fp: pairs=list(csv.DictReader(fp))
    lines=['# 真词低分差与同类词表外录音配对微调','',
        f"父模型为 R2 偏召回追加 360 步。从其整数权重与静音恢复模板重新初始化 Adam，全网继续更新。训练折找到 {tr['miss']} 个可训练低分差漏报片段、{tr['anchor']} 个已认对片段，以及 {len(neg)} 个最强关键词三帧分差至少 12 分的词表外片段。配对按相同关键词匹配，交替抽取实际触发和接近门限的负例。选中模型实际见过 {len(set(p['target'] for p in pairs))} 条不同的漏报录音和 {len(set(p['negative'] for p in pairs))} 条不同的负例录音。",'',
        '软件规则固定为三帧/27，同词冷却 500 ms，确认时限为词尾后 500 ms。开发集先最小化超出父模型的词表外误报段数，再最大化按时首对。独立集排除了此前各折的录音 PCM 以及训练、开发说话人，使用合成背景。','',
        '|数据与模型|按时首对|无上报|首错|OOV 有报段|全负误动作|重复|词尾 P95 ms|','|---|---:|---:|---:|---:|---:|---:|---:|']
    for label,r in [('开发 父模型',dev)]+[(f'开发 +{s}',ev.read(DOC/f'dev_{s}.json')) for s in STEPS]+[('新录音 父模型',parent),(f'新录音 +{step}',new)]:
        lines.append(f"|{label}|{r['first_correct_ontime']}/{r['targets']}|{r['no_event']}|{r['first_wrong']}|{r['oov_with_event']}/{r['oov_utterances']}|{r['negative_events']}|{r['duplicate_target_events']}|{r['latency_p95_ms']:.1f}|")
    lines+=['',f"同录音逐条比较，父模型无报的 {counts['misses']} 条中挽回 {counts['miss_to_correct']} 条。低分差子集挽回 {counts['weak_to_correct']}/{counts['weak_misses']}。全部目标由失败变按时正确 {counts['rescued']} 条，由按时正确变失败 {counts['lost']} 条。词表外新误报 {counts['oov_new']} 段，消除 {counts['oov_removed']} 段。",'','[逐条变化](changes.csv)']
    lines+=['',f'按说话人聚类成对重采样 5,000 次，按时首对率变化与 OOV 误报段率变化的 95% 区间（百分点）分别为 {intervals[0]}、{intervals[1]}。']
    (DOC/'README.md').write_text('\n'.join(lines)+'\n',encoding='utf8')
    print(dict(counts))
if __name__=='__main__':main()
