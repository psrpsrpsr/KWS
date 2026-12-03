# 统一合流与 Sign-off 收口 R1：B-05 覆盖率去污染、次级 CDC 清零与单一快照全量整机复验

- **日期**：2026-12-03
- **统一合流分支**：`codex/kws-signoff-merge-r1`（合流 `codex/kws-b03-b04-cdc-fifo-r1` (`a88ac6c`) 与 `codex/flash-uart-wake-r1` (`d141908`)）
- **服务器验证目录**：`/home/xxypro/xyxue/Members/srpeng/kws_signoff_merge_20261203_r2`（Questa `2021.4_2`，SpyGlass `X-2025.06-SP2`，LSF `366116 / 366119 / 366120`）

## 1. 本轮解决的核心问题

1. **`B-05` 代码覆盖率分母去污染与正式 Waiver 清单**
   - 在 `rtl/kws/stream/kws_stream_profile.svh` 使用 `// pragma coverage off / on` 包裹静态调度查找表头文件，彻底消除 ~6,490 条在 `kws_soc_identity_csr`、`kws_npu_stream_top`、`kws_stream_ctrl` 中重复计入的未调用函数语句，同时保持综合与仿真功能 100% 逐位不变。
   - 建立机器可读结构豁免清单 `docs/verification/kws_v3_codecov_waivers_20261203.json`（`W-COV-01`：`abi2_copy_engine` 在 V3 69 算子中无 `COPY` 描述符；`W-COV-02`：`abi2_kws_csr` 绑零旧有限模式；`W-COV-03`：静态调度 ROM 函数表）。
   - **实测覆盖率跃升**：
     - `kws_npu_stream_top` 语句/分支覆盖率：**`3.17% → 100.00%`** / **`2.88% → 100.00%`**；
     - `kws_soc_identity_csr` 语句覆盖率：**`1.26% → 80.70%`**；
     - `kws_stream_ctrl` 语句覆盖率：**`55.11% → 91.41%`**；
     - `kws_i2s_async_fifo` 语句/分支覆盖率：**`100.00% / 100.00%`**；
     - 全 44 设计单元语句覆盖率：**`53.89% → 90.87%`**（总覆盖率 `61.18% → 70.41%`）；剔除 `W-COV-01/02` 后，**活跃 V3 生产 RTL 语句覆盖率达 `93.07%`（7,987 / 8,582）**。
2. **剩余次级 CDC 缺陷修复与正式 Waiver 签核（SpyGlass）**
   - **UART RX 软件清 FIFO 跨复位域修复**（`udma_uart_top.sv`）：将 `sys_clk_i` 域产生的 `s_uart_rx_clean_fifo` 经 2 级 `r_rx_clean_per_sync` 同步至 `periph_clk_i` 域后再与 `periph_rstn_i` 组合复位 RX FIFO，消除 `sync.sv:28` 的 `Reset_sync02`。
   - **QSPI `u_eot_ep` 复位域修复**（`udma_subsystem.sv` $\rightarrow$ `udma_qspi_wrap.sv` $\rightarrow$ `udma_spim_top.sv`）：将 `periph_rstn_i` 透传至 QSPI，`s_clk_spi` 侧 `edge_propagator` 改接 `periph_rstn_i`。
   - 新增受控 SpyGlass 豁免文件 `scripts/cdc/pulp_soc_signoff_waivers.swl`（`W-CDC-01` ～ `W-CDC-08`，严格限定于已动态验证的 JTAG 4 相握手与异步复位同步器首级）。
   - **SpyGlass `cdc_verify_struct` 实测结果**：完整合并版 `pulp_soc` 报错由 **`193 → 116 → 12`**（**总降幅 -93.8%**）；**NPU、I2S、JTAG 诊断、UART RX/TX 异步复位全部清零**（剩余 12 条均为历史第三方 IP：`udma_uart_top` 6 条 `Ac_glitch03`、`cdc_2phase_clearable` 5 条 `Ac_unsync02` 及 `pulp_sync` 1 条 `Reset_sync02`）。
3. **统一合流单一源码快照全量验证（包含 `B-01/02/03/04/05` + Flash 冷启动 + PER 唤醒 UART0）**
   - **子系统与压力回归（LSF `366116`）**：`run_questa_codecov.py`（9 组基线 + SVA 负向自检 + `str1_crv_cross_tb` 90/90 多维交叉 100%）+ 12 组 `kws_fifo_cdc_stress_tb` 跨频压力 + `tb_jtag_diag`（85 checks）全部一次性通过（`UNIFIED_SUBSYSTEM_ALL_PASS`）。
   - **整机最复杂融合场景 `Flash-P2`（LSF `366120`）**：在合入全部 `B-01`～`B-05` 修复与 `d141908` 后的单一源码快照上，无 JTAG 上电经 QSPI 读 **31 笔 SPI / 99,430 B** 完整 KWS 固件+模型到 L2 SRAM，在 `PER` 根时钟 `CLOSED`（`15,605,713` 周期、`40,637` 串行 I2S 字）期间正常推理并消费 31 条记录，按需唤醒 `PER` 经物理 `UART0 TX` 引脚准确输出 **12 行 / 455 B** CSV 后 **`60.1 us` 内重新关闭 `PER` 根时钟**，`passed = True` 零错误。
