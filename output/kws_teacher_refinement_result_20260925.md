# Teacher 续训与 BN/SSN 统计诊断结果

日期：2026-09-25。状态：固定12轮续训及单次统计诊断完成，两个独立审计均通过。本轮没有重新评估test，也没有替换RTL/UVM权重。

## 结论

**仅降低学习率继续训练，没有超过原模型。当前保留原epoch9基线。**

但逐类结果明确了总体退步来自哪里：续训后speech整体进步，silence明显退步；BN/SSN统计重估可以恢复一部分silence表现，仍不足以超过原基线。下一轮应优先检验静音/背景噪声泛化，而不是简单追加训练轮数或扩大网络。

以下所有本轮比较均为 **valid**，不是test：

| 模型/处理 | 总体正确数 / 3080 | 总体准确率 | speech-only | 10关键词 | silence recall |
|---|---:|---:|---:|---:|---:|
| 原epoch9基线，保留 | 2748 | **89.22%** | 88.42% | 89.67% | **252/257，98.05%** |
| 本轮最后一轮，未重估统计 | 2667 | 86.59% | 89.98% | 91.23% | 127/257，49.42% |
| 同一最后一轮，仅重估BN/SSN统计 | 2704 | 87.79% | **90.15%** | **91.35%** | 159/257，61.87% |

speech-only含unknown，不含silence，共2823条；10关键词共2566条，仍以12类输出判断正确。

最后一轮相对原基线：speech多正确44条，silence少正确125条，合计少正确81条。统计重估后相对原基线：speech多正确49条，silence少正确93条，合计少正确44条。

因此不能说“网络所有类别都越训越差”，也不能只引用91.35%的关键词分数而忽略silence失败。

## 1. 实际执行的训练

- 从已审计的epoch9 best分支，恢复权重、AdamW状态和Torch RNG；不是接着epoch20 last训。
- 固定12轮；学习率从0.0003按cosine下降至0.00001。
- 网络、FP32前处理、manifest、batch64、增强、weight_decay与clip保持不变。
- 每轮22056条train，3080条valid；新增4140次优化器更新，分支累计7245步。
- CPU2线程，训练入口耗时2229.53秒（约37.2分钟）；不停止其他并行任务。
- 原基线作为round0参加valid选模，同分择早；无改善不替换。

| 新训练轮次 | valid正确数 | valid准确率 |
|---|---:|---:|
| 1 | 2679 | 86.98% |
| 2 | 2651 | 86.07% |
| 3 | 2656 | 86.23% |
| 4 | 2640 | 85.71% |
| 5 | 2662 | 86.43% |
| 6 | 2663 | 86.46% |
| 7 | 2661 | 86.40% |
| 8 | 2671 | 86.72% |
| 9 | 2664 | 86.49% |
| 10 | 2670 | 86.69% |
| 11 | 2677 | 86.92% |
| 12 | 2667 | 86.59% |

新增训练轮次最好为round1的86.98%；含原基线的最终best仍为round0的89.22%。训练CE的batch均值从0.37495降至0.31866，但总体valid没有相应改善。这里只说明本次配方/seed未获益，不否定所有降低学习率的策略。

## 2. 统计诊断的范围与发现

诊断在执行前固定：仅取本次续训last，一次全量train、无增强、不利用标签优化；模型eval，仅BN模块train，dropout关闭，重置运行统计后以momentum=None累计平均批次统计。它不是精确的全体样本合并方差估计。

