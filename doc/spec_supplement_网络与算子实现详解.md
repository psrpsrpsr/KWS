# KWS 规格书补充 — 网络与算子实现详解

> 本文是 `KWS specification_V2.docx` 的补充材料，对应汇报 PPT「网络与算子」一页。
> 规格书写作时（修订表中「实现 BCRESNET = 0%」）BCResBlock body 尚未落地，故 docx 只详细
> 记录了 MFCC 预处理链路；本文**结合最终 RTL 代码**把每个算子「具体怎么实现的」补齐，
> 既复述预处理链路（与代码核对后的版本），也补全 docx 未记录的 BCResBlock body 算子。
>
> 文档日期：2026-06-22　·　对应代码分支：`fix/classifier-conv1x1-timing`

---

## 0. 数据流总览

```
Audio(16b)
 → preprocessor_v3
     reflect_pad → hamming窗 → FFT512 → power_spectrum_v2 → mel_filter_bank(40) → axis_log2
 → preproc_to_kws_bridge_v3 : log2(Q16.16) → ln×4096 (21bit 特征)
 → kws_top : header_conv2d_v2 → body_engine_full(12×BCResBlock) → classifier
 → 12 logits(24b)

维度: (1,40,101) → header → (16,20,101) → body → (20,5,101) → classifier → 12
```

全链路**整数定点**、模块间接口统一为 **24-bit AXI-Stream 通道串行**（`tdata/tvalid/tready/tlast`）。
预处理段为流式 16-bit / 32-bit，进入模型后统一 24-bit。

贯穿全工程的两条量化基准：
- `ACT_SCALE = 4096 (Q12)` 统一激活定点；
- `BN_SHIFT = 16`：`bn_out = (acc·bn_mult_q) >>> 16 + bn_add_q`；无 BN 层改用 `>>> log2(weight_scale)`。

---

## 1. 预处理链路（MFCC）—— 与代码核对后的实现

> 顶层 `KWS_serial/src/preprocessor_v3.v` 把 5 个子块串起来：
> `until_fft_top`（补帧+加窗+FFT）→ `power_spectrum_v2` → `mel_filter_bank_top` → `axis_log2`。
> 相对 V2，唯一改动是用 `power_spectrum_v2`（DSP 乘法器）替换 CORDIC，下游格式不变。

### 1.1 Reflect Padding — `reflect_padding/.../reflect_paddding.v`
- **功能**：对 16000 点音频两端做反射补帧 → 16512 点，避免分帧时边界突变引入频谱失真。
- **实现**：原始 16000 点顺序写入 `audio_data_ram_16512_16bit`（16-bit 单端口 RAM）的 a256–a16255；
  开头 a0–a255 反射填入 a257–a512 的镜像，结尾 a16256–a16511 反射 a15999–a16254。共 16512 点。
- **读出**：状态机按帧滑窗读出，每帧 480 点、起始地址 +160（hop=160），到第 16480 点止，共 **101 帧**；
  每帧最后一点打 `m_axis_tlast`。接口 16-bit AXI-Stream。

### 1.2 Framing / Windowing — `hamming_window/.../hamming_window_top.v`
- **功能**：分帧后逐帧乘汉明窗 `w(n)=0.54−0.46·cos(2πn/(N−1))`，抑制频谱泄漏。
- **实现**：窗系数预存 ROM（16-bit，等价 2^15−1 放大）；`audio(16b) × coeff(16b) = 32b`，
  随后**截回 15 位小数**恢复原幅度：`data_16 = {data_32[31], data_32[29:15]}`（保留符号位 + 高 15 位）。
- **Zero Padding**：每帧 480 点后补 **32 个 0** → 512，供 FFT 使用。接口 16-bit in / 32-bit out AXI-Stream。

### 1.3 FFT512 — `fft512_Useip/.../fft_top.v` + Vivado FFT IP
- **功能**：512 点 FFT，时域→频域。
- **实现**：直接调用 Vivado FFT IP，**Radix-4 Burst I/O**，定点 **unscaled** 模式
  （输出位宽 = 输入位宽 + log2(N) + 1，512 点即 26-bit，避免计算溢出）。
  config 通道一次性发送 `8'b00000001`（forward、unscaled），由系统顶层 `fft_cfg_done` 寄存器保证只发一次。
