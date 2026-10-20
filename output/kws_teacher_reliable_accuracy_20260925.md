# 新 teacher 独立准确率评估报告

日期：2026-09-25。状态：固定 20 轮训练、valid 选模、一次正式 test 推理与独立统计审计均完成。

## 1. 可用于汇报的结论

**新 FP32 BCResNet teacher + FP32 log-Mel，在隔离后的 3,035 条 test 上正确 2,659 条，top-1 准确率为 87.61%。**

本次训练不载入旧 learned weights；train / valid / test 的有效 PCM、说话人及源文件 SHA 均无跨集合交集。模型仅根据 valid 选出，并在 test 推理前冻结。这是一份有来源链、有逐样本证据的独立评估结果。

“评估可靠”不等于“精度已经足够高”。本轮仍有 376 条错误，尚不宜宣称模型已达到最终产品目标；也不能把这一结果写成 NPU 的新 W8A8 准确率。

| 指标 | 结果 | 范围 |
|---|---:|---|
| valid top-1 | 2,748 / 3,080 = 89.22% | 选模用，不是独立测试 |
| test top-1 | 2,659 / 3,035 = 87.61% | 全部 12 类 |
| test balanced accuracy | 87.58% | 12 类 recall 的平均值 |
| test speech-only | 2,431 / 2,782 = 87.38% | 含 unknown，不含合成 silence |
| test keyword-only | 2,250 / 2,529 = 88.97% | 10 个关键词，仍在 12 类输出上判正确 |
| speech 说话人分组 bootstrap 95% 区间 | 84.43%～89.97% | 185 位说话人，2,000 次重采样 |
| 总体 Wilson 95% 参考区间 | 86.39%～88.74% | 仅 IID 假设参考，不应忽略说话人/噪声相关性 |

valid 与 test 相差约 1.61 个百分点。不能仅凭这一差值证明不存在任何分布偏差。

## 2. 为什么这次的评估更可信

### 数据划分

| 集合 | 样本数 | speech 说话人数 | 用途 |
|---|---:|---:|---|
| train | 22,056 | 1,469 | 梯度更新、仅训练增强 |
| valid | 3,080 | 188 | checkpoint 选择与结构一致性检查 |
| test | 3,035 | 185 | 冻结后一次正式模型评估 |

- 依据原始 Speech Commands v0.01 语料的本地官方 valid/testing 列表划分 speech；保留清单和哈希。
- 跨 train/valid、train/test、valid/test 的 PCM、speaker、source SHA 交集全部为 0。
- 同集合重复 PCM 的隔离不删除或修改原 WAV。
- unknown 按确定性 SHA 排序抽样，不根据模型表现选样本。
- silence 使用集合独占的背景噪声源：每个集合 2 个源文件，确定性裁剪及增益。
- train 的噪声增强只读取 train 噪声源，valid/test 不做增强。
- 每次加载样本核对源文件 SHA 和有效 PCM SHA；统计审核还逐条核对 index、label 与 PCM 身份。

清单构建/数据完整性审核曾读取 test 音频以建立哈希；“test 封存”指不用于梯度、调参、选模或提前查看模型测试性能，并不声称原始音频字节从未被完整性工具读取过。

### 训练和选模

- BCResNets(base_c=8，num_classes=12)，FP32 log-Mel；不继承旧模型 learned weights。
- 随机初始化后已审核的 2 轮全量 pilot，恢复其 last 模型、AdamW 状态和 Torch RNG，再训练第 3～20 轮。
- seed=240925，batch=64，CPU 2 线程，PyTorch 2.10.0+cpu；AdamW，weight_decay=0.0001，gradient clip=5。
- 第 1～8 轮 lr=0.001；第 9～20 轮按提前写入的 cosine 计划下降至 0.00001。
- 只按 valid 正确数择优；同分选最早轮次。固定 20 轮后选中 **epoch 9**，不是最后的 epoch 20。
- epoch 20 的 valid 为 2,664/3,080 = 86.49%；后期验证表现没有持续改善，不能宣称已经获得最优训练配方。
- 每轮完整遍历 22,056 条 train，共 6,900 次 optimizer step。续训读取日志为 train 397,008 次、valid 64,680 次、test 0 次；父 run 的 test 读取也是 0。
- 续训耗时 2,291.78 秒（约 38.2 分钟），不含此前 pilot；并行负载变化使单轮耗时不同。

### 冻结和测试

测试前保存 checkpoint、清单、训练报告、评估源码、前处理状态的哈希及冻结时间；创建排他的测试申请记录，防止误重复评估。正式推理覆盖全部 3,035 条 test，不更新模型或 BN 状态。

逐样本 logits 和预测已保存。独立审计从这些记录重新计算混淆矩阵和准确率，结果一致；没有再次运行 test 推理，也没有因测试分数而追加训练或重选 checkpoint。

## 3. 逐类结果

下表“正确率”是该真实类别的 recall；precision 表示所有被预测为该类的样本中正确的比例。

