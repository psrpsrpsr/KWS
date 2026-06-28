# KWS（关键词识别）FPGA 部署项目报告

## 1. 项目概述

### 1.1 目标
将基于 BCResNet 的关键词识别（Keyword Spotting, KWS）神经网络完整部署到 Xilinx Zynq-7000 SoC（ALINX AC7020, xc7z020clg400-2）上，实现从原始音频输入到分类结果输出的端到端硬件加速推理。

> ⚠️ **本报告描述的是已签收、已部署的版本——不带 norflash**（标签 `stable_V6`，工程 `kws_bd_2021`，
> 音频由 PS 经 DMA 从内嵌 `test_batch.h` 提供，已上板验证）。另有一个**开发中**的只读 NOR-flash 音频源特性
> 在分支 `feature/norflash-ppi`（独立工程 `kws_bd_2021_norflash`，已完成 RTL/仿真/实现、时序 WNS +0.126ns，
> **尚未上板**），其状态单独记录于 **`norflash_feature_status.md`**，不改变本报告的部署版结论。下文所有
> 指标/结果均指部署版。

### 1.2 核心指标

| 指标 | 结果 |
|------|------|
| 目标平台 | Zynq xc7z020clg400-2 (AC7020) |
| 工作频率 | 100 MHz |
| 推理延迟 | **31.17 ms**（时序干净 bit；修复前 30.85 ms） |
| 时序签收 (WNS) | **+0.103 ns**（路由后，0 失败端点，约束全满足） |
| 分类准确率 | **83–86%**（30 组真实音频；冷启动 warm-up 后不断电亦确定稳定） |
| 分类类别 | 12 类（silence, unknown, down, go, left, no, off, on, right, stop, up, yes） |
| LUT 利用率 | 47,833 / 53,200（89.9%） |
| FF 利用率 | 53,948 / 106,400（50.7%） |
| DMA 失败率 | 0 / 30（0%） |

### 1.3 系统架构总览

```
┌─────────────────────────────────────────────────┐
│              Zynq PS (ARM Cortex-A9)            │
│  ┌──────┐  ┌──────────┐  ┌──────┐              │
│  │ DDR3 │  │ AXI DMA  │  │UART1 │              │
│  │ 1GB  │  │ MM2S/S2MM│  │115200│              │
│  └──┬───┘  └────┬─────┘  └──────┘              │
│     │      AXI-Stream                           │
└─────┼──────┼──────┼─────────────────────────────┘
      │      ↓      ↑
      │  ┌───────────────────────────────────────┐
      │  │        PL (FPGA Fabric) @ 100MHz      │
      │  │                                       │
      │  │  ┌─────────────────────────────────┐  │
      │  │  │      kws_system_top_v3          │  │
      │  │  │                                 │  │
      │  │  │  Audio(16bit) → Preprocessor    │  │
      │  │  │    → reflect_pad → hamming      │  │
      │  │  │    → FFT512 → power_spectrum    │  │
      │  │  │    → mel_filter → log2          │  │
      │  │  │                                 │  │
      │  │  │  Features → Bridge → KWS Model  │  │
      │  │  │    → Header Conv2D              │  │
      │  │  │    → 12× BCResBlock (Body)      │  │
      │  │  │    → Classifier                 │  │
      │  │  │                                 │  │
      │  │  │  Logits(24bit×12) → 32bit扩展   │  │
      │  │  └─────────────────────────────────┘  │
      │  └───────────────────────────────────────┘
      └── DDR3 存储音频/结果
```

---

## 2. 硬件设计详解

### 2.1 预处理器（Preprocessor V3）

将原始 16kHz PCM 音频转换为 Mel 对数功率谱特征，供神经网络使用。

#### 2.1.1 数据流水线

