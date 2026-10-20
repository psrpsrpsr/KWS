"""Sequential two-candidate smoke/train/test; no test-based hyperparameter changes."""
import ctypes
import json
from pathlib import Path
import subprocess
import sys
import traceback

HERE=Path(__file__).parent
ROOT=Path('E:/bcresnet_runtime/runs')


def write(path,obj):
    temp=path.with_suffix('.tmp');temp.write_text(json.dumps(obj,indent=2),encoding='utf-8');temp.replace(path)


def execute(name,mode):
    tag=f'gscv2_hw_{name}'+('_smoke' if mode=='smoke' else '')+'_seed0'
    run=ROOT/tag
    command=[sys.executable,'-u','-B',str(HERE/'train_hardware_candidates.py'),
             '--candidate',name,'--mode',mode,'--run-dir',str(run)]
    write(HERE/'status.json',dict(state='smoke' if mode=='smoke' else 'training',candidate=name,run=str(run)))
    with (HERE/f'{name}_{mode}.stdout.log').open('x') as out,(HERE/f'{name}_{mode}.stderr.log').open('x') as err:
        subprocess.run(command,stdout=out,stderr=err,check=True)
    return run


def main():
    assert json.loads((HERE/'hardware_candidate_verification.json').read_text())['result']=='PASS'
    summary=[]
    awake=bool(ctypes.windll.kernel32.SetThreadExecutionState(0x80000001))
    try:
        for name in ['align8_down','bn_all']:
            run=execute(name,'smoke')
            assert json.loads((run/'smoke_report.json').read_text())['result']=='PASS'
        for name in ['align8_down','bn_all']:
            if (HERE/'STOP_SEQUENCE').exists():
                write(HERE/'status.json',dict(state='stopped_before_next_run',candidate=name));return
            run=execute(name,'train')
            if json.loads((run/'status.json').read_text())['state']!='complete':
                write(HERE/'status.json',dict(state='stopped_at_run_boundary',candidate=name,run=str(run)));return
            best=json.loads((run/'final_test.json').read_text())['best']
            summary.append(dict(candidate=name,run=str(run),best=best))
            write(HERE/'summary.json',summary)
            baseline=4706/4890*100
            lines=['# 硬件候选训练结果','',f'全因果FP32基线：{baseline:.6f}%（4706/4890），seed0。','',
                   '|候选|测试准确率|正确数/总数|验证选择轮次|','|---|---:|---|---:|']
            for row in summary:
                b=row['best'];t=b['test']
                lines.append(f'|{row["candidate"]}|{t["accuracy_pct"]:.6f}%|{t["correct"]}/{t["samples"]}|{b["epoch"]}|')
            lines+=['','仅完成的候选列入表格；seed0单次结果，未做跨seed标准误或量化部署。']
            (HERE/'RESULTS.md').write_text('\n'.join(lines),encoding='utf-8')
        write(HERE/'status.json',dict(state='complete',candidates=['align8_down','bn_all']))
    except Exception:
        write(HERE/'status.json',dict(state='failed',error=traceback.format_exc()));raise
    finally:ctypes.windll.kernel32.SetThreadExecutionState(0x80000000)


if __name__=='__main__':main()
