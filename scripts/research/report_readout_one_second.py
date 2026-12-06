"""Produce the per-recording one-second acceptance report from locked results."""
from pathlib import Path
import sys
from collections import Counter,defaultdict
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
from scripts.research.readout_one_second import DOC,OUT,ev,f,r3,prev,sw,old,rank,cached,decode
def main():
    lock=ev.read(DOC/'lock.json');main=lock['main'];tuned=lock['tuned'];preferred=lock['preferred']
    sweep=ev.read(DOC/'sweep.json')
    sources=ev.read(OUT/'data/holdout_manifest.json')['cases']
    def values(rows,prop):
        return {row[s+'_'+prop] for row in rows for s in ('a','b') if row.get(s+'_'+prop)}
    for path,split in [(f.R5DATA,k) for k in ('train','dev','holdout')]+[(d,'holdout') for d in (f.OUTPUT/'data',sw.OUT/'data',old.OUT/'data',prev.OUT/'data',r3.OUT/'data')]:
        history=ev.read(path/(split+'_manifest.json'))['cases']
        assert values(sources,'pcm_sha256').isdisjoint(values(history,'pcm_sha256'))
        if split in ('train','dev'):assert values(sources,'speaker').isdisjoint(values(history,'speaker'))
    results={name:next(r for r in ev.read(DOC/f'holdout_{name}.json') if r['rule']==main) for name in ('parent',tuned)}
    d=ev.read(DOC/'phases.json')
    lines=['# 词尾后一秒内首次正确与单次响应','',
           '开发集来自 R5 Speech Commands 流式构造会话，65 人；135 个词表外词接目标词、45 个双目标词、70 个双词表外、12 个纯背景。225 个目标按 on/off/up/go/stop/no/right/down/yes/left 分布为 45/44/20/20/18/17/16/15/15/15。各段间隔 1.05–2.55 秒，安静或标称 +24/+36 dB。开发集用于选择，后续新录音使用逐词等量设计。','',
           '|开发集时间段|有有效帧的命令|至少一帧真词严格第一|有效帧中真词严格第一|','|---|---:|---:|---:|']
    for i,title in enumerate(('词内前 1/3','词内中 1/3','词内后 1/3','词尾后 0–250 ms','250–500 ms','500–1000 ms')):
        q=d[str(i)];lines.append(f"|{title}|{q['available']}/225|{q['any']}/225|{q['correct_frames']/q['frames']:.1%}|")
    lines+=['','时间段分析根据已知语音活动标注离线分段，计分使用整条会话连续在线解码。每 10 ms 一帧。延迟确认在某关键词单帧严格领先至少 3 分后收集连续有效帧。如果累计第一是关键词并达到平均分差门限则提交，随后连续 15 帧没有候选才允许下一次提交。当中没有使用标注词尾。','',
            '|数据、模型和规则|按时首对|按时首对且只报一次|词表外触发段|全负动作|无上报/首错|词尾 P50/P95 ms|起音 P50/P95 ms|词尾后超 500 ms 才认对|','|---|---:|---:|---:|---:|---:|---:|---:|---:|']
    devs=[r for r in sweep if r['rule'] in (['three',27,3],['three',10,3],main,lock['budget'])]
    devs.append(min((r for r in sweep if r['rule'][0]=='sum'),key=rank))
    shown=[('开发 +60',r) for r in devs]+[(f'开发 再训 {s}',ev.read(DOC/f'dev_{s}.json')) for s in (60,180)]
    for name in ('parent',tuned):
        shown.extend((f'独立 {name}',r) for r in ev.read(DOC/f'holdout_{name}.json'))
    for title,r in shown:
        lines.append(f"|{title} {'/'.join(map(str,r['rule']))}|{r['first_correct_ontime']}/{r['targets']}|{r['once']}/{r['targets']}|{r['oov_with_event']}/{r['oov_utterances']}|{r['negative_events']}|{r['no_event']}/{r['first_wrong']}|{r['latency_p50_ms']:.0f}/{r['latency_p95_ms']:.0f}|{r['onset_p50']:.0f}/{r['onset_p95']:.0f}|{r['after500']}|")
    stats={}
    for name in ('parent',tuned):
        cases=ev.read(DOC/f"holdout_{name}_{main[0]}_{main[1]}_{main[2]}_cases.json")
        byid=defaultdict(list);speakers=defaultdict(list)
        for c in cases:
            byid[c['id']].append(c)
            if 'status' in c:speakers[c['speaker']].append(c['status']=='first_correct_ontime')
        v=np.array([(sum(a),len(a)) for a in speakers.values()]);rng=np.random.default_rng(2911)
        sampled=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
        ci=np.percentile(100*sampled[:,0]/sampled[:,1],[2.5,97.5]).round(2).tolist()
        groups=defaultdict(Counter); words=defaultdict(Counter)
        z,_=cached('holdout',name)
        for i,row in enumerate(sources):
            if row['kind']!='keywords':continue
            cs=byid[row['id']];targets=[c for c in cs if 'status' in c]
            key='single' if len(targets)==1 else ('same' if row['a_label']==row['b_label'] else 'different')
            perfect=all(c['status']=='first_correct_ontime' and c['events']==1 for c in targets)
            perfect &= all(c['events']==0 for c in cs if 'status' not in c)
            n=z['lengths'][i]
            perfect &= len(decode(z['scores'][i,:n],z['valid'][i,:n],z['times'][:n],main))==len(targets)
            groups[key]['total']+=1;groups[key]['clean_windows']+=int(perfect)
            for c in targets:
                w=c['source'].split('/')[0];words[w]['n']+=1;words[w]['correct']+=int(c['status']=='first_correct_ontime')
        stats[name]=dict(groups=dict(groups),ci=ci,words=dict(words))
    ev.dump(DOC/'groups.json',stats)
    g=stats[preferred];r=results[preferred]
    lines+=['',f"开发集预选模型 {preferred}，独立集首对率 {r['first_correct_ontime']/r['targets']:.2%}，按目标说话人聚类的 95% 区间为 {g['ci']}%。单命令前置词表外段不误触且命令窗口恰好正确一次、双同词分别正确一次、双异词分别正确一次的会话数依次为 "+'、'.join(f"{g['groups'][k]['clean_windows']}/{g['groups'][k]['total']}" for k in ('single','same','different'))+'。上述严格会话指标同时排除整条会话内全部额外动作。','',
            '开发选型按首次正确、恰好正确一次、词表外误报、确认延迟依次排序。低误报预算同时限制词表外有报段与全负动作不超过三帧/27。候选来自 28 个设置。留出集为独立源录音与合成背景，更多真实设备环境需要另行验证。']
    (DOC/'README.md').write_text('\n'.join(lines)+'\n',encoding='utf8')
if __name__=='__main__':main()
