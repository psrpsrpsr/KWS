"""Make a paired audit of first-command gains and losses after development selection."""
import csv
from collections import Counter,defaultdict
from pathlib import Path
import sys
import numpy as np

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research.finetune_vq01_three27 import DOC,OUT,ev,sw,f


def source_values(rows,key):
    return {r[s+'_'+key] for r in rows for s in ('a','b') if s+'_'+key in r}


def read_cases(model):
    with (DOC/f'holdout_{model}_cases.csv').open(encoding='utf-8-sig') as stream:
        return {(r['id'],r['side']):r for r in csv.DictReader(stream)}


if __name__=='__main__':
    selection=ev.read(DOC/'lock.json')
    name=selection['chosen']['model']
    rows=ev.read(OUT/'data/holdout_manifest.json')['cases']
    src=source_values(rows,'pcm_sha256')
    speakers=source_values(rows,'speaker')
    assert len(src)==750
    for path in [f.R5DATA/(s+'_manifest.json') for s in ('train','dev','holdout')]+[
        f.OUTPUT/'data/holdout_manifest.json',sw.OUT/'data/holdout_manifest.json']:
        prior=ev.read(path)['cases']
        assert src.isdisjoint(source_values(prior,'pcm_sha256'))
        if path.name in ('train_manifest.json','dev_manifest.json'):
            assert speakers.isdisjoint(source_values(prior,'speaker'))
    old,new=read_cases('vq01'),read_cases(name)
    assert old.keys()==new.keys()
    counts=Counter(); byword=defaultdict(Counter); bysp=defaultdict(lambda:[0,0])
    for key,a in old.items():
        b=new[key];assert a['source']==b['source']
        x,y=[int(r['status']=='first_correct_ontime') for r in (a,b)]
        counts[x,y]+=1;byword[a['source'].split('/')[0]][x,y]+=1
        bysp[a['speaker']][0]+=y-x;bysp[a['speaker']][1]+=1
    v=np.array(list(bysp.values()));rng=np.random.default_rng(27)
    boot=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
    evidence=dict(new_recordings=len(src),speakers=len(speakers),target_speakers=len(v),
                  gained=counts[0,1],lost=counts[1,0],paired_pp95=np.percentile(100*boot[:,0]/boot[:,1],[2.5,97.5]).tolist(),
                  by_word={k:dict(gain=z[0,1],loss=z[1,0]) for k,z in byword.items()})
    ev.dump(DOC/'paired.json',evidence)
    metrics=[selection['baseline'],ev.read(DOC/'dev_120.json'),ev.read(DOC/'dev_240.json'),
             ev.read(DOC/'holdout_vq01.json'),ev.read(DOC/f'holdout_{name}.json')]
    report=['# VQ01 三帧/27 首轮微调结果','',
            '后续固定以 VQ01＋三帧/27 对照。第一轮从 VQ01 开始，对全网和静音模板联合优化；所有候选按同一整数门限和词尾 500 ms 时限评分。120 步和 240 步都使开发集误触发超过基线，锁定超额较小的 120 步作诊断，保留 VQ01 作为基准。','',
            '|数据／模型|按时首次正确|首次错词|无上报|首次正确但迟到|受影响 OOV 段|全负误动作|确认延迟 P50/P95 ms|',
            '|---|---:|---:|---:|---:|---:|---:|---:|']
    for label,m in zip(('开发 VQ01','开发 120 步','开发 240 步','新验证 VQ01','新验证 '+name+' 步'),metrics):
        report.append(f"|{label}|{m['first_correct_ontime']}/{m['targets']}|{m['first_wrong']}|{m['no_event']}|{m['first_correct_late']}|{m['oov_with_event']}/{m['oov_utterances']}|{m['negative_events']}|{float(m['latency_p50_ms']):.1f}/{float(m['latency_p95_ms']):.1f}|")
    lo,hi=evidence['paired_pp95']
    report+=['',f"同一验证录音的逐例配对中，120 步模型新认对 {counts[0,1]} 条、丢失原本正确的 {counts[1,0]} 条。按目标说话人聚类重采样的成功率差 95% 区间为 [{lo:.2f}, {hi:.2f}] 个百分点。",
             '',f"新测试有 {len(rows)} 个连续会话、{len(speakers)} 名说话人、{len(src)} 条互异源语音，与此前各折及门限细扫没有相同源 PCM。说话人与训练和开发隔离，容许较早留出说话人贡献不同录音。十个目标各 25 条，词表外 500 段，全负曝光 {metrics[-1]['negative_seconds']/60:.2f} 分钟。条件为无外加噪声及 +24/+36 dB 数字稳态背景；时间来自软件帧可用时钟，词尾来自干净源录音能量估计。P50/P95 仅对首报正确的样本统计。",'',
             '目标在训练中需要一段真词连续占优，OOV 则惩罚最易触发的三帧。开发集从 120 增到 240 步只多认对 2 条，负集误动作却从 5 增至 10。优先在训练折挖出会连续报词的 OOV 硬负例，同时保留原本会按时认对的短词；沿用同一开发选点约束。新测试录音保留作复核。']
    exactly=[sum(t['status']=='first_correct_ontime' and int(t['events'])==1 for t in rec.values())
             for rec in (old,new)]
    report+=['',f"新集若要求按时首报正确且全窗恰好只提交一次，成功数为 {exactly[0]}→{exactly[1]}/250。额外目标事件为 {metrics[-2]['extra_target_events']}→{metrics[-1]['extra_target_events']}。因此把首报收益映射为一次且仅一次的设备动作时，还要计入重复提交。"]
    finite=ev.read(OUT/'finite/report.json')
    assert finite['status']=='PASS' and finite['binding']['candidate']['image_sha256']==metrics[-1]['image']
    ev.dump(DOC/'finite.json',{k:finite[k] for k in ('samples','binding','original_correct_candidate_wrong','original_wrong_candidate_correct','logits_sha256')})
    q=finite['quality']
    report+=['',f"固定前端官方 {finite['samples']} 条单段的 Top-1 从 VQ01 的 {q['baseline']['correct']}（{q['baseline']['accuracy']:.2%}）到候选的 {q['candidate']['correct']}（{q['candidate']['accuracy']:.2%}）。优化器只用训练折和校准单段，官方测试与新连续录音都在开发锁定后评分。",'',
             '[训练与选型协议](protocol.md) · [按词配对变化](paired.json) · [复现说明](../../versioning/versions/vq01-three27-tune-r1.md)']
    (DOC/'README.md').write_text('\n'.join(report)+'\n',encoding='utf-8')
    print(evidence)
