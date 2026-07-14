# KWS FPGA 项目周报（2026-07-05）

| 项 | 内容 |
|---|---|
| **项目** | BCResNet-1 关键词识别（12 类）FPGA 部署，纯整数定点 |
| **目标器件** | Zynq-7020 `xc7z020clg400-2`（ALINX AC7020），100 MHz |
| **报告日期** | 2026-07-05（覆盖 06-23 ~ 07-05） |
| **里程碑** | ① 上板"必须断电"根因修复 → 无需断电、确定性可复现（`stable_V5/V6`）；② **NOR-Flash 音频源特性**全流程完成（RTL/仿真/综合/时序/bit/XSA/PS 软件），仅上板待硬件；③ 项目汇报材料成型并用 `ppt-master` 优化 |
| **当前分支/基线** | `feature/norflash-ppi`（基于签收基线 `stable_V6`）；部署基线仍为 `dual_engine_dev` / `stable_V6` |

> 代码块为真实报告/日志/文档摘录（标注来源）。

---

## 零、承接上周（06-22 三项欠账已全部补齐）

上周报告遗留的 3 条 next-step 本周全部关闭：

| 上周待办 | 本周状态 |
|---|---|
| 合并时序修复、干净 bit 重打标签 | ✅ 合入 `dual_engine_dev`，打 `stable_V5`（时序干净 bit）、`stable_V6`（= V5 bit + 有效测试向量） |
| （根治）样本间复位免"必须断电" | ✅ **PS 冷启动 warm-up 修复**：首样本前跑一轮丢弃式 DMA 预热，杀掉冷启动 `DMA FAIL[0]` → 断电不再是前提，确定性可复现 |
| 重生成废的 `cls_test_expected.hex` | ✅ 从 `.pth` 同源重生成，classifier 自检 12/12 PASS（并入 `stable_V6`） |

至此**部署基线（无 norflash）四层闭环 + 无需断电**，是一个干净、确定性、可复现的可部署系统。

---

## 一、本阶段成果（Highlights）

1. **上板"脏状态/必须断电"根因修复**：定位为冷启动首轮 DMA 残留态；在 `kws_main.c` 加入**首样本前一轮丢弃式 DMA 预热（warm-up）**，冷启动 `DMA FAIL[0]` 消除。上板从"批测前必须完全断电重上电"变为**软重烧即可、确定性 0 DMA 失败**（`stable_V5`）。
2. **NOR-Flash（并行 PPI）只读音频源特性 M1–M6 全部完成**（在 `stable_V6` 之上，隔离开发，**不改动部署基线**）：让 KWS 可从外部 NOR flash 读测试音频，替代片内 C 数组。RTL + 仿真 + BD 集成 + 时序重签收 + bit/XSA + PS 软件**全部就绪**，只剩**上板验证（受硬件到货约束）**。
3. **配套 provisioning（写 flash）工程**也完成：写控制器 RTL + 行为模型 + TB 34/34 PASS、datasheet 参数锁定、独立 bit+XSA（WNS +3.274ns）+ Vitis 应用。
4. **项目汇报材料成型**：完整项目报告 `project_report.md`、`spec_supplement_网络与算子实现详解.md`、28 页汇报 PPTX（含预处理/DS-CNN 算法↔硬件映射图 + 九天睿芯 ADA100 对比），并下载 `ppt-master` 技能、按其 `blueprint/dark-tech` 设计体系优化了整套 PPT 外观。

---

## 二、设计方法与实现

### 2.1 部署基线系统架构（未变）
```
Audio(16b) → preprocessor_v3 [reflect_pad→hamming→FFT512→power→mel(40)→log2]
           → bridge_v3 [log2 Q16.16 → ln×4096, 21bit]
           → kws_top: header_conv2d_v2 → body_engine_full(12×BCResBlock) → classifier
           → 12 logits →(符号扩展 24→32)→ AXI-DMA → ARM PS
维度: (1,40,101) → (16,20,101) → (20,5,101) → 12
```
- 双引擎 body（12 block 折叠到 2 套运行时可配引擎 + 乒乓 BRAM + 编译期配置 LUT）——"放不下(210%)→放得下(96%)"的关键；全 24-bit AXI-Stream 通道串行。

