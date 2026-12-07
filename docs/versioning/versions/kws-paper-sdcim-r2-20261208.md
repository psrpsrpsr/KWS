# 版本记录：`kws-paper-sdcim-r2-20261208`

- **日期**：2026-12-08
- **分支**：`paper/kws-thesis-sdcim-r1`
- **基线提交**：`62a45c2`（`RTL-Freeze-VQ04-20261206`）
- **远端目标**：`paper-kws` → `https://github.com/psrpsrpsr/KWS.git`（仅本地提交，未推送）

## 变更摘要

1. 新增引脚兼容全可综合稀疏感知数字存内计算核（SA-SDCIM R2）：
   - `rtl/kws/compute/abi2_sdcim_icg.sv`（标准单元 ICG 封装）
   - `rtl/kws/compute/abi2_sdcim_csa42_tree.sv`（支持 N=32/64 的结构化 4:2 Compressor CSA 压缩树）
   - `rtl/kws/compute/abi2_sdcim_core.sv`（门控 DFF/Latch SCM + 写口预计算通道级 Booth 非零位图 + 2 级折叠 Radix-4 Booth 无乘法器流水线 + 空间零隔离与组级早退 + 并行乘法基线对照开关）
2. 在 `abi2_cim_dense_engine.sv` / `abi2_execute_fabric.sv` / `kws_npu_stream_top.sv` 中新增默认关闭的 `parameter bit K_PRUNE_PROG = 1'b0`，支持按 `ceil(K/2)` 裁剪无效尾 ICP 编程写操作（保持向后兼容）。
3. 新增零黑盒全数字流式 NPU 顶层封装 `rtl/kws/stream/kws_npu_stream_sdcim_top.sv` 及清单 `rtl/kws/stream/sdcim_files.f`。
4. 新增独立四档单元验证台 `tb/v1/unit/abi2_sdcim_core_tb.sv`、为 `abi2_cim_dense_engine_tb.sv` 与 `kws_npu_stream_tb.sv` 增加可选 `USE_SDCIM_CORE` 接入宏，并新增自动化消融脚本 `scripts/run_sdcim_ablation.py`。
5. 补齐论文追溯目录 `docs/paper/README.md`、完整 R2 验证与综合消融报告 `docs/verification/sdcim_r2/` 及 VQ04 静音/换词技术报告。

## 实测验证结果

- **XSim 2019.2 独立单元**：`N32/M4` 与 `N64/M8` 各 **20,508** 组点积 + **13** 项错码 0 误差通过（覆盖 PAR / FOLD / SA-DFF / SA-LATCH 四档与 INT4/INT6/Ternary 早退校验）。
- **XSim 2019.2 稠密引擎联调**：`abi2_cim_dense_engine_tb` + `abi2_sdcim_core` 全部通过（含硬取消与分体权重中止恢复）。
- **XSim 2019.2 全 69 算子 KWS V3 541 帧五档流式回归**：五档均通过 **1,994,876** 中间字节、**17,312** GAP 和与 **333** 组 logits 逐位比对；T3（`SA_SDCIM_KPRN`）编程次数由 569,968 降至 **273,500（−52.01%）**、9.46% 计算触发 1 拍零快路径、Session 0 执行周期较并行基线再降 **3.19%**。
- **Vivado 2021.1 OOC 综合（`xc7a100tcsg324-1`）**：
  - 100 MHz 独立核：`BASELINE_PAR` 10,051 LUT / WNS −2.522 ns → `SDCIM_FOLD` **4,082 LUT (−59.39%) / WNS +0.521 ns** → `SA_SDCIM` **4,892 LUT (−51.33%) / WNS +0.318 ns**（CARRY4 1,852 → 64，0 DSP，0 Blackbox）。
  - 25 MHz 全数字 NPU：`NPU_T0` 29,008 LUT → `NPU_T3` **24,266 LUT (−16.35%)** / WNS **+20.116 ns** / **0 Blackbox**。

## 已知局限

- 当前综合结果属于 FPGA OOC 逻辑综合，尚未完成 ASIC 标准单元库综合、门级 SAIF 功耗测量、SoC 整机 UVM/Flash 复验与 FPGA 板级实测。
