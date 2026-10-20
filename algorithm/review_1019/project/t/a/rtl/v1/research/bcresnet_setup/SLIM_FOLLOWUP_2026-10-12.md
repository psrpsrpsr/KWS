# 通道缩减补充实验

统一口径：GSC v1 的 3,093 条验证样本，FP32，无评估增广。
保留 12 个块、原有时间分支 SiLU；未叠加 A1 ReLU 替换。
本轮未读取官方测试集进行评估。

## W4：中间档位 [8,8,12,12]

- 与 W2/W3 相同的训练集通道重要性选择、原模型权重切片继承。
- 20 轮 CE 微调，初始 SGD 学习率 0.001，余弦退火。
- 参数 5,800；卷积核元素 4,076；估算卷积 MAC 1,906,860。
- 微调前验证准确率 25.347559%；最佳第 17 轮 93.954090%。
- 文件：`runs/w4_channels_seed0/{config.json,metrics.jsonl,status.json,best.pth}`。

## W3 续训：[4,4,8,8] 达到 90%

- 从 `runs/w3_channels_seed0/best.pth` 的模型权重继续微调，起点 89.072098%。
- 重置优化器/调度器；SGD 初始学习率 0.0005，余弦周期 40 轮。
- 预先设定验证准确率达到 90% 即结束；实际追加 22 轮。
- 第 22 轮 2,785/3,093 = **90.042030%**，较起点多答对 30 条。
- 参数仍为 3,588；卷积核元素 2,472；估算卷积 MAC 1,332,776。
- 原模型参数 9,232，故参数减少约 61.1%；原模型卷积核元素 6,804，减少约 63.7%。
- `verify_slim_checkpoint.py` 独立重新加载最佳权重，逐项复现正确数和完整混淆矩阵，验证索引哈希匹配。
- 权重 SHA-256：`2e14437c39033896ac7acfbf2f420dce6962f610ce2773af7cdd0eb9abb918db`。
- 文件：`runs/w3_continue_channels_seed0/{config.json,metrics.jsonl,status.json,best.pth,checkpoint_verification.json}`。

注意：这是单 seed、反复使用验证集选择权重及停止训练后的验证结果，尚未证明独立测试准确率超过 90%。
W4 是 20 轮微调，W3 续训额外用了 22 轮，两者训练预算不同。
模型统计为软件静态估算，不代表 RTL 实测资源或延迟。

## W3 低学习率精调

- 从上述 90.042030% 最佳权重出发，额外 20 轮 CE 微调。
- 初始 SGD 学习率 0.0001，20 轮余弦退火；无目标阈值提前停止。
- 最佳第 4 轮：2,793/3,093 = **90.300679%**；第 13 轮同正确数，保留最早权重。
- 相比上一阶段多答对 8 条，提升 0.258649 个百分点；相比最初 W3 多答对 38 条。
- 模型仍为 [4,4,8,8]，3,588 参数；本轮未评估官方测试集。
- 原始 20 轮 + 续训 22 轮 + 精调 20 轮，共 62 轮。
- 文件：`runs/w3_refine_channels_seed0/{config.json,metrics.jsonl,status.json,best.pth,checkpoint_verification.json}`。

## W3 叠加 ReLU

- 从 W3 精调后的 90.300679% 最佳权重出发，将 12 个时间分支 SiLU 全部替换为 ReLU。
- 直接替换、未训练：1,608/3,093 = 51.988361%。
- 额外 20 轮 CE 微调，初始学习率 0.0005，余弦退火；最佳第 16 轮。
- 最佳：2,796/3,093 = **90.397672%**，比替换前多答对 3 条（+0.096993 个百分点）。
- 参数 3,588、卷积核元素 2,472、卷积 MAC 1,332,776 均未改变。
- 重新加载模型时按 config 恢复 ReLU，核对 12 个替换模块名称、0 个剩余 SiLU，逐项复现完整混淆矩阵。
- 文件：`runs/w3_relu_channels_seed0/{config.json,metrics.jsonl,status.json,best.pth,checkpoint_verification.json}`。
- 本次没有从同一权重、同一学习率追加 20 轮 SiLU 对照，因此不能将多答对 3 条归因于 ReLU；能确认的是该组合经微调可恢复到约 90.4%。
- 单 seed、FP32 验证结果；未进行该组合的 INT8 量化、独立测试或 RTL 验证。

## 2026-10-13：4488 + ReLU 的 W8A8 PTQ