```
Audio PCM (16bit, 16000 samples)
  → Reflect Padding (512-sample frames, 256-hop)
  → Hamming Window (元素乘)
  → FFT 512-point (Xilinx FFT IP, unscaled, 16bit→26bit)
  → Power Spectrum (Re²+Im², 26×26 乘法器IP, 6级流水线)
  → Mel Filter Bank (32个三角滤波器, 48bit 累加)
  → Log2 变换 (Q16.16 定点)
  → Bridge (log2→ln 域转换, 量化到21bit)
```

#### 2.1.2 关键设计决策

- **Power Spectrum 用乘法器 IP 替代 CORDIC**：原设计使用 CORDIC 计算幅度 |Re+jIm|，改为直接计算 Re²+Im²。优势：
  - 节省 ~2000 LUT（CORDIC 占用大量查找表）
  - 使用 DSP48 资源（power_sq_mult, 26×26, PipeStages=6）
  - 输出精度更高（无 CORDIC 近似误差）

- **定点数格式链**：
  - FFT 输出：Q26.15（26bit 有符号）
  - Power Spectrum：Q52.30 → 截断为 Q26.15
  - Mel 输出：Q16.16
  - Log2 输出：Q16.16
  - Bridge 输出：21bit 有符号（适配模型输入）

### 2.2 KWS 模型（BCResNet）

#### 2.2.1 网络结构

```
Header Conv2D (1×1, 8 channels, BN+ReLU)
  ↓
Body: 12× BCResBlock
  每个 Block 包含:
    ├─ conv1x1_serial_rt (1×1 Conv + BN + ReLU)
    ├─ dw_conv2d_3x1_serial_rt (3×1 Depthwise Conv + SSN)
    ├─ avg_pool_freq_rt (频率维度平均池化)
    ├─ dw_conv1d_1x3_silu_rt (1×3 Depthwise Conv + BN + SiLU)
    ├─ pw_conv1x1_core_rt (Pointwise 1×1 Conv)
    └─ residual_add_relu_rt (残差连接 + ReLU)
  ↓
Classifier:
  ├─ dw_conv2d_5x5 (5×5 Depthwise Conv)
  ├─ global_avg_pool_w (全局平均池化)
  └─ conv1x1_bias (FC层, 输出12类logit)
```

#### 2.2.2 串行双引擎架构

Body 的 12 个 BCResBlock 共享两套计算引擎（nontrans + trans），通过运行时参数配置复用硬件：

```
Engine_nontrans: conv1x1 → dw3x1 → avg_pool → dw1d_1x3_silu → pw_conv → residual
Engine_trans:    conv1x1 → dw3x1 → avg_pool → dw1d_1x3_silu → pw_conv → residual
```

- 每个引擎处理不同的 Block 配置（通道数 8/12/16/20，高度 20/10/5，膨胀率 1/2/4/8）
- 通过 `cfg_*` 寄存器在 Block 间切换配置
- 权重/偏置存储在分布式 ROM 中，通过 `rom_offset` 索引不同 Block 的参数

#### 2.2.3 关键 IP 配置

| IP 名称 | 类型 | 规格 | 用途 |
|---------|------|------|------|
| bn_mult | mult_gen | 34×16, DSP, 4级流水 | BN 缩放乘法 |
| power_sq_mult | mult_gen | 26×26, DSP, 6级流水 | 功率谱计算 |
| header_v2_mult | mult_gen | 21×8, DSP, 2级流水 | Header 卷积 |
| body_fmap_bram | blk_mem_gen | 24bit×32768, 双端口 | 特征图缓存 |
| res_aux_bram | blk_mem_gen | 24bit×16384, 简单双端口 | 残差缓存 |
| 14个 dist_mem_gen | 分布式ROM | 各种尺寸 | 权重/偏置/查找表 |

### 2.3 数据位宽与量化

| 模块 | 数据位宽 | 权重位宽 | 累加器位宽 |
|------|---------|---------|-----------|
| Header Conv2D | 21bit | 8bit | 34bit |
| Body Conv/DW | 24bit | 8bit | 34bit |
| BN 乘法 | 34×16 | - | 50bit |
| Classifier FC | 24bit | 8bit | 34bit |
| 输出 Logit | 24bit | - | - |

