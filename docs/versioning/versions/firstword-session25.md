# 二十五轮连续会话训练

2026-12-04。在软件整数参考上对比从 220 步模型出发的两种训练输入。训练与开发录音及说话人同本轮新测试集隔离。开发集各取一个候选，确认器固定。连续组第 24 轮在新 330 条目标命令上首次按时认对 284 条，裁剪组第 21 轮为 278 条，已部署版本为 279 条。源帧延迟采用软件确认计时。

复现脚本为 `scripts/research/session25_firstword.py`（prepare、crop、full）和 `scripts/research/report_session25_firstword.py`（data、report）。需先恢复 firstword-epoch20、firstword-r6 及关联基线资产。前 20 个裁剪检查点沿用上轮归档。新归档包含训练会话特征及标注、新测试特征、两组新检查点的权重与模板、两个入选模型的完整导出，以及最终 Adam 状态。

`releases/firstword-session25/assets.zip` 的 SHA-256 为 `3bbfaf4bec47e0d16f890a48c5216e57a0608ca41dd694c99050bd711f099081`。归档核对 1,037 个工作区资产。首批 6 段训练会话的全部有效帧及整数分数已与参考比对。本次证据范围为软件，逐轮指标、配对差异及旧验证集复测见[实验报告](../../verification/firstword_session25/README.md)。