### 2.2 本阶段重点：NOR-Flash 音频源（集成方案 "a"，模型/DMA 数据通路字节不变）
> 来源：`norflash_feature_status.md`（2026-06-28）、`plan_norflash_read.md`
```
NOR flash --(PPI 总线)--> norflash_reader (FIFO) --PS PIO--> DDR tx_buf
        --> 现有 AXI-DMA MM2S --> kws_system_top_v3 --> logits  (原样不变)
```
- **`norflash_reader`**（`src/norflash_reader.v`）：AXI4-Lite 从机 + 页感知异步 NOR 读 FSM + 32 深 FIFO，**只读**（DQ 仅输入、无三态）。
- **BD 改动**（`create_bd_2021_norflash.tcl`，独立工程 `kws_bd_2021_norflash`）：`axi_ic_gp` 由 1→2 MI，M01 引出外部 AXI4-Lite 主口 `M_AXI_NORFLASH` @ `0x40410000/64K`（DMA 仍 `0x40400000`）；`norflash_reader` 实例化在 **wrapper**（自定义 RTL 不进 BD，遵循 `implementation_guide.md §11.3`）；49 根 PL 引脚走 J11/J12（Bank34/35，LVCMOS33）。
- **模型/DMA/HP 通路/24→32 符号扩展全部不变** → +0.103ns 的签收结构上得以保留（重实现后 +0.126ns）。

**寄存器映射**（base `0x40410000`）：CTRL / BASE_OFFSET(word) / WORD_COUNT(=16000) / STATUS(busy/done/empty/full/err/fifo_cnt) / DATA(RO 弹一字) / CONFIG(page_mode + tACC/tPAGE/tOE) / VERSION("NOR0")。

### 2.3 provisioning（写 flash，run-once 独立工程）
> 来源：`plan_flash_provisioning.md`、`norflash_datasheet_params.md`
- `norflash_writer.v`：块擦除 + write-to-buffer + 状态轮询，参数**逐条对齐 TJ28FW02GA datasheet 并锁定**；独立工程 `flash_prov_bd_2021`（842 LUT / 49 IOB，WNS +3.274ns）+ Vitis 应用 `flash_prov_main.c`。

### 2.4 汇报材料与 PPT 优化
- 下载 `ppt-master` 技能（`~/.claude/skills/ppt-master`）。判断：该汇报 PPT 由 pptxgenjs 原生形状拼装（图密集），**不走其 SVG 全流水线**（会先转 Markdown 丢图），而是**借其设计体系**改 `deck_build/build.js`：暗色页加工程蓝图网格 + 角点登记标记（`blueprintGrid`）、同级卡片阴影克制（去 shadow+border+底纹叠加）、英雄数字加同色微辉光。28 页逐页渲染核对无误。

---

## 三、实验结果

### 3.1 NOR-Flash 特性里程碑（`feature/norflash-ppi`）
> 来源：`norflash_feature_status.md` §2
```text
M1 RTL+行为模型+TB ...... sim 6/6 PASS（checks=1257, errors=0）
                          单字/16字整页/多页/1000字/背压/看门狗
M2 OOC 综合 ............. 188 LUT, 174 FF, 0 BRAM, 0 DSP（预算 ≤800）
M3/M4 BD 集成 + XDC ..... 对抗式复查干净；49 引脚 vs 手册零重复；
                          norflash 自动映射 @0x40410000/64K
M5 完整构建 + 时序重签收 . WNS +0.126ns, WHS +0.049, 0 失败端点, DRC 0 Errors
                          bit + XSA 已出（隔离工程）
M6 PS 软件 .............. kws_main_norflash.c 编译干净（xsct EXIT=0, -Wall -Wextra 0 warn）
                          flash 取数 + 双源等价校验（flash vs test_batch.h memcmp）
provisioning ............ writer TB 34/34 PASS；bit+XSA 已出（WNS +3.274ns）
上板验证 ................ ⏭ 硬件受阻（需 flash 芯片 + 转接板）
```