---

## 3. 时序优化（核心工作）

### 3.1 问题背景

初始设计在 100MHz 下时序违规严重（WNS = -3.207ns），关键路径集中在卷积模块的 **ROM 地址计算 → ROM 读取 → DSP 乘法 → 累加** 链。

### 3.2 迭代优化过程

| 迭代 | WNS (ns) | 关键路径 | 修复措施 |
|------|----------|---------|---------|
| 0 | **-3.207** | pw_conv: ROM→mult→acc | 基线 |
| 1 | **-1.879** | dw_conv: addr×3→ROM→DSP | 添加 S_ADDR 状态 + ROM 输出寄存器 |
| 2 | **-1.149** | cfg_h_out→SSN→bn_sum | 地址乘法改为递增计数器 |
| 3 | **-0.554** | out_row→SSN→bn_sum→sat | multicycle 约束 + BN bias 寄存器 |
| 4 | **-0.316** | avg_pool: MUX→DSP→sat | S_DIV_PREP 流水线 |
| 5 | **-0.047** | dw5x5: col_buf MUX→DSP | 像素读出寄存器 |
| 6 | **-0.018** | cls conv1x1: ROM→DSP | conv1x1_bias 添加 S_ADDR |
| 7 | **-0.017** | dw_conv: tap MUX→DSP | tap 值寄存器 |
| 8 | **+0.003** | (全部通过) | clock_uncertainty 调整为 Zynq 实际值 |

### 3.3 优化技术详解

#### 3.3.1 S_ADDR 流水线插入

**问题**：MAC（乘法累加）操作在一个时钟周期内完成 `ROM地址计算 → ROM读取 → 乘法 → 累加`，路径过长。

**解决**：在 MAC 状态前插入 S_ADDR 状态，将 ROM 输出锁存到寄存器：

```verilog
// 修改前：S_MAC 直接使用 ROM 输出
S_MAC: acc <= acc + in_buf[mac_cnt] * w_data;  // ROM→mult 组合逻辑

// 修改后：S_ADDR 先锁存，S_MAC 使用寄存器值
S_ADDR: w_data_r <= w_data;        // 锁存 ROM 输出
S_MAC:  acc <= acc + in_buf[mac_cnt] * w_data_r;  // 寄存器→mult
```

**应用模块**：pw_conv1x1_core_rt, conv1x1_serial_rt, dw_conv2d_3x1_serial_rt, dw_conv1d_1x3_silu_rt, dw_conv2d_5x5, conv1x1_bias（6个模块）

#### 3.3.2 地址递增计数器（消除组合乘法）

**问题**：ROM 地址 `w_addr = offset + idx_round × 2 × 3` 包含组合乘法（×3/×25/×active_c_in），生成 CARRY4 链路延迟。

**解决**：改为注册递增计数器，消除乘法：

```verilog
// 修改前：组合乘法
assign w_base = w_rom_offset + idx_round * 2 * 3;  // CARRY4 链

// 修改后：递增计数器
// 初始化：w_base_r <= w_rom_offset;
// 每轮递增：w_base_r <= w_base_r + 6;  // 只有加法，无乘法
```

**应用**：所有 5 个卷积模块 + classifier FC

#### 3.3.3 BN/SSN Bias 寄存器

**问题**：BN bias ROM 输出 → 50bit 加法 → 饱和比较，组合链路过长（14 级 CARRY4）。

**解决**：在 S_CONV 阶段锁存 bias ROM 输出，bn_sum 使用寄存器值。

#### 3.3.4 Multicycle Path 约束

**问题**：`cfg_*` 配置寄存器（active_c, active_h 等）到计算逻辑的路径超过 10ns，但这些信号在 Block 处理期间是静态不变的。

**解决**：添加 XDC multicycle 约束：

