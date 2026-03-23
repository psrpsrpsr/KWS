# Header Conv2D V2 — 通道串行版 Header 卷积模块

## 1. 模块概述

`header_conv2d_v2` 实现 BCResNet-1 模型的 Header 层：`Conv2d(1, 16, 5×5, stride=(2,1), pad=2) + BatchNorm + ReLU`。

相比旧版 `conv2d_parallel_axi_top`（16通道全并行，需 32 个乘法器），本模块采用**通道并行度=2**的串行架构，每轮处理 2 个输出通道（even + odd），共 8 轮完成 16 个通道。

| 项目 | 旧版 (并行度=16) | 新版 (并行度=2) |
|------|------------------|-----------------|
| 乘法器数量 | 32 | 4 |
| 权重 ROM 数量 | 16 | 2 |
| 输出位宽 | 1024-bit 全通道并行 | 24-bit 通道串行 |
| DSP 用量 | ~32 | ~8 |
| 输出接口 | 宽总线 | AXI-Stream 24-bit |

## 2. 接口定义

| 信号 | 方向 | 位宽 | 说明 |
|------|------|------|------|
| `aclk` | input | 1 | 系统时钟 (100MHz) |
| `aresetn` | input | 1 | 异步低有效复位 |
| `s_axis_tdata` | input | 32 | 输入像素数据（Preprocessor 输出，取低 21 位） |
| `s_axis_tvalid` | input | 1 | 输入有效 |
| `s_axis_tlast` | input | 1 | 帧结束标志 |
| `s_axis_tready` | output | 1 | 输入就绪（S_IDLE 或 S_INPUT 时为 1） |
| `m_axis_tdata` | output | 24 | 输出数据（fused BN+ReLU 后，24-bit 无符号） |
| `m_axis_tvalid` | output | 1 | 输出有效 |
| `m_axis_tlast` | output | 1 | 帧结束标志（最后一个像素的最后一个通道） |
| `m_axis_tready` | input | 1 | 下游就绪 |

### 输入格式
- 列优先 (col-major)：for w=0..100: for h=0..39，共 4040 个 32-bit 值
- 有效数据为低 21 位有符号整数（Log Mel 特征）

### 输出格式
- 通道串行：for ow=0..100: for oh=0..19: for ch=0..15，共 32320 个 24-bit 值
- 每个像素输出 16 个通道，顺序为 ch0, ch1, ch2, ..., ch15
- 每对通道（even, odd）由一个 round 产出

## 3. 架构设计

### 3.1 状态机

```
S_IDLE → S_INPUT → S_CALC → S_FLUSH → S_DONE → S_IDLE
```

| 状态 | 功能 |
|------|------|
| S_IDLE | 等待输入，收到 valid 后进入 S_INPUT |
| S_INPUT | 接收 4040 个像素写入输入 RAM |
| S_CALC | 卷积计算，遍历所有 (ow, oh, round, k) |
| S_FLUSH | 等待流水线排空（6 个周期） |
| S_DONE | 等待输出完成后回到 S_IDLE |

### 3.2 计算索引遍历顺序

```
for idx_ow = 0..100:
  for idx_oh = 0..19:
    for idx_round = 0..7:        // 每轮处理 2 个通道 (round*2, round*2+1)
      for idx_k = 0,2,4,...,24:  // 13 个 kernel cycle，每次处理 2 个 kernel 位置
        idx_k = 25               // gap cycle（插入 1 拍间隔，解决流水线边界对齐）
```

每个 kernel cycle 处理 2 个 kernel 位置（position A = idx_k, position B = idx_k+1），共 5×5=25 个位置。每 round 实际占 14 个周期（13 kernel + 1 gap）。

### 3.3 IP 核配置

| IP 名称 | 类型 | 规格 | 延迟 | 用途 |
|---------|------|------|------|------|
| `header_v2_input_ram` | True Dual Port BRAM | 4096×21-bit, Use_ENA_Pin | 1cc | 输入特征缓存 |
| `header_v2_wrom_a` | Dual Port ROM (BRAM) | 256×8-bit, .coe 初始化 | 1cc | 偶数通道权重 |
| `header_v2_wrom_b` | Dual Port ROM (BRAM) | 256×8-bit, .coe 初始化 | 1cc | 奇数通道权重 |
| `header_v2_mult` | mult_gen | 21×8 signed, PipeStages=2 | 2cc | 乘法器 (×4) |
| `header_v2_bn_scale` | Distributed ROM | 16×16-bit, async | 0cc | BN fused scale |
| `header_v2_bn_bias` | Distributed ROM | 16×16-bit, async | 0cc | BN fused bias |

### 3.4 流水线结构（5 级）

