"""Per-word, paired and duplicate-action audit of the locked continuation."""
import csv
from collections import defaultdict
from pathlib import Path
import sys
import numpy as np
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research.continue_vq01_three27 import DOC,OUT,STAGES,ev,f,sw,old


def keyed(name):
    with (DOC/f'holdout_{name}_cases.csv').open(encoding='utf-8-sig') as fp:
        return {(r['id'],r['side']):r for r in csv.DictReader(fp)}


def report():
    lock=ev.read(DOC/'lock.json');name=lock['chosen']['model']
    before,middle,after=[keyed(n) for n in ('vq01','parent',name)]
    assert before.keys()==after.keys()==middle.keys()
    delta=defaultdict(lambda:[0,0]); words=defaultdict(lambda:np.zeros(8,dtype=int))
    once=[0,0,0]; changes=[]
    for key,a in before.items():
        b,c=middle[key],after[key]
        assert a['source']==b['source']==c['source']
        ids=[int(r['status']=='first_correct_ontime') for r in (a,b,c)]
        x,y,z=ids
        for j,r in enumerate((a,b,c)):once[j]+=int(ids[j] and int(r['events'])==1)
        w=a['source'].split('/')[0]
        words[w]+=[1,x,y,z,int(z>x),int(z<x),int(z>y),int(z<y)]
        delta[a['speaker']][0]+=z-x;delta[a['speaker']][1]+=1
        if len(set(ids))>1:changes.append(dict(id=key[0],side=key[1],source=a['source'],vq01=a['status'],parent=b['status'],chosen=c['status']))
    v=np.array(list(delta.values()));rng=np.random.default_rng(2722)
    draws=v[rng.integers(len(v),size=(5000,len(v)))].sum(1)
    ci=np.percentile(100*draws[:,0]/draws[:,1],[2.5,97.5]).tolist()
    samples=ev.read(OUT/'data/holdout_manifest.json')['cases']
    def props(rows,k):
        return {r[s+'_'+k] for r in rows for s in ('a','b') if s+'_'+k in r}
    for d,s in [(f.R5DATA,k) for k in ('train','dev','holdout')]+[(p,'holdout') for p in (sw.OUT/'data',f.OUTPUT/'data',ROOT/'build/vq01_three27_tune_r1/data')]:
        prior=ev.read(d/(s+'_manifest.json'))['cases']
        assert props(samples,'pcm_sha256').isdisjoint(props(prior,'pcm_sha256'))
        if s in ('train','dev'): assert props(samples,'speaker').isdisjoint(props(prior,'speaker'))
    fields=('n','vq01','parent','selected','gain_vq01','loss_vq01','gain_parent','loss_parent')
    table=[dict(word=k,**dict(zip(fields,map(int,n)))) for k,n in sorted(words.items())]
    ev.write_csv(DOC/'words.csv',table);ev.write_csv(DOC/'changed.csv',changes)
    ev.dump(DOC/'paired.json',dict(once=once,ci95_pp=ci,words=table,target_speakers=len(v)))
    rows=[('开发：原始 VQ01',lock['baseline']),('开发：起点 120',ev.read(ROOT/'docs/verification/vq01_three27_tune_r1/dev_120.json'))]
    rows += [('开发：'+('召回组' if s in (180,360) else '原组')+'追加 '+str(s),ev.read(DOC/f'dev_{s}.json')) for s in (*STAGES,180,360)]
    rows += [('独立验证：'+label,ev.read(DOC/f'holdout_{n}.json')) for n,label in [('vq01','原始 VQ01'),('parent','起点 120'),(name,'追加 '+name)]]
    diff=100*(sum(r['selected']-r['vq01'] for r in table))/len(after)
    text=['# 三帧/27 全网及静音模板续训','',
          f'开发集锁定追加 {name} 步。独立新录音相对原始 VQ01 的总体按时首次认对率变化 {diff:+.2f} 个百分点，按目标说话人聚类重采样的 95% 区间为 [{ci[0]:.2f}, {ci[1]:.2f}]。10 个百分点目标按整体验证点估计判定：'+('达到。' if diff>=10 else '未达到。'),'',
          '| 数据及候选 | 按时首对 | 首错 | 无上报 | 迟到首对 | OOV 有报段 | 全负误动作 | 重复事件 | 词尾 P50/P95 ms |','|---|---:|---:|---:|---:|---:|---:|---:|---:|']
    for label,r in rows:
        text.append(f"|{label}|{r['first_correct_ontime']}/{r['targets']}|{r['first_wrong']}|{r['no_event']}|{r['first_correct_late']}|{r['oov_with_event']}/{r['oov_utterances']}|{r['negative_events']}|{r['duplicate_target_events']}|{float(r['latency_p50_ms']):.1f}/{float(r['latency_p95_ms']):.1f}|")
    text+=['',f"一次命令只执行一次且按时认对：原始 VQ01、120 步起点、选中模型分别为 {once[0]}、{once[1]}、{once[2]}，分母均为 {len(after)}。全负曝光 {rows[-1][1]['negative_seconds']/60:.2f} 分钟；属于构造会话。时延按首报正确样本计算，负数表示在估计词尾前已确认。",'',
           '|词|条数|原始 VQ01 对|起点对|续训对|相对原始挽回/损失|相对起点挽回/损失|','|---|---:|---:|---:|---:|---:|---:|']
    for r in table:
        text.append('|{word}|{n}|{vq01}|{parent}|{selected}|{gain_vq01}/{loss_vq01}|{gain_parent}/{loss_parent}|'.format(**r))
    text+=['','对错沿用“首次提交且不晚于词尾后 500 ms”。各折排除相同源 PCM，训练和开发说话人与新集不重合。历史留出说话人可能以不同录音出现。新集不是设备录音，背景使用相同类型的合成稳态噪声。','',
           '[预登记协议](protocol.md) · [训练折自然错例统计](mining.json) · [补充错例](stress.json) · [每条翻转录音](changed.csv) · [版本记录](../../versioning/versions/vq01-three27-tune-r2.md)']
    train=ev.read(DOC/f'train_{name}.json')
    text+=['','### 训练覆盖与判定','',
           f"初始化继承 120 步整数模型和模板，重新初始化 Adam。选中检查点又更新 {name} 次，累计 {120+int(name)} 步，训练 {train['learned_layers']} 个卷积参数层；模板相对起点改变 {train['changed_template']}/40 个码值。分层依据起点模型在训练折的真实首个提交事件。自然可训练真实首错共 6 个，覆盖 4 词；另用训练折录音合成 60 个短间隔干扰首错，每词 6 个。补充样本不计入测试。各格为选中检查点实际训练次数/不同片段数。",'',
           '|词|自然漏报或迟到|自然原正确|自然首错|补充首错|','|---|---:|---:|---:|---:|']
    from tools.kws_clean_dataset import LABELS
    for w in sorted(words):
        cells=[]
        for status in ('no_event','first_correct_ontime','first_wrong','stress_wrong'):
            e=train['exposures'].get(str((LABELS[w],status)),dict(draws=0,unique=0))
            cells.append(f"{e['draws']}/{e['unique']}")
        text.append('|'+w+'|'+'|'.join(cells)+'|')
    text+=['','R5 训练折共 1,105 个目标，1,102 个有可用于三帧训练的连续有效片段。其他 3 个未被用于该损失；独立验证仍将所有目标计入分母。']
    neg=rows[-1][1];base=rows[-3][1]
    text+=['',f"目标首错变化 {neg['first_wrong']-base['first_wrong']:+d}；全负误动作变化 {neg['negative_events']-base['negative_events']:+d}；OOV 触发段变化 {neg['oov_with_event']-base['oov_with_event']:+d}；重复动作变化 {neg['duplicate_target_events']-base['duplicate_target_events']:+d}。重复事件统计同一目标窗内再次出现的同词提交，不能与目标首错数相加。"]
    official=ev.read(DOC/'finite.json')['quality']
    alt=lock['efficacy']['model']
    if alt!=name:
        u=ev.read(DOC/f'holdout_{alt}.json')
        extra=keyed(alt)
        extra_words=[]
        for w in sorted(words):
            pairs=[(int(a['status']=='first_correct_ontime'),int(extra[k]['status']=='first_correct_ontime')) for k,a in before.items() if a['source'].split('/')[0]==w]
            extra_words.append(dict(word=w,n=len(pairs),correct=sum(b for a,b in pairs),gained=sum(b>a for a,b in pairs),lost=sum(b<a for a,b in pairs)))
        ev.write_csv(DOC/'efficacy_words.csv',extra_words)
        single=sum(r['status']=='first_correct_ontime' and int(r['events'])==1 for r in extra.values())
        text+=['',f'偏召回模型仅上报一次且按时认对 {single}/{len(extra)} 条。']
        text+=['',f"开发首次正确优先的诊断点为追加 {alt} 步。相同新集按时首对 {u['first_correct_ontime']}/{u['targets']}，首错 {u['first_wrong']}，无动作 {u['no_event']}，OOV 有报 {u['oov_with_event']}/{u['oov_utterances']}，全负事件 {u['negative_events']}，重复 {u['duplicate_target_events']}，词尾 P50/P95 为 {u['latency_p50_ms']:.1f}/{u['latency_p95_ms']:.1f} ms。见[诊断点逐词得失](efficacy_words.csv)。"]
    text+=['',f"原始官方单段分类正确 {official['baseline']['correct']}/3081；续训候选 {official['candidate']['correct']}/3081。该项只取整段分类，不含三帧事件。"]
    text+=['','本轮两个锁定候选都未达到净增 40 条的目标，继续保留 VQ01 作为部署基线。下一轮固定三帧/27，从训练折挖掘尚未提交的真词、重复提交的第二个窗口和越过门限的词表外片段。对首次正确提交之前和之后使用不同的监督，并另封新录音检验。']
    (DOC/'README.md').write_text('\n'.join(text)+'\n',encoding='utf-8')
    print(text[2],once)