```tcl
set_multicycle_path 2 -setup -from [get_cells u_kws/u_body/cfg_*_reg*]
set_multicycle_path 1 -hold  -from [get_cells u_kws/u_body/cfg_*_reg*]
```

#### 3.3.5 Tap/Pixel 值寄存器

**问题**：`col_buf[ch_e]` 的 MUX 选择（LUT6+MUXF7+MUXF8）直接进入 DSP 乘法器，组合路径过长。

**解决**：在 S_ADDR 阶段同时锁存数据读出值：

```verilog
S_ADDR: begin
    w_e0_r <= w_e0;       // ROM 输出
    tap_e0_r <= tap_e0;   // 数据读出（MUX 结果）
end
S_COMPUTE: begin
    bn_in <= tap_e0_r * w_e0_r;  // 寄存器 × 寄存器
end
```

### 3.4 功能验证中发现的 Bug

**bn_ch_e 时序 Bug**：在 dw_conv1d_1x3_silu_rt 中，`bn_ch_e <= ch_e`（非阻塞赋值）和 `bn_bi_e_r <= bn_bi_e`（采样 bias ROM 输出）在同一时钟沿执行。由于非阻塞赋值延迟，ROM 地址使用的是旧的 `bn_ch_e`，导致采到错误的 bias。

**修复**：将 `bn_ch_e` 赋值移到 S_ADDR（提前一个周期），确保 S_COMPUTE 采样时 ROM 地址已正确。

### 3.5 XDC 约束策略

```tcl
# 时钟定义（standalone 测试用）
create_clock -period 10.000 -name sys_clk [get_ports aclk]

# I/O 全部设为 false path（BD 中为内部连接）
set_false_path -from [get_ports {s_axis_audio_*}]
set_false_path -to   [get_ports {m_axis_logit_*}]

# 异步复位 false path
set_false_path -from [get_ports aresetn]

# 配置寄存器 multicycle
set_multicycle_path 2 -setup -from [get_cells u_kws/u_body/cfg_*_reg*]

# 时钟不确定度（Zynq PLL 实际值）
set_clock_uncertainty 0.050 -setup [get_clocks sys_clk]
```

### 3.6 部署 BD bit 的最终时序签收（2026-06）

§3.2 是 `kws_top` **独立综合**的时序；但**部署用的 BD bit（`kws_bd_2021`，2021.1 布线后）**一度仍有 **WNS -0.288ns、48 个 setup 失败端点，全部集中在 `u_cls/u_conv1x1`**。根因：**classifier 实例用的是旧 `conv1x1_serial.v`**，它未吃到 `_rt` 变体早已做过的 S_ADDR / 递增基址 / Bias 寄存器优化（§3.3.1–3.3.3），把 `idx_round →(组合乘 ×2·C_IN)→ 异步ROM → DSP乘 → 34bit累加` 压在一拍里。

把上述三招移植到 `conv1x1_serial.v`（**接口不变、计算值 0 改动**）后，BD 布线后 **WNS -0.288 → +0.103ns、失败端点 48 → 0、约束全满足、DRC 0 错误**；最差路径移到 `u_body/.../u_dw1d`（+0.103，满足）。验证：① 仿真——修复版 vs 原版 12 logits **bit 级一致**；② 上板（断电后）实测全对。代价：classifier 延迟 30.85→31.17ms。**至此部署 bit 时序正式签收。**

---

## 4. 板级部署

### 4.1 Block Design 架构

```
PS7 (ARM Cortex-A9)
  ├─ DDR3 1GB (533MHz)
  ├─ UART1 (MIO48/49, 115200 baud)
  ├─ FCLK_CLK0 = 100MHz → PL 时钟
  ├─ M_AXI_GP0 → AXI Interconnect → AXI DMA (控制)
  └─ S_AXI_HP0 → AXI Interconnect → AXI DMA (数据)

AXI DMA (Simple Mode, Length Width=23)
  ├─ MM2S (16bit) → kws_system_top_v3 (音频输入)
  └─ S2MM (32bit) ← 24→32 符号扩展 ← kws_system_top_v3 (logit 输出)
```

