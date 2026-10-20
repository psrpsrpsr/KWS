# 静音增强配对训练计划

2026-09-25，在本轮首个valid结果产生前记录。固定12轮，不使用test性能调参。

## 目的

上一轮续训提高了speech-only valid，但silence召回率明显下降。本轮检验扩展train静音分布能否保留语音收益、避免静音退步。噪声覆盖不足是待验证的假设，不是已确认的唯一根因。

## 配对条件

- 从同一epoch9 checkpoint、AdamW状态和Torch RNG开始。
- 对照为 `build/kws-teacher-refine-20260925-024412`，其报告SHA为 `015b3470119424ab65e202e36d5a78e5d2c897563df1fbc44c2b2aa459bba7ba`。
- 固定12轮，lr从0.0003余弦衰减至0.00001，batch64、CPU2线程。
- 网络、FP32前处理、manifest、speech增强、梯度裁剪和优化器均保持不变。
- 新静音增强使用单独Torch generator，seed440925，不消耗主随机数流。
- 结束时要求原始样本读取账本与对照逐字节一致，last checkpoint主RNG状态也一致；否则不接受“配对对照已完成”的结论。

## 唯一改动：train标签0的增强策略

概率在运行前固定，不根据valid结果中途调整：

| 模式 | 抽样概率 | 输入来源 |
|---|---:|---|
| original | 25% | 原清单的train silence保持原样 |
| train_crop | 25% | 仅从两个既有train噪声源随机裁剪，去均值、调整幅度 |
| procedural | 45% | 私有RNG生成高斯序列，FFT频谱按随机指数整形，不使用任何录音 |
| zero | 5% | 全零波形 |

train_crop/procedural的目标RMS按log10均匀覆盖[-4,-1]，即0.0001～0.1；随后RNE、clip到PCM16网格，实际RMS可能因裁剪/量化而不同。procedural的功率谱指数在[-1,2]均匀抽样，DC设为0。未根据valid/test音频估计任何频谱或幅度参数。

真实录音只来自train噪声源，valid/test来源隔离不变；全零等生成训练增强允许重复，不把它们伪称为原清单中的独立录音。

每个静音事件记录原始index/PCM SHA、模式、生成参数、输出PCM SHA；真实噪声裁剪另记train源SHA和offset。语音样本的增强函数与主RNG不变，单元测试对11个非silence标签验证输出与RNG逐位相同。

## 验收

1. 完整12轮，每轮22056 train、3080 valid；baseline重放2748/3080。
2. 原基线纳入选模；只按valid正确数选择，平分择早。无改善不替换原模型。
3. 同时汇报总体、silence、unknown、speech-only及10关键词结果，不只挑一个有利指标。
4. 全部1838×12=22056个静音增强事件有记录，四模式每轮均有命中。
5. 最佳checkpoint重载重放逐位一致；浮点部署迁移通过既有容差。
6. 独立审计验证来源、完整遍历、配对随机数、模型状态、优化器步数及保存logits的混淆矩阵。
7. test推理读取为0；不把旧模型的87.61% test成绩套用到新模型。不替换RTL/UVM的现用权重。

本轮不额外做BN重估，以免在同一对照中混入第二项处理变化。

## 文件

- [训练入口](E:/24212020150/intern/achieve_memory/scripts/train_kws_silence_diversity.py)
- [静音增强实现](E:/24212020150/intern/achieve_memory/tools/kws_silence_training.py)
- [独立审计](E:/24212020150/intern/achieve_memory/scripts/audit_kws_silence_diversity.py)
- [本轮冻结计划](E:/24212020150/intern/achieve_memory/build/kws-silence-diversity-20260925-125215/plan.json)

静音增强6项单元测试与事件审计5项测试均已通过。