### 3.2 资源占用对比（部署基线 vs norflash 特性）
```text
部署基线（stable_V6, Jun-15 bit）  LUT 47,861 / 53,200 = 89.96%（唯一瓶颈）
norflash 特性（含 +188 LUT）       LUT ~48,049          ≈ 90.3%
FF 50.5% · BRAM 63.9% · DSP 55.9%（基线；norflash 不占 BRAM/DSP）
```

### 3.3 M5 时序小结（为何 +0.126 而非默认构建）
> 来源：`norflash_feature_status.md` §3
- 默认实现 WNS **−0.001ns**（差 1ps），失败路径**全在模型内**（`u_eng_trans/u_dw1d`，93.8% 走线）——是 ~90% LUT 下加 188 LUT + 49 IOB 引入的**布局拥塞**，非逻辑/约束 bug；flash 路径已 false-path，未出现在失败路径。
- `phys_opt` 无法回收。定位：norflash 407/417 单元落在 X0Y1（恰是关键路径终点区）。
- **修法**：`Pblock norflash_reader → CLOCKREGION_X0Y0` 腾出 X0Y1 + 开 phys_opt → **WNS +0.126ns**，最差路径移到 `u_eng_nontrans/u_dw1d`。norflash 零代价（其只算 AXI-Lite，flash 总线 false-path）。

### 3.4 部署基线上板（warm-up 修复后，`stable_V5`）
```text
KWS Batch Test on Zynq AC7020 @ 100MHz, 30 samples
软重烧即可（无需断电）: 确定性可复现, DMA Fail: 0, Avg Latency: 31.17 ms
准确率与 Python 参考一致（~83–86%）
```

---

## 四、关键问题与解决

| 问题 | 定位 | 解决 |
|---|---|---|
| 上板"必须断电"才可复现 | 冷启动首轮 DMA/DDR/PL 残留态 → `DMA FAIL[0]` | **PS 首样本前 warm-up 丢弃一轮 DMA** → 冷启动即稳、0 失败（`stable_V5`）|
| norflash M5 默认构建差 1ps | ~90% LUT + 加 188LUT/49IOB 的布局拥塞（模型内路径）| `norflash` Pblock 锁 X0Y0 + phys_opt → WNS +0.126ns |
| 2021.1 IPI 批处理 `create_bd_design` 偶发失败 | 杀软对每次改写的安装文件加锁（非脚本 bug）| **重试**即可（第 2–3 次过；见记忆 env_vivado_ipi_batch）|
| 汇报 PPT 若走 ppt-master 全流水线会丢图 | 该 PPT 是原生形状拼装、非文字为主 | 只借其**设计体系**改 build.js，不转 SVG/Markdown |
| `cls_test_expected.hex` 为废向量（上周遗留）| tb 悬空 + 旧向量 | 从 `.pth` 同源重生成，12/12 PASS |

---

## 五、下一步

2. **上板验证 norflash**：provision 写入音频 → 跑双源等价测试（flash 读 vs `test_batch.h` 逐字节 + logit 对比）→ 通过后该特性才算"已验证"，再考虑合入基线。
3. （可选，精度）当前上板 ~83–86% 低于软件参考 ~95%（手动量化所致）：QAT 重训 + 校准量化 + 数据增强。
4. 汇报材料定稿：按听众进一步收敛页数/口径（PPT 已可用）。

---

### 一句话总结
本周补齐上周 3 项欠账（**上板无需断电、确定性 0 DMA 失败**，`stable_V5/V6`），并在签收基线之上**隔离完成 NOR-Flash 音频源特性全链路**（RTL/仿真/综合/时序 +0.126ns/bit/XSA/PS 软件 + provisioning），仅剩上板验证受 flash 芯片到货约束；同时项目汇报材料成型并用 `ppt-master` 完成外观优化。
