# 硬件友好型模型架构分析

## 当前瓶颈

| 资源 | 使用量 | 容量 | 占比 | 瓶颈？ |
|------|--------|------|------|--------|
| LUT | 51,160 | 53,200 | 96.2% | **YES** |
| FF | 54,848 | 106,400 | 51.6% | no |
| BRAM | 73.5 | 140 | 52.5% | no |
| DSP | 58 | 220 | 26.4% | no |

LUT 是唯一瓶颈，而 DSP 和 BRAM 有大量余量。

### LUT 贡献分解（模型部分）

| 模块 | LUT | 占比 |
|------|-----|------|
| u_body/u_eng_trans | 18,308 | 35.8% |
| u_body/u_eng_nontrans | 16,243 | 31.7% |
| u_cls/u_dw5x5 | 10,574 | 20.7% |
| 其他 | 6,035 | 11.8% |

## 方案一：预处理对齐（不改模型）

**问题**：硬件用 `log2(|FFT|)`，训练用 `ln(|FFT|^2)`
**方案**：`preprocessor_v2` — 用 `Re^2+Im^2` 替代 CORDIC，用 `axis_ln` 替代 `axis_log2`

- **资源变化**：CORDIC IP (~2000 LUT) → power_spectrum (~200 LUT) + axis_ln (~200 LUT)
- **预估节省**：~1600 LUT
- **准确率影响**：0%（与训练 pipeline 完全一致）
- **推荐度**：★★★★★

## 方案二：减少 Body Engine 内部 LUT

### 2a. 将更多乘法从 LUT 迁移到 DSP

当前 `bn_mult` 是 34×16 Use_LUTs（4级流水），消耗大量 LUT。
每个 engine 内有多个 `bn_mult` 实例。

**方案**：将部分 bn_mult 改为 Use_Mults (DSP)
- DSP 余量：220 - 58 = 162 个
- 每个 bn_mult 用 DSP：~2 DSP
- 潜在可迁移：8-12 个 bn_mult 实例 → 节省 ~3000-5000 LUT，消耗 ~16-24 DSP

**推荐度**：★★★★☆

### 2b. SiLU → ReLU 简化

当前 `dw_conv1d_1x3_silu` 使用 SiLU 激活函数：
```
SiLU(x) = x * sigmoid(x)
```
需要 sigmoid LUT + 乘法，消耗 LUT。

**方案**：替换为 ReLU（单个 max(0, x) 操作）
- **节省**：每个 engine ~500-800 LUT（LUT、乘法器）
- **代价**：需要重新训练模型（SiLU → ReLU）
- **准确率影响**：可能下降 1-3%
- **推荐度**：★★★☆☆

## 方案三：模型架构调整（需重训练）

### 3a. 减少通道数

当前通道配置：16→8→8→12→12→16→16→20→20→20→20→20
后 6 个 block 都是 C=20。

**方案**：将后几个 block 的通道数从 20 降到 16
- 权重减少 ~36%，MAC 减少 ~36%
- ROM 更小，conv1x1/pw_conv 的循环次数更少
- **预估 LUT 节省**：~3000-4000
- **准确率影响**：可能下降 2-5%

### 3b. 减少 Block 数量

当前 12 个 BCResBlock，分 4 个 Stage。

**方案**：每个 Stage 减到 2 个 Block（共 8 个）
- 运行时间减少 ~33%
- ROM 减小 ~33%
- **LUT 影响**：主要减少 ROM 大小，对 engine LUT 影响小
- **准确率影响**：可能下降 3-8%

### 3c. 统一 kernel size

当前 classifier 使用 5×5 depthwise conv（`dw_conv2d_5x5`），消耗 10,574 LUT。
Body 使用 3×1 depthwise conv。

**方案**：将 classifier 的 5×5 conv 改为两层 3×1 conv（效果近似，参数更少）
- **节省**：~5000-7000 LUT（u_dw5x5 是第三大 LUT 消耗者）
- **代价**：需要重新设计 classifier 架构并重训练
- **准确率影响**：可能下降 1-2%

### 3d. 预处理匹配硬件

**方案**：用 `log2(mel_magnitude)` 重新训练模型（匹配当前硬件 preprocessor）
- **节省**：不需要 bridge 模块，不需要 power_spectrum 的平方运算
- **代价**：重训练 + 验证
- **准确率影响**：理论上 0%（因为训练和推理使用相同预处理）

## 综合建议（优先级排序）

| 优先级 | 方案 | 节省 LUT | 需重训 | 复杂度 |
|--------|------|----------|--------|--------|
| 1 | 方案一：preprocessor_v2 | ~1600 | 否 | 低 |
| 2 | 方案 2a：bn_mult → DSP | ~3000-5000 | 否 | 低 |
| 3 | 方案 3c：classifier 5×5→3×1 | ~5000-7000 | **是** | 中 |
| 4 | 方案 3d：训练匹配硬件预处理 | ~200 | **是** | 低 |
| 5 | 方案 2b：SiLU → ReLU | ~1000-1600 | **是** | 中 |
| 6 | 方案 3a：减少通道数 | ~3000-4000 | **是** | 中 |

**最佳路径**：
1. 先做方案一（preprocessor_v2）+ 方案 2a（bn_mult DSP），不需要重训练，可能节省 ~5000-6000 LUT → 降到 ~45000 LUT (84.6%)
2. 如果还需要进一步优化，做方案 3c（classifier 重构）+ 方案 3d（预处理匹配训练）

## 如果选择重训练

推荐的训练脚本修改（基于当前 `qat_1205_true_quant_8bit.pth`）：

```python
# 预处理改为匹配硬件
mel = MelSpectrogram(power=1.0, ...)  # magnitude, not power
logmel = torch.log2(mel + 1e-6)       # log2, not ln

# 或者保持 power=2 但用 log2
mel = MelSpectrogram(power=2.0, ...)
logmel = torch.log2(mel + 1e-6)       # log2 instead of ln
```

模型结构修改建议：
```python
# classifier: 替换 5x5 DW conv 为两层 3x1
# 原始: DWConv(5,5) -> Conv1x1 -> GAP -> FC
# 改为: DWConv(3,1) -> DWConv(3,1) -> Conv1x1 -> GAP -> FC
# 这样可以复用 body 的 engine，不需要单独的 u_dw5x5 模块
```
