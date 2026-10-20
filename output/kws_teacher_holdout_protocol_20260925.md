# Clean teacher 独立测试协议（2026-09-25）

## 目的与范围

本轮先建立一个可信的 **FP32 BCResNet teacher + FP32 log-Mel 前处理** 精度基线。
它不是新的 W8A8 部署精度，也不是 RTL 的 bit-exact 通过率。
旧模型继续可以作为硬件功能回归基线，本轮不替换 RTL/UVM 使用的权重。

## 固定数据边界

- 清单：`build/kws-clean-data-20260924-173015/manifest.json`。
- 清单 SHA256：`e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698`。
- train / valid / test：22,056 / 3,080 / 3,035。
- 采用原始语料的本地官方划分列表；检查跨集合说话人、有效 PCM 不重叠。
- unknown 按清单规则确定性抽样；silence 使用集合独占的背景噪声源生成。
- 因此这是一个自定义、来源隔离的 12 类基准，不是旧的 3,081 条测试集。
- 训练与验证代码不打开 test 音频；清单构建和一致性审核可以读取音频以计算哈希，不能利用测试性能选模型。

## 在 test 推理前固定训练与选模规则

1. 使用已审核的随机初始化 teacher 的完整两轮训练结果续训；不载入旧模型权重。
2. 总计固定训练 20 轮，seed=240925，batch=64，AdamW，weight_decay=0.0001，clip_grad_norm=5。
3. 第 1～8 轮学习率 0.001；第 9～20 轮按预先写入 `plan.json` 的 cosine 计划下降至 0.00001。
4. 仅 train 做数据增强；valid/test 均不增强。
5. 在全部 20 轮中选 valid 正确数最高的一轮；同分选最早一轮。
6. 验证 checkpoint 重放和浮点部署结构迁移，并审核完整样本读取记录。
7. 不因 test 分数高低增加训练轮数、更改超参数或重新选择 checkpoint。

续训目录：`build/kws-teacher-epoch20-20260925-014637`。

## 一次正式测试与证据

`scripts/evaluate_kws_teacher_holdout.py` 在打开任何 test 波形前：

- 核对父训练记录、源码、清单、checkpoint 与读取记录的哈希和一致性。
- 在训练目录排他创建 `holdout_evaluation_claim.json`，拒绝误触发的重复测试。
- 保存冻结记录：模型/前处理状态、选中 epoch、训练报告、清单、评估代码哈希、环境版本。

随后完整推理 3,035 条 test，保存逐样本 logits、预测和混淆矩阵。
`scripts/audit_kws_teacher_holdout.py` 只重算已保存的预测统计，不再次推理或训练。
失败也保留测试申请记录，不通过删除记录悄悄重新测试。

## 汇报指标与限制

- 全部 12 类的 top-1：正确数 / 3,035。
- 各类样本数、正确数、召回率与精确率；macro recall（balanced accuracy）。
- speech-only（含 unknown、不含合成 silence）与 keyword-only 准确率。
- 总体 Wilson 95% 区间仅作 IID 假设下的参考。
- speech-only 另按说话人分组 bootstrap，2,000 次，seed=240925。
- silence 仅有两种独立测试噪声源，不足以证明对任意环境噪声均有同等泛化。
- 单个训练 seed、20 轮结果可证明本次独立评估的性能，不能证明已达最优精度或量产场景性能。
- 本轮测试结果公开后，后续若反复据此调参，应视为开发反馈；新的无偏验收需要额外封存的数据或预先固定新的评估协议。

本文件在正式 test 推理之前撰写，不预填任何测试准确率。
