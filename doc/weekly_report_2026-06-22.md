# KWS FPGA 项目周报（2026-06-22）

| 项 | 内容 |
|---|---|
| **项目** | BCResNet-1 关键词识别（12 类）FPGA 部署，纯整数定点 |
| **目标器件** | Zynq-7020 `xc7z020clg400-2`（ALINX AC7020），100 MHz |
| **报告日期** | 2026-06-22 |
| **里程碑** | **时序已签收（WNS +0.103ns）+ 上板功能验证通过** → "上版完成"两块欠账补齐 |
| **分支/标签** | `fix/classifier-conv1x1-timing`；`timing_clean_2026-06-15` |

> 代码块为真实报告/日志摘录（标注来源）。

---

## 一、本阶段成果（Highlights）

1. **修复并签收了部署 bit 的 setup 时序违例**：classifier `conv1x1` 关键路径 WNS **−0.288ns → +0.103ns**，失败端点 **48 → 0**，"All timing constraints met"，已出干净 bit。
2. **上板功能验证通过**：干净上电后实测 30 样本**全部正确、0 DMA 失败**，准确率与 Python 参考一致 → 软/硬/仿真三方吻合。
3. **修复为纯延迟变换、计算 bit 级等价**（仿真证：修复版 vs 原版 12 logits 完全相同），不影响精度。
4. 顺带定位并解决两个干扰项：测试平台悬空端口导致的全 X、以及上板"脏状态"（反复软重烧未断电）现象。

至此，整条链路（preprocessor → header → dual-engine body(12 block) → classifier → DMA → PS）**功能、综合、时序、上板四个层面全部闭环**。

---

## 二、设计方法与实现

### 2.1 系统架构
```
Audio(16b) → preprocessor_v3 [reflect_pad→hamming→FFT512→power_spectrum→mel(40)→log2]
           → bridge_v3 [log2 Q16.16 → ln×4096, 21bit]
           → kws_top: header_conv2d_v2 → body_engine_full(12×BCResBlock) → classifier
           → 12 logits → (符号扩展 24→32) → AXI-DMA → ARM PS
维度: (1,40,101) → (16,20,101) → (20,5,101) → 12
```
- **双引擎 body（核心思想）**：12 个 BCResBlock 折叠到 2 套运行时可配引擎（transition / non-transition）+ 乒乓 BRAM + 编译期 block 配置 LUT，是"放不下(210%)→放得下(96%)"的关键。
- 全 24-bit AXI-Stream 通道串行；2 通道并行；所有 BRAM/ROM/乘法器为 Xilinx IP。

### 2.2 量化方案
- `ACT_SCALE=4096 (Q12)` 统一激活定点；`BN_SHIFT=16`；无 BN 层用 `log2(weight_scale)` 右移。
- 权重唯一真源 = QAT `.pth`（`gen_all_coe_from_pth.py`）；`integer_inference.py` 同源生成位精确参考。

### 2.3 本阶段重点：时序修复方法
**问题**：classifier 的 `conv1x1_serial.v` 把一长串组合逻辑压在一拍里：
`idx_round →(组合乘 ×2·C_IN)→ 异步ROM → DSP乘 → 34bit累加 → acc寄存器`（数据通路 10.178ns / 9 级逻辑）→ WNS −0.288ns、48 个 setup 端点全在 `u_cls/u_conv1x1`。

**修法**（把板上已验证的 `conv1x1_serial_rt.v` 三招流水化移植过来，**接口不变、计算值 0 改动**）：
1. **寄存器化 ROM 基址**（每轮 `+= 2·C_IN`，地址变纯加法）→ 消除组合乘法（路径源头）；
2. **新增 `S_ADDR` 级**先锁存异步 ROM 输出 → 打断 `ROM→DSP→累加` 最长链；
3. **寄存 BN bias** → 打断 BN ROM→加法器。

代价：每 MAC tap 多 1 拍（classifier 延迟 30.85→31.17ms，可忽略）。