- **数据格式**：输出 64-bit `{Im[57:32], Re[25:0]}`，每分量 **fix26_15**；每帧 257 个有效频点。
- **取舍**：之所以不取 scaled / block-floating，是 unscaled 在 16-bit 输入下不损失精度，省去对 scale factor 的额外位宽管理。

### 1.4 Power Spectrum — `KWS_serial/src/power_spectrum_v2.v`（替代 CORDIC）
- **功能**：`|X|² = Re² + Im²`（原 MFCC 用 CORDIC 求模 `√(Re²+Im²)`，这里直接算平方和）。
- **实现**：两个 `power_sq_mult` IP（**26×26 有符号 → 52-bit，DSP48，PipeStages=6**）并行算 Re²、Im²；
  **8 级流水** = 输入寄存(1) + 乘法器(6) + 求和/移位/饱和(1)，用 `pipe_valid[5:0]`/`pipe_last[5:0]` 移位寄存器对齐控制位。
- **定点**：`POST_SHIFT = 5`（`power_sum >> 5`），高位非零则饱和到 `0xFFFFFFFF`，输出 32-bit 无符号。
- **收益**：省 ~2000 LUT（CORDIC 占大量 LUT），且无 CORDIC 近似误差、精度更高。

### 1.5 Mel Filterbank — `mel_fliter/mel_filter_bank_top.v`
- **功能**：40 个三角滤波器，把 257 个功率谱点加权累加成 40 维 Mel 能量。
- **实现**：系数表 `mel_rom`（**34-bit/项**）打包了偶/奇两路：`{odd_done[33], even_done[32], odd_coeff[31:16], even_coeff[15:0]}`。
  - 偶/奇两路 `mult_gen_0`（48-bit，**Latency=4**）**并行**计算 `power × coeff`，分别累加到 `acc_even/acc_odd`（48-bit）；
  - ROM 输出的 `done` 标志经 4 拍流水对齐到累加级；`done=1` 时把 `(acc + 本次乘积) >> 15` 输出，并清零累加器、滤波器号 +2；
  - 偶路号 0,2,4… 奇路号 1,3,5…，输出 `tid` 0–39；`tid==39` 打 `tlast`。每帧产出 40 个值，共 101 帧。
- **要点**：三角窗中心频率错开，偶/奇两路不会同拍 `done`，无需仲裁；任一频点只被相邻非 0 系数的滤波器累加。

### 1.6 Logarithmic Transformation — `Logarithmic_Transformation/axis_log2.v`
- **功能**：对 Mel 能量取 `log₂`，输出 Q16.16 定点（Vivado 无现成定点 log IP）。
- **实现（CLZ + LUT，3 级流水）**：
  1. **找 MSB**：32 路优先编码器得到最高有效位下标 `msb_idx`（即 log₂ 的**整数部分**）；
  2. **归一化**：`norm = data << (31 − msb_idx)`，取尾数高 5 位 `norm[30:26]` 作查表地址；
  3. **查表**：32 点 LUT 存 `log2(1 + x/32) × 65536`（**小数部分**）；
  4. 拼接输出 `{msb_idx[15:0], fractional[15:0]}` = Q16.16；带 `pipe_ready` 反压。

### 1.7 Bridge（log2→ln 域）— `KWS_serial/src/preproc_to_kws_bridge_v3.v`
- **功能**：模型是按**自然对数 ln** 训练的，需把预处理的 `log₂` 域转成 `ln × ACT_SCALE` 并量化到 21-bit。
- **数学**：`ln(mel) × 4096 = (log2_Q16.16 − OFFSET) × SCALE_K >> 16`
  - `OFFSET_Q16 = 25 × 65536 = 1638400`（含 `30 − POST_SHIFT` 的尺度补偿）；
  - `SCALE_K = round(ln(2) × 4096) = 2839`。
