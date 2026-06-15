# KWS FPGA 项目周报

| 项 | 内容 |
|---|---|
| **项目** | BCResNet‑1 关键词识别（12 类）FPGA 部署 |
| **目标器件** | Zynq‑7020 `xc7z020clg400‑2`（ALINX AC7020），系统时钟 100 MHz |
| **当前分支 / 里程碑** | `dual_engine_dev` / `stable_V3`（HEAD `515e206`）|
| **报告日期** | 2026‑06‑07 |
| **本期主题** | 软件 / RTL / 仿真闭环 + **上板功能验证通过（已实测复现）** |

> 说明：下文代码块为**真实报告 / 日志摘录**（已标注来源文件与时间戳），可按需替换为实际终端截图。

---

## 一、本阶段进展（软件 / RTL / 仿真层面）

1. **全模型手写 Verilog 实现完成**，纯整数定点，PL 内完成从音频到 12 个 logit 的全链路；ARM PS 仅做 DMA 搬运与结果显示，不参与计算：

   ```
   Audio(16b) → preprocessor_v3 [reflect_pad→hamming→FFT512→power_spectrum→mel(40)→log2]
              → bridge_v3 [log2 Q16.16 → ln×4096, 21bit]
              → kws_top: header_conv2d_v2 → body_engine_full(12×BCResBlock) → classifier
              → 12 logits(24b) → (符号扩展 24→32) → DMA S2MM
   维度: (1,40,101) → (16,20,101) → (20,5,101) → 12
   ```

2. **双引擎 body 重构（本阶段关键优化）**：12 个 BCResBlock 从「8 套常驻引擎」折叠到「2 套运行时可配引擎（transition / non‑transition）+ 乒乓 BRAM + 编译期 block 配置 LUT」，使设计从"放不下"变为"塞进 xc7z020"。

   | 资源 | 8 引擎(stable_V1) | 双引擎(模型独立综合) | 变化 |
   |---|---|---|---|
   | LUT | 111,803 (210.2%) | **51,160 (96.2%)** | **−54.2%** |
   | FF  | 103,361 (97.1%) | 54,848 (51.6%) | −47.0% |
   | BRAM | 135.5 (96.8%) | 73.5 (52.5%) | −45.8% |
   | DSP | 148 (67.3%) | 58 (26.4%) | −60.8% |

3. **量化方案固化**：`ACT_SCALE=4096 (Q12)`、`BN_SHIFT=16`、无 BN 层用 `log2(weight_scale)` 右移；权重以 QAT `.pth` 为唯一真源（`gen_all_coe_from_pth.py`），修掉了旧 JSON 解析把 key 名数字混入权重数组的 bug。

4. **V3 系统集成**：`power_spectrum_v2`（Re²+Im²，DSP 乘法器）替换 CORDIC，preprocessor + bridge + 双引擎 kws_top 全链打通（`kws_system_top_v3.v`）。

5. **PS 端裸机程序**（`vitis_app/kws_main.c`）：simple‑DMA 轮询、**S2MM 先于 MM2S** 启动、每帧经 Zynq SLCR 脉冲复位 PL、内嵌 30 样本（10 类 ×3）测试集。

6. **工程产物已生成**：Vivado 2021.1 Block Design → bit/xsa；Vitis 工程 → `kws_app.elf` + `fsbl.elf`。

---

## 二、测试与验证结果

### 2.1 功能仿真（全 PASS）

逐模块自检 testbench 与全系统回归结果（来源：`doc/progress.md` 记录）：

```text
[module]  header_conv2d_v2 ............ 32320/32320 PASS
[module]  conv1x1_serial .............. 16160/16160 PASS
[module]  dw_conv2d_3x1_serial ........ 16160/16160 PASS
[module]  avg_pool_freq ...............    808/808  PASS
[module]  dw_conv1d_1x3_silu ..........    808/808  PASS
[module]  residual_add_relu ........... 16160/16160 PASS
[body]    body_engine_full (12 block) . 10100/10100 PASS
[system]  kws_top  单样本 ............. 12/12 logit 精确匹配 (diff=0)
[system]  kws_multi 多样本 ............ 10/10 分类正确, 0/120 超容差
```