```
Stage 0 (pipe[0]): 地址发出 → BRAM/ROM 采样
Stage 1 (pipe[1]): BRAM/ROM 输出有效 → pad mux (pipe_is_pad[1]) → 乘法器输入
Stage 2 (pipe[2]): 乘法器采样组合逻辑输入 → 乘法器 stage 1
Stage 3 (pipe[3]): 乘法器 stage 2
Stage 4 (pipe[4]): 乘法器输出有效 → 累加器更新 / BN 计算 / 输出捕获
```

**关键对齐关系**：
- `pipe_is_pad[1]` 与 BRAM 输出（均为地址发出后 1cc）对齐
- 乘法器输出在 `pipe[4]` 有效
- 累加器 `acc_e/acc_o` 在 `pipe_last_k[4]=1` 时包含完整卷积结果
- BN 使用 `acc_e`（寄存器值）和 `pipe_round[4]`（组合逻辑），避免下一轮数据污染

### 3.5 BN + ReLU 融合

BN 参数预融合为 `fused_scale` 和 `fused_bias`（Q8 定点，16-bit）：

```
fused_scale[ch] = round(gamma[ch] / sqrt(var[ch] + eps) * 256)
fused_bias[ch]  = round((beta[ch] - gamma[ch] * mean[ch] / sqrt(var[ch] + eps)) * 256)
```

硬件计算：
```
bn_result = clamp(ReLU((acc * fused_scale) >>> 8 + fused_bias), 0, 2^23-1)
```

### 3.6 输出串行化

每个 round 产出 2 个 BN 结果（even channel, odd channel），通过 2-beat 串行化输出：
1. `bn_buf_valid=1` → 捕获 `bn_result_e/o` 到 `obuf_e/o`
2. Beat 1: `m_axis_tdata = obuf_e`, `m_axis_tvalid = 1`
3. Beat 2: `m_axis_tdata = obuf_o`, `m_axis_tvalid = 1`, `m_axis_tlast`（仅最后像素最后 round）

## 4. 权重 ROM 布局

权重 ROM 按 round 组织，每个 ROM 存 8 个 round × 25 个权重 = 200 条目：

```
ROM_A (偶数通道): [round0_ch0_w0..w24, round1_ch2_w0..w24, ..., round7_ch14_w0..w24]
ROM_B (奇数通道): [round0_ch1_w0..w24, round1_ch3_w0..w24, ..., round7_ch15_w0..w24]
```

ROM 地址 = `idx_round × 25 + idx_k`。双端口同时读取 position A（idx_k）和 position B（idx_k+1）的权重。

## 5. 资源使用（综合结果）

器件：xc7z020clg400-2

| 资源 | 使用量 | 可用量 | 利用率 |
|------|--------|--------|--------|
| DSP48E1 | 8 | 220 | 3.6% |
| RAMB18E1 | 3 | 280 | 1.1% |
| RAMB36E1 | 2 | 140 | 1.4% |
| LUT | ~700 | 53200 | ~1.3% |
| FF | ~260 | 106400 | ~0.2% |

## 6. 延迟估算

- 输入阶段：4040 周期
- 计算阶段：2020 像素 × 8 轮 × 14 周期/轮 = 226,240 周期
- 总计：~230,280 周期 ≈ **2.3ms @100MHz**

## 7. 仿真验证

- 测试向量：Python 脚本 `gen_header_v2_params.py` 生成随机输入和参考输出
- 仿真结果：**32320/32320 全部匹配 (PASS)**
- Vivado 工程：`E:\vivado_pj\KWS\KWS_serial_v2_impl\`

## 8. 文件清单

| 文件 | 路径 | 说明 |
|------|------|------|
| RTL 设计 | `KWS_serial/src/header_conv2d_v2.v` | Header Conv2D 模块 |
| Testbench | `KWS_serial/tb/tb_header_conv2d_v2.v` | 仿真激励与比较 |
| 参数生成 | `KWS_serial/scripts/gen_header_v2_params.py` | 提取权重/BN参数 |
| 工程脚本 | `KWS_serial/scripts/run_header_v2.tcl` | 创建工程+IP+仿真+综合 |
| 重跑仿真 | `KWS_serial/scripts/resim_v2.tcl` | 在已有工程上重跑仿真 |
| 权重数据 | `KWS_serial/scripts/header_v2_weight_rom_a/b.coe` | 偶数/奇数通道权重 |
| BN 参数 | `KWS_serial/scripts/header_v2_bn_scale/bias.coe/.hex` | 融合 BN 参数 |
| 测试数据 | `KWS_serial/scripts/header_v2_test_input/expected.hex` | 测试向量 |
| Vivado工程 | `KWS_serial_v2_impl/` | 最终通过仿真的工程 |
