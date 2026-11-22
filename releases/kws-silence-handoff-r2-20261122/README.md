# KWS 静音门控最优方案研究与 RTL 落地交接

这是目标导向的R2交接包。**接手人的主线是继续优化与微调“模板＋约半秒收尾”，用公平对照判断最优方案，然后推进到硬件RTL实现和验证。** 旧R1包侧重已有软件结果复现；本版补入可训练权重/模型源、固定FE校准与评估资产、生产RTL及TB，并新增具体任务书。历史报告保持原样，其“仅软件”是过去完成范围，不是后续工作的终点。

## 可直接转交的工作说明

本项目希望降低KWS持续监听时NN计算与SRAM访问的开销，复用现有FE的活动信息，在静音期间暂停NN并在语音到来时恢复，避免另加独立VAD网络。前期已基于当前VB31、BN/ReLU和8/8/16/16通道模型比较冻结、重置与静音模板恢复；“模板＋约半秒收尾”在理想边界的纯静音条件下能保持基线识别表现并明显减少NN更新，但真实背景和实际FE门控仍有新增漏检，尚未证明最优。接手后的重点是以该方案为主候选，建立与当前整数部署一致的可微流式训练和状态恢复流程，开展针对背景、语音尾部与唤醒起音的微调，并与同等训练预算的冻结等方案公平比较，确定质量、延迟和能耗约束下的优选方案；随后把模型、模板和控制时序固化为接口契约，完成FE到NN活动门控、安全入睡、模板装载和唤醒缓存的RTL落地，最终通过软件到RTL一致性及实际访问/能耗验证形成可复现交付。基线指标对齐是微调准备环节，最终目标是经研究选型并能在硬件运行的静音门控方案。

## 接手后先看什么

1. **当前任务书**：`docs/plans/kws_quiet_template_sw_to_rtl_20261122.md`，规定S0至H2各阶段、训练方法、对照、接口、验证和交付物。
2. **研究配置草案**：`configs/kws_quiet_template_research_r1.json`，明确主候选50低帧、训练控制与待定义预算。它是研究计划，不是已经实现的训练命令。
3. **历史基础**：九页Word及R1/R2报告，位于`docs/overview/`和`docs/verification/kws_silence_gate*/`。252次错误事件不是252条有限分类错误。
4. **训练起点**：`model/hamming_qat_integer_with_source_1021/`的模型源与`evidence/qat/best.pth`；`tools/kws_v3_model.py`的固定FE校准、69边界导出与ABI2评价链路。
5. **策略评价**：`tools/kws_silence_stream.py`、`kws_silence_fair.py`、`kws_silence_cost.py`。这些整数参考不可直接反传；源包历史81边界QAT与Q20指标也不等于ABI2。
6. **RTL入口**：`rtl/kws/stream/`、`rtl/kws/frontend/`、`rtl/kws/compute/`及`rtl/kws/soc/files.f`；具体修改与验证位置见任务书第五、六节。

## 包内资产和边界

包含两轮完整研究归档、训练源checkpoint与许可、G1校准/结果归档、固定FE校准/验证/测试缓存、当前生产NPU RTL、生成绑定、必要TB/遗留支持、仿真runner、特征流与PCM fixture。原始模型源中的训练脚本包含旧路径和缺失外部依赖，**尚不能开箱直接训练**；实现可移植流式微调入口就是本次交接任务的一部分。需要另行准备授权的完整训练PCM和新麦克风/说话人holdout，不能把R1/R2已研究语料当新盲测。

固定FE缓存归档目录名含旧CAF1，但本版只复用其中输入缓存/索引作为桥接基础；不能把旧CAF1权重当VB31。源包94.62%是历史Q20参考，当前ABI2有限101帧验收94.32%须按G1身份核对。旧资产/历史报告不证明新训练模型或新RTL通过。

本版包括生产NPU和相关测试入口，不包含整个PULP CPU/外设SoC工程、EDA安装、库单元/实体Macro或工艺功耗视图。后续完整SoC集成与物理签核仍需对应工程及工具，包内NPU/PCM路径可作为RTL实现起点。未跟踪VAD目录、用户未提交文件和9月旧teacher静音训练不混入本版。

## 解压和恢复

在新目录解压，进入`kws_silence_sw_to_rtl_handoff_20261122`：

```powershell
python -B scripts/package_kws_silence_sw_to_rtl_20261122.py verify
python -B scripts/package_kws_silence_sw_to_rtl_20261122.py restore
python -B -m unittest tools.test_kws_silence_stream tools.test_kws_silence_policy tools.test_kws_silence_fair tools.test_kws_silence_cost tools.test_kws_silence_fair_analysis -v
python -B model/hamming_qat_integer_with_source_1021/load_model.py
```

恢复只校验/还原资产，不训练。校验与恢复依赖Python标准库；软件评价需NumPy/CPU PyTorch/soundfile，绘图需matplotlib，历史Word重建需python-docx，训练环境需接手人配置。所有新实验使用新输出目录，不覆盖任何原checkpoint、协议、模板或结果。

RTL命令是后续具备仿真器时的入口，本次打包未运行EDA：

```powershell
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --fixture build/kws_v3/stream_r1 --top kws_npu_stream_tb --out build/quiet_handoff_feature_new
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --fixture build/kws_v3/stream_pcm_r2 --top kws_pcm_stream_tb --out build/quiet_handoff_pcm_new
```

`--xsim-bin`按本机EDA安装设置。生产实现以`rtl/kws`为准，完整旧TB引用的少量`rtl/v1/abi2`支持已按filelist带入。本版没有实现新静音门控RTL，也没有执行软件微调；任务和输入已整理供接手人继续完成。
