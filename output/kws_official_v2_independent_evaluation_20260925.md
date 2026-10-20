# 官方 Speech Commands v2 独立语音评估（2026-09-25）

## 目的和边界

检验旧模型在未与**当前可追溯历史数据**重叠的公开语音上是否仍然有效，而不是先假定旧模型性能差。暂停继续训练，不根据这次测试结果筛选样本、修改模型或选择 checkpoint。

旧训练当时没有完整不可变的数据清单，因此本次只能证明与现有可审计数据隔离，不能证明从未存在过任何未知历史数据。软件整数参考推理不等于这批音频已经重新跑过 RTL/UVM。

## 官方来源

- [TensorFlow Datasets 官方构建代码](https://github.com/tensorflow/datasets/blob/master/tensorflow_datasets/datasets/speech_commands/speech_commands_dataset_builder.py)
- [官方校验表](https://github.com/tensorflow/datasets/blob/master/tensorflow_datasets/datasets/speech_commands/checksums.tsv)
- 完整包：`https://storage.googleapis.com/download.tensorflow.org/data/speech_commands_v0.02.tar.gz`
- 测试包：`https://storage.googleapis.com/download.tensorflow.org/data/speech_commands_test_set_v0.02.tar.gz`

| 文件 | 字节数 | SHA256 |
|---|---:|---|
| speech_commands_v0.02.tar.gz | 2428923189 | af14739ee7dc311471de98f5f9d2c9191b18aedfe957f4a6ff791c709868ff58 |
| speech_commands_test_set_v0.02.tar.gz | 112563277 | cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df |

## 预先确定的审计与取样规则

1. 对旧训练仓库 `data` 下所有 WAV 建立排除清单，包含原始 v1、历史 train/valid/test、派生副本。文件逐个读取，重复内容缓存只减少解码次数，不跳过内容校验。
2. 候选来自完整 v2 的官方 `testing_list.txt`。本次做的是**这部分候选测试语音**的逐项内容审计，不声称已对整个 v2 的每个训练样本做内容审计。
3. 排除文件 SHA256 重叠、解码 PCM 重叠、补零/裁剪到一秒后的有效 PCM 重叠，以及与全部已知历史数据共享说话人 ID 的候选。
   历史派生目录包含 16 kHz 单声道 FLOAT WAV 静音；这类参考文件额外按 `round-to-even(x*32768)` 并饱和转换为 PCM16 后参与排除。候选官方语音仍必须为 PCM16，不借此放宽候选格式。相关解码单测已覆盖。
4. 对剩余候选，用 64 频带谱特征找最近 8 条历史语音，核对 ±1600 点位移内的绝对波形相关系数；≥0.995 时排除。此方法可筛查部分增益/小位移变换，**不是任意音频变换的穷举证明**。
5. 收入全部符合条件的十个关键词；unknown 依文件 SHA256 排序选前 `ceil(关键词数/10)` 条。规则不参考模型输出。
6. 静音不进入本次测试。即使噪声裁剪不同，也不能把同一个已用背景噪声源算作新独立来源。
7. 至少十个关键词与 unknown 都有样本，且总说话人不少于 30，才允许推理。推理入口再次验证新 teacher 训练清单中所有数据源均被排除审计覆盖。
8. 保留原来的 12 类输出：silence=0、unknown=1、down=2、go=3、left=4、no=5、off=6、on=7、right=8、stop=9、up=10、yes=11。语音被预测成 silence 仍算错误。

## 固定的模型比较

| 模型 | checkpoint | 前处理 / 推理 |
|---|---|---|
| 当前 NPU 旧 W8A8 | hw_qat_w8a8/best.pth；SHA256 4fbe339b… | 原 FP32 LogMel → INT8 边界 → 编译整数网络 |
| 旧定点前处理 W8A8 | hw_qat_e2e_w8a8/deploy_best.pth；SHA256 815afd99… | 固定点 LogMel → 编译整数网络 |
| 新 teacher | kws-silence-diversity-20260925-125215/best.pth；SHA256 b50d3871… | FP32 LogMel → FP32 网络 |

三者使用完全相同的输入 WAV 与标签，每套使用其冻结的原前处理。这个比较是系统结果比较，不能把差异全部归因于训练方法，因为网络精度和前处理也可能不同。

## 证据目录和实现

运行目录：`E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940`

- `archives/`：下载包与 HTTP 来源回执。
- `download_report.json`：官方哈希验证与安全解压结果。
- `audit/`：初次单线程尝试的预声明记录；因读取性能中止，**不是正式完成结果**。
- `audit_complete/`：第一次并行尝试，遇到历史 FLOAT WAV 后停止，**不是完成结果**。
- `audit_complete_v2/`：支持历史 FLOAT WAV 后的正式完整审计、排除原因、冻结 manifest。
- `evaluation/`：推理前 freeze、每条预测、原始 logits、汇总结果（仅审计通过后生成）。
- 下载脚本：`scripts/download_kws_v2_official.py`。
- 审计脚本：`scripts/audit_kws_v2_independent.py`；辅助和单测：`tools/kws_independent_audit.py`、`tools/test_kws_independent_audit.py`。
- 评估脚本：`scripts/evaluate_kws_v2_independent.py`。
- 独立结果复核：`scripts/verify_kws_v2_evaluation.py`，只重算已保存预测，不重新推理。

## 结果

### 下载与隔离审计：通过

- 两个官方包都通过预先固定的 SHA256 和字节数校验，安全解压完成。
- 历史排除语料：308,963 个 WAV，64,794 种文件内容，1,881 个可解析说话人；其中 PCM16 306,594 个、FLOAT 2,369 个。
- 官方 v2 测试候选 11,005 条。6,228 条命中旧文件/PCM 内容，6,274 条命中旧说话人，275 条命中候选内部重复。**这些原因有交集，不能相加当作排除总数。**
- 筛查后符合条件的语音共 4,513 条；近重复启发式没有发现额外命中，不代表任意变换都已排除。
- 按预声明配比冻结 **1,802 条、62 个独立于已知历史语料的说话人**，其中关键词 1,638 条、unknown 164 条。
- v2 六个背景噪声文件全部与历史数据同哈希，故不测试 silence。
- 已额外核查所选样本不存在候选清单内同 PCM 不同标签冲突。
- 冻结 manifest SHA256：`b24db31fbb7d3aad9159d036b5b1ef1b36505c1fa76bd62f3a3ec018bc55341d`。

| 类别 | 样本数 |
|---|---:|
| unknown | 164 |
| down | 161 |
| go | 171 |
| left | 157 |
| no | 166 |
| off | 161 |
| on | 157 |
| right | 162 |
| stop | 160 |
| up | 170 |
| yes | 173 |

### 模型结果

三套模型均完成 1,802 条推理。推理前后模型/前处理状态不变，模型和代码文件哈希不变，逐条预测与保存的 logits 独立重算一致，`independent_recount.json` 判定通过。

| 冻结模型 | 正确/总数 | 语音子集准确率 | 十关键词准确率 | unknown 召回率 | 说话人 bootstrap 95% 区间 |
|---|---:|---:|---:|---:|---|
| 当前 NPU 旧 W8A8 | 1658/1802 | **92.01%** | 93.65% | 75.61% | 88.86%–94.55% |
| 旧定点前处理 W8A8 | 1664/1802 | **92.34%** | 93.47% | 81.10% | 89.01%–94.94% |
| 新 FP32 teacher | 1501/1802 | **83.30%** | 85.35% | 62.80% | 79.18%–86.91% |

区间使用说话人为抽样单位，2,000 次 bootstrap，seed=240925；其含义限于这批数据和本次规则，并非所有部署环境的性能保证。

### 逐类召回率

| 类别 | 当前 NPU 旧 W8A8 | 旧定点前处理 W8A8 | 新 teacher |
|---|---:|---:|---:|
| unknown | 75.61% | 81.10% | 62.80% |
| down | 86.34% | 85.09% | 73.91% |
| go | 92.98% | 91.81% | 71.35% |
| left | 98.09% | 98.73% | 88.54% |
| no | 95.78% | 96.99% | 91.57% |
| off | 95.03% | 95.03% | 88.20% |
| on | 87.26% | 87.90% | 84.08% |
| right | 93.21% | 92.59% | 83.95% |
| stop | 97.50% | 97.50% | 93.75% |
| up | 91.18% | 91.18% | 83.53% |
| yes | 98.84% | 97.69% | 94.80% |

### 配对比较

当前 NPU 旧模型与新 teacher 使用相同的 1,802 条输入：

- 两者都正确：1,467 条。
- 仅旧 NPU 模型正确：191 条。
- 仅新 teacher 正确：34 条。
- 两者都错误：110 条。
- 新 teacher 比旧 NPU 低 **8.71 个百分点**；按说话人配对 bootstrap 的差值 95% 区间为 **−11.12 至 −6.71 个百分点**。

旧定点版本仅比旧 NPU 版本多正确 6 条（0.33 个百分点）；不能据此认定定点前处理本身更好，因为两套权重不同，本次也未证明该小差异具有统计意义。

## 结论与下一步建议

1. **旧模型具备实际泛化能力，不应仅因历史测试重叠而否定旧参数。** 历史重叠说明当时的评估证据不足，并不等于旧模型训练失败；本次新增独立语音提供了更可信的支持。
2. **保留当前 NPU W8A8 作为工程基线，不建议现在换成新 teacher，也不建议继续无目标地重训。** 本轮没有修改任何模型参数、RTL/UVM 或启动新训练。
3. 旧定点前处理版本也达到 92.34%，支持继续研究其硬件实现；但它与当前 NPU 模型是不同 checkpoint，后续集成必须明确版本，不能直接混用权重或量化参数。
4. 当前旧 NPU 的主要可见短板是 unknown（75.61%）、down（86.34%）和 on（87.26%）。新 teacher 的本次表现明显更弱，但本实验没有定位其原因，不把差异简单归因于量化或某个训练环节。
5. **仍未覆盖独立静音、连续背景音误触发率、实际麦克风/噪声场景，以及本批语音的 RTL/UVM 回归。** 因此不能宣称完整 KWS 产品质量已经达标，也不能把这里的分类准确率当作硬件 bit-exact pass rate。
6. 本测试集已经揭示结果。后续如据此修改模型或前处理，它只能作为已见回归集，最终泛化验收应另保留新的盲测来源，不能反复调参后仍称它是首次独立测试。

## 可复查证据

- [官方下载与校验回执](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/download_report.json)
- [正式重叠审计报告](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/audit_complete_v2/audit_report.json)
- [冻结语音清单](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/audit_complete_v2/manifest.json)
- [推理前模型/代码冻结记录](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/evaluation/freeze.json)
- [完整指标与混淆矩阵](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/evaluation/result.json)
- [独立复核与配对统计](E:/24212020150/intern/achieve_memory/build/kws-v2-independent-20260925-213940/evaluation/independent_recount.json)

汇总结果 SHA256：`040155f554d6e1488a1fe5e6bf2d4998651e4a828ec77af77b8b6f398dccc461`。

工具验证：审计辅助 8 项单测通过；5 个新增实现文件 AST 解析通过；合成零输入的 FP32 LogMel→INT8 网络及定点前处理接口检查通过；正式三模型推理与独立结果复核通过。
