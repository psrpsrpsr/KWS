# KWS V3 + VQ04 合流快照：CDC 0-Error 核签与 M-A2 三大前仿盲区闭环报告

日期：2026-12-04  
分支：`codex/kws-cdc-ma2-vq04-r1`（基于 `409770c` 合并 VQ04 第 24 轮部署分支 `a7a9a61`，保持 STR1 1.2 16B 紧凑记录、B-01~B-05 修复、Flash-P2 及 VQ04/PQ04 静音模板支持）  
EDA 平台：LabServer Linux LSF（`asicskl33`）— Synopsys SpyGlass `X-2025.06-SP2`、Synopsys VC Static (`vc_static_shell X-2025.06-SP2`)、QuestaSim-64 `2021.4_2`。

---

## 1. 静态 CDC 清零核签与 VC SpyGlass RDC/Lint 基线

### 1.1 `pulp_soc` 剩余 12 条 + 新暴露 1 条 Error 全量归零（193 $\rightarrow$ 12 $\rightarrow$ **0**）

| 缺陷/告警项 | 根因与修复措施 | 修改文件 (SHA-256 前 16 位) | 修复前 | 修复后 |
|---|---|---|---|---|
| `udma_spim_top` `Reset_sync02`（1 条真缺陷） | `u_clockgen`（`periph_clk_i` 域）及 `s_clk_spi` 域 `u_dc_cmd`/`u_dc_tx`/`u_dc_rx`/`u_spictrl`/`u_txrx` 错接 `sys_clk_i` 域 `rstn_i`，全部改接已透传的 `periph_rstn_i` | `soc/pulp_npu_v2/rtl/udma_qspi/rtl/udma_spim_top.sv` (`5a32a45fa9cd5f2b`) | 1 | **0** |
| `udma_uart_top` `Ac_glitch03`（6 条真缺陷） | `per_empty_sync` / `per_stopped_sync` / `event_idle_sync` / `r_status_sync` / `stop_sync` / `tx_fifo_empty_sync` 首级 D 端前存在源域组合汇聚毛刺，在各自源时钟域增加纯寄存器打拍（`r_per_empty_q` 等 6 路） | `soc/pulp_npu_v2/rtl/udma_uart/rtl/udma_uart_top.sv` (`92a1730cd2d9e576`) | 6 | **0** |
| `udma_core` `Reset_sync02`（1 条深层真缺陷） | 修完 QSPI 后 SpyGlass 进一步穿透暴露 `udma_core.gen_periph_clocks[0].i_clk_gate_per`（`per_clk_i` 域）错接 `HRESETn`，新增 `per_rstn_i` 端口并从 `udma_subsystem.periph_resetn_i` 接入，按 `PERIPH_USE_SYS_CLK[i]` 分域选通复位 | `soc/pulp_npu_v2/rtl/udma_core/rtl/core/udma_core.sv` (`5ab8b152c965c7f6`)<br>`soc/pulp_npu_v2/rtl/pulp_io/src/udma_subsystem.sv` (`07f0bd4e9b20a00b`) | 1 | **0** |
| `cdc_2phase_clearable` `Ac_unsync02`（5 条参数化名未命中） | 上游 `riscv-dbg` `i_dmi_cdc` 两相 CDC 因 SpyGlass 展开名带参数后缀未命中原 `-du`，更新 `W-CDC-04` 为 `-msg "*i_dmi_cdc*"` | `scripts/cdc/pulp_soc_signoff_waivers.swl` (`b89669edb86b37d4`) | 5 | **0** |
| `kws_i2s_async_fifo` 独立块 `Reset_sync02`（2 条有意复位同步器） | 为 `src_reset_q[0]` / `dst_reset_q[0]` 异步复位同步释放首级寄存器建立 `W-FIFO-01/02` | `scripts/cdc/fifo49_signoff_waivers.swl` (`d061e52c429c4b07`) | 2 | **0** |

- **SpyGlass 最终实测结果**（LSF Job `366622`，报告见 `spyglass_cdc_zero_summary.json`、`pulp_soc_cdc_0error_struct.rpt`、`fifo49_cdc_0error_struct.rpt`）：
  - **`pulp_soc`（625 文件，含完整合并态 V3 + VQ04 适配器）：`cdc_verify_struct` = 0 Errors（193 $\rightarrow$ 12 $\rightarrow$ 0）！**
  - **`kws_i2s_async_fifo`（49-bit 同步读 BRAM + FWFT）：`cdc_verify_struct` = 0 Errors！**