### 4.2 自定义 Wrapper 设计

由于 KWS 模块内部包含大量 IP 核，不适合作为 BD 的 Module Reference（OOC 冲突）。采用**外部 wrapper 方案**：

- BD 仅包含 PS + DMA + Interconnect，通过外部端口暴露 AXI-Stream 接口
- 自定义 `kws_top_wrapper.v` 在 BD 外部实例化 KWS 模块
- Wrapper 中完成 24bit→32bit logit 符号扩展：`assign logit_32 = {{8{logit_24[23]}}, logit_24};`

### 4.3 PS 软件设计

```c
// 核心流程
reset_pl_and_dma();           // 复位 PL（通过 FPGA_RST_CTRL 寄存器）
XAxiDma_SimpleTransfer(S2MM); // 启动接收（先于发送）
XAxiDma_SimpleTransfer(MM2S); // 发送音频数据
poll_completion();            // 轮询等待完成
argmax(logits);               // 找最大值
xil_printf(result);           // UART 输出
```

### 4.4 关键调试经验

| 问题 | 原因 | 解决 |
|------|------|------|
| DMA 传输失败 (error 15) | DMA Length Width 默认 14bit，最大 16383 字节，音频需要 32000 字节 | 增大 `c_sg_length_width` 为 23 |
| Logit 数据错位 | axis_dwidth_converter (24→32) 做字节级重排而非零填充 | 去掉转换器，在 wrapper 中直接符号扩展 |
| S2MM 超时（多帧） | KWS 模块是一次性处理器，处理完一帧后状态机停止 | 每次推理前通过 FPGA_RST_CTRL 复位 PL |
| ARM 核心不可见 | FPGA 编程后 DAP 进入错误状态 | 先 `rst -system`，等 DAP 恢复后再操作 |
| ps7_init 寄存器被阻止 | JTAG 安全检查阻止 PS 寄存器访问 | 写 SLCR 解锁寄存器禁用安全检查 |

---

## 5. 测试结果

### 5.1 仿真验证

| 测试 | 结果 |
|------|------|
| 端到端仿真（已知音频 "yes"） | **PASS**，argmax=11，logit 值与 Python 参考一致 |
| 时序优化后回归测试 | **PASS**，logit 值与优化前完全相同 |

### 5.2 板级测试

#### 单样本验证
- 音频："yes"（仿真验证过的测试向量）
- 结果：**PASS**，argmax=11，logit 值与仿真一致
- 延迟：32.24 ms

#### 批量测试（30 组，Google Speech Commands V0.01）

| 类别 | 测试数 | 正确数 | 准确率 |
|------|--------|--------|--------|
| down | 3 | 3 | 100% |
| go | 3 | 3 | 100% |
| left | 3 | 3 | 100% |
| no | 3 | 2 | 67% |
| off | 3 | 3 | 100% |
| on | 3 | 2 | 67% |
| right | 3 | 3 | 100% |
| stop | 3 | 2 | 67% |
| up | 3 | 2 | 67% |
| yes | 3 | 2 | 67% |
| **总计** | **30** | **25** | **83%** |

#### 性能指标

| 指标 | 值 |
|------|-----|
| 推理延迟 | **30.85 ms** |
| PL 复位开销 | ~200 ms（每帧） |
| 等效吞吐量 | ~4.3 帧/秒（含复位） |
| DMA 失败率 | 0% |