- **实现（2 级流水）**：Stage1 `corrected = log2 − OFFSET`（有符号），`prod = corrected × SCALE_K`（44-bit）；
  Stage2 `prod >> 16`，加 `prod[15]` 四舍五入，饱和到 **21-bit 有符号**（±1048575）后符号扩展到 32-bit 输出。
  内部 `s1_count` 计满 `TOTAL_SAMP=4040`（40×101）产生 `tlast`。

---

## 2. BCResBlock body —— docx 未记录部分（核心补充）

> body 的 12 个 BCResBlock 折叠到**两套运行时可配引擎**上（`bcresblock_engine_rt.v` 实例化）。
> 拓扑（是否含 transition / 是否含 shortcut）是编译期 `generate` 选择，
> 而**通道数/高度/stride/dilation/各 ROM 偏移/移位量**全部走输入端口运行时配置。
> 块内数据通路（见 `bcresblock_engine_rt.v`）：
>
> ```
> [opt. transition conv1x1+BN+ReLU]
>   → dw_conv2d_3x1 + SSN
>   → stream_fork ─┬─ avg_pool_freq → axis_fifo_bram → dw_conv1d_1x3+SiLU → pw_conv1x1
>                  └────────────────────────────────────────────────────→ residual_add_relu
>                                                       (+ shortcut, 非 transition block)
> ```

### 2.0 全 body 模块共性约定
- **2 通道并行**：每轮同时算偶/奇两个输出通道（`ch_e=idx_round*2`, `ch_o=ch_e+1`），先输出偶后奇，**总轮数 = c_out/2**。
- **全 IP 化**：卷积 MAC 用 DSP；BN/SSN 缩放统一用 `bn_mult`（**34×16，4 级流水，Use_LUTs**）；权重/BN/查找表全为 `dist_mem`/BRAM ROM。
- **时序三件套**（贯穿所有 `_rt` 模块，对应 100MHz 时序收敛）：
  1. **S_ADDR 流水级**：先把异步 ROM 输出 + 数据读出锁存到寄存器，再进 DSP，打断 `ROM→乘→累加` 长组合链；
  2. **寄存器化地址计数器**：ROM 基址用 `base += stride`/轮的纯加法递增，消除 `idx×stride` 组合乘法；
  3. **寄存 BN/SSN bias**：打断 `ROM→50bit 加法→饱和` 链。
- **统一饱和**：所有输出节点饱和到声明位宽（多数 24-bit 有符号）。

### 2.1 Transition Conv1×1 + BN + ReLU — `conv1x1_serial_rt.v`
- **作用**：transition block 的通道升维（如 8→12、12→16、16→20）。`BN_ENABLE=1` 时带 BN+ReLU。
- **位宽**：data 24-bit，权重 8-bit，累加器 34-bit，BN 乘积 50-bit（34+16）。
- **FSM**：`S_RECV`(串收 c_in 个输入) → `S_ADDR`(锁存 ROM) → `S_MAC`(`acc += in_buf[k]×w_r`) → `S_BN_CAP`(锁存 acc、置 BN 地址) → `S_BN_W1`(等 bn_mult 4 拍、锁 bias) → `S_BN_W2`(`(P>>>16)+bias`、ReLU、饱和 24-bit) → `S_OUT_E/S_OUT_O`(偶/奇输出) → `S_NEXT`。
- **关键实现**：`w_base_e_r=rom_offset`、`w_base_o_r=rom_offset+c_in`，每轮 `+= 2·c_in`（偶/奇通道权重交错存储）；
  BN 地址 `bn_offset + {idx_round,1'b0}`（偶）/ `+1`（奇）。
- **IP**：`conv1x1_weight_rom`×2、`conv1x1_bn_scale/bias`×2、`bn_mult`×2。