def check_and_finite():
    import torch
    from tools.kws_quiet_candidate_export import CandidateSilenceEvaluator,evaluate_finite
    from scripts.research.check_kws_quiet_r3_wake import restore_oracle_snapshot
    from scripts.research.continue_vq01_three27 import fixed_mask,BASE
    torch.set_num_threads(1)
    selected=ev.read(DOC/'lock.json')['chosen']
    folder=OUT/selected['model']/'candidate'
    engine=CandidateSilenceEvaluator(folder,expected_image_sha256=selected['image'])
    fold,rows,_=f.frames.read_fold(OUT/'data','holdout')
    for i,row in enumerate(rows):
        n=fold['lengths'][i];x=fold['features'][i,:,:n]
        active=fixed_mask(x.sum(0,dtype=np.int16),-2200,-2240)
        wake=f.frames.b_wake_index(row,fold['times'][:n],active) if row['b_label']>=2 else None
        if wake is None:continue
        quiet=np.array(engine.template['fe_quiet_feature'],dtype=np.int8)
        reference=engine.evaluate(x,active,strategy='template',template_feature=quiet)
        machine=engine.new_packed()
        restore_oracle_snapshot(machine,folder/'stream/quiet_template/snapshot.npz')
        count=0
        for t in range(wake,min(n,wake+120)):
            if not active[t]:break
            assert reference['valid'][t]
            np.testing.assert_array_equal(machine.push(x[:,t]).logits,reference['logits'][:,t])
            count+=12
        assert count
        ev.dump(DOC/'packed.json',dict(scores=count,id=row['id'],image=selected['image']))
        break
    else:raise ValueError('Missing restore check')
    path=ROOT/'build/kws_causal_fe_v1'
    result=evaluate_finite(folder,path/'test_cache_r1/fixed_fe_features.npz',path/'data_index/official_test.json',OUT/'finite',split='official_test',baseline_dir=BASE)
    ev.dump(DOC/'finite.json',{k:result[k] for k in ('quality','binding','samples','original_correct_candidate_wrong','original_wrong_candidate_correct')})

if __name__=='__main__':
    if len(sys.argv)>1 and sys.argv[1]=='check':check_and_finite()
    else:report()