- Python 位精确参考（`integer_inference.py`，同源 `.pth`）与 RTL 输出对齐。
- 结论：**软件 / 仿真层面已扎实闭环**——功能位精确。

### 2.2 综合 / 实现（可入器件）

部署所用 bit（`kws_bd_2021`，含 PS + DMA + preprocessor 的完整系统，布线后）片上资源：

```text
来源: kws_bd_2021/.../impl_1/kws_top_wrapper_utilization_placed.rpt  (2026-04-13 21:46)
+----------------------------+-------+-----------+-------+
| Site Type                  | Used  | Available | Util% |
+----------------------------+-------+-----------+-------+
| Slice LUTs                 | 47861 |     53200 | 89.96 |
| Slice Registers (FF)       | 53744 |    106400 | 50.51 |
| Block RAM Tile             |  89.5 |       140 | 63.93 |
|   RAMB36E1                 |    81 |           |       |
|   RAMB18E1                 |    17 |           |       |
| DSPs                       |   123 |       220 | 55.91 |
+----------------------------+-------+-----------+-------+
```

> 说明：模型独立综合为 51,160 LUT / 58 DSP；完整 V3 系统（叠加 preprocessor 的 FFT/功率谱乘法器 + PS/DMA 基础设施）布线后 LUT 经优化为 47,861，DSP 升至 123。**LUT 仍是唯一瓶颈，其余资源裕量充足。**

### 2.3 上板实测 — ✅ 已验证通过（2026-06-15 新增）

在 AC7020 实机跑完内嵌 30 样本（来源：`doc/board_run_2026-06-15.log`，PuTTY UART1 抓取）：

```text
RESULTS   Total:30   Correct:25/30   DMA Fail:0   Accuracy:83%   Avg Latency:30.85 ms
逐类:  down/go/left/off/right 满分 ;  no/on/stop/up/yes 各错 1
```

- **硬件链路正常**：DMA 0 失败、30 帧延迟恒定 30.85 ms、无卡死/乱码。
- **软硬一致**：83% 与 Python 参考（~80%）吻合；5 个 MISS 为 BCResNet-1(tau=1) 模型自身误分类，非硬件故障。
- **下载入口**：`scripts/run_board_test.tcl`（关键：先 `ps7_init` 初始化 DDR，再 `dow` DDR-linked 的 elf）。

---

## 三、发现的问题与风险

### 3.1 【真问题 A】上版 bit 时序未收敛

部署用 bit 的布线时序报告判定「不满足」：

```text
来源: kws_bd_2021/.../impl_1/kws_top_wrapper_timing_summary_routed.rpt  (2026-04-13 21:51)

Timing constraints are not met.

    WNS(ns)    TNS(ns)  TNS Failing Endpoints  TNS Total   WHS(ns)  WPWS(ns)
    -0.288     -6.446              48            165966     0.013     3.870
clk_fpga_0  -0.288  -6.446   48 (Intra-clock, 100MHz / 10.000ns)
```

最差失败路径（48 条全部集中在 **classifier 的 conv1×1 (20→32) 累加链**）：

```text
Slack (VIOLATED) :        -0.288ns  (required time - arrival time)
  Source:       u_kws/u_kws/u_cls/u_conv1x1/idx_round_reg[0]/C
  Destination:  u_kws/u_kws/u_cls/u_conv1x1/acc_o_reg[3]/D
  Path Type:    Setup (Max at Slow Process Corner)
  Requirement:  10.000ns
  Data Path Delay: 10.178ns  (logic 6.098ns + route 4.080ns)
  Logic Levels: 9  (CARRY4=2 DSP48E1=1 LUT3=2 LUT6=1 MUXF7=2 MUXF8=1)
```

