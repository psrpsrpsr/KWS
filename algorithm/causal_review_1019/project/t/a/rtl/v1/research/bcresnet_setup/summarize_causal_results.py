"""Audit saved evidence and refresh an honest partial/final causal comparison."""
import hashlib
import json
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent
ROOT = Path('E:/bcresnet_runtime/runs')


def read(path):
    return json.loads(path.read_text(encoding='utf-8-sig'))


def main():
    estimates = read(HERE/'causal_structure_verification.json')['variants']
    baseline_config = read(ROOT/'gscv2_tau1_seed0/config.json')
    results = []
    streaming_path = HERE/'streaming_state_verification.json'
    streaming = read(streaming_path) if streaming_path.exists() else None
    for level, tag in enumerate(['baseline','8','8_4','8_4_2','8_4_2_1','full']):
        run = ROOT/('gscv2_tau1_seed0' if level == 0 else f'gscv2_causal_{tag}_seed0')
        row = dict(level=level, variant=tag, run=str(run), state='not_started',
                   lookahead_frames=estimates[level]['lookahead_frames'],
                   fp32_state_bytes=estimates[level]['fp32_bytes'])
        if (run/'config.json').exists():
            config = read(run/'config.json')
            assert config['data_index_sha256'] == baseline_config['data_index_sha256']
            assert config['seed'] == 0 and config['epochs'] == 200
            assert config['source_sha256'] == baseline_config['source_sha256']
            row['state'] = read(run/'status.json')['state'] if (run/'status.json').exists() else 'initializing'
        if (run/'final_test.json').exists():
            assert row['state'] == 'complete'
            metrics = [json.loads(line) for line in (run/'metrics.jsonl').read_text().splitlines()]
            assert [r['epoch'] for r in metrics] == list(range(1,201))
            result = read(run/'final_test.json')['best']
            # Validation ties retain the earlier checkpoint, as in the runner.
            selected = max(metrics, key=lambda r:r['validation']['accuracy_pct'])
            assert result['epoch'] == selected['epoch']
            test = result['test']
            assert test['samples'] == 4890
            assert sum(map(sum,test['confusion_matrix'])) == test['samples']
            assert sum(test['confusion_matrix'][i][i] for i in range(12)) == test['correct']
            digest = hashlib.sha256((run/'best.pth').read_bytes()).hexdigest()
            assert digest == result['checkpoint_sha256']
            row.update(test_accuracy_pct=test['accuracy_pct'], correct=test['correct'],
                       samples=test['samples'], best_epoch=result['epoch'], checkpoint_sha256=digest)
        results.append(row)
        if streaming and streaming['result'] == 'PASS':
            row['streaming_tensor_state_bytes'] = streaming['results'][level]['state_bytes']
    report = dict(updated=datetime.now().isoformat(), results=results,
        state_scope='FP32 conv history + separate residual alignment buffers; excludes frontend, pooling, temporary workspace and weights; analytical estimate, not measured memory',
        requested_state_bytes=[14752,5712], requested_state_reproduced=False)
    (HERE/'causal_results.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
    lines = ['# GSC v2 因果化阶段结果', '', f'更新：{report["updated"]}。seed=0，各版独立训练200轮，按验证选模。', '',
             '|版本|状态|测试准确率|正确数/总数|FP32缓存估计 byte|逐帧实现张量状态 byte|卷积前视帧|',
             '|---|---|---:|---|---:|---:|---:|']
    for r in results:
        acc = f'{r["test_accuracy_pct"]:.6f}%' if 'test_accuracy_pct' in r else '待完成'
        count = f'{r["correct"]}/{r["samples"]}' if 'correct' in r else '—'
        measured = str(r.get('streaming_tensor_state_bytes','待核验'))
        lines.append(f'|{r["variant"]}|{r["state"]}|{acc}|{count}|{r["fp32_state_bytes"]:,}|{measured}|{r["lookahead_frames"]}|')
    lines += ['', '测试结果核对了200轮完整记录、验证选模轮次、混淆矩阵计数、权重SHA-256、数据索引与公开源文件哈希；本汇总没有重新运行测试。', '',
              '缓存仅估算卷积历史和独立残差对齐缓冲，采用FP32、不复用缓冲；不含前端、时间池化、临时工作区和权重，不是最小值或设备实测。逐层计算见 causal_structure_verification.json / state_estimate.json。', '',
              '逐帧实现张量状态：CPU、FP32、batch=1，按实际保留tensor的底层storage字节计数并去重；含历史、残差对齐、128 byte时间池化累计量及8 byte计数，不含Python对象、权重、前端及临时算子空间。是当前流式实现的持久张量状态，不是最小内存或GPU显存。有限语句逐层flush，不是滑窗持续唤醒词接口。核验见streaming_state_verification.json。', '',
              '学长给的14,752→5,712 byte尚未复现，不据此改模型、量化或凑数。前视仅为卷积特征栈；0帧不代表整套语音系统零延迟。', '',
              '继续顺序完成seed0各版；整组完成后再处理已讨论的seed1/2，不并行抢占当前GPU。']
    (HERE/'CAUSAL_V2_RESULTS.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    print(json.dumps([{k:v for k,v in r.items() if k not in ('checkpoint_sha256','run')} for r in results],indent=2))


if __name__ == '__main__':
    main()