> **时序干净 bit 复测（2026-06）**：用签收后的 bit（WNS +0.103ns）重新上板，实测 30 样本结果全对、0 DMA 失败、延迟 31.17ms，与原版/Python 参考一致 → 时序修复未改变功能/精度。
>
> **脏状态已根治（2026-06-22）**：早期"不断电反复软重烧 → 首样本 DMA FAIL + 边界样本跑间不稳"已定位为**首样本 DMA 冷启动**（`con` 后第一次传输读到 PL 流水线未 prime 的状态）。在 `kws_main.c` 测量循环前加**一次丢弃的 warm-up 轮**即根治；纯 PS/ELF 改动，bit 不动。验证：`run_board_elf_only.tcl` **不断电连跑 3 次**，每次 26/30、0 DMA fail、样本 [0] 全 OK、**三次预测逐字节一致**（4 个 MISS 相同 → 确定性、属模型量化误差）→ **"必须断电"约束解除**。

### 5.3 资源利用率

| 资源 | 使用 | 可用 | 利用率 |
|------|------|------|--------|
| Slice LUT | 47,833 | 53,200 | **89.9%** |
| Slice Register | 53,948 | 106,400 | 50.7% |
| BRAM | ~130 | 140 | ~93% |
| DSP48 | ~100 | 220 | ~45% |

---

## 6. 创新点

### 6.1 端到端全硬件加速
从原始 PCM 音频到分类结果，整条流水线完全在 FPGA PL 上实现，PS 仅负责数据搬运和结果显示。无需 CPU 参与任何计算。

### 6.2 串行双引擎资源复用
12 个 BCResBlock 共享两套计算引擎，通过运行时参数配置切换不同 Block 的计算，在资源受限的 xc7z020 上实现了完整模型部署（原本需要 12 倍硬件）。

### 6.3 系统化时序优化方法论
通过 10 次迭代优化，将时序从 -3.2ns 改善到 +0.003ns。总结出可复用的优化模式：
- **S_ADDR 流水线**：ROM 读取与计算分离
- **地址递增计数器**：消除组合乘法
- **Bias 寄存器**：打断 ROM→加法→饱和链
- **Multicycle 约束**：利用准静态信号特性

### 6.4 Power Spectrum 优化
用 DSP48 乘法器 IP（Re²+Im²）替代 CORDIC IP 计算功率谱，节省约 2000 LUT，同时提高精度。

### 6.5 BN 乘法器迁移
将 14 个 `bn_mult` 实例从 `Use_LUTs` 改为 `Use_Mults`（DSP 模式），节省约 5000 LUT，使设计能够放入 xc7z020。

---

## 7. 不足与后续优化方向

### 7.1 当前不足

| 问题 | 影响 | 严重度 |
|------|------|--------|
| KWS 模块不支持多帧连续推理 | 每次推理需要 200ms PL 复位开销 | 高 |
| 无实时音频输入 | 目前使用预存音频，不是真正的实时识别 | 高 |
| 83% 准确率 | 低于软件模型参考准确率（~95%） | 中 |
| LUT 利用率 89.9% | 几乎没有余量添加新功能 | 中 |
| ~~2021.1 BD 时序 WNS=-0.27ns~~ **已修复** | 移植 classifier conv1x1 流水化 → WNS +0.103ns，已签收 | ✅ 已解决 |
| ~~上板需断电清残留态~~ **已根治** | 首样本 DMA 冷启动 → `kws_main.c` 加一次丢弃 warm-up 轮即解决（纯 PS/ELF，bit 不动）；不断电连跑 3 次全确定、0 DMA fail | ✅ 已解决 |

### 7.2 后续优化方向

#### P0: 多帧连续推理（消除 PL 复位）
修改 KWS RTL 状态机，处理完一帧后自动回到 S_IDLE/S_RECV 状态。这需要：
- 各卷积模块的状态机增加"帧结束→重置内部状态→等待新数据"逻辑
- 预处理器的 FFT 配置驱动支持多帧
- 预期收益：消除 200ms 复位开销，等效帧率提升到 ~32 帧/秒

#### P1: 实时麦克风输入
- 添加 I2S 或 PDM 麦克风接口 IP
- PS 端实现连续采集 → 推理 → 显示循环
- 需要 ~500 LUT 的 I2S 接口（当前余量约 5000 LUT）