### 2.2 Depthwise Conv 3×1 + SSN — `dw_conv2d_3x1_serial_rt.v`（f2 频率分支）
- **作用**：频率方向（高度）3-tap 深度卷积；SSN（Spatial Sub-band Normalization）替代标准 BN。
- **行缓冲**：`row_prev / row_cur / in_buf`（各 MAX_C 宽）；每来一行 `S_SHIFT` 把 `row_prev←row_cur←in_buf` 滚动。
- **3-tap 卷积**：`bn_in = tap0×w0 + tap1×w1 + tap2×w2`（taps = 上一行/当前行/新行；权重 3 个/通道）。
- **stride**：`produce_output = (in_row≥1) && (stride==1 || in_row[0])`；`need_bot_pad`（stride=1）补底部 0 行使输出行数对齐。
- **SSN**：按输出行分 **5 组**做归一化——`grp_idx`：`h_out=20→out_row>>2`、`10→out_row>>1`、`5→out_row`；
  `ssn_addr = ssn_offset + ch×5 + grp_idx`；随后 `bn_mult` 缩放 + ssn_bias，饱和有符号 24-bit。
- **ROM 基址**：`dw_w_base = w_offset (+3 奇)`，每轮 `+=6`（每通道 3 个权重 × 偶奇 2）。
- **IP**：`dw_weight_rom`×6（偶奇各 3 tap）、`dw_ssn_scale/bias`×2、`bn_mult`×2。

### 2.3 Stream Fork + FIFO — `stream_fork.v` + `axis_fifo_bram.v`
- **stream_fork**：1→2 复制（A=avg_pool 分支，B=残差 aux 分支）；
  `s_tready = (a_sent||ma_ready) && (b_sent||mb_ready)`，**两路都接收后才推进**，保证两支数据一致。
- **axis_fifo_bram（必需，防死锁）**：f1 分支在 `avg_pool` 与 `dw_conv1d` 之间插入 BRAM FIFO
  （**深度 2048，DATA_W=25 = 24-bit data + 1-bit tlast**，FWFT 输出）。
  否则 f1 路径未就绪时会通过 fork 反压 f2 的 aux 分支，造成**死锁**（design_improvements §10）。

### 2.4 Avg Pool（频率维）— `avg_pool_freq_rt.v`
- **作用**：沿高度（频率）维做平均池化，把 H 压成 1（送入 f1 时间分支）。
- **实现**：`S_RECV` 逐通道累加 H 行（32-bit acc/通道）；**乘倒数代替除法**：`avg = (acc × div_m) >>> 16`，
  `div_m = round(65536 / H)`（H=20→3277、10→6554、5→13107，由 block 配置运行时传入）。
- **时序**：`S_DIV_PREP` 先把 `acc[ch_e]/acc[ch_o]` 锁存，打断 `MUX→DSP` 链，再在 `S_DIV` 乘。饱和到 24-bit。

### 2.5 Depthwise Conv 1×3 + BN + SiLU — `dw_conv1d_1x3_silu_rt.v`（f1 时间分支）
- **作用**：时间方向（宽度 W=101）带膨胀的 3-tap 深度卷积，接 BN + SiLU 激活。
- **膨胀缓冲**：`col_buf` 深度 `BUF_DEPTH = 2×MAX_DILATION+1 = 17`（×MAX_C 宽）；每来一列 `S_SHIFT` 左移一列。
- **tap 选择（按 dilation 固定 3 个位置，避免大动态索引）**：
  - `d=1`: col_buf[14],[15],[16]　`d=2`: [12],[14],[16]　`d=4`: [8],[12],[16]　`d=8`: [0],[8],[16]
- **BN**：`bn_mult` 缩放 + bias（`bn_ch` 提前到 `S_ADDR` 置好，避免非阻塞赋值采到旧地址的时序 bug）。
- **SiLU**：`SiLU(x)=x·σ(x)`。`sig_addr = clamp((bn_out>>>16)+128, 0, 255)` 查 **256×8 `sigmoid_lut`**（存 σ(x)×256）；
  `silu = (bn_out × sig_val) >>> 8`，饱和 24-bit。
- **IP**：`dw1d_weight_rom`×6、`dw1d_bn_scale/bias`×2、`bn_mult`×2、`sigmoid_lut`×2。

