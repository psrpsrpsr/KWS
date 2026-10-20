"""Build a self-contained review bundle, retaining original evidence bytes."""
import ast,hashlib,json,os,shutil,zipfile
from pathlib import Path

HERE=Path(__file__).resolve().parent
V1=HERE.parents[1]
TARGET=HERE.parents[3]
WORK=V1/'outputs/review_1019'
REL=Path('project/t/a/rtl/v1')
SETUP=WORK/REL/'research/bcresnet_setup'
RUNTIME=Path('E:/bcresnet_runtime')
manifest=[]

def copy(src,dst):
    dst.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(src,dst)
    manifest.append(dict(path=dst.relative_to(WORK).as_posix(),source=str(src),sha256=hashlib.sha256(src.read_bytes()).hexdigest(),bytes=src.stat().st_size))

def tree(src,dst):
    assert src.is_dir(),src
    for p in sorted(src.rglob('*')):
        if p.is_file() and not {'.git','__pycache__'}.intersection(p.parts) and p.suffix not in ['.pyc','.tmp']:
            copy(p,dst/p.relative_to(src))

def main():
    if WORK.with_suffix('.zip').exists():raise RuntimeError('Refusing to overwrite completed review archive')
    WORK.mkdir(parents=True,exist_ok=True)
    scripts=['build_optimization_decision','visualize_optimization_decision','build_optimization_delivery',
        'package_optimization_review','screen_hardware_candidates','test_hardware_screening',
        'train_slim_channels','train_w1_channel_candidate','train_w1_distillation','train_a1_activation',
        'train_slim_qat','verify_slim_checkpoint','ptq_int8','train_causal','causal_bcresnet',
        'full_multiseed_worker','run_full_multiseed','performance_preprocess',
        'export_integer_network','integer_reference','evaluate_integer_export','verify_integer_export']
    # Include project-local imports recursively; no installed site-packages or credentials.
    pending=list(scripts);done=set()
    while pending:
        name=pending.pop()
        if name in done:continue
        done.add(name);p=HERE/(name+'.py')
        if not p.exists():raise FileNotFoundError(p)
        copy(p,SETUP/p.name)
        for node in ast.walk(ast.parse(p.read_text(encoding='utf-8-sig'))):
            names=([node.module.split('.')[0]] if isinstance(node,ast.ImportFrom) and node.module else [a.name.split('.')[0] for a in node.names] if isinstance(node,ast.Import) else [])
            pending.extend(n for n in names if (HERE/(n+'.py')).is_file() and n not in done)
    tree(HERE/'optimization_decision',SETUP/'optimization_decision')
    tree(V1/'research/qualcomm_bcresnet',WORK/REL/'research/qualcomm_bcresnet')
    for n in ['EXPERIMENT_LOG_2026-10-12.md','SLIM_FOLLOWUP_2026-10-12.md','causal_performance_report.json']:
        copy(HERE/n,SETUP/n)
    for n in ['a1_activation_seed0','w1_distillation_seed0','w2_channels_seed0','w3_channels_seed0',
              'w4_channels_seed0','w3_continue_channels_seed0','w3_refine_channels_seed0',
              'w3_relu_channels_seed0','w3_relu_ptq_mse_seed0','w3_relu_qat_seed0','w3_relu_frozen_official_test']:
        tree(HERE/'runs'/n,SETUP/'runs'/n)
    for src in [TARGET/'generated/abi2/kws_npu_abi2.py',TARGET/'tools/compile_kws_w8a8.py',TARGET/'tools/export_kws_qat_specs.py',
                V1/'abi2/abi2_cim_dense_engine.sv',V1/'abi2/abi2_nfu_engine.sv',V1/'abi2/abi2_shared_postop.sv']:
        copy(src,WORK/'project/t/a'/src.relative_to(TARGET))
    tree(HERE/'exports/v2_full_integer_seed0',SETUP/'exports/v2_full_integer_seed0')
    for run in ['gscv1_tau1_seed0','gscv1_tau1_seed0_ptq_int8','gscv2_causal_full_seed0',
                'gscv2_causal_full_seed1','gscv2_causal_full_seed2','gscv2_causal_full_multiseed']:
        src=RUNTIME/'runs'/run
        for p in sorted(src.iterdir()):
            if p.is_file() and (p.suffix in ['.json','.jsonl','.md'] or p.name in ['best.pth','last.pth']):
                copy(p,WORK/'runtime/runs'/run/p.name)
    # Index files allow sample/hash auditing without redistributing WAV data.
    for version in [1,2]:
        tree(RUNTIME/f'data/indexes_v{version}_seed0',WORK/f'runtime/data/indexes_v{version}_seed0')
    report=SETUP/'optimization_decision/网络优化和量化结果.md'
    text=report.read_text(encoding='utf-8')
    text=text.replace('E:/bcresnet_runtime/runs/gscv2_causal_full_multiseed/RESULTS.md',
        Path(os.path.relpath(WORK/'runtime/runs/gscv2_causal_full_multiseed/RESULTS.md',report.parent)).as_posix())
    report.write_text(text,encoding='utf-8')
    # Record the intentional presentation-only link rewrite separately.
    manifest[:]=[m for m in manifest if m['path']!=report.relative_to(WORK).as_posix()]
    (WORK/'PROVENANCE.json').write_text(json.dumps(dict(original_files=manifest,derived_files=[str(report.relative_to(WORK))],scope='Review archive; no new training/evaluation'),indent=2,ensure_ascii=False),encoding='utf-8')
    reviewer=r'''import hashlib,json,os,sys,subprocess
from pathlib import Path
root=Path(__file__).resolve().parent
manifest=json.loads((root/'SHA256SUMS.json').read_text(encoding='utf-8'))
for name,digest in manifest.items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest()==digest,name
print('PASS: all packaged file hashes',len(manifest))
checked=0
def visit(value):
    global checked
    if isinstance(value,dict):
        if all(k in value for k in ['samples','correct','accuracy_pct']):
            n,c=value['samples'],value['correct']
            assert n>0 and abs(100*c/n-value['accuracy_pct'])<1e-7
            if 'confusion_matrix' in value:
                cm=value['confusion_matrix'];assert sum(map(sum,cm))==n
                assert sum(cm[i][i] for i in range(len(cm)))==c
            checked+=1
        for v in value.values():visit(v)
    elif isinstance(value,list):
        for v in value:visit(v)
for p in root.rglob('*.json'):
    if p.name not in ['SHA256SUMS.json','PROVENANCE.json']:
        visit(json.loads(p.read_text(encoding='utf-8-sig')))
print('PASS: reported counts/accuracy/confusion matrices',checked)
if '--stats' in sys.argv:
    setup=root/'project/t/a/rtl/v1/research/bcresnet_setup'
    os.environ['BCRESNET_SOURCE_ROOT']=str(setup.parent/'qualcomm_bcresnet')
    sys.path.insert(0,str(setup))
    subprocess.run([sys.executable,'-B',str(setup/'test_hardware_screening.py')],check=True)
    import torch
    torch.set_num_threads(1)
    from screen_hardware_candidates import analyze
    expected=json.loads((setup/'optimization_decision/hardware_costs.json').read_text(encoding='utf-8'))['candidates']
    for name,old in expected.items():
        new=analyze(old['config'])
        for field in ['trainable_params','conv_mac','conv_kernel_elements','weight_storage_rows_16B','parameter_allocated_records','memory']:
            assert new[field]==old[field],(name,field)
    print('PASS: all 7 models hardware statistics reproduced')
'''
    (WORK/'review_check.py').write_text(reviewer,encoding='utf-8')
    (WORK/'README_检查入口.md').write_text('''# 网络优化和量化结果：审阅包

日期：2026-10-19。本包用于审阅决策表与追溯已有实验，不代表新一轮训练结果。

1. 先看[正式报告](project/t/a/rtl/v1/research/bcresnet_setup/optimization_decision/网络优化和量化结果.md)，其中包含三方面决策表、来源与前置条件。
2. 汇报图见同目录DECISION_OVERVIEW.png、PDF和SVG。
3. 不依赖PyTorch的证据一致性核验：`python -B review_check.py`。检查文件哈希、报告正确数/样本数/准确率及已有混淆矩阵的一致性；不重新推理。
4. 安装匹配的PyTorch等环境后：`python -B review_check.py --stats`，运行6项统计单测，并用真实模型重新计算7候选的参数、MAC、权重行和访存，逐项对照交付JSON。无需GPU或音频数据。

## 包含的内容

- 报告、图表、统计明细与原始实验准确率报告。
- 相关训练/QAT/PTQ/核验/统计代码及其项目内依赖；公开BC-ResNet源码和LICENSE。
- 相关v1训练目录中的实际权重、配置、metrics、量化尺度和已有核验记录。
- v1原始基线及v2全因果三个种子的best/last权重、配置、metrics和测试报告；完整整数参考导出目录。v2作为附录证据，不混入v1决策的精度比较。
- v1/v2固定索引；硬件统计使用的ABI代码和相关RTL源码。
- PROVENANCE.json保存原文件路径和哈希；SHA256SUMS.json保存本包实际文件哈希。原报告中的历史绝对路径/哈希保留作溯源，不承诺在异机直接可访问。

## 环境和复测边界

参考实验环境：Python、torch 2.7.1+cu118、torchaudio 2.7.1+cu118、torchvision 0.22.1+cu118、numpy 2.2.6；其余准确版本以各config.json为准。图表生成需要matplotlib及中文字体；可直接查看已导出的图，不影响统计核验。

未打包Speech Commands WAV数据、Python虚拟环境、下载缓存。重跑准确率须另备合法取得的对应v1/v2数据，按索引和哈希检查；配置BCRESNET_SOURCE_ROOT、BCRESNET_DATA_ROOT等路径，检查各脚本参数/default路径后再运行。训练代码部分保留原E盘路径，不是开箱即训练的跨平台安装包。

QAT checkpoint使用浮点master权重与量化尺度，须通过train_slim_qat.QATModel恢复；不能按普通FP32模型加载后宣称复现量化准确率。v1 QAT/PTQ主要是Q/DQ模拟；v2整数参考是独立软件整数核心，前端仍浮点，非ABI2部署镜像。

硬件收益为解析统计，不是RTL实测加速。review_check.py的准确率检查是证据内部一致性检查，不等于重跑测试集。实际重新执行的核验结果另见本zip旁的REVIEW_CHECK.log。
''',encoding='utf-8')
    hashes={p.relative_to(WORK).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(WORK.rglob('*')) if p.is_file() and not {'.git','__pycache__'}.intersection(p.parts)}
    (WORK/'SHA256SUMS.json').write_text(json.dumps(hashes,indent=2,ensure_ascii=False),encoding='utf-8')
    archive=WORK.with_suffix('.zip')
    with zipfile.ZipFile(archive,'x',compression=zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for p in sorted(WORK.rglob('*')):
            if p.is_file() and not {'.git','__pycache__'}.intersection(p.parts):z.write(p,p.relative_to(WORK))
    archive.with_suffix('.zip.sha256').write_text(hashlib.sha256(archive.read_bytes()).hexdigest()+'  '+archive.name+'\n',encoding='ascii')
    print(json.dumps(dict(archive=str(archive),files=len(hashes)+1,bytes=archive.stat().st_size),indent=2))

if __name__=='__main__':main()