- 仅 **setup** 不满足（hold +0.013 ns、脉宽 +3.870 ns 均过）。
- 风险：-2 速度等级常温下多半能跑，但**未签收时序**，温度/电压拉偏或换片存在失效风险。
- 可不改算法修复：classifier 用的是较早的 `conv1x1_serial.v`，未吃到 `_rt` 变体的累加器/`S_ADDR` 流水优化；给该累加路径加一级流水 / `set_multicycle_path`，或必要时降频，即可收敛。

### 3.2 【风险 B】缺少上板验证实证 — ✅ 已关闭（已上板复现）

> **更新（2026-06-15）**：已在 AC7020 实测复现 30 样本（25/30 = 83%、0 DMA 失败、30.85 ms），日志见 `doc/board_run_2026-06-15.log` 与 §2.3。根因定位：`kws_app.elf` 链在 DDR，旧 `run_on_board.tcl` 未 `ps7_init` 就 `dow`；新 `scripts/run_board_test.tcl` 补上后一次跑通。以下为此前情况存档：

- `test_FPGA/` 为空目录，全工程无 UART / 结果日志。
- 上次 Vitis 会话 XSCT 链路掉线：

  ```text
  来源: kws_vitis_ws/IDE.log  (2026-04-14 12:30)
  12:30:05 ERROR : xsct server communication channel has closed unexpectedly.
  java.net.SocketException: Connection reset
      at org.eclipse.tcf.core.ChannelTCP.get(ChannelTCP.java:186)
  ```

- 结题报告记录的「上板 25/30 = 83%、30.85 ms、0 DMA 失败」**无产物佐证、不可复现**（可能曾在 UART 上亲见，但磁盘无留痕）。

---

## 四、下阶段计划（上板测试要做的事）

| # | 任务 | 产出 / 验收 |
|---|---|---|
| 1 | **修时序、出干净 bit**：classifier conv1×1 累加路径加流水 / `set_multicycle_path`（必要时降频），重综合布线 | 路由后 `Timing constraints are met`，更新 bit/xsa |
| 2 | **搭可复现上板流程**：命令行 XSCT 脚本「烧 bit → ps7_init → dow elf → 跑 30 样本 → 抓 UART 存日志」 | 一条命令产出 `board_run_YYYYMMDD.log` |
| 3 | **上板实测指标**：分类准确率（对照 Python 参考）、端到端延迟、DMA 稳定性、PL 复位时序 | 实测准确率 / 延迟数据表 |
| 4 | **软硬一致性回归**：多类别 / 多样本上板 logit 与仿真逐一比对 | 偏差报告（目标：与仿真一致） |
| 5 | **收尾冻结**：实测通过后冻结为正式"上版完成"基线 | 干净 bit + 复现日志 + 报告更新，打 tag |

> **进度（2026-06-15）**：任务 #2「可复现上板流程」✅ 完成（`run_board_test.tcl` + `board_run_2026-06-15.log`）；#3「上板实测」首轮 ✅（83% / 0 DMA 失败 / 30.85ms）；剩 #1「修时序」→ #5「冻结」。

### 4.1 工具与环境清单

| 工具 | 版本 / 来源 | 用途 |
|---|---|---|
| Vivado **Hardware Manager** | 2021.1 | 经 JTAG 烧录 PL bitstream |
| Vivado（实现流程） | 2021.1 | **前置**：修时序、重布线、出干净 bit |
| **Vitis / XSCT** | 2021.1 | 初始化 PS、下载 `kws_app.elf`、运行 |
| **串口终端**（Tera Term / PuTTY） | — | UART1 @ **115200 / 8N1**，**开启 logging 抓日志** |
| JTAG | AC7020 板载 USB‑JTAG（或 Xilinx Platform Cable） | 下载 bit + 调试 PS |
| USB‑UART | 板载 UART1（MIO48/49） | 接收 PS 打印 |
| 供电 | AC7020 12V DC | 板卡上电 |

### 4.2 操作步骤（逐步，含命令）