### 2.6 Pointwise Conv 1×1 — `pw_conv1x1_core_rt.v`
- **作用**：f1 分支末端逐点卷积（通道混合），**无 BN 无激活**。
- **与 conv1x1 区别**：省去 S_BN_* 阶段；输出用运行时 `output_shift`（本网络各 block 取 **8 或 9**）做 `acc >>> output_shift` 消除权重 scale 放大（而非 BN 缩放），延迟更短。

### 2.7 Residual Add + ReLU — `residual_add_relu_rt.v`
- **作用**：把 f2 分支（aux，经 fork B）与 f1 分支输出相加，可选再加 shortcut，最后 ReLU。
- **实现**：
  - `S_STORE_AUX`：aux 数据先写入 `res_aux_bram`（**16384×24 简单双端口**，要求 `c×h×W ≤ 16384`）；
  - `S_RECV_F1`：逐通道收 f1 到 `f1_buf`，同时按地址从 BRAM 读回对应 aux；
  - `S_CALC_*`：`out = ReLU(aux + f1_buf[ch] + shortcut)`，shortcut 来自外部 FIFO（`HAS_SHORTCUT=1` 时）；三项 26-bit 相加后饱和 24-bit。
- **时序**：`plane_stride=h×c`、`row_stride=c`、`total_aux=h×c×W` 都**寄存一次**，读地址 `col×plane_stride + row×row_stride + ch` 只用加法，避免组合乘法。
- **shortcut 来源**：`body_engine_full.v` 在 `S_DRAIN` 阶段从源 ping-pong BRAM 读出 shortcut，经 `sc_*` 端口喂入（非 transition block：1,3,5,6,7,9,10,11）。

---

## 3. 小结：每个部分「怎么实现」一句话版

| 部分 | 关键实现手段 |
|---|---|
| Reflect Pad | RAM 镜像填充 16000→16512，滑窗读出 101 帧 |
| Hamming | ROM 系数 × 音频，截 15 位小数；补 0 到 512 |
| FFT512 | Vivado FFT IP，Radix-4 Burst I/O，unscaled，输出 fix26_15 |
| Power Spectrum | 2× 26×26 DSP 乘法器算 Re²+Im²，8 级流水，替代 CORDIC |
| Mel(40) | mel_rom 打包偶/奇系数 + done 标志，双路 48-bit 累加，>>15 |
| log2 | CLZ 找 MSB（整数）+ 32 点 LUT（小数），Q16.16 |
| Bridge | (log2−OFFSET)×SCALE_K>>16，量化到 21-bit ln×4096 |
| Transition conv1×1 | 串行 MAC + bn_mult + ReLU；2 通道并行；S_ADDR/递增基址/寄存 bias |
| dw3×1 + SSN | 行缓冲 3-tap，stride 逻辑，SSN 按 5 组归一化 |
| fork + FIFO | 1→2 复制；f1 经深 2048 BRAM FIFO 解耦防死锁 |
| avg_pool | 沿 H 累加，乘倒数 (acc×div_m)>>16 代替除法 |
| dw1×3 + SiLU | 深 17 膨胀缓冲，按 dilation 选 tap；SiLU = x×LUT(σ)>>8 |
| pw conv1×1 | 纯 MAC，无 BN，输出 >>> output_shift(8/9) |
| residual | aux 存 16384×24 BRAM，+f1+shortcut，ReLU，寄存 stride 防组合乘 |

---

## 4. BC-ResNet 论文算法 ↔ 本工程硬件映射

> 配套总览图：`KWS_工程实现总览图.png`。本节把 Qualcomm BC-ResNet 论文（Interspeech 2021）的
> 算法定义逐项对到我们的 RTL 模块上，说明"软件怎么定义的、硬件怎么落地的"。

### 4.1 广播残差（Broadcasted Residual Learning）

论文核心公式（Eq.1 / Eq.2）：

```
y = x + f2(x) + BC( f1( avgpool( f2(x) ) ) )
```

含义：把残差函数拆成 **2D 频率分支 f2** 和 **1D 时间分支 f1**；f2 输出按频率维平均池化降到 1×w
做时间运算 f1，再用 **BC（broadcasting，沿频率维展开 1×w → h×w）** 加回到 2D 维度。这样既保留
2D 卷积对频率方向的归纳偏置，又把昂贵的 pointwise/1×3 卷积放在 h 被压成 1 的时间特征上算，
计算量比 2D 深度可分离卷积少约 h 倍。

