# 干净数据 FP32 训练入口 v0.1

日期：2026-09-25。状态：训练基础设施、全量试跑及固定20轮独立测试已完成；**新teacher已有可信FP32基线，但未获最终部署批准**。下文原始入口规则仍适用；续训与正式测试补充见末节。

## 范围

入口 `scripts/train_kws_clean.py`，支持 `smoke`（默认）与 `train`。
它是工作区内的新入口，不修改外部 `hw_qat/train_qat.py`，不替代未来W8A8/QAT阶段。
外部只读复用 `bcresnet.py::BCResNets(base_c=8,num_classes=12)`、SubSpectralNorm、FP32 LogMelFrontend、部署迁移函数；不加载旧learned weights。

## 数据与来源硬门槛

- 必须显式传manifest与expected SHA。沿用 `kws_clean_manifest_v1` 的12类映射、counts和隔离检查。
- 实例化train/valid数据集；没有test语音读取接口。全manifest的test metadata仍可用于隔离检查，不等于读取test音频或标签择优。
- 只读manifest列出的两个train噪声源，验证源SHA；6个noise source路径/hash必须唯一，各集合各2个，silence记录的owner必须一致。
- 每条音频载入验证源WAV与有效PCM SHA。读取日志保存split、index、label、PCM SHA、是否增强。
- 不接受 `--resume`、`--checkpoint`、`--teacher`、`--test-root`。当前仅支持随机初始化新run；重启续训未来另做来源链门控。
- 新输出必须在本工作区build下的全新目录，拒绝复用既有输出目录；旧语音/旧checkpoint/RTL/UVM均不写入。

## 当前确定性配方

CPU、2线程、固定seed（默认240925）、PyTorch deterministic algorithms。
FP32前处理与网络训练，不用旧候选的INT8 input_scale固定新模型。
AdamW，初始LR=0.001、weight_decay=0.0001、global gradient norm clip=5；CE监督，无蒸馏。
这是验证训练管线的基础配方，**未证明是最终高准确率配方**，没有内置LR schedule或恢复机制。

每个非silence训练样本：零填充time-shift ±1600点；80%概率混入一个train噪声源的随机crop，gain∈[0,0.1)。最终RNE/clamp回PCM16网格。
silence保持manifest确定的crop/gain，不用新的随机噪声替换其分布。valid无增强，不消耗augmentation RNG。
没有SpecAugment。`--no-augment`只影响train；改变配方必须记录在新的provenance中。

smoke固定2个epoch，每个类别2个train/valid样本（各24条），默认batch12→共4个optimizer step。
train模式读取完整22056条train和3080条valid；epoch/batch可指定。默认epoch=2是短程管线配置，不是“训练完成”的标准。

## 训练、评估和checkpoint规则

- 每个batch检查loss/gradient有限、梯度非零，optimizer真实执行；最终state必须与初始化不同。
- valid严格eval/inference mode，检查包括BN buffers在内的state评估前后不变。
- 只用valid accuracy选择best；平分取最早epoch，不使用test选择checkpoint。
- 保存 `initial.pth`、`best.pth`、`last.pth`、`history.json`、`deploy_candidate.pth`、`read_audit.json`、`report.json`。每轮完成valid后更新last/history，最终report记录总耗时。
- provenance含manifest SHA、seed、模型配置、配方、source SHA、父checkpoint身份。初始parent为null，部署候选parent为本run best.pth的SHA。
- best含optimizer state与torch RNG；**这些状态的保存不表示已实现resume能力**。
- 重新加载本run best，重复valid logits要求逐位相同；部署迁移后全部smoke valid logits要求rtol1e-4/atol1e-5内一致。
- smoke产物标记 `smoke_only_not_teacher`；train产物也仅标记 `unqualified_fresh_training_candidate`。`model_qualified`保持false，没有自动批准开关。

不得拿smoke的2/24正确率当模型准确率结果。完整teacher训练、valid选模、冻结后test评估、QAT/固定FE适配仍需独立节点。
旧QAT入口并不理解本规范的所有门槛；未来必须显式接入新manifest与qualified来源链，不能直接沿用旧命令。

## 复现冒烟

```powershell
E:/miniconda/python.exe -B scripts/train_kws_clean.py --manifest build/kws-clean-data-20260924-173015/manifest.json --manifest-sha256 e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698
```

重复两次、获得两个不同输出目录后，用 `scripts/audit_kws_clean_training.py <runA> <runB>` 检查初始/最终/best state及训练history完全一致。
Windows受限令牌可能无法访问外部WAV或Python mode0700临时目录；这属于环境权限错误，不能豁免测试或把错误当PASS。

