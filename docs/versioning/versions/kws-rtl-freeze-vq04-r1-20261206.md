# kws-rtl-freeze-vq04-r1-20261206

- **日期**：2026-12-06
- **分支 / 标签**：`codex/kws-rtl-freeze-vq04-r1` / `RTL-Freeze-VQ04-20261206`
- **冻结模型**：`VQ04/PQ04`（`MODEL_ID=0x56513034`, `PROGRAM_ID=0x50513034`, 镜像 `b707e22a...`, 调度 `c453b103...`, 4,839 拍学习静音模板）
- **目的**：完成前仿真正式冻结（RTL-Freeze）前最后 3 项收口——单一合流主线 SHA 全量复跑、`SCN-SOC-01` VQ04 终极一体化整机 + `SCN-SOC-04` Flash 异常边界闭环、以及代码覆盖率长尾精审与精细 Exclusion（`W-COV-01..09`）。

## 核心成果与证据绑定

1. **单一主线统一复跑（0-Error CDC + 全量 Full-SoC + UVM + VPlan）**：
   - 在含 `dd080f6`（`udma_core`/`udma_spim_top`/`udma_uart_top` 0-Error CDC RTL 修复）与 `fc5fdb8`（UVM 1.2 + RAL + 8 模块 SVA）的单一源码快照上，重跑 SpyGlass CDC（`pulp_soc` 625 文件 = **0 Errors**、`fifo49` = **0 Errors**）、UVM Tier-1、Timeout-Tail、Recovery+BusWait 与 VPlan 审计（10 需求簇 / 12 错码 0 漏测、0 过期 SHA）。
2. **`SCN-SOC-01` VQ04 终极一体化整机（LSF `366891`）**：
   - 单次真实 CV32E40P 整机仿真同时跑通：无 JTAG SPI Flash 冷启动 102,088 B VQ04 固件与权重（31 笔 SPI 读）+ 4 轮并发异步 JTAG TCK 轮询 + 6 次活跃期动态变频（15.0/10.87/12.288 MHz）+ 55,360 样本（229/229 稀疏记录逐字零差异、16 帧静音跳过与 4,839 拍恢复）+ 2 次跨批确认词唤醒 `PER` 经真实 UART0 输出 **`CMD,1,3,166\r\n`** 与 **`CMD,1,9,311\r\n`** 后 `34.2 µs` 重关 `PER`（`passed=True, production_source_unchanged=True`）。
3. **`SCN-SOC-04` Flash 异常边界（LSF `366897`）**：
   - Mid-boot POR（Boot 1 第 6 笔 SPI 读注入异步硬复位后 Boot 2 完整冷启动并跑通 18,500 样本 / 15 记录 / PER CLOSED IRQ）与损坏 Flash 镜像头兜底（Boot ROM 安全拒绝不跳入 `0x1c008000`）双双 `passed=True`。
4. **代码覆盖率长尾补洞与精细 Exclusion（73-UCDB, LSF `366896`）**：
   - 新增 `kws_v3_exec_fabric_tail_tb.sv` 并合并 `kws_resctrl_race_tb.sv` 至 73-UCDB；编写零错误可执行的 `scripts/codecov/kws_v3_exclusions_freeze.do` 与 `docs/verification/kws_v3_codecov_waivers_20261206.json`（`W-COV-01..09`）。
   - `abi2_execute_fabric` Statements `75.27% -> 92.34%`、Branches `73.52% -> 90.16%`；`kws_soc_resource_ctrl` Statements `100.00%`、Branches `99.34%`、Conditions `80.95%`；45 活跃 DU 最终 DU 覆盖 **`81.18% (sbcef)` / `79.10% (sbceft)`**，可达 FSM States **`265/265 = 100.00%`**，Statements **`94.04%`**，Branches **`89.03%`**，Toggles **`66.63%`**。

完整报告与所有 JSON/报表原件见 [RTL-Freeze 验证归档](../../verification/kws_rtl_freeze_vq04_20261206/README.md)。
