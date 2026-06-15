# KWS FPGA 实现详细指南

> 本文档详细说明每个模块的接口、架构、状态机和实现细节，作为阅读和维护代码的参考手册。

---

## 目录

1. [系统顶层](#1-系统顶层)
2. [预处理器链路](#2-预处理器链路)
3. [KWS 模型顶层](#3-kws-模型顶层)
4. [Header 卷积](#4-header-卷积)
5. [Body 引擎调度器](#5-body-引擎调度器)
6. [BCResBlock 引擎](#6-bcresblock-引擎)
7. [计算模块详解](#7-计算模块详解)
8. [分类器](#8-分类器)
9. [辅助模块](#9-辅助模块)
10. [PS 软件](#10-ps-软件)
11. [Block Design](#11-block-design)

---

## 1. 系统顶层

### 1.1 kws_system_top_v3

**文件**: `src/kws_system_top_v3.v`

**功能**: 整个 KWS 系统的最外层封装，连接预处理器、桥接器和 KWS 模型。

**接口**:

```
┌──────────────────────────────────────────┐
│          kws_system_top_v3               │
│                                          │
│  aclk ──────→                            │
│  aresetn ───→                            │
│                                          │
│  s_axis_audio_tdata[15:0]  ──→   ──→ m_axis_logit_tdata[23:0]  │
│  s_axis_audio_tvalid       ──→   ──→ m_axis_logit_tvalid       │
│  s_axis_audio_tlast        ──→   ──→ m_axis_logit_tlast        │
│  s_axis_audio_tready       ←──   ←── m_axis_logit_tready       │
│                                          │
└──────────────────────────────────────────┘
```

| 端口 | 方向 | 位宽 | 说明 |
|------|------|------|------|
| `aclk` | input | 1 | 系统时钟（100MHz） |
| `aresetn` | input | 1 | 低有效异步复位 |
| `s_axis_audio_tdata` | input | 16 | PCM 音频样本（16bit 有符号） |
| `s_axis_audio_tvalid` | input | 1 | 音频数据有效 |
| `s_axis_audio_tlast` | input | 1 | 最后一个音频样本标记 |
| `s_axis_audio_tready` | output | 1 | 就绪接收音频 |
| `m_axis_logit_tdata` | output | 24 | 分类 logit（24bit 有符号） |
| `m_axis_logit_tvalid` | output | 1 | logit 数据有效 |
| `m_axis_logit_tlast` | output | 1 | 最后一个 logit 标记 |
| `m_axis_logit_tready` | input | 1 | 下游就绪接收 logit |

**内部数据流**:

```
Audio(16bit) ──→ [preprocessor_v3] ──→ Log2 Mel(32bit Q16.16)
                                            │
                                            ↓
                              [preproc_to_kws_bridge_v3]
                                            │
                                            ↓
                                    Features(21bit)
                                            │
                                            ↓
                                      [kws_top] ──→ Logits(24bit)
```

**FFT 配置自动驱动器**: 顶层包含一个一次性 FFT 配置逻辑，复位释放后自动发送 `8'b00000001`（forward FFT、未缩放）到 FFT IP 的 config 通道，通过 `fft_cfg_done` 寄存器保证只发一次。

```verilog
// FFT config auto-driver (一次性)
reg fft_cfg_done;
always @(posedge aclk or negedge aresetn) begin
    if (!aresetn) fft_cfg_done <= 0;
    else if (w_fft_cfg_tready && !fft_cfg_done) fft_cfg_done <= 1;
end
assign w_fft_cfg_tdata  = 8'b00000001;  // forward, unscaled
assign w_fft_cfg_tvalid = ~fft_cfg_done;
assign w_fft_cfg_tlast  = 1'b1;
```

---

## 2. 预处理器链路

### 2.1 preprocessor_v3

**文件**: `src/preprocessor_v3.v`

**功能**: 将 16kHz PCM 音频转换为 40 通道 Mel 对数功率谱。

**内部模块链**:

```
Audio(16bit)
  │
  ↓
┌─────────────┐
│ until_fft_top│  反射填充 → 汉明窗 → FFT 512点
│             │  输入：16bit PCM，16000 样本
│             │  输出：64bit（{Im[31:0], Re[31:0]}），每帧 257 个频点
│             │  帧数：(16000-512)/256 + 1 ≈ 62 帧（实际由 reflect padding 决定）
└──────┬──────┘
       │ w_fft_tdata[63:0]
       ↓
┌──────────────┐
│power_spectrum│  Re²+Im²，26×26 乘法器 IP
│    _v2       │  输入：FFT 复数输出
│              │  输出：32bit 无符号功率值
└──────┬───────┘
       │ w_power_tdata[31:0]
       ↓
┌────────────────┐
│mel_filter_bank │  40 个三角滤波器，48bit 累加
│     _top       │  输入：功率谱（每帧 257 点）
│                │  输出：40 通道 Mel 能量（32bit），101 帧
│                │  tid[5:0]：通道编号（0-39）
└──────┬─────────┘
       │ w_mel_tdata[31:0], w_mel_tid[5:0]
       ↓
┌──────────┐
│ axis_log2│  对数变换 log₂(x)
│          │  输入：32bit 无符号 Mel 能量
│          │  输出：32bit Q16.16 定点 log₂ 值
└──────┬───┘
       │ m_axis_result_tdata[31:0]
       ↓
输出：4040 个 Q16.16 log₂ 值（40通道 × 101帧）
```

### 2.2 power_spectrum_v2

**文件**: `src/power_spectrum_v2.v`

**功能**: 计算 FFT 输出的功率谱 |X|² = Re² + Im²。

**参数**: `POST_SHIFT = 5`（右移量，防止溢出）

**接口**:

| 端口 | 方向 | 位宽 | 说明 |
|------|------|------|------|
| `s_axis_tdata` | input | 64 | FFT 输出 {Im[31:0], Re[31:0]} |
| `s_axis_tvalid/tlast` | input | 1 | AXI-Stream 控制 |
| `m_axis_tdata` | output | 32 | 功率值（无符号） |
| `m_axis_tvalid/tlast` | output | 1 | AXI-Stream 控制 |

**流水线架构（8 级）**:

```
Cycle 0 (输入寄存):
  re_r <= FFT[57:32] 的有效 26bit (fix26_15)
  im_r <= FFT[25:0]  的有效 26bit (fix26_15)
  s0_valid <= tvalid
  s0_last  <= tlast

Cycle 1-6 (乘法器 IP, PipeStages=6):
  power_sq_mult u_sq_re: A=re_r, B=re_r → P_re (52bit)
  power_sq_mult u_sq_im: A=im_r, B=im_r → P_im (52bit)
  pipe_valid[5:0] 跟踪有效位

Cycle 7 (求和+移位+饱和):
  sum = P_re + P_im  (53bit 无符号)
  shifted = sum >> POST_SHIFT  (48bit)
  if (shifted[47:32] != 0)
    output = 0xFFFFFFFF  (饱和)
  else
    output = shifted[31:0]
```

**设计要点**:
- 使用 `power_sq_mult` IP（26×26, Use_Mults, DSP48, 6 级流水线）替代 CORDIC
- `pipe_valid[5:0]` 移位寄存器跟踪流水线有效位，确保输出时序对齐
- `POST_SHIFT=5` 对应预处理中的功率缩放因子

### 2.3 preproc_to_kws_bridge_v3

**文件**: `src/preproc_to_kws_bridge_v3.v`

**功能**: 将 log₂ 域 Q16.16 值转换为 ln 域量化值，匹配 KWS 模型输入格式。

**数学原理**:

```
输入: log2_val (Q16.16 定点)
目标: ln(mel_power) × 4096

推导:
  log2_val = log₂(mel_power × 2^POST_SHIFT)
           = log₂(mel_power) + POST_SHIFT
  
  ln(mel_power) = (log2_val - POST_SHIFT) × ln(2)
  
  ln(mel_power) × 4096 = (log2_val - POST_SHIFT) × ln(2) × 4096
                        = (log2_val - OFFSET_Q16) × SCALE_K / 2^16

其中:
  OFFSET_Q16 = POST_SHIFT × 65536 = 5 × 65536 = 327680... 
  实际代码中 OFFSET_Q16 = 1638400 = 25 × 65536（包含额外偏移）
  SCALE_K = ⌊ln(2) × 4096⌋ = 2839
```

**流水线（2 级）**:

```
Stage 1:
  diff = s_axis_tdata - OFFSET_Q16  (有符号减法)
  prod = diff × SCALE_K             (32×12 = 44bit)
  s1_valid/last <= 有效位

Stage 2:
  shifted = prod >>> 16              (保留整数部分)
  rounded = shifted + prod[15]       (四舍五入)
  output  = saturate_21bit(rounded)  (饱和到 ±1048576)
```

**接口**:

| 端口 | 方向 | 位宽 | 说明 |
|------|------|------|------|
| `s_axis_tdata` | input | 32 | log₂(mel) Q16.16 |
| `m_axis_tdata` | output | 32 | ln(mel)×4096，低 21bit 有效 |

**帧计数器**: 内部 `s1_count` 计数到 `TOTAL_SAMP=4040` 后自动复位，用于生成 `m_axis_tlast`。

---

## 3. KWS 模型顶层

### 3.1 kws_top

**文件**: `src/kws_top.v`

**功能**: 神经网络模型的顶层封装，连接 Header → Body → Classifier。

**数据维度变换**:

```
输入:  (1, 40, 101) — 1通道, 40频率bin, 101时间帧
        ↓ [header_conv2d_v2]
中间:  (16, 20, 101) — 16通道, 20高度(stride=2), 101宽度
        ↓ [body_engine_full × 12 blocks]
中间:  (20, 5, 101) — 20通道, 5高度, 101宽度
        ↓ [classifier]
输出:  (12) — 12个分类logit
```

**子模块实例化与 ROM 偏移**:

```verilog
header_conv2d_v2 u_header (
    // ROM offsets 固定为 0（Header 的权重在 ROM 的起始位置）
);

body_engine_full u_body (
    // 每个 Block 的 ROM offset 由内部 LUT 表生成
);

classifier u_cls (
    .conv1x1_rom_offset(16'd1024),   // Body 后面的 conv1x1 权重起始
    .conv1x1_bn_offset(8'd64),       // BN 参数起始
    // 其他固定参数
);
```

---

## 4. Header 卷积

### 4.1 header_conv2d_v2

**文件**: `src/header_conv2d_v2.v`

**功能**: 5×5 Conv2D，1→16 通道，stride=(2,1)，padding=(2,2)。

**参数**:

| 参数 | 值 | 说明 |
|------|-----|------|
| INPUT_H | 40 | 输入高度（频率维度） |
| INPUT_W | 101 | 输入宽度（时间维度） |
| OUTPUT_H | 20 | 输出高度（stride_h=2） |
| OUTPUT_W | 101 | 输出宽度（stride_w=1） |
| OUT_CH | 16 | 输出通道数 |
| K_SIZE | 5 | 卷积核尺寸 |
| NUM_ROUNDS | 8 | 轮次数（16通道÷2并行=8轮） |

**状态机**:

```
S_IDLE ──→ S_INPUT ──→ S_CALC ──→ S_FLUSH ──→ S_DONE ──→ S_IDLE
  │                                               │
  └── 等待输入        计算所有像素         输出最后残留
```

**S_INPUT 阶段**:
- 接收 4040 个 21bit 输入样本
- 存入 `header_v2_input_ram`（4096×21 双端口 BRAM）
- 地址：`col * 40 + row`（列优先存储，便于后续滑窗读取）
- 收到 `tlast` 后转入 S_CALC

**S_CALC 阶段 — 地址生成**:

```
三重嵌套循环:
  for round = 0..7:           // 8 轮（每轮处理 2 个输出通道）
    for out_row = 0..19:      // 20 个输出行
      for out_col = 0..100:   // 101 个输出列
        for k = 0..24:        // 25 个核元素（5×5）
          kh = k / 5          // 核行号
          kw = k % 5          // 核列号
          in_row = out_row * 2 + kh - 2  // 考虑 stride=2, pad=2
          in_col = out_col + kw - 2      // 考虑 pad=2
          
          if (in_row < 0 || in_row >= 40 || in_col < 0 || in_col >= 101):
            pad = 1  // 零填充
          else:
            BRAM_addr = in_col * 40 + in_row
```

**卷积流水线（5 级）**:

```
Stage 0: BRAM 读取（地址在上一周期设定）
Stage 1: 填充判断 — pad_a? 输入=0 : BRAM 输出
Stage 2-3: 乘法器 IP（header_v2_mult, 21×8, 2 级流水线）
           mp_a = input × weight_even_channel
           mp_b = input × weight_odd_channel
Stage 4: 累加
         if (新像素起始): acc_e = mp_a, acc_o = mp_b
         else: acc_e += mp_a, acc_o += mp_b
```

**BN 流水线（紧接累加完成后）**:

```
累加完成时:
  1. 捕获 acc_e/acc_o → bn_in
  2. 设置 BN ROM 地址 = round × 2 / round × 2 + 1
  3. 等待 bn_mult IP（4 级流水线, 34×16）
  4. bn_out = (bn_mult_P >>> 16) + bias
  5. ReLU: if (bn_out < 0) bn_out = 0
  6. 饱和到 24bit
```

**输出序列化**:
- 每轮产生 2 个通道的输出
- 先输出偶通道（S_OUT_E），再输出奇通道（S_OUT_O）
- 支持反压（检查 m_axis_tready）

**使用的 IP**:

| IP | 规格 | 用途 |
|----|------|------|
| header_v2_input_ram | BRAM 4096×21 双端口 | 输入特征图存储 |
| header_v2_wrom_a/b | BRAM ROM 256×8 双端口 | 卷积权重（a=偶, b=奇） |
| header_v2_mult | mult_gen 21×8, 2级 | 卷积乘法 |
| header_v2_bn_scale | dist_mem 16×16 | BN 缩放因子 |
| header_v2_bn_bias | dist_mem 16×16 | BN 偏置 |
| bn_mult | mult_gen 34×16, 4级 | BN 缩放乘法 |

---

## 5. Body 引擎调度器

### 5.1 body_engine_full

**文件**: `src/body_engine_full.v`

**功能**: 管理 12 个 BCResBlock 的串行执行，包括配置切换、Ping-Pong BRAM 调度和数据搬运。

**核心思想**: 12 个 Block 共享 2 套计算引擎（transition + non-transition），通过运行时参数配置复用硬件。

**状态机**:

```
S_IDLE ──→ S_LOAD ──→ S_START_BLK ──→ S_WARM ──→ S_FEED ──→ S_DRAIN
  ↑                                                              │
  │         ┌──────────────────────────────────────────────────┘
  │         ↓
  │      S_NEXT ──→ (block_id < 12?) ──→ S_START_BLK (下一个Block)
  │         │
  │         ↓ (block_id == 12)
  │      S_OUTPUT ──→ S_DONE ──→ S_IDLE
  └──────────────────────────────┘
```

**各状态功能**:

| 状态 | 功能 |
|------|------|
| S_IDLE | 等待输入开始 |
| S_LOAD | 接收 4040 个输入特征，写入 BRAM bank A |
| S_START_BLK | 从 LUT 表加载当前 Block 的配置（通道数、高度、步幅、膨胀率、ROM 偏移） |
| S_WARM | 等待 6 个时钟周期（流水线预热） |
| S_FEED | 从源 BRAM 读数据，送入引擎；同时将引擎输出写入目标 BRAM |
| S_DRAIN | 输入全部送完，排空引擎流水线中残留数据 |
| S_NEXT | 切换 Ping-Pong BRAM，准备下一个 Block |
| S_OUTPUT | 读取最终结果（Block 11 输出），送到下游 |

**Block 配置表（12 个 Block）**:

```
Block  Trans  Shortcut  C_in  C_out  H_in  H_out  Stride  Dilation
  0      Y       N       16     8     20     20      1       1
  1      N       Y        8     8     20     20      1       1
  2      Y       N        8    12     20     10      2       2
  3      N       Y       12    12     10     10      1       2
  4      Y       N       12    16     10      5      2       4
  5      N       Y       16    16      5      5      1       4
  6      N       Y       16    16      5      5      1       4
  7      N       Y       16    16      5      5      1       4
  8      Y       N       16    20      5      5      1       4
  9      N       Y       20    20      5      5      1       8
 10      N       Y       20    20      5      5      1       8
 11      N       Y       20    20      5      5      1       8
```

**Ping-Pong BRAM 机制**:

```
buf_sel = 0:
  读取: BRAM_A (端口 B) → 引擎输入
  写入: BRAM_B (端口 A) ← 引擎输出

buf_sel = 1:
  读取: BRAM_B (端口 B) → 引擎输入  
  写入: BRAM_A (端口 A) ← 引擎输出

每个 Block 完成后: buf_sel <= ~buf_sel
```

**双引擎架构**:

```
                    ┌─ cfg_is_trans=1 ─→ [Engine_trans]   ── 输出
源 BRAM → mux ──┤
                    └─ cfg_is_trans=0 ─→ [Engine_nontrans] ── 输出
                                              ↑
                                         shortcut FIFO
                                              ↑
                                         源 BRAM (另一端口)
```

- `Engine_trans`: 有 Transition Conv1×1，无 Shortcut
- `Engine_nontrans`: 无 Transition Conv1×1，有 Shortcut（从 FIFO 读取）
- 每次只有一个引擎处于激活状态

**Shortcut 数据路径**:
- Non-transition Block 需要残差连接
- 输入数据同时送入引擎和 `axis_fifo_bram`
- `residual_add_relu_rt` 从 FIFO 读取 shortcut 数据

---

## 6. BCResBlock 引擎

### 6.1 bcresblock_engine_rt

**文件**: `src/bcresblock_engine_rt.v`

**功能**: 单个 BCResBlock 的完整计算流水线。

**参数**:

| 参数 | 说明 |
|------|------|
| HAS_TRANSITION | 编译时选择：是否包含 Transition Conv1×1 |
| HAS_SHORTCUT | 编译时选择：是否有残差 shortcut |
| SSN_GROUPS | SSN 分组数（固定 5） |
| FIFO_DEPTH | 分支缓冲深度（2048） |

**内部数据流**:

```
Input
  │
  ↓ (HAS_TRANSITION ? Conv1×1+BN+ReLU : bypass)
  │
  ↓ [dw_conv2d_3x1 + SSN]
  │
  ↓ [stream_fork]
  ├────────────────────┐
  ↓ A                  ↓ B
[avg_pool_freq]    [axis_fifo_bram]
  │                    │
  ↓                    │
[dw_conv1d_1x3_silu]  │
  │                    │
  ↓                    │
[pw_conv1x1_core]      │
  │                    │
  ↓                    ↓
[residual_add_relu] ←──┘ (+ shortcut from body_engine if HAS_SHORTCUT)
  │
  ↓
Output
```

**运行时配置端口**: 所有计算参数通过输入端口传入，运行时可变：

```verilog
input [5:0]  active_c_in, active_c_out;
input [5:0]  active_h_in, active_h_out;
input [1:0]  active_stride_h;
input [3:0]  active_dilation;
input [15:0] active_div_m;        // avg_pool 除法常数
input [15:0] trans_rom_offset;    // transition conv1x1 权重偏移
input [7:0]  trans_bn_offset;     // transition BN 偏移
input [9:0]  dw_w_rom_offset;     // DW 3×1 权重偏移
input [9:0]  dw_ssn_rom_offset;   // SSN 参数偏移
input [9:0]  dw1d_w_rom_offset;   // DW 1×3 权重偏移
input [7:0]  dw1d_bn_rom_offset;  // DW 1×3 BN 偏移
input [15:0] pw_rom_offset;       // PW conv 权重偏移
input [4:0]  pw_output_shift;     // PW conv 输出移位量
```

---

## 7. 计算模块详解

### 7.1 conv1x1_serial_rt — 1×1 卷积 + BN + ReLU

**文件**: `src/conv1x1_serial_rt.v`

**功能**: 运行时可配置的 1×1 点卷积，带可选 BN 和 ReLU。

**状态机**:

```
S_RECV ──→ S_ADDR ──→ S_MAC ──→ S_BN_CAP ──→ S_BN_W1 ──→ S_BN_W2
  ↑                     │                                      │
  │                     └──→ (mac_cnt < c_in-1) ──→ S_ADDR    │
  │                                                            ↓
  └── S_NEXT ←── S_OUT_O ←── S_OUT_E ←──────────────────────┘
```

**各状态详解**:

| 状态 | 操作 | 时钟数 |
|------|------|--------|
| S_RECV | 串行接收 `active_c_in` 个输入到 `in_buf[]` | c_in 个 |
| S_ADDR | 锁存 ROM 输出 `w_data_e_r/o_r`（打断 ROM→DSP 链） | 1 |
| S_MAC | `acc += in_buf[mac_cnt] * w_data_r`，递增 mac_cnt | 1 |
| S_BN_CAP | 捕获累加结果，设置 BN ROM 地址 | 1 |
| S_BN_W1 | 等待 bn_mult 流水线（4 周期），同时锁存 BN bias | 4 |
| S_BN_W2 | 计算 `(scaled >>> 16) + bias`，ReLU，饱和到 24bit | 1 |
| S_OUT_E | 输出偶通道 | 1（受反压） |
| S_OUT_O | 输出奇通道 | 1（受反压） |
| S_NEXT | 递增 idx_round，若未完则回 S_ADDR | 1 |

**注册地址计数器**（时序优化关键）:

```verilog
// 初始化（S_RECV → S_ADDR 转移时）:
w_base_e_r <= rom_offset;
w_base_o_r <= rom_offset + active_c_in;

// 每轮递增（S_NEXT → S_ADDR 转移时）:
w_base_e_r <= w_base_e_r + {active_c_in, 1'b0};  // += 2*c_in
w_base_o_r <= w_base_o_r + {active_c_in, 1'b0};

// ROM 地址（组合逻辑，仅加法无乘法）:
w_addr_e = w_base_e_r + mac_cnt;
w_addr_o = w_base_o_r + mac_cnt;
```

**2 通道并行处理**: 每轮同时处理偶/奇两个输出通道，总轮数 = `active_c_out / 2`。

### 7.2 dw_conv2d_3x1_serial_rt — 3×1 深度可分离卷积 + SSN

**文件**: `src/dw_conv2d_3x1_serial_rt.v`

**功能**: 3×1 深度卷积（垂直方向 3 个元素），带 SSN（Spatial Sub-band Normalization）。

**行缓冲机制**:

```
           row_prev[ch]   row_cur[ch]   in_buf[ch]
               ↑              ↑              ↑
              旧行           当前行         新输入行

每次 S_SHIFT:
  row_prev ← row_cur
  row_cur  ← in_buf
  in_row++
```

**3-tap 卷积**:

```verilog
// S_CONV: 使用寄存后的 tap 值（时序优化）
bn_in_e <= tap_e0_r * w_e0_r     // row_prev × weight[0]
         + tap_e1_r * w_e1_r     // row_cur  × weight[1]
         + tap_e2_r * w_e2_r;    // in_buf   × weight[2]
```

**SSN（Spatial Sub-band Normalization）**:

SSN 替代标准 BN，按空间位置分组归一化：

```
grp_idx = case(active_h_out)
    20: out_row >> 2    // 每 4 行一组，共 5 组
    10: out_row >> 1    // 每 2 行一组，共 5 组
     5: out_row         // 每行一组，共 5 组
endcase

ssn_addr = offset + ch × SSN_GROUPS + grp_idx
```

### 7.3 avg_pool_freq_rt — 频率维度平均池化

**文件**: `src/avg_pool_freq_rt.v`

**功能**: 沿高度（频率）维度平均池化。

**计算方法**: 用乘法替代除法

```
avg = sum / H = (sum × div_m) >> DIV_N

其中 div_m = round(2^DIV_N / H)
例如 H=20: div_m = round(65536 / 20) = 3277
     H=10: div_m = round(65536 / 10) = 6554
     H=5:  div_m = round(65536 / 5)  = 13107
```

**状态机**:

```
S_RECV: 累加 H 行数据到 acc[ch]
  → 当 row_cnt == active_h - 1:
S_DIV_PREP: 锁存 acc[ch_e], acc[ch_o]（打断 MUX→DSP 链）
S_DIV: div_result = (div_acc × div_m) >> 16，饱和到 24bit
S_OUT_E/O: 输出两个通道
S_NEXT: 下一轮（下两个通道）
```

### 7.4 dw_conv1d_1x3_silu_rt — 1×3 深度卷积 + BN + SiLU

**文件**: `src/dw_conv1d_1x3_silu_rt.v`

**功能**: 带膨胀（dilation）的 1×3 时间维度深度卷积，接 BN 和 SiLU 激活。

**膨胀缓冲区**:

```
BUF_DEPTH = 2 × MAX_DILATION + 1 = 17
col_buf[17 × 20]  // 17 列 × 20 通道

Tap 选择（根据 dilation）:
  d=1: col_buf[14], col_buf[15], col_buf[16]  // 相邻 3 列
  d=2: col_buf[12], col_buf[14], col_buf[16]  // 间隔 2
  d=4: col_buf[8],  col_buf[12], col_buf[16]  // 间隔 4
  d=8: col_buf[0],  col_buf[8],  col_buf[16]  // 间隔 8
```

**SiLU 激活函数**:

```
SiLU(x) = x × σ(x)

硬件实现:
  1. sig_idx = (bn_out >> 16) + 128    // 映射到 [0,255]
  2. sig_val = sigmoid_lut[clamp(sig_idx, 0, 255)]  // 8bit 查找表
  3. silu_result = (bn_out × sig_val) >> 8  // 24bit × 8bit → 24bit
```

**SiLU 查找表**: 256 个 8bit 值，表示 σ(x) × 256，覆盖 x ∈ [-128, +127] 的 Q8.0 范围。

### 7.5 pw_conv1x1_core_rt — 逐点卷积

**文件**: `src/pw_conv1x1_core_rt.v`

**功能**: 纯 1×1 卷积，无 BN 无激活，仅 MAC + 移位。

与 `conv1x1_serial_rt` 的区别:
- 无 BN 阶段（省略 S_BN_CAP/W1/W2）
- 输出使用 `output_shift` 参数右移（而非 BN 缩放）
- 更少的状态，更短的延迟

### 7.6 residual_add_relu_rt — 残差加法 + ReLU

**文件**: `src/residual_add_relu_rt.v`

**功能**: 接收两路输入（主路径 f1 + 辅助路径 aux），相加后 ReLU。

**双输入协调**:

```
阶段 1 (S_STORE_AUX):
  接收辅助路径数据，存入 BRAM (res_aux_bram, 16384×24bit)
  
阶段 2 (S_RECV_F1):
  逐通道接收主路径数据到 f1_buf[]
  同时从 BRAM 读取对应位置的辅助数据
  
阶段 3 (S_CALC):
  out[ch] = ReLU(aux[ch] + f1_buf[ch] + shortcut[ch])
  shortcut 来自外部 FIFO（如果 HAS_SHORTCUT=1）
```

**BRAM 地址计算**（使用注册乘积避免组合乘法）:

```verilog
// 注册的步幅乘积（在 S_STORE_AUX 开始时计算一次）
reg [15:0] plane_stride;  // = active_h × active_c
reg [15:0] row_stride;    // = active_c

// 读地址
rd_addr = col_cnt × plane_stride + row_cnt × row_stride + ch
```

---

## 8. 分类器

### 8.1 classifier

**文件**: `src/classifier.v`

**功能**: 将 Body 输出 (20, 5, 101) 转换为 12 个分类 logit。

**子模块链**:

```
(20, 5, 101) ──→ [dw_conv2d_5x5] ──→ (20, 1, 101)
                  5×5 深度卷积，H从5到1

(20, 1, 101) ──→ [conv1x1_serial] ──→ (32, 1, 101)
                  1×1 卷积 20→32通道 + BN + ReLU

(32, 1, 101) ──→ [global_avg_pool_w] ──→ (32, 1, 1)
                  沿 W 维度全局平均池化

(32, 1, 1) ──→ [conv1x1_bias] ──→ (12, 1, 1)
               FC 层 32→12 + 偏置，无 BN 无激活
```

### 8.2 dw_conv2d_5x5

**文件**: `src/dw_conv2d_5x5.v`

**功能**: 5×5 深度卷积，固定参数（C=20, H=5, KH=5, KW=5）。

**列缓冲区**: 存储 5 列 × 5 行 × 32 通道的数据（宽度填充 PAD_W=2）。

**MAC 序列（25 次乘累加/通道对）**:

```
for mac_tap = 0..24:
  S_ADDR: 锁存 weight ROM 输出 + pixel 读出
  S_MAC:  acc += pix_r × w_data_r
  
完成后:
S_SAT: result = saturate_24bit(acc >> OUTPUT_SHIFT)
```

### 8.3 global_avg_pool_w

**文件**: `src/global_avg_pool_w.v`

**功能**: 沿 W=101 维度全局平均，(32, 1, 101) → (32, 1, 1)。

```
acc[ch] = Σ input[ch, w] for w = 0..100
result[ch] = (acc[ch] × 649) >> 16    // 649 ≈ 65536/101
```

### 8.4 conv1x1_bias

**文件**: `src/conv1x1_bias.v`

**功能**: 最终 FC 层，32→12 通道，带偏置，无 BN 无 ReLU。

```
out[co] = (Σ in[ci] × w[co][ci]) >> OUTPUT_SHIFT + bias[co]
```

**S_BIAS 阶段**:

```verilog
biased_e = (acc_e >>> OUTPUT_SHIFT) + sign_extend(bias_e);
if (biased_e > SAT_MAX)      result_e = SAT_MAX;
else if (biased_e < SAT_MIN) result_e = SAT_MIN;
else                          result_e = biased_e;
```

---

## 9. 辅助模块

### 9.1 stream_fork — 1-to-2 流分叉

**文件**: `src/stream_fork.v`

**功能**: 将一路 AXI-Stream 复制为两路，保证两路都接收后才推进。

```
         ┌──→ M_A (avg_pool 分支)
Input ──┤
         └──→ M_B (FIFO 分支)

逻辑:
  s_tready = (a_sent || m_a_tready) && (b_sent || m_b_tready)
  m_a_tvalid = s_tvalid && !a_sent
  m_b_tvalid = s_tvalid && !b_sent
```

### 9.2 axis_fifo_bram — BRAM FIFO

**文件**: `src/axis_fifo_bram.v`

**功能**: 基于 BRAM 的 FIFO，深度可配置，FWFT（First-Word-Fall-Through）输出。

```
参数: DEPTH=1024/2048, DATA_W=25 (24bit data + 1bit tlast)

写入: wr_ptr 递增，数据写入 BRAM[wr_ptr]
读取: rd_ptr 递增，BRAM[rd_ptr] → 输出寄存器
状态: S_EMPTY → S_READING → S_VALID

占用率: used = wr_ptr - rd_ptr
满/空: full = (used >= DEPTH), empty = (used == 0)
```

---

## 10. PS 软件

### 10.1 kws_main.c

**文件**: `vitis_app/kws_main.c`

**功能**: ARM Cortex-A9 上运行的裸机 C 程序，控制 DMA 传输和结果处理。

**整体流程**:

```
main()
  ├── init_dma()                    // 初始化 AXI DMA
  ├── for each test_sample:
  │     ├── reset_pl_and_dma()      // 复位 PL + 重新初始化 DMA
  │     ├── run_inference()         // 执行推理
  │     │     ├── memcpy → tx_buf   // 复制音频到发送缓冲区
  │     │     ├── cache flush       // 刷新 D-cache
  │     │     ├── S2MM transfer     // 启动接收（先于发送！）
  │     │     ├── MM2S transfer     // 启动发送
  │     │     ├── poll MM2S done    // 轮询发送完成
  │     │     ├── poll S2MM done    // 轮询接收完成（等待 PL 处理）
  │     │     ├── cache invalidate  // 失效 D-cache（读取 DMA 写入的数据）
  │     │     └── copy logits       // 复制结果
  │     ├── argmax()                // 找最大 logit
  │     └── xil_printf()           // UART 打印结果
  └── print summary                // 打印总正确率和平均延迟
```

**PL 复位机制**:

```c
// Zynq SLCR 寄存器控制 PL 复位
Xil_Out32(0xF8000008, 0xDF0D);    // 解锁 SLCR
Xil_Out32(0xF8000240, 0x1);       // 置位 FPGA0_OUT_RST（PL 复位有效）
usleep(100000);                    // 持续 100ms
Xil_Out32(0xF8000240, 0x0);       // 清除复位
usleep(100000);                    // 等待 100ms 稳定
Xil_Out32(0xF8000004, 0x767B);    // 锁定 SLCR
```

**DMA 传输要点**:
- S2MM（接收）必须先于 MM2S（发送）启动，否则 PL 输出的数据可能丢失
- Simple DMA 模式（无 SG），Length Width=23（支持最大 8MB 传输）
- 发送 32000 字节（16000 × 2），接收 48 字节（12 × 4）
- 轮询模式，无中断

**延迟测量**:

```c
XTime t0, t1;
XTime_GetTime(&t0);
// ... DMA 传输 + PL 处理 ...
XTime_GetTime(&t1);
latency_us = (t1 - t0) / (COUNTS_PER_SECOND / 1000000);
// COUNTS_PER_SECOND = CPU_freq / 2 = 333MHz
```

---

## 11. Block Design

### 11.1 架构

**文件**: `scripts/create_bd_2021.tcl`

```
┌────────────────────────────────────────────────────────────────┐
│  kws_top_wrapper.v (自定义顶层)                                │
│                                                                │
│  ┌──────────────────── kws_bd (Block Design) ────────────────┐ │
│  │                                                           │ │
│  │  ┌─────────┐    ┌──────────┐    ┌──────────────────┐     │ │
│  │  │  Zynq   │    │ AXI      │    │  AXI             │     │ │
│  │  │   PS7   │←──→│ Intercon │←──→│  DMA             │     │ │
│  │  │         │    │  (GP)    │    │                  │     │ │
│  │  │ DDR3    │    └──────────┘    │  MM2S(16bit) ──→│─────│─┤
│  │  │ UART1   │                    │  S2MM(32bit) ←──│─────│─┤
│  │  │ FCLK    │←──→ AXI Intercon   │                  │     │ │
│  │  │ 100MHz  │     (HP)  ←────────│  M_AXI_MM2S     │     │ │
│  │  └─────────┘               ←────│  M_AXI_S2MM     │     │ │
│  │                                 └──────────────────┘     │ │
│  │  pl_clk ───────→  pl_resetn ──→                          │ │
│  └───────────────────────────────────────────────────────────┘ │
│                      │                    ↑                    │
│                      ↓                    │                    │
│  ┌──────────────────────────────────────────────────────────┐ │
│  │                kws_system_top_v3                          │ │
│  │                                                          │ │
│  │  aclk = pl_clk     aresetn = pl_resetn                  │ │
│  │                                                          │ │
│  │  audio_tdata[15:0] ←── MM2S                              │ │
│  │  logit_tdata[23:0] ──→ 符号扩展 ──→ logit_32[31:0] ──→ S2MM │ │
│  └──────────────────────────────────────────────────────────┘ │
│                                                                │
│  // 24→32 符号扩展（替代 axis_dwidth_converter）              │
│  assign logit_tdata_32 = {{8{logit_tdata_24[23]}}, logit_tdata_24}; │
│                                                                │
└────────────────────────────────────────────────────────────────┘
```

### 11.2 为什么不用 axis_dwidth_converter

`axis_dwidth_converter`（24→32）做的是**字节级重排**而非零填充：
- 输入 4 × 3 字节 = 12 字节
- 输出 3 × 4 字节 = 12 字节
- 结果：logit 值跨 word 边界被拆分，导致数据错位

正确做法：在 wrapper 中直接做 24→32 位符号扩展，每个 logit 独立映射到一个 32 位 word。

### 11.3 为什么不用 Module Reference

Vivado BD 的 Module Reference 要求所有子 IP 禁用 OOC（Out-of-Context）综合。但 BD 内部 IP（DMA、Interconnect）的 OOC 属性是只读的，无法修改。

解决方案：KWS 模块放在 BD 外部的自定义 wrapper 中实例化，BD 仅包含 PS + DMA 基础设施，通过外部端口暴露 AXI-Stream 接口。

### 11.4 Zynq PS 配置

| 配置项 | 值 |
|--------|-----|
| DDR | DDR3, MT41K256M16 RE-125, 533MHz, 32-bit |
| UART | UART1, MIO 48..49, 115200 baud |
| FCLK_CLK0 | 100 MHz |
| S_AXI_HP0 | 启用（DMA 数据通路） |
| M_AXI_GP0 | 启用（DMA 控制通路） |
| IRQ_F2P | 启用（DMA 中断，但软件用轮询） |

### 11.5 XSCT 下载流程

```tcl
connect                           # 连接 JTAG
targets -set -filter {name =~ "xc7z020"}
fpga -file kws_top_wrapper.bit    # 烧录 bitstream
targets -set -filter {name =~ "*Cortex*#0"}
catch {stop}                      # 停止 ARM
source ps7_init.tcl
ps7_init                          # 初始化 PS（DDR/UART/时钟）
ps7_post_config                   # 使能 PL 接口
dow kws_app.elf                   # 下载程序
con                               # 运行
```

---

## 附录: 全局设计模式总结

### A1. AXI-Stream 握手协议

所有模块间使用 AXI-Stream 接口：
- `tvalid`: 发送方数据就绪
- `tready`: 接收方可以接收
- `tlast`: 帧结束标记
- 数据传输条件: `tvalid && tready` 同时为高

### A2. 2 通道并行

所有计算模块同时处理**偶/奇**两个输出通道（`ch_e = idx_round*2`, `ch_o = idx_round*2+1`），减少约一半延迟。输出时先发偶通道（S_OUT_E），再发奇通道（S_OUT_O）。

### A3. S_ADDR 流水线模式

每个计算模块在 MAC 之前插入 S_ADDR 状态，锁存 ROM 输出和数据读取，打断组合逻辑链：

```
S_ADDR: w_data_r <= ROM_output;    // 1 周期
S_MAC:  acc += input × w_data_r;   // 1 周期
```

### A4. 注册地址计数器

所有 ROM 地址使用递增计数器替代组合乘法：

```verilog
// 替代: addr = offset + idx_round * stride
// 改为: 初始化 base=offset, 每轮 base += stride
```

### A5. 定点数饱和

所有输出节点都有饱和逻辑：

```verilog
localparam signed [W-1:0] SAT_POS = (1 << (OUT_W-1)) - 1;
localparam signed [W-1:0] SAT_NEG = -(1 << (OUT_W-1));

if (val > SAT_POS)      result <= SAT_POS;
else if (val < SAT_NEG) result <= SAT_NEG;
else                     result <= val;
```

---

*文档生成日期：2026-04-14*
