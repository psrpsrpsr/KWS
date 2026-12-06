# KWS V3 + VQ04 前仿真正式冻结（RTL-Freeze）最终收口报告

- **日期**：2026-12-06
- **冻结模型**：**VQ04/PQ04**（`MODEL_ID=0x56513034`, `PROGRAM_ID=0x50513034`, 镜像 SHA-256 `b707e22a3e2ca481409931d20f48f3e251a4ab7b6fd30d01ca6645939ea4e9ee`, 调度 SHA-256 `c453b103b66fcc1098d0480777ddcb39927100f71aeb9211f0828a3ec5e76fb7`, 4,839 拍学习静音模板）
- **统一主线分支**：`codex/kws-rtl-freeze-vq04-r1`（基于 `dd080f6` 0-Error CDC RTL 修复 + `fc5fdb8` UVM 1.2/RAL/71-UCDB 框架的统一合流快照 `24b246a`）
- **EDA 平台**：LabServer Linux LSF（`asicskl33`, `bsub`）— QuestaSim-64 `2021.4_2` + UVM 1.2 + Synopsys SpyGlass `X-2025.06-SP2`
- **服务器实测归档目录**：`/home/xxypro/xyxue/Members/srpeng/kws_rtl_freeze_20261206`

---

## 1. 项 1：双轨合流唯一主线 SHA 统一复跑与 VPlan 审计

在同一洁净冻结 RTL 快照（含 `dd080f6` 对 `udma_core.sv`/`udma_spim_top.sv`/`udma_uart_top.sv`/`udma_subsystem.sv` 的最新 0-Error CDC 生产 RTL 修复及 `VQ04/PQ04` 适配器白名单）下，重新统一执行静态 CDC、UVM、定向补洞、全量 Full-SoC 整机回归与 VPlan SHA 绑定：

| 验证项目 | LSF Job | 洁净防篡改校验 (`passed`) | 核心实测数据 |
|---|---|---|---|
| **SpyGlass 静态 CDC（`pulp_soc` 625 文件 + `fifo49`）** | `366882` | **0 Errors** | `pulp_soc` = **0 Errors** (`193 -> 0`), `fifo49` = **0 Errors** (`spyglass_freeze_0error_summary.json`) |
| **UVM 1.2 Tier-1（RAL+E2E / Fault+Macro）** | `366889` | **PASS** | `UVM_ERROR : 0`, `8-module SVA 0 violations` |
| **定向补洞（`exec_fabric_tail` + `resctrl_race`）** | `366896` | **PASS** | `KWS_V3_EXEC_FABRIC_TAIL_PASS checks=10`, `KWS_RESCTRL_RACE_PASS checks=565 txns=990` |
| **Full-SoC `SCN-SOC-01` VQ04 终极一体化** | `366891` | **`True`** (`production_source_unchanged=True`) | 无 JTAG Flash 冷启动 102,088 B + 6 次活跃变频 + 4 次异步 JTAG + 4,839 拍静音恢复 + 2 次唤醒 UART0 输出 `CMD,1,3,166` / `CMD,1,9,311` + 229/229 稀疏记录逐字零差异 |
| **Full-SoC `SCN-SOC-04A` Mid-boot POR** | `366897` | **`True`** (`production_source_unchanged=True`) | Boot 1 搬运第 6 笔 SPI 读（`t=5.15 ms`）注入异步硬复位 $\rightarrow$ Boot 2 完整冷启动 96,778 B（35 笔 SPI）并跑通 18,500 样本 / 15 条记录 / PER CLOSED IRQ |
| **Full-SoC `SCN-SOC-04B` Corrupt Flash Header** | `366897` | **`True`** (`production_source_unchanged=True`) | 损坏 Flash 头（`0xffffffff / count=0 / entry=0xdeadbeef`）Boot ROM 安全拒绝，`entry_seen=0`，`CORRUPT_FLASH_SAFE_PASS` |
| **Full-SoC `SCN-SOC-02` Timeout-Tail** | `366900` | **`True`** (`production_source_unchanged=True`) | `PER CLOSED` + `IRQ_TIMEOUT` + 尾批唤醒 WFI CPU 排空全通（`freeze_timeout_tail_report.json`） |
| **Full-SoC `SCN-SOC-03/04` Recovery + BusWait** | `366900` | **`True`** (`production_source_unchanged=True`) | 非法描述符 `0x100` 恢复 + 满环 `ERR_RING_FULL 0x104` 恢复 + 510 拍 AXI 等待，87 条记录 / 30,000 样本全通过（`freeze_recovery_buswait_report.json`） |
| **VPlan SHA 绑定审计 (`audit_kws_v3_vplan.py`)** | 本地 | **0 漏测 / 0 过期** | 10 大需求簇、12/12 `ERR_*` 错误码 100% 绑定最新冻结 SHA（`v3_vplan_traceability_20261206.json`） |

---

## 2. 项 2：生产全形态“终极一体化”整机（`SCN-SOC-01`）与 Flash 异常边界（`SCN-SOC-04`）

