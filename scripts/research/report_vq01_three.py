"""Verify the three-frame readout against the historical reference, and report paired changes."""
import csv
import sys
from pathlib import Path

import numpy as np

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from scripts.research import sweep_vq01_three as sweep
from scripts.research.kws_silence_experiment import events

ev=sweep.ev
doc=sweep.DOC


def verify(split):
    if split=='fresh':
        ev.FRESH=sweep.OUT
    cases, z, _=ev.load_scores(split,'vq01')
    rows=list(csv.DictReader((doc/(split+'.csv')).open(encoding='utf-8-sig')))
    paired=[]
    for i,case in enumerate(cases):
        n=z['lengths'][i]
        times=z['times'][:n]
        payload=dict(logits=z['logits'][i,:,:n],valid=z['valid'][i,:n])
        prepared=ev.sc.prepare_session(case,times)
        by_margin=[]
        for r in rows:
            predicted=events(payload,times,margin=int(r['margin']))
            indexed=[(int(np.searchsorted(times,t)),k) for t,k in predicted]
            by_margin.append(ev.sc.score_prepared(prepared,indexed))
        paired.append(by_margin)
    baseline=None
    for j in reversed(range(len(rows))):
        observed=[case[j] for case in paired]
        metrics=ev.sc.summarize(observed)
        for k,value in metrics.items():
            assert np.isclose(float(rows[j][k]),value),(split,j,k)
        hits=np.array([t['status']=='first_correct_ontime' for s in observed for t in s['targets']])
        delays=np.array([t['first_end_ms'] if t['status']=='first_correct_ontime' else np.nan
                         for s in observed for t in s['targets']])
        if baseline is not None:
            old,old_delays=baseline
            rows[j]['recovered_vs_next_higher']=int((hits&~old).sum())
            rows[j]['lost_vs_next_higher']=int((~hits&old).sum())
            rows[j]['matched_latency_change_p50_ms']=float(np.median((delays-old_delays)[hits&old]))
        baseline=hits,delays
    ev.write_csv(doc/(split+'_paired.csv'),rows)
    return rows