## 2026-09-25 全量试跑状态

固定seed240925、batch64、2个epoch的全量试跑及独立审计已通过。每轮22056条train、3080条valid，690次optimizer step；最终valid为2059/3080，test未读取。
这是可用的全量训练来源链，不是已收敛teacher。last/best仍没有开放任意resume能力；下一步续训必须验证新来源链，不能允许旧权重混入。
审计入口：`scripts/audit_kws_teacher_pilot.py`；阶段报告：`output/kws_teacher_fullpilot_20260925.md`。

## 2026-09-25 固定20轮训练与独立测试补充

新增 `scripts/continue_kws_teacher.py` 仅接受来源审计通过的全量两轮pilot及其报告SHA；恢复last模型、AdamW与Torch RNG，固定续训epoch3～20，不接受任意旧权重来源。原始 `train_kws_clean.py` 的fresh-only约束不变。

本轮固定seed240925、batch64。epoch1～8学习率0.001，epoch9～20按预写入计划cosine下降至0.00001；按valid正确数选择best、平分择早，不用test选模。累计6900次optimizer step。最终选中epoch9，valid=2748/3080（89.22%），重放逐位一致，浮点部署迁移最大logits误差6.67572021484375e-06。

`scripts/evaluate_kws_teacher_holdout.py` 检查来源与读取账本、写入排他测试申请及冻结记录后，才加载test波形。正式测试得到2659/3035（87.61%）。`scripts/audit_kws_teacher_holdout.py` 从保存的逐样本预测独立重算并通过，不重新推理。

此结果是 **FP32 teacher + FP32 log-Mel** 的自定义来源隔离12类基准成绩，不是新W8A8或RTL分类精度。测试分数公开后不能持续据此调参又宣称同一test是全新盲测；后续最终验收需要额外封存数据或事先明确新协议。`teacher_qualified=false` 不自动改为部署批准。

完整结果与限制：[独立准确率报告](E:/24212020150/intern/achieve_memory/output/kws_teacher_reliable_accuracy_20260925.md)。

## 2026-09-25 低学习率分支与统计诊断

新增独立入口 `scripts/refine_kws_teacher.py`，仅接受上述已审计父模型，从epoch9 best恢复并固定训练12轮。新轮次valid最高2679/3080（86.98%），未超过原2748/3080（89.22%）；选模保留原基线。

对该分支last做一次train-only BN/SSN统计重估，valid由2667/3080（86.59%）提升至2704/3080（87.79%），仍未超过原模型。30个BN模块仅运行统计buffer变化，所有可学习参数不变；重载重放、浮点部署迁移、两项独立审计均通过。

本轮总体退步主要集中在silence：原baseline valid silence为252/257，分支last为127/257，统计重估后159/257；speech-only则由88.42%提高到89.98%/90.15%。后续优先检验train静音/噪声覆盖，不能把valid/test噪声纳入训练或改变valid定义来提高分数。

本轮test读取0，没有新的test准确率，旧87.61%不能套用到候选模型。完整记录：[续训与统计诊断报告](E:/24212020150/intern/achieve_memory/output/kws_teacher_refinement_result_20260925.md)。

## 2026-09-25 静音增强配对实验

新增 `tools/kws_silence_training.py` 与 `scripts/train_kws_silence_diversity.py`，保持上一轮起点、优化器、12轮学习率、speech增强不变，只增加train silence多样性。私有RNG seed440925，不改变主RNG；增强混合为原样25%、train源动态裁剪25%、独立程序噪声45%、全零5%。valid/test定义不变。

最佳新增第8轮valid=2799/3080（90.88%），较原基线2748/3080（89.22%）多正确51条。speech-only从88.42%提高到90.05%，silence从252/257提高到257/257；但speech误报为silence从21条增至25条，不能把silence recall全对解读为完美判别。

同轮对照：原配方第8轮2671/3080，新增强2799/3080；silence多正确133条、speech少5条。12轮silence均为257/257。配对样本账本与主RNG逐位一致、22056个增强事件来源检查、模型/步数/选模/保存预测独立审计均通过。浮点部署迁移最大logits误差7.62939453125e-06，valid混淆矩阵一致。

此为新的FP32开发候选，非W8A8、非最终部署批准。test读取0，旧87.61%不适用于新候选。下一阶段先检验训练配方的seed稳定性，继续关注unknown/go/down及静音误报；正式测试仍需事先固定协议。

完整结果：[静音增强配对训练报告](E:/24212020150/intern/achieve_memory/output/kws_silence_diversity_result_20260925.md)。
