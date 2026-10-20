"""Only full-causal seeds 1/2, fixed data/evaluation RNG, automatic accuracy summary."""
import ctypes,hashlib,json,math,statistics,subprocess,sys,traceback
from pathlib import Path

HERE=Path(__file__).parent
ROOT=Path('E:/bcresnet_runtime/runs')
def read(p):return json.loads(p.read_text(encoding='utf-8-sig'))
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def write(p,value):
    tmp=p.with_suffix('.tmp');tmp.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n',encoding='utf-8');tmp.replace(p)
def collect():
    results=[]
    base=read(ROOT/'gscv2_causal_full_seed0/config.json')
    for seed in [0,1,2]:
        run=ROOT/f'gscv2_causal_full_seed{seed}'
        if not (run/'status.json').exists() or read(run/'status.json')['state']!='complete':continue
        config=read(run/'config.json')
        assert config['causal_level']==5 and config['epochs']==200 and config['batch_size']==100
        assert config['data_index_sha256']==base['data_index_sha256']
        assert config['source_sha256']==base['source_sha256']
        assert config['causal_source_sha256']==base['causal_source_sha256']
        metrics=[json.loads(s) for s in (run/'metrics.jsonl').read_text().splitlines()]
        assert [r['epoch'] for r in metrics]==list(range(1,201))
        chosen=read(run/'final_test.json')['best'];test=chosen['test']
        assert chosen['epoch']==max(metrics,key=lambda r:r['validation']['accuracy_pct'])['epoch']
        assert sha(run/'best.pth')==chosen['checkpoint_sha256']
        assert test['samples']==4890 and sum(map(sum,test['confusion_matrix']))==4890
        assert sum(test['confusion_matrix'][i][i] for i in range(12))==test['correct']
        results.append(dict(seed=seed,run=str(run),**chosen))
    values=[r['test']['accuracy_pct'] for r in results]
    summary=dict(state='complete' if len(results)==3 else 'partial',scope='full-causal FP32; fixed v2 indexes and eval RNG; validation-selected best only',results=results)
    if len(values)==3:
        summary.update(mean_accuracy_pct=statistics.mean(values),sample_std_pp=statistics.stdev(values),standard_error_pp=statistics.stdev(values)/math.sqrt(3))
    write(HERE/'summary.json',summary)
    lines=['# 全因果模型三种子准确率','','FP32；200轮/seed，固定v2数据索引与评估RNG；按验证集选best后测试，不按测试选择权重。','','| seed | best轮次 | 测试正确数 | 测试准确率 |','|---|---|---|---|']
    lines += [f"| {r['seed']} | {r['epoch']} | {r['test']['correct']}/4890 | {r['test']['accuracy_pct']:.6f}% |" for r in results]
    if len(values)==3:lines += ['',f"均值 ± 标准误：{summary['mean_accuracy_pct']:.6f}% ± {summary['standard_error_pp']:.6f} 个百分点（n=3，样本标准差/√3）。"]
    else:lines+=['','尚未三种子完成，不报告跨seed标准误。']
    (HERE/'RESULTS.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')

def execute(seed,mode):
    run=ROOT/(f'gscv2_causal_full_seed{seed}' if mode=='train' else f'gscv2_causal_full_seed{seed}_multiseed_smoke')
    write(HERE/'status.json',dict(state=mode,seed=seed,run=str(run)))
    command=[sys.executable,'-u','-B',str(HERE/'full_multiseed_worker.py'),'--causal-level','5','--mode',mode,'--seed',str(seed),'--data-seed','0','--evaluation-seed','0','--epochs','200','--batch-size','100','--run-dir',str(run)]
    with (HERE/f'seed{seed}_{mode}.stdout.log').open('x',encoding='utf-8') as out,(HERE/f'seed{seed}_{mode}.stderr.log').open('x',encoding='utf-8') as err:
        subprocess.run(command,stdout=out,stderr=err,check=True)
    expected='complete' if mode=='train' else 'smoke_complete'
    if read(run/'status.json')['state']!=expected:raise RuntimeError(f'Run stopped: {run}')
    return run

def main():
    ctypes.windll.kernel32.SetThreadExecutionState(0x80000001)
    try:
        assert read(HERE/'causal_performance_report.json')['result']=='PASS'
        assert sha(HERE/'causal_bcresnet.py')==read(ROOT/'gscv2_causal_full_seed0/config.json')['causal_source_sha256']
        collect()
        for seed in [1,2]:
            run=execute(seed,'smoke')
            assert read(run/'smoke_report.json')['result']=='PASS'
        for seed in [1,2]:
            if (HERE/'STOP_SEQUENCE').exists():
                write(HERE/'status.json',dict(state='stopped_before_next_run',next_seed=seed));return
            execute(seed,'train');collect()
        write(HERE/'status.json',dict(state='complete',completed_seeds=[0,1,2]))
    except Exception:
        write(HERE/'status.json',dict(state='failed',traceback=traceback.format_exc()));raise
    finally:ctypes.windll.kernel32.SetThreadExecutionState(0x80000000)

if __name__=='__main__':main()