| 类别 | 正确 / 总数 | Recall | Precision |
|---|---:|---:|---:|
| silence | 228 / 253 | 90.12% | 95.00% |
| unknown | 181 / 253 | 71.54% | 77.35% |
| down | 187 / 251 | 74.50% | 91.67% |
| go | 196 / 248 | 79.03% | 80.33% |
| left | 235 / 262 | 89.69% | 90.73% |
| no | 218 / 249 | 87.55% | 81.65% |
| off | 235 / 261 | 90.04% | 92.52% |
| on | 222 / 240 | 92.50% | 88.10% |
| right | 234 / 253 | 92.49% | 86.35% |
| stop | 233 / 246 | 94.72% | 95.10% |
| up | 255 / 269 | 94.80% | 81.99% |
| yes | 235 / 250 | 94.00% | 92.52% |

主要混淆包括：unknown→right 29 条、silence→on 25 条、down→go 24 条、down→no 22 条、go→no 20 条、off→up 18 条。这些是观察到的错误分布，不是已经确定的根因。完整矩阵见评估 JSON（行是真实标签，列是预测标签，映射记录在 freeze 中）。

## 4. 与旧结果、NPU 进展的关系

旧报告的 97.56% 使用旧的 3,081 条测试集；当前目录审计发现旧 train/test 有大量重复文件，且旧训练日缺少不可变音频清单。新结果采用重新隔离后的 3,035 条自定义 12 类基准，**不能把分数差全部归因于某一个因素，也不能直接作同基准性能退步比较**。

本轮可靠地回答的是：“这个从干净 train 训练、由 valid 选择的新 teacher，在这份独立 test 上有多准？”答案是 **87.61%**。

- 旧 RTL/UVM 的 bit-exact/任务通过率仍然是硬件实现一致性证据，与分类准确率不同。
- 本轮没有替换 RTL/UVM 的既有 W8A8 权重，没有修改生产 RTL/UVM 或外部训练源码/原始语音。
- 当前新模型仍为 FP32 teacher；尚未完成新 W8A8 QAT，也未验证固定点前处理接入后的分类精度。
- 浮点部署结构迁移已在 valid 验证：最大 logits 绝对误差 6.67572021484375e-06，容差 rtol=1e-4、atol=1e-5；这不等于量化精度验收。
- 训练报告中的 `teacher_qualified=false` 保留原义：本次没有自动授予最终部署批准。

## 5. 限制和建议的后续顺序

这是单个 seed、固定 20 轮的基线，不是最优准确率证明。测试仅覆盖本地语料的独立说话人和两种测试噪声源，不能外推为任意麦克风、远场、混响及连续流场景的准确率；本轮也没有测流式误唤醒率。

建议先在 train/valid 内改进 teacher 训练配方并确认稳定性，再进行干净来源链的 W8A8 QAT 与固定点前处理适配。不要直接把精度尚有明显短板的 teacher 作为最终部署模型。

本次 test 分数与错误分布现在已公开。后续如果持续利用其反馈开发模型，就不能再把同一 test 当作全新盲测；最终验收应准备额外封存数据，或事先明确新的评估协议。重复计算已保存预测用于审计不等于反复调参测 test。

## 6. 证据入口

- [测试前固定的评估协议](E:/24212020150/intern/achieve_memory/output/kws_teacher_holdout_protocol_20260925.md)
- [训练计划](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/plan.json)
- [训练报告](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/report.json)
- [第 3～20 轮完整历史](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/history.json)
- [正式评估报告及完整混淆矩阵](E:/24212020150/intern/achieve_memory/build/kws-teacher-holdout-20260925-022526/report.json)
- [冻结记录](E:/24212020150/intern/achieve_memory/build/kws-teacher-holdout-20260925-022526/freeze.json)
- [逐样本预测](E:/24212020150/intern/achieve_memory/build/kws-teacher-holdout-20260925-022526/predictions.json)
- [逐样本 logits](E:/24212020150/intern/achieve_memory/build/kws-teacher-holdout-20260925-022526/logits.npy)
- [独立重计数审计](E:/24212020150/intern/achieve_memory/build/kws-teacher-holdout-20260925-022526/independent_audit.json)
- [选中的 FP32 checkpoint](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/best.pth)
- [浮点部署结构候选](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/deploy_candidate.pth)

关键 SHA256：

```text
manifest: e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698
best.pth: 99f97c2719317c2ba2fa0baf5342f1d0462e8c10d4034076bd671de42957ba53
training report: f1b04915c6fc874d61cbc29afa50572b7945fc4ee25ffc4786109d441ac04673
test report: d5963b35a0dc498d322603d121fc17fd3e0a25b95262c46321b34cd93d2a717e
```

本轮新增/使用的训练续训检查 6 项、评分及读取记录检查 11 项、独立审计检查 8 项测试全部通过。审计可从既有预测重算，不需要重新做 test 推理；正式测试入口有排他申请保护，请勿为追分而删除该记录。
