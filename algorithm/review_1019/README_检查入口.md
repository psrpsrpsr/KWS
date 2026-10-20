# 网络优化和量化结果：审阅包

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