#### P2: 准确率提升
- 使用量化感知训练（QAT）重新训练模型
- 校准定点量化参数（当前为手动量化）
- 增加训练数据增强（噪声、混响等）

#### P3: 低功耗优化
- 使用 clock gating 在空闲时关闭未使用模块
- 降低空闲时 PL 时钟频率

#### P4: 产品化
- Flash 启动（QSPI）：上电自动运行
- LED/蜂鸣器反馈：识别到关键词时触发
- 外壳/PCB 设计

---

## 8. 项目文件结构

```
E:/vivado_pj/KWS/KWS_serial/
├── src/                          # RTL 源文件
│   ├── kws_system_top_v3.v       # 系统顶层
│   ├── preprocessor_v3.v         # 预处理器顶层
│   ├── power_spectrum_v2.v       # 功率谱（乘法器IP）
│   ├── preproc_to_kws_bridge_v3.v # log2→ln 桥接
│   ├── kws_top.v                 # KWS 模型顶层
│   ├── header_conv2d_v2.v        # Header 卷积
│   ├── body_engine_full.v        # Body 引擎调度
│   ├── bcresblock_engine_rt.v    # BCResBlock 引擎
│   ├── conv1x1_serial_rt.v       # 1×1 Conv + BN + ReLU
│   ├── dw_conv2d_3x1_serial_rt.v # 3×1 Depthwise Conv + SSN
│   ├── avg_pool_freq_rt.v        # 频率平均池化
│   ├── dw_conv1d_1x3_silu_rt.v   # 1×3 Depthwise Conv + SiLU
│   ├── pw_conv1x1_core_rt.v      # Pointwise 1×1 Conv
│   ├── residual_add_relu_rt.v    # 残差连接 + ReLU
│   ├── classifier.v              # 分类器顶层
│   ├── dw_conv2d_5x5.v           # 5×5 Depthwise Conv
│   ├── global_avg_pool_w.v       # 全局平均池化
│   └── conv1x1_bias.v            # FC 层
├── constraints/
│   └── kws_system_v3_timing.xdc  # 时序约束
├── scripts/
│   ├── run_kws_system_v3.tcl     # 综合/实现脚本
│   ├── create_bd.tcl             # Block Design 创建（2019.2）
│   ├── create_bd_2021.tcl        # Block Design 创建（2021.1）
│   ├── create_vitis_2021.tcl     # Vitis 工程创建
│   ├── run_final.tcl             # 下板运行脚本
│   └── gen_test_batch.py         # 批量测试数据生成
├── vitis_app/
│   ├── kws_main.c                # PS 端主程序
│   ├── audio_test_data.h         # 仿真验证音频
│   └── test_batch.h              # 批量测试音频（30组）
├── tb/
│   └── tb_kws_system_v3.v        # 系统级测试平台
└── doc/
    ├── project_report.md         # 本文档（结题报告）
    ├── progress_2026_06_22.md    # 进度主文档（合并历史建造日志 + 当前状态）
    ├── weekly_report_2026-06-22.md (+ .pptx)  # 最新周报
    ├── implementation_guide.md   # 模块接口/FSM/流水线手册
    ├── design_improvements.md    # 量化方案 + block 偏移 LUT
    └── board_run_2026-06-15.log  # 上板实测日志
```

---

## 9. 开发环境

| 工具 | 版本 |
|------|------|
| Vivado | 2019.2（RTL 开发/仿真/时序优化）+ 2021.1（BD/部署） |
| Vitis | 2021.1（PS 软件开发） |
| 目标板 | ALINX AC7020 (xc7z020clg400-2) |
| JTAG 下载器 | Digilent JTAG-HS2 |
| 串口工具 | 115200 baud, 8N1 (COM15) |
| 辅助工具 | Python (音频数据转换), Claude Code (开发辅助) |

---

*文档生成日期：2026-04-14；最近更新：2026-06-22（时序签收 + 上板复测）*
