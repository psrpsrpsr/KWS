"""Package causal training, per-stage accuracy/SE coverage, and integer reference."""
import ast,csv,hashlib,json,zipfile
from pathlib import Path
import package_optimization_review as pack

HERE=Path(__file__).resolve().parent;V1=HERE.parents[1]
WORK=V1/'outputs/causal_review_1019'
SETUP=WORK/'project/t/a/rtl/v1/research/bcresnet_setup'
RUNTIME=Path('E:/bcresnet_runtime')

def main():
    archive=WORK.with_suffix('.zip')
    if archive.exists():raise RuntimeError('Refusing overwrite of completed package')
    WORK.mkdir(parents=True,exist_ok=True);pack.WORK=WORK;pack.manifest.clear()
    copy,tree=pack.copy,pack.tree
    scripts=['train_fp32','train_causal','causal_bcresnet','run_causal_sequence','summarize_causal_results',
             'verify_streaming_state','causal_optimized_worker','resume_causal_optimized','performance_preprocess',
             'prepare_v2_indexes','export_integer_network','integer_reference','evaluate_integer_export',
             'verify_integer_export','ptq_causal_streaming','run_full_multiseed','full_multiseed_worker',
             'package_causal_review','package_optimization_review']
    done=set()
    while scripts:
        n=scripts.pop()
        if n in done:continue
        done.add(n);p=HERE/(n+'.py');copy(p,SETUP/p.name)
        for node in ast.walk(ast.parse(p.read_text(encoding='utf-8-sig'))):
            names=([node.module.split('.')[0]] if isinstance(node,ast.ImportFrom) and node.module else [a.name.split('.')[0] for a in node.names] if isinstance(node,ast.Import) else [])
            scripts.extend(n for n in names if n not in done and (HERE/(n+'.py')).is_file())
    for p in HERE.glob('start*causal*.ps1'):copy(p,SETUP/p.name)
    for n in ['start_v2_training.ps1','start_full_multiseed.ps1','CAUSAL_V2_PROTOCOL.md','CAUSAL_V2_RESULTS.md',
              'causal_results.json','causal_structure_verification.json','streaming_state_verification.json','causal_performance_report.json']:
        copy(HERE/n,SETUP/n)
    for folder in ['v2_mse_diagnosis','v2_full_mse_diagnosis','exports/v2_full_integer_seed0']:
        tree(HERE/folder,SETUP/folder)
    tree(V1/'research/qualcomm_bcresnet',SETUP.parent/'qualcomm_bcresnet')
    tree(RUNTIME/'data/indexes_v2_seed0',WORK/'runtime/data/indexes_v2_seed0')
    stages=json.loads((HERE/'causal_results.json').read_text(encoding='utf-8'))['results']
    mult=json.loads((RUNTIME/'runs/gscv2_causal_full_multiseed/summary.json').read_text(encoding='utf-8'))
    assert mult['state']=='complete'
    runs=[Path(s['run']) for s in stages]+[RUNTIME/f'runs/gscv2_causal_full_seed{i}' for i in [1,2]]
    for src in runs+[RUNTIME/'runs/gscv2_causal_sequence_seed0',RUNTIME/'runs/gscv2_causal_full_multiseed']:
        for p in sorted(src.iterdir()):
            if p.is_file() and (p.suffix in ['.json','.jsonl','.md','.py','.log'] or p.name in ['best.pth','last.pth']):
                copy(p,WORK/'runtime/runs'/src.name/p.name)
        if (src/'performance_v1').is_dir():tree(src/'performance_v1',WORK/'runtime/runs'/src.name/'performance_v1')
    records=[]
    for s in stages:
        record=dict(variant=s['variant'],seed0_accuracy_pct=s['test_accuracy_pct'],seed1_accuracy_pct=None,seed2_accuracy_pct=None,
            completed_seeds=1,mean_accuracy_pct=s['test_accuracy_pct'],standard_error_pp=None,
            fp32_persistent_state_bytes=s['streaming_tensor_state_bytes'],lookahead_frames=s['lookahead_frames'])
        if s['variant']=='full':
            record.update(seed1_accuracy_pct=mult['results'][1]['test']['accuracy_pct'],seed2_accuracy_pct=mult['results'][2]['test']['accuracy_pct'],
                          completed_seeds=3,mean_accuracy_pct=mult['mean_accuracy_pct'],standard_error_pp=mult['standard_error_pp'])
        records.append(record)
    (WORK/'stage_results.json').write_text(json.dumps(records,indent=2),encoding='utf-8')
    with (WORK/'stage_results.csv').open('w',newline='',encoding='utf-8-sig') as f:
        writer=csv.DictWriter(f,fieldnames=list(records[0]));writer.writeheader();writer.writerows(records)
    report='''# BC-ResNet v2逐级因果化：交付报告

日期：2026-10-19。交付内容：训练脚本、各步骤测试准确率表（含标准误覆盖情况）、已导出的全因果seed0整数参考网络。

## 验收覆盖情况

| 项目 | 当前状态 |
|---|---|
| 公开BC-ResNet＋Speech Commands v2训练 | 已完成，附公开源码/LICENSE、训练脚本及原始结果 |
| 原模型及逐级因果化seed0 | 全部完成，各200轮 |
| 每阶段三个种子及标准误 | **部分完成：仅全因果版完成3种子，其余阶段仍缺seed1/2** |
| 前视58→0帧 | 已核验；仅卷积特征栈，不包括前端、整句池化等待和计算耗时 |
| 状态14,752→5,712byte | **未按同口径复现**；当前实现的实际持久状态另表列明 |
| 导出的整数网络 | 全因果seed0软件整数参考已完成，官方测试96.237219%；非ABI2硬件部署镜像 |

## 各步骤准确率与状态

测试为固定4890条；每个seed独立随机初始化训练200轮，以验证集选best，不按测试结果选择权重。SE是跨训练seed的样本标准差/√n，非测试样本的二项分布误差。n=1时SE记“待补”，不能填0；表中的单seed均值仅表示该唯一观测。

| 阶段 | seed0测试% | seed1测试% | seed2测试% | n | 均值% | 标准误（百分点） | FP32实际持久状态byte | 卷积前视帧 |
|---|---:|---:|---:|---:|---:|---|---:|---:|
'''
    fmt=lambda v:'待补' if v is None else f'{v:.6f}'
    for r in records:
        report+=f"| {r['variant']} | {fmt(r['seed0_accuracy_pct'])} | {fmt(r['seed1_accuracy_pct'])} | {fmt(r['seed2_accuracy_pct'])} | {r['completed_seeds']} | {r['mean_accuracy_pct']:.6f} | {fmt(r['standard_error_pp'])} | {r['fp32_persistent_state_bytes']} | {r['lookahead_frames']} |\n"
    report+='''
stage_results.csv/JSON提供相同数据；原始证据位于runtime/runs/各run的config、metrics.jsonl、best.pth、final_test.json。full包含输入端和分类头时间卷积因果化，四stage因果仍有4帧前视。原始汇总中的“继续seed0”等旧文字属于历史，当前覆盖以本表和对应run为准。

## 数据划分、时间语义、量化和评估

- 数据：GSC v2，12类（10关键词＋unknown＋silence），固定官方划分索引；训练36923、验证4445、测试4890。索引生成脚本含说话人互斥检查，unknown各划分内固定抽样，silence为合成静音入口。多seed固定相同数据索引，变化的是训练随机性；全因果补seed实验也固定评估RNG。
- 时间：16kHz音频，40维LogMel，窗长480样本、帧移160样本、FFT512，1秒输入101帧。改变时间补零方向，dilation和参数量9232保持不变。0帧只指特征栈未来依赖；BN/SSN在eval模式固定统计。
- 训练：FP32，batch100、SGD momentum0.9、weight_decay0.001、峰值lr0.1、5轮warmup＋逐iteration余弦衰减，200轮；训练增广沿用公开实现，验证采用固定RNG的既有增广语义，测试不增广。各级独立训练，不继承上一阶段权重。
- 量化：主阶段表为FP32；原模型和full另做W8A8 PTQ，训练集每类80条共960条MSE校准，权重逐输出通道、激活逐tensor对称INT8，未用测试选择范围。本任务没有逐级QAT，也没有给所有阶段导出整数网络。
- 流式：逐帧push、逐层flush、有限语句运行池化；并非持续滑窗KWS。状态为CPU、batch1实际持久张量底层storage去重统计，含历史/残差/池化sum和计数，排除权重、前端、Python对象和临时workspace；不承诺理论最小缓存。FP32原模型46216→full10056byte，实际INT8另为11656→2616byte，静态尺度各324byte单列。不能混用FP32与INT8或学长未明确的口径。

## 导出的整数参考网络

路径：project/t/a/rtl/v1/research/bcresnet_setup/exports/v2_full_integer_seed0/。

核心文件：network.json（图与整数规范）、tensors.npz（整数权重/偏移/缩放/LUT）、integer_reference.py、run_integer.py、golden_io.npz、LICENSE。目录内包含完整测试报告、逐条预测、Q/DQ一致性比较和历史类型审计证据。

| full seed0版本 | 测试准确率 | 正确数 |
|---|---:|---:|
| FP32 | 96.237219% | 4706/4890 |
| MSE Q/DQ量化模拟 | 96.278119% | 4708/4890 |
| 导出软件整数参考 | 96.237219% | 4706/4890 |

整数核心输入INT8 LogMel，输出INT32 Q20 logits；前端音频转LogMel仍浮点。CPU将INT8范围操作数扩展为INT32做整数卷积，定点中间乘法INT64，不是原生INT8加速，也不是所有中间张量都为INT8。此前INT8流式缓存统计不适用于本参考执行器的Q20整段临时布局。相同准确率不表示逐条输出一致；整数与Q/DQ有27条分类不同。

## 检查入口与复现

运行 `python -B review_check.py` 核对文件哈希、原始记录准确率/混淆矩阵、各run 200轮、验证选best、best权重哈希、索引一致性及三seed均值/SE。此过程不重新推理测试集。

安装匹配PyTorch和numpy后运行 `python -B review_check.py --integer`：独立加载导出网络，核对golden整数输出逐位一致、检查实际执行中无浮点张量，以及负数tie舍入。无需WAV或GPU。此为少量golden核验，完整4890测试结果来自已有冻结报告。

完整训练/准确率复测需另外取得Speech Commands v2 WAV、准备运行环境并适配路径；源代码部分保留E盘默认路径和历史快照，不是异机一键训练包。参考torch/torchaudio 2.7.1+cu118、torchvision0.22.1+cu118、numpy2.2.6，准确版本见各config。主训练入口为train_fp32.py、train_causal.py和run_full_multiseed.py；优化缓存等价证据见causal_performance_report.json。

包内保留训练时脚本快照及当前脚本，两者哈希可能不同，以各run config和快照为准。当前train_causal.py的--data-seed、--evaluation-seed用于固定跨seed实验条件；旧版将索引种子绑定训练seed，补seed须使用新入口，不能直接运行旧快照后误以为数据相同。

PROVENANCE.json记录来源，SHA256SUMS.json记录实际交付文件；不含WAV/虚拟环境。本次仅整理与核验，未启动缺少种子的训练，不能把当前包宣称为各阶段三seed全部交齐。
'''
    (WORK/'逐级因果化交付报告.md').write_text(report,encoding='utf-8')
    original=(V1/'outputs/review_1019/review_check.py').read_text(encoding='utf-8')
    checker=original[:original.index("if '--stats' in sys.argv:")]+'''import statistics,math
setup=root/'project/t/a/rtl/v1/research/bcresnet_setup'
data=json.loads((root/'stage_results.json').read_text(encoding='utf-8'))
shared=None
for stage in data:
    seeds=range(3) if stage['variant']=='full' else [0]
    values=[]
    for seed in seeds:
        name='gscv2_tau1_seed0' if stage['variant']=='baseline' else 'gscv2_causal_'+stage['variant']+'_seed'+str(seed)
        run=root/'runtime/runs'/name
        cfg=json.loads((run/'config.json').read_text(encoding='utf-8'))
        if shared is None:shared=cfg['data_index_sha256']
        assert cfg['data_index_sha256']==shared
        rows=[json.loads(line) for line in (run/'metrics.jsonl').read_text().splitlines()]
        assert [r['epoch'] for r in rows]==list(range(1,201))
        best=json.loads((run/'final_test.json').read_text(encoding='utf-8'))['best']
        assert best['epoch']==max(rows,key=lambda r:r['validation']['accuracy_pct'])['epoch']
        assert hashlib.sha256((run/'best.pth').read_bytes()).hexdigest()==best['checkpoint_sha256']
        values.append(best['test']['accuracy_pct'])
        assert abs(values[-1]-stage['seed'+str(seed)+'_accuracy_pct'])<1e-9
    assert abs(statistics.mean(values)-stage['mean_accuracy_pct'])<1e-9
    if len(values)==3:assert abs(statistics.stdev(values)/math.sqrt(3)-stage['standard_error_pp'])<1e-9
    else:assert stage['standard_error_pp'] is None
print('PASS: all 8 training runs, best selection, hashes, fixed indexes, stage values and SE coverage')
if '--integer' in sys.argv:
    import numpy as np,torch,importlib.util
    from torch.utils._python_dispatch import TorchDispatchMode
    package=setup/'exports/v2_full_integer_seed0'
    spec=importlib.util.spec_from_file_location('delivered_integer_reference',package/'integer_reference.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    torch.set_num_threads(1)
    golden=np.load(package/'golden_io.npz',allow_pickle=False)
    class Audit(TorchDispatchMode):
        def __init__(self):super().__init__();self.calls=0
        def __torch_dispatch__(self,func,types,args=(),kwargs=None):
            def check(x):
                if isinstance(x,torch.Tensor):assert not x.is_floating_point(),str(func)
                elif isinstance(x,(list,tuple)):
                    for item in x:check(item)
                elif isinstance(x,dict):
                    for item in x.values():check(item)
            check(args);check(kwargs or {});out=func(*args,**(kwargs or {}));check(out);self.calls+=1;return out
    network=module.IntegerNetwork(package)
    audit=Audit()
    with audit:actual=network(torch.from_numpy(golden['input_int8']))
    assert torch.equal(actual,torch.from_numpy(golden['output_logits_q20']))
    assert module.rne_shift(torch.tensor([-7,-5,-3,-1,1,3,5,7]),1).tolist()==[-4,-2,-2,0,0,2,2,4]
    with np.load(package/'tensors.npz',allow_pickle=False) as tensors:
        assert all(np.issubdtype(tensors[k].dtype,np.integer) for k in tensors.files)
    print('PASS: standalone integer golden bit equality, signed RNE, integer-only tensor archive and',audit.calls,'executed operations without floating tensors')
'''
    (WORK/'review_check.py').write_text(checker,encoding='utf-8')
    (WORK/'README_检查入口.md').write_text('''# 逐级因果化：审阅入口

先看[逐级因果化交付报告](逐级因果化交付报告.md)，及stage_results.csv。三个交付部分均提供：训练代码与权重/日志、逐步准确率和标准误覆盖表、完整导出整数参考网络。

重要缺口：仅full完成3个seed，其余阶段SE尚缺；14752→5712byte未同口径复现。报告明确记录，不表示全部要求已验收。

包内project/t/a/rtl/v1/research/bcresnet_setup是代码与协议/流式/量化核验证据；runtime/runs保存8次正式训练和队列快照，runtime/data保存固定索引（无WAV）。exports/v2_full_integer_seed0在上述代码目录内。

`python -B review_check.py`：标准库核对来源文件与训练/准确率证据。

`python -B review_check.py --integer`：需torch、numpy，执行整数golden核验，无需GPU/WAV。重新跑4890条测试需数据集和路径适配。整数核心前端之外仍浮点，非NPU部署镜像。

详细环境、状态边界、源文件哈希、历史快照与现代码差异、重训入口都在主报告。未包含音频、虚拟环境和下载缓存；原历史报告绝对路径保留溯源，不保证异机可直接访问。
''',encoding='utf-8')
    (WORK/'PROVENANCE.json').write_text(json.dumps(dict(original_files=pack.manifest,scope='Delivery assembly only; no new training/full-test evaluation'),indent=2,ensure_ascii=False),encoding='utf-8')
    files=[p for p in sorted(WORK.rglob('*')) if p.is_file() and not {'.git','__pycache__'}.intersection(p.parts)]
    (WORK/'SHA256SUMS.json').write_text(json.dumps({p.relative_to(WORK).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in files},indent=2,ensure_ascii=False),encoding='utf-8')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for p in files+[WORK/'SHA256SUMS.json']:z.write(p,p.relative_to(WORK))
    archive.with_suffix('.zip.sha256').write_text(hashlib.sha256(archive.read_bytes()).hexdigest()+'  '+archive.name+'\n',encoding='ascii')
    print(json.dumps(dict(archive=str(archive),files=len(files)+1,bytes=archive.stat().st_size),indent=2))

if __name__=='__main__':main()
