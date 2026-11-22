# KWS NPU 静音门控软件研究交接包

交接日期：2026年11月22日。请先阅读下面的交接摘要，再看九页Word总结和两轮完整报告。本包保存代码、测试、文档、模型与输入证据；没有在本次打包中执行训练或新增硬件研究。

## 可直接用于交接的摘要

本研究针对KWS持续监听时NN计算与SRAM访问带来的开销，希望复用现有FE的声音活动信息，在安静时暂停不必要的NN更新、声音到来时恢复识别，避免另加独立VAD网络。研究固定当前VB31部署模型、BN/ReLU及8/8/16/16通道、整数FE和ABI2，已完成软件评估，尚未训练或修改硬件。目前发现FE能反映声音强弱，但简单门限仍不能兼顾真实背景休眠与语音保留；冻结会残留旧词历史，重置存在冷启动漏检。预存静音模板加约半秒收尾是较有希望的候选，在理想边界、三秒纯零间隔的200例中保持基线检出与错误事件，NN更新减少39.37%；但全1000个含背景条件样本仍有9个基线成功B变为漏检，实际FE门控也未达到无损，且这些工作量数据不是实测功耗。后续应先对齐原94.32%有限片段分类与连续触发指标，明确退化来自模型、上下文还是事件规则，再补充真实麦克风背景和新的说话人数据；必要时在相同拓扑与量化约束下比较模板加半秒和冻结加一秒的状态感知微调，软件验证通过后再讨论硬件门控与物理能耗。

## 阅读和代码入口

1. `docs/overview/KWS_NPU静音门控研究总结_20261117_R1.docx`：九页总结，含状态、收尾、成本与后续顺序。
2. `docs/verification/kws_silence_gate_sw_r1_20261111/README.md`：R1探索，FE统计、unknown、冻结残留、冷启动与背景门限。
3. `docs/verification/kws_silence_gate_fair_r2_20261116/README.md`：R2公平矩阵及事后H51边界校验。
4. `docs/versioning/evidence/kws-silence-summary-r1-20261117/metric_clarification.json`：252次B错误事件涉及170条case，103条也检出B；不能解释为252条有限分类错误。
5. `scripts/research/kws_silence_fe.py`与`kws_silence_fe_eval.py`：现有整数FE及活动分数探索。
6. `tools/kws_silence_stream.py`：冻结、合法重置和模板前缀等价模拟；`tools/kws_silence_fair.py`和`kws_silence_fair_exact_tail.py`：公平矩阵和独立追加校验。
7. `tools/kws_silence_cost.py`：启动感知逻辑成本与快照验证。217帧模拟初始化、快照装入证明与预存模板成本分开计量。
8. `scripts/research/analyze_kws_silence_fair*.py`及对应测试：逐例新增漏检、错误事件与逻辑成本分析。

## 包含的资产

- R1五个、R2二十一个原始分卷，原字节保留。模型canonical、ABI2镜像、选择音频及许可、连续特征、mask、logits、逐例结果、失败/弃用/中断与恢复记录均可恢复。
- 受控`build/kws_v3/stream_r1/`全93项fixture、固定FE系数和软件依赖、ABI schema与生成绑定。
- 四份生产RTL及Macro配置仅作为逻辑成本的只读依据，不构成完整硬件工程或新硬件验收。
- `MANIFEST.json`逐项记录路径、大小和SHA-256。ZIP外另生成压缩包SHA回执。包内保留项目相对目录。

不纳入用户未跟踪的`VAD/`目录、编辑器临时文件、其他SoC在研改动或整个仓库。早期2026年9月teacher静音增强训练使用不同模型/FE，不是本轮部署模型门控研究，也未混入主包。

## 校验和恢复

解压到新目录，进入`kws_silence_handoff_20261122`。校验及恢复只依赖Python标准库：

```powershell
python -B scripts/package_kws_silence_handoff_20261122.py verify
python -B scripts/package_kws_silence_handoff_20261122.py restore
```

恢复会逐分卷核对SHA，并拒绝覆盖不同字节的已有文件。相同模型/输入在两轮中重复出现属于正常情况。推荐只在这个新解压目录操作，禁止对原研究记录执行reset、clean或覆盖输出。

软件执行需要NumPy、CPU PyTorch和soundfile；绘图另需matplotlib，Word重建另需python-docx。本次交接核验环境版本另见`runtime_environment.json`；不自动安装软件，也不保证任意环境下都能逐字节生成相同ZIP。

恢复后先运行定向测试：

```powershell
python -B -m unittest tools.test_kws_silence_stream tools.test_kws_silence_policy tools.test_kws_silence_fair tools.test_kws_silence_cost tools.test_kws_silence_fair_analysis -v
```

重放完整R2矩阵会耗时，需使用从未存在的新输出目录；原始`results`、协议和fixture不可覆盖：

```powershell
python -B tools/kws_silence_fair.py --manifest build/silence_gate_fair_r2_20261116/data_r2/test_manifest.json --split test --output build/kws_silence_handoff_replay_new
```

重放所选样本不要求重新下载完整GSC；从原库重新选样仍依赖原始完整数据集，路径见历史协议。音频原许可及变换记录在两轮分卷中保留。

本包包含R1/R2研究所选输入，不额外复制完整GSC或原3081条分类验收的全部输入。后续若开展原94.32%分类基线桥接，需要另按`docs/versioning/versions/kws-v3-20261028.md`恢复相应验收资产，不能把本包的200条B当作原3081条测试集。

## 结论和验收边界

模型镜像SHA-256为`855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`。研究锚点为`ea8c582`与标签`kws-silence-gate-fair-r2-20261116`，总结为`1c610ac`。具体打包输入由清单绑定，不能只凭当前文件名或日期判断版本。

三种状态同一列使用相同门控mask。oracle使用clip标注，不能代替可部署FE。正式H50只保留49个低帧，H51保留50个低帧，后者是同语料上的事后校验。1000case复用200条B，不是新的独立盲测；原训练重叠未排除。复制与帧更新只是逻辑代理，恢复时钟、SRAM动态/漏电与整芯片节能尚未测量。研究事件规则尚未完成产品FAR/FRR验收。

本包仅用于软件交接。没有将SoC已有的其他时钟门控误称为已部署的静音门控，没有新增训练、RTL改动、硬件仿真或远端推送。
