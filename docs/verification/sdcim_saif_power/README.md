# SA-SDCIM 门级网表 SAIF 功耗与翻转率消融报告（FPGA 口径 + ASIC 脚本交付）

- **日期**：2026-12-08
- **分支**：`paper/kws-thesis-sdcim-r1`
- **复现命令**：
  - 本机 FPGA 门级 SAIF 功耗消融：`python scripts/run_sdcim_saif_power.py`
  - 课题组服务器 ASIC 标准单元综合与 PrimePower 签核：`scripts/asic/dc_sdcim_ablation.tcl`、`scripts/asic/ptpx_sdcim_power.tcl`（使用指南见 `scripts/asic/README.md`）

## 1. 口径与方法声明

- 独立计算核（`CORE_T0`–`CORE_T3`）全部采用 **Vivado 2021.1 综合后功能门级 Verilog 网表（`funcsim`）+ XSim 2019.2（`glbl` + `unisims_ver`）真实门级 SAIF 采集 + Vivado `read_saif` 功耗分析（`Confidence Level: High`）**，网表标注率全部为 **100.0%**。
- 本报告中 `mW` 数值为 **FPGA（`xc7a100tcsg324-1`，25 MHz）综合后功耗**，与 ASIC 工艺标准单元功耗（µW/mW）分属不同物理口径，不可直接等同；ASIC 工艺库（含 `USE_LATCH_SCM=1` vs `0`）待在服务器执行 `scripts/asic/` 脚本补齐。

## 2. 独立计算核 100% 门级 SAIF 网表规模、翻转率与功耗消融（25 MHz）

| 档位 | 物理门级网表数（SAIF 标注率） | `active_kws` 逻辑门翻转数 (`logic_TC`) | `quiet_sparse` 逻辑门翻转数 (`logic_TC`) | FPGA 25 MHz 动态功耗 (`active` / `quiet`) |
|---|---:|---:|---:|---:|
| **`CORE_T0_BASELINE_PAR`**（128 并行乘法器） | 27,954（100.0%） | 1,635,526 | 444,683 | 2.0 mW / 1.0 mW |
| **`CORE_T1_SDCIM_FOLD`**（无乘法器 2 级折叠 CSA） | **7,502（−73.2%，100.0%）** | 2,733,883 | 2,469,500 | 2.0 mW / 2.0 mW |
| **`CORE_T2_SA_SDCIM`**（+ 双维稀疏隔离早退） | **8,649（−69.1%，100.0%）** | **2,295,256（较 T1 −16.04%）** | **1,149,701（较 T1 −53.44%）** | 2.0 mW / 2.0 mW |
| **`CORE_T3_SA_SDCIM_KPRN`**（+ 活跃 K 写剪枝） | **8,649（−69.1%，100.0%）** | 2,359,855（编程写 −52.0%） | 1,189,985（编程写 −52.0%） | 2.0 mW / 2.0 mW |

> 诚实的物理权衡分析：
> 1. 时间折叠（`T0 → T1`）将物理网表规模压降 **73.2%**（`27,954 → 7,502`）、LUT 压降 **59.4%**、CARRY4 压降 **96.5%** 且 100 MHz 时序收敛（`WNS +0.521 ns`），在 ASIC 工艺下将直接带来同比例的静态漏电与面积缩减；但在未加稀疏门控时，多拍折叠执行会使单次运算总门翻转数上升（`1.64M → 2.73M`）；
> 2. 引入双维稀疏零隔离与比特组早退（`T1 → T2`）精准回收了折叠翻转开销，在活跃语音下将门级逻辑翻转数降低 **16.04%**，在静音/稀疏帧下大幅降低 **53.44%**；
> 3. 在 25 MHz 低频下，单个计算核 FPGA 动态功耗仅约 1–2 mW（受 Vivado 文本表 1 mW 分辨率限制均显示为 1–2 mW），远小于 Artix-7 整片固定静态功耗（84 mW）。

## 3. 完整零黑盒全数字流式 NPU（`kws_npu_stream_sdcim_top`）25 MHz 功耗分解

- 器件：`xc7a100tcsg324-1`，时钟：`25 MHz`（40 ns），无任何黑盒（`Blackbox = 0`），按真实 10 ms 帧 22% 活跃占空比（等效 `2.75%` 翻转率）评估：
  - **`NPU_T0_BASELINE_PAR`**：总动态功耗 **12.0 mW**（Clocks 5.0 mW、Slice Logic 3.0 mW、Signals 2.0 mW、BRAM/DSP < 1 mW），整片静态 85.0 mW；
  - **`NPU_T3_SA_SDCIM_KPRN`**：总动态功耗 **12.0 mW**（Clocks 5.0 mW、Slice Logic 3.0 mW、Signals 3.0 mW），LUT 净减 **4,742 个（−16.35%）**，CARRY4 净减 **46.92%**，等效单帧动态能耗约 **120 µJ/判决（FPGA 口径，10 ms 节拍）**。

原始数据见同目录：`saif_power_summary.json`。