if __name__=='__main__':
    dev,new=verify('dev'),verify('fresh')
    select=ev.read(doc/'selection.json')
    body=['# VQ01 连续三帧确认：4 至 32 逐档回放','',
          '开发集选点后锁定；以下逐档验证曲线用于描述实测取舍。主折中预算设为开发全负会话最多 2 次误动作，目标首错不超过 1%。另外报告 0、1、4 次预算。各预算先最大化词尾后 500 ms 内按时首次正确数，相同时依次比较全负误动作、首错、P95 及门限。所有门限仅改变每帧第一名领先第二名的最低整数分差。','',
          '开发：225 个目标，82 个全负会话，约 10.02 分钟。新验证：500 个目标（十词各 50）、1,000 段 OOV、250 个双 OOV 会话和 24 个纯背景会话。所有语音源文件与已用录音分离，新集 224 名说话人与训练、开发、上轮新增验证均无交叉；其中 222 人曾在更早 R5 留出中用其他录音出现。合成流在每个目标前安排一个 OOV，覆盖干净及固定稳态合成噪声条件，不能据以估计自然环境每日误动作。','',
          '正确以全部有意命令为分母；首错表示首个提交为别词，随后改正仍算首错。负误为全负会话内的事件数；OOV 为有事件的词表外语音段数，包含混合会话，两列有重叠。P50/P95 为首报正确者相对估计词尾的有符号软件延迟，负数表示在词尾前确认。增量均以同一验证集相邻更高一档为参照。','',
          '|门限|开发按时对 /225|开发首错/负误|验证按时对 /500|降一档新增对/丢失对|验证首错|验证负误（变化）|OOV 有报 /1000|无上报|迟到正确|词尾后 P50/P95 ms|',
          '|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|']
    points={int(r['margin']):r for r in new}
    summary=['## 开发选点迁移到新录音后的代价','',
             '开发集要求目标首次报错率 ≤1%。若坚持约 10 分钟开发负音频零事件，此区间无解。允许 1、2、4 次分别锁定 30、27、26，2 次是为研究折中而设的主预算。下列数字均在锁后读取。','']
    for t in (30,27,26):
        low,high=points[t],points[32]
        diff=lambda k:int(low[k])-int(high[k])
        summary.append(f"- **{t} 对比 32**：按时首报正确 {low['first_correct_ontime']}/500（{diff('first_correct_ontime'):+d}），目标首错 {low['first_wrong']}（{diff('first_wrong'):+d}），全负误动作 {low['negative_events']}（{diff('negative_events'):+d}），OOV 有报 {low['oov_with_event']}/1000（{diff('oov_with_event'):+d}）。首次正确 P95 {float(low['latency_p95_ms']):.1f} ms，相比 32 变化 {float(low['latency_p95_ms'])-float(high['latency_p95_ms']):+.1f} ms。")
    summary+=['','这些预算服务于实验选点。开发 82 个全负会话和新集 274 个全负会话曝光不同；比较两集的误触发可用事件数除以负音频时长。P95 的人群会随门限变化，配对 CSV 另列同一条录音在相邻两档均按时认对时的时延变化中位数。','']
    body[2:2]=summary
    for d,r in zip(reversed(dev),reversed(new)):
        body.append('|{}|{}|{}/{}|{}|{}/{}|{}|{}（{}）|{}|{}|{}|{:.1f}/{:.1f}|'.format(
            r['margin'],d['first_correct_ontime'],d['first_wrong'],d['negative_events'],r['first_correct_ontime'],
            r.get('recovered_vs_next_higher','—'),r.get('lost_vs_next_higher','—'),r['first_wrong'],
            r['negative_events'],r['delta_vs_next_higher_negative_events'] or '—',r['oov_with_event'],
            r['no_event'],r['first_correct_late'],float(r['latency_p50_ms']),float(r['latency_p95_ms'])))
    body+=['','全负曝光为 {:.2f} 分钟。29 档逐档与历史三帧参考实现重放一致。开发锁及原始分数 SHA 随结果保存。'.format(float(new[0]['negative_seconds'])/60),'',
           '[开发逐档数据](dev_paired.csv) · [新验证逐档数据](fresh_paired.csv) · [选点锁](lock.json)']
    body+=['','![新录音上各门限的正确响应、误报与软件时延](curve.png)']
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.font_manager import FontProperties
    font=Path('C:/Windows/Fonts/msyh.ttc')
    if font.exists():
        from matplotlib import font_manager
        font_manager.fontManager.addfont(font)
        plt.rcParams['font.family']=FontProperties(fname=font).get_name()
    fig,axes=plt.subplots(3,1,figsize=(8.5,7.4),sharex=True,layout='constrained')
    for ax,series,ylabel in zip(axes,[
            [('first_correct_ontime','按时首次认对')],
            [('negative_events','全负会话误动作'),('first_wrong','目标首报错词')],
            [('latency_p50_ms','P50'),('latency_p95_ms','P95')]],
            ['目标命令数 / 500','次数','词尾后确认延迟 (ms)']):
        for (key,label),color in zip(series,['#00766c','#b65323']):
            ax.plot(range(4,33),[float(row[key]) for row in new],label=label,color=color,marker='.',lw=1.8)
        ax.axvline(27,ls='--',color='#72787e',lw=1)
        ax.set_ylabel(ylabel)
        ax.legend(loc='best',frameon=False)
        ax.grid(alpha=.18)
    axes[0].set_title('VQ01 三帧确认 · 新验证录音（虚线为开发集主候选 27）')
    axes[-1].set_xlabel('每帧最低领先分差')
    axes[-1].set_xticks([4,8,12,16,20,24,26,27,30,32])
    fig.savefig(doc/'curve.png',dpi=155)
    plt.close(fig)
    (doc/'README.md').write_text('\n'.join(body)+'\n',encoding='utf-8')