**硬件落地（一个 BCResBlock = `bcresblock_engine_rt` 一次执行）：**

| 论文项 | 维度 | 我们的硬件实现 |
|---|---|---|
| `f2(x)` | h×w | `dw_conv2d_3x1_serial_rt`（3×1 频率深度卷积）+ SSN（5 子带） |
| `avgpool(f2(x))` | 1×w | `avg_pool_freq_rt`（沿 H 累加，乘倒数代替除法） |
| `f1(...)` | 1×w | `dw_conv1d_1x3_silu_rt`（1×3 时间深度卷积 + BN + swish/SiLU）→ `pw_conv1x1_core_rt`（1×1 pointwise） |
| `BC(...)` | 1×w→h×w | **不是单独模块**：`residual_add_relu_rt` 在加法时，把每个时间列的 1×w 向量 `f1_buf[ch]` 沿所有 h 个频率行**复用**（逐 (col,row,ch) 读 aux + 同一 f1 向量），即实现"按频率广播" |
| `x`（identity shortcut） | h×w | `body_engine_full` 在 S_DRAIN 阶段从源 ping-pong BRAM 读出，经 `sc_*` 端口送入 `residual_add_relu_rt`（仅 normal block） |
| `+`（三项相加 + ReLU） | h×w | `residual_add_relu_rt`：`y = ReLU(aux + f1_buf + shortcut)`，26-bit 相加后饱和 24-bit |

注意 fork 的两支正好对应公式两项：**fork-B（aux）= f2(x)**，**fork-A（avgpool→f1）= BC(f1(avgpool(f2(x))))**。

### 4.2 Normal block vs Transition block

论文 §2.1：通道数改变时用 **transition block**，它 (a) 在最前面加 1×1 卷积 + BN + ReLU 改变通道，
(b) **没有 identity shortcut**。我们的实现：

- transition：`HAS_TRANSITION=1`（实例化 `conv1x1_serial_rt` 做升维）、`HAS_SHORTCUT=0`（residual 不加 x）。
- normal：`HAS_TRANSITION=0`（直通）、`HAS_SHORTCUT=1`（residual 加 identity x）。

### 4.3 论文 Table 1（BC-ResNet-1）↔ 我们的 block 配置 LUT

论文 Table 1 把 12 个 BC-ResBlock 分成 4 个 stage（每段 n=2/2/4/4、通道 8/12/16/20），
频率方向用 stride 下采样、时间方向用 dilation 1/2/4/8。我们在 `body_engine_full.v` 用
**编译期 block 配置 LUT** 逐 block 编码 (C_in, C_out, H_in, H_out, stride, dilation, 各 ROM 偏移)，
12 个 block 串行复用 2 套 `_rt` 引擎执行：

| Stage | 论文 (n, c, s, d) | 我们的 block | 维度变化 |
|---|---|---|---|
| Header | conv2d 5×5, 16, s(2,1) | `header_conv2d_v2` | (1,40,W)→(16,20,W) |
| Stage 1 | n2, c8, s1, d1 | block 0(trans 16→8) / 1 | (16,20,W)→(8,20,W) |
| Stage 2 | n2, c12, s(2,1), d2 | block 2(trans+stride) / 3 | →(12,10,W) |
| Stage 3 | n4, c16, s(2,1), d4 | block 4(trans+stride) / 5,6,7 | →(16,5,W) |
| Stage 4 | n4, c20, s1, d8 | block 8(trans 16→20) / 9,10,11 | →(20,5,W) |
| Classifier | DWconv5×5 → 1×1(32) → avgpool → 1×1(12) | `classifier`（`dw_conv2d_5x5`→`conv1x1_serial`→`global_avg_pool_w`→`conv1x1_bias`） | (20,5,W)→12 |

> 软件中这是一个 `for` 循环堆叠的网络；硬件中是**两套引擎 + 乒乓 BRAM + 配置 LUT 的 FSM 调度**——
> 这是论文没有、属于本工程的实现贡献（把 210% LUT 的"每层一套硬件"压到 96%）。

