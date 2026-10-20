# 网络结构改动统计：审阅入口

请先看[统计表与两种建议训练改动](统计表与两种建议训练改动.md)。交付重点：19候选完整统计表，以及align8_down、bn_all两种建议和选择依据。

包内project/t/a/rtl/v1/research/bcresnet_setup/保留原目录层级（简化名称以适应Windows路径长度），含统计脚本与依赖、hardware_screening JSON/CSV/历史报告、训练/模型/PTQ/核验代码、两个候选的PTQ权重尺度与报告。runtime/runs/含对应训练权重、config、metrics、status、final_test及训练时脚本快照。公开BC-ResNet源码及LICENSE、ABI定义、相关RTL和v2索引同时附上。

纯Python文件及记录核验：`python -B review_check.py`。

在具备torch、torchaudio、torchvision、numpy、soundfile的项目兼容环境中运行 `python -B review_check.py --stats`：不需要GPU或WAV，重算19模型并比对记录，验证训练模型构造及因果性。参考环境torch 2.7.1+cu118、torchaudio 2.7.1+cu118、torchvision 0.22.1+cu118、numpy 2.2.6，具体来源见config。无需本机E盘数据路径即可进行此项核验。

准确率复测需自行准备Speech Commands v2 WAV并配置路径；未打包数据集/虚拟环境。历史训练脚本保留E盘默认路径，检查人须适配实际环境。上述checker只核对记录/混淆矩阵、重算硬件统计和构造检查，不重新推理整个测试集。

PROVENANCE.json保存原文件来源和哈希，SHA256SUMS.json保存包内文件哈希。没有启动新训练，没有修改ABI/RTL。硬件收益仍是调度规则解析估算，非RTL仿真/上板签核；group重排和因果ABI支持的限制请务必阅读主报告。
