"""Second deliverable: all hardware candidates, two recommendations, review evidence."""
import ast,hashlib,json,os,zipfile
from pathlib import Path
import package_optimization_review as pack

HERE=Path(__file__).resolve().parent
V1=HERE.parents[1];TARGET=HERE.parents[3]
WORK=V1/'outputs/hw_review_1019'
REL=Path('project/t/a/rtl/v1')
SETUP=WORK/REL/'research/bcresnet_setup'

def main():
    archive=WORK.with_suffix('.zip')
    if archive.exists():raise RuntimeError('Refusing to overwrite completed package')
    WORK.mkdir(parents=True,exist_ok=True)
    pack.WORK=WORK;pack.manifest.clear()
    copy,tree=pack.copy,pack.tree
    todo=['screen_hardware_candidates','test_hardware_screening','write_hardware_screening_report',
          'hardware_candidate_model','verify_hardware_candidates','train_hardware_candidates',
          'run_hardware_training','ptq_hardware_candidates','package_hardware_review',
          'package_optimization_review']
    done=set()
    while todo:
        name=todo.pop()
        if name in done:continue
        done.add(name);p=HERE/(name+'.py');copy(p,SETUP/p.name)
        for node in ast.walk(ast.parse(p.read_text(encoding='utf-8-sig'))):
            names=([node.module.split('.')[0]] if isinstance(node,ast.ImportFrom) and node.module else [a.name.split('.')[0] for a in node.names] if isinstance(node,ast.Import) else [])
            todo.extend(n for n in names if n not in done and (HERE/(n+'.py')).is_file())
    for folder in ['hardware_screening','hardware_mse_ptq']:
        tree(HERE/folder,SETUP/folder)
    for n in ['hardware_candidate_verification.json','start_hardware_training.ps1']:
        copy(HERE/n,SETUP/n)
    tree(V1/'research/qualcomm_bcresnet',WORK/REL/'research/qualcomm_bcresnet')
    for p in [TARGET/'generated/abi2/kws_npu_abi2.py',TARGET/'tools/compile_kws_w8a8.py',TARGET/'tools/export_kws_qat_specs.py',
              V1/'abi2/abi2_cim_dense_engine.sv',V1/'abi2/abi2_nfu_engine.sv',V1/'abi2/abi2_shared_postop.sv']:
        copy(p,WORK/'project/t/a'/p.relative_to(TARGET))
    for run in ['gscv2_causal_full_seed0','gscv2_hw_align8_down_seed0','gscv2_hw_bn_all_seed0','gscv2_hardware_sequence_seed0']:
        src=Path('E:/bcresnet_runtime/runs')/run
        for p in sorted(src.iterdir()):
            if p.is_file() and (p.suffix in ['.json','.jsonl','.md','.py'] or p.name in ['best.pth','last.pth']):
                copy(p,WORK/'runtime/runs'/run/p.name)
    tree(Path('E:/bcresnet_runtime/data/indexes_v2_seed0'),WORK/'runtime/data/indexes_v2_seed0')
    stats=json.loads((HERE/'hardware_screening/candidate_costs.json').read_text(encoding='utf-8'))
    assert len(stats['candidates'])==19
    byname={r['config']['name']:r for r in stats['candidates']}
    assert byname['align4_no_change']['memory']==byname['baseline_full_causal']['memory']
    report='''# 网络结构改动评估：统计表与两种建议训练方案

交付日期：2026-10-19。评估对象：GSC v2、BC-ResNet-1全因果结构。19种候选均先构造实际模型再统计。硬件数字为依据当前ABI/RTL调度的解析计数，未作新RTL仿真，不代表已可部署。

## 1. lane数与统计口径

- SPAD/NFU为4 lane，来自生成ABI的SPAD_BANK_COUNT=4；CIM阵列为8路输出×64输入位置，来自abi2_cim_dense_engine.sv的CIM_M=8、CIM_N=64。
- 原stage通道8、12、16、20已经全部对齐4 lane。因此align4_no_change是必要的无改动对照，统计收益为0。
- align8_down改为8、8、16、16，指CIM输出分组对齐并同时剪通道。其收益不能全部归因于4 lane对齐。12分类输出保持12类。
- Weight row定义为16byte全局权重行；静态占用行与一次推理的动态行读取分别列出。总访存是各端口请求之和，不是字节数、周期或能耗。输入batch1、40×101，W8A8目标映射。

## 2. 各种改动统计表

'''
    report+='| 候选 | 参数量 | Weight占用行（16B） | 动态Weight行读 | 总访存请求 | 参数区byte | 约束/问题 |\n|---|---:|---:|---:|---:|---:|---|\n'
    for r in stats['candidates']:
        report+=f"| {r['config']['name']} | {r['trainable_params']:,} | {r['weight_storage_rows_16B']} | {r['memory']['weight_row_read_requests']} | {r['memory']['memory_port_requests']:,} | {r['parameter_allocated_bytes']:,} | {'；'.join(r['mapping_errors']) or '未触发容量检查项'} |\n"
    report+='''
“未触发容量检查项”不等于可直接部署。全部候选仍需因果padding的ABI/lowering支持；group还需分组卷积lowering及tensor重排。group计数未计重排流量，是乐观下限。各端口分项和逐descriptor账本见[candidate_costs.json](project/t/a/rtl/v1/research/bcresnet_setup/hardware_screening/candidate_costs.json)，便于表格处理的原始CSV见[candidate_costs.csv](project/t/a/rtl/v1/research/bcresnet_setup/hardware_screening/candidate_costs.csv)。

## 3. 建议训练的两种改动

| 优先级 | 改动 | 统计选择依据 | 训练前置条件 |
|---|---|---|---|
| 1 | align8_down：通道8,8,16,16，保留SSN和SiLU | 参数9232→7660；Weight占用429→346行；动态行读438→351；总请求907938→780468，少14.04% | 同v2固定索引，保留等宽stage的transition投影；全因果随机初始化，seed0、200轮，同预算对照；不是复用旧v1剪枝准确率 |
| 2 | bn_all：空间SSN全部替换为BN，通道不变 | 参数9232→7760；归一化等参数区27200→15424byte，少11776byte；Weight行不变；请求仅少0.081% | 单独替换归一化以隔离影响；保留全因果和12个SiLU，同数据/200轮预算；导出需适配空间BN融合 |

选择逻辑：第一个主要减小权重与访存，第二个主要节省归一化参数存储。两种独立训练，不叠加改动。原训练shortlist中的align8_s3_down仅为后备方案，不计入推荐的两种。

暂不训练分组卷积候选：本次8个group候选在当前逐组CIM映射、尚不计重排成本的情况下，请求均增加，且多项超过描述符/权重/K64容量。此结论只针对已评估的候选和硬件调度，不代表group卷积普遍无效。

align8_up同时超权重容量（8272>8192byte）和F1容量，总请求也增加，予以排除。

## 4. 两个入选方案的已有训练结果（补充证据）

筛选是先统计后训练。以下为随后已经完成的seed0实验，不是本次打包新跑的结果。

| 模型 | FP32测试准确率 | MSE PTQ模拟测试准确率 |
|---|---:|---:|
| 全因果原结构基线 | 96.237219% | 96.278119% |
| align8_down | 96.032720% | 95.848671% |
| bn_all | 96.237219% | 96.032720% |

FP32基线和BN正确数相同，不代表逐条预测相同。均为单seed，未提供这两个候选的跨seed标准误。PTQ为浮点Q/DQ模拟，未给这两个候选导出独立整数网络，不是QAT。

原始FP32训练报告位于runtime/runs/gscv2_hardware_sequence_seed0/RESULTS.md；原始PTQ报告位于project/t/a/rtl/v1/research/bcresnet_setup/hardware_mse_ptq/RESULTS.md。基线PTQ来源是项目既有全因果MSE报告，本包主要携带这两个候选的PTQ证据；基线行仅作参考。

## 5. 检查路径与限制

先运行根目录review_check.py检查哈希及准确率/混淆矩阵记录；加--stats可重算19个候选、运行6项统计单测，并复核两候选实际训练构造与筛选图输出完全一致、未来输入扰动不影响过去特征。

原历史REPORT.md和training_shortlist.json保持原始字节，用于证明筛选时状态；其中“未启动训练”仅对应当时的筛选阶段，当前完成情况以上述补充结果和各run status为准。候选逐层明细中的旧脚本哈希也保留为历史来源；本次包内代码由SHA256SUMS.json标识，须以复算一致性核验当前统计实现。

未计AXI/DMA、描述符读取、内部DW缓存、CIM内部编程及额外重排等流量。精确范围和统计公式见原hardware_screening/REPORT.md。SSN→BN并不自动减少执行期参数访问；其请求收益主要来自preflight减少。
'''
    (WORK/'统计表与两种建议训练改动.md').write_text(report,encoding='utf-8')
    # Adapt the previous audited checker to this task's complete 19-candidate evidence.
    old=(V1/'outputs/review_1019/review_check.py').read_text(encoding='utf-8')
    old=old[:old.index('    expected=json.loads')]+'''    expected=json.loads((setup/'hardware_screening/candidate_costs.json').read_text(encoding='utf-8'))['candidates']
    for previous in expected:
        current=analyze(previous['config'])
        for field in ['trainable_params','conv_mac','conv_kernel_elements','weight_storage_rows_16B','parameter_allocated_records','memory','mapping_errors']:
            assert current[field]==previous[field],(previous['config']['name'],field)
    print('PASS: all 19 hardware candidate statistics reproduced')
    from hardware_candidate_model import build_candidate,CONFIGS
    from screen_hardware_candidates import build
    with torch.no_grad():
        for name,cfg in CONFIGS.items():
            model=build_candidate(name).eval()
            config=dict(name=name,widths=cfg['stage_channels'])
            if name=='bn_all':config['bn_stages']=[0,1,2,3]
            screened,_=build(config);screened.load_state_dict(model.state_dict(),strict=True)
            x=torch.randn(2,1,40,65)
            torch.testing.assert_close(model(x),screened(x),rtol=0,atol=0)
            def features(z):
                z=model.cnn_head(z)
                for stage in model.BCBlocks:
                    for block in stage:z=block(z)
                return model.classifier[:4](z)
            changed=x.clone();changed[...,33:]=torch.randn_like(changed[...,33:])
            torch.testing.assert_close(features(x)[...,:33],features(changed)[...,:33],rtol=0,atol=0)
    print('PASS: both training graphs match screening and pass causal perturbation checks')
'''
    (WORK/'review_check.py').write_text(old,encoding='utf-8')
    (WORK/'README_检查入口.md').write_text('''# 网络结构改动统计：审阅入口

请先看[统计表与两种建议训练改动](统计表与两种建议训练改动.md)。交付重点：19候选完整统计表，以及align8_down、bn_all两种建议和选择依据。

包内project/t/a/rtl/v1/research/bcresnet_setup/保留原目录层级（简化名称以适应Windows路径长度），含统计脚本与依赖、hardware_screening JSON/CSV/历史报告、训练/模型/PTQ/核验代码、两个候选的PTQ权重尺度与报告。runtime/runs/含对应训练权重、config、metrics、status、final_test及训练时脚本快照。公开BC-ResNet源码及LICENSE、ABI定义、相关RTL和v2索引同时附上。

纯Python文件及记录核验：`python -B review_check.py`。

在具备torch、torchaudio、torchvision、numpy、soundfile的项目兼容环境中运行 `python -B review_check.py --stats`：不需要GPU或WAV，重算19模型并比对记录，验证训练模型构造及因果性。参考环境torch 2.7.1+cu118、torchaudio 2.7.1+cu118、torchvision 0.22.1+cu118、numpy 2.2.6，具体来源见config。无需本机E盘数据路径即可进行此项核验。

准确率复测需自行准备Speech Commands v2 WAV并配置路径；未打包数据集/虚拟环境。历史训练脚本保留E盘默认路径，检查人须适配实际环境。上述checker只核对记录/混淆矩阵、重算硬件统计和构造检查，不重新推理整个测试集。

PROVENANCE.json保存原文件来源和哈希，SHA256SUMS.json保存包内文件哈希。没有启动新训练，没有修改ABI/RTL。硬件收益仍是调度规则解析估算，非RTL仿真/上板签核；group重排和因果ABI支持的限制请务必阅读主报告。
''',encoding='utf-8')
    (WORK/'PROVENANCE.json').write_text(json.dumps(dict(original_files=pack.manifest,scope='Hardware screening review; no new training or accuracy evaluation'),indent=2,ensure_ascii=False),encoding='utf-8')
    files=[p for p in sorted(WORK.rglob('*')) if p.is_file() and not {'.git','__pycache__'}.intersection(p.parts)]
    (WORK/'SHA256SUMS.json').write_text(json.dumps({p.relative_to(WORK).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in files},indent=2,ensure_ascii=False),encoding='utf-8')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for p in files+[WORK/'SHA256SUMS.json']:z.write(p,p.relative_to(WORK))
    archive.with_suffix('.zip.sha256').write_text(hashlib.sha256(archive.read_bytes()).hexdigest()+'  '+archive.name+'\n',encoding='ascii')
    print(json.dumps(dict(archive=str(archive),files=len(files)+1,bytes=archive.stat().st_size),indent=2))

if __name__=='__main__':main()