### 1.2 VC SpyGlass RDC & Lint 首次全量扫通（`vc_static_shell X-2025.06-SP2`）

- 在 LSF Job `366677`（`out_vcst_rdc_fast`，峰值内存 `4.3 GB`，耗时 `299 s`）上使用同步 SRAM 存根（保持 `clk_i/rst_ni` 精确域）首次打通 Synopsys **VC SpyGlass RDC + Lint** 全流分析（报告见 `vcst_rdc_pulp_soc_baseline.rpt`）：
  - **RDC 精确分桶**：识别 `4 Clocks / 5 Resets`，`INTEGRITY_RESET` **0 Errors**，共定位 **10 簇 `RDC_CORRUPT_OBSERVED` 跨复位域路径**，全部位于 `pulp_soc` 外设/集群桥/JTAG 调试口（`axi_slave_cdc_i` / `axi_master_cdc_i` 集群桥、`udma_spim_top` 时钟门控、`tap_top`/`jtag_diag_transport`/`soc_debug_controller`），**`rtl/kws/` NPU 生产域内部 0 条 RDC 违规**。
  - **边界说明**：`pulpissimo` 含父级 `soc_clk_rst_gen`/padframe 顶层 RDC 签核及上述 10 簇外设/集群桥复位序约束（`set_reset_order`）留作后续 `M-B` 顶层物理签核工作项。

### 1.3 CDC 0-Error 快照零回归复验

- **整机 `Flash-P2`**（LSF Job `366633`，`fullsoc_flash_p2_cdc0_report.json`）：`passed = True`、`frozen_source_unchanged = True`、`production_source_unchanged = True`、`compile_dependencies_unchanged = True`；真实 CV32E40P 从 SPI Flash 冷启动 99,456 B 镜像、接收 21,000 样本、核对 30 条紧凑记录、唤醒 `PER` 打印 **455 B UART0 CSV** 后重关 `PER`（`wakes=1 recloses=1`，`FULLSOC_STREAM_CPU_PASS`、`FULLSOC_PER_GATE_PASS`、`FULLSOC_IRQ_PASS` 全通过）。
- **12 组 FIFO 跨频压力 + JTAG 双 TAP 诊断**（LSF Job `366645`）：12/12 跨频压力通过、`tb_jtag_diag` 85 checks 通过（`FIFO12_AND_JTAG_ALL_PASS`）。

---

## 2. 总控文档 `M-A2` 三大最关键前仿盲区补齐实测

### 盲区 1：`str1_crv_cross_tb` 补挂 `u_top` 独立逐帧 A8 Logits + `window_end` + `startup` 数值比对器
- 修改 `tb/v1/soc/str1_crv_cross_tb.sv`（`16f0edfac193d6c8`）：
  - 在 `u_top` 端到端全链路（`abi2_kws_axi_top` + 行为级 CIM Macro + `PER_CLK_GATING_ENABLE=1` + 随机种子 AXI 背压）上新增跨过 `n=100`（`+TOP_LONG_SAMPLES=16500`）的长流实时消费比对器，逐条核对 L2 紧凑环的 **12 维 signed A8 Logits、31-bit `window_end`、`startup` 标志、控制块终态及总发布数**。
  - **正向通过**（Seed 1）：`STR1_CRV_CROSS_PASS seed=1 checks=23356 per_wakes=86 top_records=2 top_logits_bytes=24`。
  - **负向变异自检**（`+SB_NEG_TEST=1`，篡改第 0 条记录 `logit[0]` 1 个 LSB）：100% 精准触发 `SB_LOGIT_MISMATCH rec=0 class=0 got=0x0d exp=0x0c` 并以非零码终止。

### 盲区 2：`SCN-SUB-01`（`kws_soc_resource_ctrl` 34 步全路径竞态）+ `SCN-SUB-05`（VQ04 4,839 拍静音模板恢复在途并发异常）
- **`SCN-SUB-01` (`tb/v1/soc/kws_resctrl_race_tb.sv`, `1deab33ff9cd8282`)**：
  - 构造 23 类定向+背压交叉场景（**46/46 Cross Bins 100%**，565 checks，990 笔总线事务），覆盖 `CLAIM/reclaim` no-op 竞态、`RELEASE/reclaim`（step 25/26/27）竞态、早期取消未退订事件 `op=1 -> op=4 FLUSH` 回退路径及 10 种触发 `step_q=29` 硬件隔离态路径（验证绝不伪造 ACK/done，仅硬复位解除）；并在 `kws_str1_sva_binds.sv` 新增 `kws_soc_resource_ctrl_sva`（`A_RESCTRL_REQ_STABLE`、`A_RESCTRL_ISOLATED_SILENT`、`A_RESCTRL_ISOLATED_STICKY`）。
  - **覆盖率跃升**：`kws_soc_resource_ctrl` **FSM State `33.33% -> 100.00%`**、**FSM Transitions `0% -> 66.66%`**、**Statements `74.25% -> 100.00%`（202/202）**、**Branches `71.24% -> 99.34%`（152/153）**、**Conditions `19.04% -> 70.23%`**。