### 2.1 `SCN-SOC-01`：单次整机仿真全耦合通过（LSF Job `366891`）
- **实测链路（`scn_soc_01_vq04_ultimate_report.json`）**：
  1. `bootsel=2'b10` **无 JTAG SPI Flash 冷启动**：Boot ROM 从外部引脚 SPI Flash 读取 **31 笔、102,088 B**（含 VQ04 R2 十帧确认 C 固件、VQ04 权重/参数装载表与 229 条稀疏黄金表），逐字节核对 L2 4-Bank + Code-Bank SRAM 物理写口并跳转 `0x1c008000`（`FLASH_KWS_ENTRY bytes=102088 spi_reads=31`）；
  2. **运行期并发异步 JTAG TCK 轮询**：推理期间异步触发 4 轮 JTAG BYPASS + DTM IDCODE（`0x50001db3`）轮询零干扰（`FULLSOC_ASYNC_JTAG_POLL_PASS polls=4`）；
  3. **活跃期 6 次异步动态变频**：在 `cpu_records >= 1` 后、避开 UART 发送窗执行 6 次变频（`15.0 MHz / 10.87 MHz / 12.288 MHz`）并回落标称 `12.288 MHz`（`FULLSOC_CLOCK_CHANGE index=1..6`）；
  4. **VQ04 静音入睡、4,839 拍恢复与两次唤醒 UART0 输出确认词**：
     - 55,360 样本（110,719 串口槽）下 229/229 条稀疏记录逐字核对零差异（跳过 16 帧静音、1 次 4,839 拍模板恢复）；
     - 帧 **166** 跨批确认 `go`（label=3）$\rightarrow$ 唤醒已关闭的 `PER` 根门控，经真实 UART0 TX 引脚以 114,841 baud 输出 **`CMD,1,3,166\r\n`**，停止位结束后 `34.2 µs` 重关 `PER` 恢复 `CLOSED`；
     - 帧 **311** 跨批确认 `stop`（label=9）$\rightarrow$ 第二次唤醒 `PER` 输出 **`CMD,1,9,311\r\n`**，停止位结束后 `34.2 µs` 再次重关 `PER`（`UART_WAKE_PASS pattern=P5 wakes=2 recloses=2`, `FULLSOC_UART_PAD_PASS bytes=26 lines=2`, `FULLSOC_PER_GATE_PASS closed_cycles=42480327 words=110623 irq_acks=23`）。

### 2.2 `SCN-SOC-04`：SPI Flash 异常边界（LSF Job `366897`）
- **Mid-boot POR（`scn_soc_04a_midboot_por_report.json`）**：在 Boot 1 搬运进行到第 6 笔 SPI 读（`t=5.149 ms`, `entry_seen=0`）时强行拉低 `s_hard_reset_n` 模拟上电跌压复位；释放复位后 Boot 2 从零开始完整搬运 96,778 B（35 笔 SPI 读），跑通 18,500 样本 / 15 条记录 / `PER CLOSED` IRQ16 + WFI，**无 Boot ROM 或 QSPI 状态机卡死**（`passed = True`）。
- **损坏 Flash 镜像头兜底（`scn_soc_04b_corrupt_flash_report.json`）**：将 Flash 头 16 字节篡改为非法值，验证 Boot ROM 读取校验后安全中止、绝不跳入应用入口 `0x1c008000`（`CORRUPT_FLASH_SAFE_PASS`, `passed = True`）。

---

## 3. 项 3：代码覆盖率长尾精审、定向补洞与精细 Exclusion 闭环（73-UCDB）

1. **定向补洞（`tb/v3/directed/kws_v3_exec_fabric_tail_tb.sv` + `tb/v1/soc/kws_resctrl_race_tb.sv`）**：
   - 在与 71-UCDB 同一编译库中运行两项定向补洞并合并为 **73-UCDB**（LSF Job `366896`）：
     - **`abi2_execute_fabric`**（补齐 `ROUTE_ERROR` 引擎失配、`ROUTE_NOP` count=0/!=0、Postop `param_rsp_error_i`、SPAD 写越界 `commit_done_error`、SiLU LUT outstanding 与软 `abort_i`）：Statements 由 **`75.27% -> 80.44%`**（原始）$\rightarrow$ **`92.34%`**（豁免 `W-COV-05` `ROUTE_COPY` 与防御性 default 后），Branches **`73.52% -> 90.16%`**，Conditions **`40.00% -> 56.96%`**；
     - **`kws_soc_resource_ctrl`**：Statements **`91.58% -> 100.00%`（202/202）**、Branches **`91.50% -> 99.34%`（152/153）**、Conditions **`63.09% -> 80.95%`**、FSM States **`100.00%`（3/3）**、FSM Transitions **`83.33%`（5/6）**。
2. **精细模块/行/FSM/信号级 Waiver 清单（`scripts/codecov/kws_v3_exclusions_freeze.do` + `docs/verification/kws_v3_codecov_waivers_20261206.json`, `W-COV-01..09`）**：
   - 精确区分“架构恒定分母”（STR1 绑零有限端口、AXI4 固定属性与 `[32:127]` 未使用写掩码、PULPissimo L2 64-bit 高位恒零地址 `[29:63]`、64-bit 样本计数高位 `[20:63]`、ABI2 参数保留零位 `[69:123]`）与有效动态逻辑；
   - **45 个活跃生产 DU 最终聚合实测（`waived_73_exact_per_du_sbceft.txt` & `sbcef.txt`）**：
     - **DU 视图总覆盖**：**`81.18% (sbcef)` / `79.10% (sbceft)`**（较 71-UCDB 的 `80.07% / 77.69%` 进一步抬升）；
     - **FSM States（全 23 个 FSM 模块）**：**`265 / 265 = 100.00%`**（含 `W-COV-04` 正式豁免）；
     - **Statements**：**`4,131 / 4,393 = 94.04%`**（较 `92.50%` 提升 `+1.54%`）；
     - **Branches**：**`2,492 / 2,799 = 89.03%`**（较 `87.81%` 提升 `+1.22%`）；
     - **Conditions / Expressions**：**`62.82%` / `78.61%`**（较 `60.55% / 77.91%` 同步提升）；
     - **Toggles**：**`61,885 / 92,878 = 66.63%`**（较 `63.43%` 提升 `+3.20%`，核心算术/FE/状态存储模块 `90%–99.86%`；`abi2_kws_axi_top` Toggle 由 `34.39% -> 47.48%`）。