- 冻结 `w3_relu_channels_seed0/best.pth`，哈希与上述重载核验一致；量化脚本按 checkpoint config 构造 SlimBCResNets 并恢复 ReLU，检查 0 个剩余 SiLU。
- FP32 在同一份验证集复现 2,796/3,093 = 90.397672%，完整混淆矩阵与 checkpoint 相同；训练/验证索引哈希与训练 config 相同。
- 校准为训练集平衡抽样，每类 80 条，共 960 条，seed 0。
- 权重逐输出通道对称 INT8，激活边界逐 tensor 对称 INT8，零点 0；BN/SSN/部分 affine 仍浮点，实际运算为软件 Q/DQ，不是 ABI2 位精确整数模型。
- absmax 校准：2,001/3,093 = **64.694471%**，证据 `runs/w3_relu_ptq_absmax_seed0/ptq_report.json`。
- MSE 校准：使用训练校准样本，各边界确定性抽样，搜索 absmax 范围的 0.5..1.0 倍，步长 0.025。
- 全网 MSE：2,757/3,093 = **89.136760%**，比 FP32 少答对 39 条，下降 **1.260912 个百分点**。
- 仅 stage0 改 MSE 的诊断结果为 74.232137%，不作为候选部署方案。
- `runs/w3_relu_ptq_mse_seed0/diagnostics.json` 中 absmax 正确数及完整混淆矩阵独立复现，complete=true；记录了各情形 scale。
- MSE 文件：同目录 `mse_calibration.json`、`mse_all_fakequant_state.pth`。卷积 INT8 原始 payload 共 2,472 字节，不包含 BN/SSN、scale、bias 或容器开销，不能说整个模型只有 2.4KB。
- 全程未读取官方测试集评估，未追加训练、未做 QAT 或 RTL 适配。

## 2026-10-13：4488 + ReLU 的 W8A8 QAT

- 源为冻结的 `w3_relu_channels_seed0/best.pth` float 权重，激活使用上一实验训练集 MSE 校准范围，边界及范围固定。
- 初始量化前向完整复现 MSE PTQ 的混淆矩阵，2,757/3,093 = 89.136760%。
- 固定种子 0，完整训练集 CE 训练 20 轮；SGD 初始学习率 0.00002、momentum 0.9、weight_decay 0.0001，余弦退火；梯度范数裁剪 5。
- 卷积 float master weights 逐输出通道动态 absmax Q/DQ，STE 裁剪区间内传递梯度、区间外为零；bias/BN/SSN 等仍浮点。BN 运行统计冻结，affine 参数参与训练，Dropout 正常启用。
- 检查首 batch 所有卷积梯度有限且总梯度非零；每轮检查 BN/SSN 的运行统计及 batch counter 完全不变。
- 小样本 `w3_relu_qat_smoke_seed0` 仅检查训练/保存/重载流程，不作为精度实验；正式输出 `runs/w3_relu_qat_seed0/`。
- 最佳第 18 轮：**2,797/3,093 = 90.430003%**；较 PTQ 多答对 40 条，提升 1.293243 个百分点；较源 FP32 多答对 1 条。
- 最佳 checkpoint 保存 float master weights 和 activation_scales；量化评估须通过 `train_slim_qat.QATModel`，不能直接作为普通 FP32 checkpoint 评估。
- 重新创建量化模型并加载最佳 checkpoint，完整混淆矩阵复现，`checkpoint_verification.json` 核验通过。
- 最佳 checkpoint SHA-256 `029cc8ba6a89701e4d229465e984f9d1d6b9ecc486a22a965fc2431af9abed93`。
- 输出 `conv_weights_int8.npz`（原始 kernel 2,472 字节）、`quantization_scales.json`、`best.pth`、`last.pth`、`metrics.jsonl`、`config.json` 和 `status.json`。
- 全程未读取官方测试集。结果为单 seed 软件 W8A8 Q/DQ 验证，未完成全整数执行/ABI2 exporter/RTL 签核；追加预算不同，1 条差异不能证明 QAT 高于 FP32 泛化表现。

## 2026-10-13：多 seed 中断与冻结官方测试

- 用户授权 QAT seed 1、2，各计划 20 轮，源权重、MSE 范围和数据划分同 seed0；仅 QAT 训练随机性变化。
- 用户随后要求先停止，两组完成第 11 轮后停止，status 为 stopped_by_user，进程已结束。seed1 最佳第 4 轮 90.203686%；seed2 最佳第 11 轮 90.300679%。
- 因预算未完成，不将它们与 20 轮 seed0 结果混合报告正式多 seed 稳定性；停止前的最佳权重、last 权重及完整轮次记录保留。
- 随后根据用户请求评估官方 GSC v1 12 类测试集（3,081 条），前端无增广、评估 RNG 5252。
- 在测试前锁定 seed0 的已核验 QAT 最佳权重，未比较或选择被中断的 seed1/2 测试结果；FP32、MSE PTQ 也使用先前冻结的权重与校准范围。
- FP32：2,814/3,081 = **91.333982%**。
- MSE PTQ：2,763/3,081 = **89.678676%**。
- QAT seed0：2,792/3,081 = **90.619929%**。
- QAT 相对 PTQ 多答对 29 条（+0.941253 个百分点），相对 FP32 少答对 22 条（−0.714054 个百分点）。
- 证据 `runs/w3_relu_frozen_official_test/test_report.json`，complete=true；含测试索引、源 FP32/QAT 和校准文件哈希以及三组完整混淆矩阵。执行脚本 `evaluate_slim_quant_test.py`。
- 测试阶段未训练、未重新校准；仍是软件 Q/DQ 而非整数 RTL。官方测试此前被历史模型评估过，不称为整个研究从未使用过的盲测。