- **`SCN-SUB-05` (`tb/v1/soc/kws_quiet_restore_exc_tb.sv`, `e84115755537cd12`)**：
  - 基于最新 **VQ04/PQ04** 调度、静音恢复 ROM 与 55,360 样本真实 PCM（`releases/kws-e24-rtl-r1`），在 4,839 周期模板恢复（`REST_WRITE`/`REST_ACK`/`REST_GAP`）进行半途并行注入全部 6 类并发异常 + 完整黄金对照（LSF Jobs `366662/366665/366666/366667/366669/366670/366671` **7/7 PASS**）：
    - Mode 0：纯净 VQ04 55,360 样本全流通过（16 帧跳过、1 次 4,839 拍恢复、**229 条稀疏记录 / 2,748 字节 A8 logits 逐位零差异**）。
    - Mode 1/2/3/4/5/6：`REST_WRITE` 注入 `cu_abort`（`ERR_ABORTED`）、`REST_ACK` 注入 `quiesce+reclaim`（`ERR_ABORTED`）、`REST_WRITE` 注入 `flush_i`（`ERR_ABORTED`）并**免重装模型无缝续跑完整 55,360 样本 VQ04 黄金流 229/229 记录全通过**、`REST_WRITE` 注入 `i2s_fault_i`（`ERR_PCM`）、`REST_GAP` 原子提交边界注入 `cu_abort`（`ERR_ABORTED`）、恢复后首帧注入 `macro_err`（`ERR_CORE`）。
  - `kws_npu_stream_top`（VQ04 `QUIET_ENABLE=1`）实测：**FSM States `100%`（4/4）、FSM Transitions `100%`（7/7）、Statements `95.94%`、Branches `95.61%`、Toggles `61.92%`**。

### 盲区 3：Questa 覆盖率升级 `+cover=sbceft`（补齐 Toggle）+ 全回归 100% SVA 挂载 + 30 随机种子 CRV 扩跑
- 升级 `scripts/codecov/run_questa_codecov.py`（`fc991cc8da6949a2`）：
  - 编译选项由 `+cover=sbcef` 升级为 **`+cover=sbceft`**（首次纳入 92,090 条 Toggle bins）；
  - 为原漏挂 SVA 的 `writer` / `io` / `lifecycle` 补齐 `work.kws_str1_sva_binds` 挂载（全回归 100% 挂载 6 模块 SVA，零违例）；
  - 连续执行 **30 个独立随机种子（Seeds 1..30）** `str1_crv_cross_tb` 回归（LSF Job `366643`），**30/30 全部 PASS，0 新 Bug，0 SVA 违例**。
- **全量合并 UCDB 实测总账（`all_ma2_merged.ucdb`，LSF Job `366691`，报告见 `ma2_all_summary.txt` & `ma2_all_per_du_sbceft.txt`）**：
  - **多维功能覆盖率（6 个 Covergroup）**：**168/168 bins = 100.00%**（`str1_crv_cross` 90/90 + `kws_resctrl_race` 71/71 + `kws_quiet_restore_exc` 7/7）。
  - **44 个生产 DU 代码覆盖率（`+cover=sbceft`）**：
    - 全 44 模块：Statements **87.22%**（6,484/7,434）、Branches **83.58%**、FSM States **91.52%**、**Toggles 57.72%**（53,154/92,090）。
    - 42 个活跃 V3 模块（排除 V3 不可达的 `abi2_copy_engine` & `abi2_kws_csr`）：Statements **90.54%**（6,181/6,827）、Branches **87.58%**、FSM States **94.07%**（254/270）、**Toggles 59.96%**（52,156/86,982）；其中 `kws_i2s_async_fifo` **Statement / Branch / Toggle 全部 100.00%**，`kws_soc_resource_ctrl` **Statement / FSM State 100.00%**。