BN默认在推理时使用运行均值和方差，momentum=None表示累计平均，参见[PyTorch 2.10官方说明](https://docs.pytorch.org/docs/2.10/generated/torch.nn.BatchNorm2d.html)。本地SSN内部也使用BatchNorm2d，因此一起重估。

- 共30个BN模块（含SSN内部），每个完整处理345个batch。
- 独立比较checkpoint确认：仅90个运行统计/计数buffer变化；卷积权重、分类器及BN/SSN可学习仿射参数逐位不变。
- 同一权重的总体valid增加37条正确，即 **+1.20个百分点**；其中silence增加32条，speech增加5条。
- 校准后相对原基线仍少44条正确，即 **低1.43个百分点**，所以不提升为新的best。
- 候选保存后重新加载，valid logits逐位重放；浮点部署迁移最大logits绝对误差6.67572021484375e-06，通过rtol=1e-4/atol=1e-5。

统计量改变确实影响了本例的valid表现；但仅凭这个实验，不能断言统计估计就是所有退步的唯一根因，也不能把它描述成已确认的RTL或量化bug。

## 3. 下一步值得优先检验的训练方向

已确认的事实是silence泛化退步。当前训练silence仅来自独占的两个train噪声源，且沿用固定裁剪/增益；valid使用另外两个噪声源。来源隔离应继续保留，不能为了提分把valid噪声放回train。

工作假设：当前训练对有限噪声源/静音分布逐渐过拟合，BN统计偏差也贡献了一部分误差。该假设需要新的train/valid对照实验验证，尚不是完整因果结论。

建议下一轮只改变train的silence生成/增强覆盖（例如仅基于train源的动态裁剪/幅度变化、独立生成的噪声），保持网络与数据隔离；提前固定实验预算，分别观察总体、silence、unknown和关键词指标。不能靠改变valid定义或删去难例获得分数提升。

本轮尚未开始该新配方，也未进行新W8A8 QAT。无需因此修改NPU RTL。

## 4. 审计与测试边界

- 续训读取：train 264672次、valid 49280次、test 0次。
- 统计诊断读取：train 22056次、valid 12320次、test 0次。
- 6项续训门控单元测试、6项统计重估单元测试均通过。
- 两个独立审计分别核对来源/源码/产物哈希、完整逐样本读取、模型tensor、优化器步数或BN变化范围，并从保存logits重算valid混淆矩阵。
- 源数据、外部训练代码、旧模型、生产RTL/UVM未修改；没有Git提交或推送。
- 此前 **87.61% test准确率仍只属于原epoch9模型**。本轮候选没有新的test准确率，不能套用旧分数。
- test结果已公开；继续开发仍使用train/valid，最终盲测需要另行明确封存数据/评估协议。

## 5. 证据与文件

- [执行前计划及追加诊断定义](E:/24212020150/intern/achieve_memory/output/kws_teacher_refinement_plan_20260925.md)
- [12轮训练报告](E:/24212020150/intern/achieve_memory/build/kws-teacher-refine-20260925-024412/report.json)
- [训练独立审计](E:/24212020150/intern/achieve_memory/build/kws-teacher-refine-20260925-024412/independent_audit.json)
- [完整训练历史](E:/24212020150/intern/achieve_memory/build/kws-teacher-refine-20260925-024412/history.json)
- [统计诊断报告](E:/24212020150/intern/achieve_memory/build/kws-teacher-bn-diagnostic-20260925-032219/report.json)
- [统计诊断独立审计](E:/24212020150/intern/achieve_memory/build/kws-teacher-bn-diagnostic-20260925-032219/independent_audit.json)
- [统计诊断候选，仅供分析](E:/24212020150/intern/achieve_memory/build/kws-teacher-bn-diagnostic-20260925-032219/candidate.pth)
- [继续保留的原best模型](E:/24212020150/intern/achieve_memory/build/kws-teacher-epoch20-20260925-014637/best.pth)

```text
续训report SHA256: 015b3470119424ab65e202e36d5a78e5d2c897563df1fbc44c2b2aa459bba7ba
统计诊断report SHA256: 7720a117c41a33177ddf95d6bc847e43af321f20d7fa05183ab2c8389166c64f
统计诊断candidate SHA256: e4ee5363e95eb995f67bd600590325bde93dc82cccefb5e2598998eb283ffd1d
```