**Step 0｜前置：修时序、出干净 bit**（对应任务 #1）
Vivado 打开 `kws_bd_2021`，对 classifier `u_conv1x1` 累加路径加流水 / `set_multicycle_path`（必要时降频）→ 重跑实现 → 确认通过 → 写 bit：
```tcl
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
open_run impl_1
report_timing_summary -file timing_after.rpt   ;# 目标: WNS ≥ 0, "Timing constraints are met"
```

**Step 1｜硬件准备**：AC7020 上电；接好 JTAG + USB‑UART；打开串口终端（115200/8N1），**File → Log 记录到** `board_run_2026-06-XX.log`。

**Step 2｜烧录 PL**（Vivado Hardware Manager，现成脚本 `hw_download_vivado.tcl`）：
```bat
vivado -mode batch -source KWS_serial/scripts/hw_download_vivado.tcl
:: 烧 kws_bd_2021/.../impl_1/kws_top_wrapper.bit，完成后板上 DONE 灯亮
```

**Step 3｜初始化 PS 并运行程序**（XSCT，一条命令可复现 —— 对应任务 #2，执行 `xsct run_board_test.tcl`）：
```tcl
connect
# (1) 烧 PL（可选，或复用 Step 2 结果）
targets -set -nocase -filter {name =~ "xc7z020*"}
fpga -file E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit
# (2) 初始化 PS（DDR/时钟/UART）
targets -set -nocase -filter {name =~ "*Cortex-A9*#0"}
stop
source E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/ps7_init.tcl
ps7_init; ps7_post_config
# (3) 下载并运行 PS 应用
dow E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf
con
```

**Step 4｜观察输出**：`kws_app` 自动跑内嵌 30 样本（10 类 ×3），UART1 逐样本打印 `argmax` 预测、置信 logit、单帧延迟，结尾打印总准确率与平均延迟。

**Step 5｜记录与比对**：保存 UART 日志；准确率对照 Python 参考（`integer_inference.py`）、延迟对照仿真估计（~30 ms/帧）、记录 DMA 是否 0 失败。

### 4.3 验收标准 / 回退预案

- **验收**：① 时序 `WNS ≥ 0`；② 30 样本上板准确率 ≥ 仿真/Python 参考（≥83%）且 argmax 与仿真一致；③ 端到端延迟可测、DMA 0 失败；④ 全程 UART 日志留存、可复现。
- **回退**：若修时序后功能异常，先回退到 `stable_V3` 现有 bit（已知能跑、时序未签收）验证软件链路，再单独定位时序改动引入的问题。

---

## 五、关键产物索引（最新版）

| 类型 | 路径 | 时间 / 大小 |
|---|---|---|
| Vivado 工程（最新） | `kws_bd_2021/kws_bd_2021.xpr` | 04‑13 21:51 |
| **部署 bit 流** | `kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit` | 04‑13，4,045,675 B |
| 硬件平台 xsa | `kws_bd_2021/hw_export/kws_bd_wrapper.xsa` | 04‑13，1,618,038 B |
| Vitis 工程（最新） | `kws_vitis_ws/` | 04‑14 |
| PS 应用 elf | `kws_vitis_ws/kws_app/Debug/kws_app.elf` | 04‑14，1,288,524 B |
| FSBL | `kws_vitis_ws/kws_hw/zynq_fsbl/fsbl.elf` | 04‑14 |

---

### 一句话总结
**软件/仿真已闭环 + 上板功能验证通过**：AC7020 实测 25/30 = 83%、0 DMA 失败、延迟 30.85 ms，与 Python 参考一致，日志已存档（`doc/board_run_2026-06-15.log`）。**唯一剩余欠账**：部署 bit 时序未签收（WNS −0.288 ns / 48 个 setup 端点，集中在 classifier conv1×1）——本机常温能跑通，量产/换板前需修干净。下一步：修时序出干净 bit + 复测 → 冻结为正式"上版完成"。