### 2.4 上板部署方法（关键坑）
- `kws_app.elf` 链在 **DDR(0x100000)** → **必须先 `ps7_init` 再 `dow`**（否则崩）。
- DMA 简单轮询：**S2MM 先于 MM2S**；样本间经 SLCR 脉冲复位 PL。
- **批测前完全断电重上电**清残留态，保证可复现（见第四节）。

---

## 三、实验结果

### 3.1 功能仿真（全 PASS）
```text
各计算模块自检 ............ 16160/16160 · 808/808 · 32320/32320 全 PASS
body_engine_full(12 block)  10100/10100 PASS
kws_top 单样本 ............ 12/12 logit 精确匹配 (diff=0)
kws_top 多样本 ............ 10/10 分类正确, 0/120 超容差
classifier(时序修复后) .... 修复版 vs 原版 12 logits bit 级一致
```

### 3.2 资源占用（部署 bit，BD 布线后）
```text
来源: kws_top_wrapper_utilization_placed.rpt
LUT  47,861 / 53,200  = 89.96%   (唯一瓶颈)
FF   53,744 / 106,400 = 50.51%
BRAM 89.5  / 140      = 63.93%
DSP  123   / 220      = 55.91%
```

### 3.3 时序：修复前后（路由后，Vivado 2021.1）
| 指标 | 修复前 | 修复后 |
|---|---|---|
| WNS | **−0.288 ns** | **+0.103 ns** ✅ |
| TNS | −6.446 | 0.000 ✅ |
| 失败 setup 端点 | 48（`u_cls/u_conv1x1`）| **0** ✅ |
| 判定 | 不满足 | **All constraints met** |
| DRC | — | 0 Errors |

```text
>>> TIMING_AFTER_FIX  WNS=+0.102514  WHS=+0.027743  TNS=0.000000
>>> RESULT: SETUP TIMING MET (WNS >= 0)
```
修复后最差路径已移到 `u_body/.../u_dw1d`（+0.103ns，满足）——classifier conv1×1 彻底移出关键路径。

### 3.4 上板实测（AC7020，时序干净 bit）
```text
KWS Batch Test on Zynq AC7020 @ 100MHz, 30 samples
干净上电后: 结果全部正确, DMA Fail: 0, Avg Latency: 31.17 ms
准确率与 Python 参考一致 (~83-86%)
```
- 延迟 30.85→31.17ms（+0.32ms）= 时序修复加的流水周期，符合预期。
- 时序干净 bit 在硬件上功能/精度与原版一致。

---

## 四、关键问题与解决

| 问题 | 定位 | 解决 |
|---|---|---|
| 部署 bit setup 时序违例 | classifier conv1x1 单周期长路径 | 移植 `_rt` 三招流水化 → WNS +0.103，签收 |
| classifier 仿真全 X | tb 悬空 `conv1x1_rom/bn_offset` → 地址 X | tb 接 offset=0；并发现 `cls_test_expected.hex` 是废向量 |
| 仿真 `Spawn failed: Broken pipe` | 非交互 shell 拦截 xsim 子进程 IPC | WMI 甩出进程树 + 直接 xsim（`xelab` 显式带 `glbl` 拉 GSR） |
| 上板 DMA FAIL/跑间不稳 | 反复软重烧未断电 → DMA/DDR/PL 脏状态 | **批测前断电重上电**（断电后全对、0 失败）|

---

## 五、下一步
1. 合并 `fix/classifier-conv1x1-timing` → `dual_engine_dev`，干净 bit 上重打部署标签。
2. （可选根治）加强 `kws_main.c` 样本间复位（清 PL BRAM/FIFO + 首样本 DMA 冷启动），免去"必须断电"。
3. 重生成 `cls_test_expected.hex`（当前为废向量）。

---

### 一句话总结
**功能 / 综合 / 时序 / 上板四层全部闭环**：时序违例已修复并签收（WNS +0.103ns、0 失败端点），上板（断电后）实测全对、0 DMA 失败，且修复经仿真证明与原版 bit 级等价。KWS BCResNet-1 已是一个**时序干净、硬件验证通过**的可部署系统。