### 4.4 算子级算法↔实现要点

- **SSN（SubSpectralNorm，论文用 5 子带）**：软件把频率轴分 5 组分别归一化；硬件 `dw_conv2d_3x1_serial_rt`
  按 `out_row` 算 `grp_idx`（h_out=20→>>2 / 10→>>1 / 5→逐行）选 5 组的 scale/bias，`bn_mult` 缩放。
- **swish/SiLU 激活**：软件 `x·σ(x)`；硬件 `dw_conv1d_1x3_silu_rt` 用 256×8 `sigmoid_lut` 查 σ，
  `silu=(x×σ)>>8`。
- **avgpool by frequency**：软件 `mean`；硬件用 `(acc×div_m)>>16`、`div_m=round(65536/H)` 乘倒数避免除法器。
- **dropout（论文 p=0.1）**：仅训练期生效，推理为恒等，硬件无对应模块（已折掉）。
- **BN（论文 f1 内、header、classifier）**：训练后与卷积折叠为 `y=k·x+b`，硬件用 `bn_mult`(34×16,4级)
  做 `(acc·bn_mult_q)>>16 + bn_add_q`；无 BN 的 pointwise/DW5×5/FC 改用 `>>output_shift`。

---

## 5. 与九天睿芯（存算一体 KWS 芯片）对标

> 配套对比页见汇报 PPT。九天睿芯（Reexen）做的是**模拟 SRAM 存算一体（CIM）的"感存算一体"ASIC**，
> 代表产品 ADA100（音频）/ ADA20X（视觉）。这里把它和本工程做一次定位对比。

| 维度 | 九天睿芯 ADA100（Reexen） | 本工程 KWS_serial |
|---|---|---|
| 实现载体 | ASIC，已量产 | FPGA 原型（Zynq-7020） |
| 计算范式 | 模拟 SRAM 存算一体（CIM）、感存算一体 | 数字整数定点（BRAM + DSP） |
| 工艺 | 先进 CMOS（ADA200 为 TSMC 22nm） | 28nm FPGA（xc7z020） |
| 功耗 | KWS ~150 µA（< 1 mW）；VAD ~60 µA | 数百 mW 量级（FPGA，未做功耗优化） |
| 能效 | ~20 TOPS/W（ADA 系列宣称） | 远低（数字 FPGA） |
| KWS 规模 | ≤ 30 关键词 + VAD / ASC / 降噪 | 12 类 BC-ResNet-1 |
| 灵活性 | 固定功能 ASIC，不可改 | 全可重构 RTL |
| 可验证性 | 黑盒 | bit 级仿真 ↔ 上板透明 |
| 成熟度 | 量产（与歌尔合作智能麦克风） | 研究/教学原型，上板验证（83%、0 DMA 失败） |

**分析**：两者是设计空间的两端。ADA100 用**模拟存算一体 + 流片**换取微瓦/亚毫瓦级 always-on 超低功耗，
代价是牺牲灵活性、面向量产；本工程用**数字 FPGA 较高功耗**换取**完全可重构、位精确可验证、端到端透明、
无需流片的快速迭代**。我们的价值不在功耗对标，而在：完整端到端硬件化 + 系统化时序优化方法论 +
双引擎资源复用（把 210% LUT 压到 96%）。**可借鉴方向**：①ASIC 化；②引入存算一体 / 模拟 MAC 消除数据搬运；
③事件驱动 VAD 前级唤醒 + clock gating 降功耗。

**来源**：
- 我爱音频网《九天睿芯推出基于感存算一体 ADA100 智能语音芯片》https://www.52audio.com/archives/126483.html
- EE Times《Inference Sensing and In-Memory Computing Chip Startup Claims 20 TOPS/W》https://www.eetimes.com/inference-sensing-and-in-memory-computing-chip-startup-claims-20-tops-w/
- eeNews Europe《Neuromorphic startup Reexen gains ground with Goertek》https://www.eenewseurope.com/en/neuromorphic-startup-reexen-gains-ground-with-goertek/

