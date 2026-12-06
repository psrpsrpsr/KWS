# KWS V3 NPU IP 与 PULPissimo SoC 验证推进与 Sign-off 总控计划

更新日期：2026-12-05（已完成标准化 KWS V3 STR1 UVM 1.2 + RAL 重构、补洞 Pattern `SCN-SUB-01~05` & `SCN-SOC-01~04`、`VQ04` 229 条稀疏流及 4,839 拍恢复中途故障验证、32/32 种子 CRV 零 Bug 收敛及 71-UCDB `+cover=sbceft` 全库合并；实测 8 组多维 Cross 100.00%、23/23 可达 FSM States 100.00%、DU 覆盖 80.07% `sbcef` / 77.69% `sbceft`）  
文档定位：**项目级验证与签核（Verification & Sign-off）单一推进总账**。用于统一管理从前仿真收敛、静态签核、硬核与网表后仿，到最终物理时序/功耗与系统级产品验收的目标、当前真实进度、并行分工边界及退出判据。  
状态说明：本文档为规划与进度对账文档，具体实测证据以对应版本记录（如 `codex/kws-parallel-verif-r1` 下的 `docs/verification/kws_b01_b02_fix_20261203/`、`codex/flash-uart-wake-r1` 下的 `releases/kws-flash-uart-wake-r1-20261129/`）与冻结归档为准。

---

## 1. 验收治理原则与证据红线

1. **状态分级定义**
   - `DONE`：已在对应源码快照下完成独立仿真/检查，具备非零比对计数、零未决事务、源码/资产 SHA-256 绑定及可恢复归档。
   - `IN_PROGRESS`：已有活跃分支/工作区正在推进实现或取证，尚未冻结最终归档。
   - `PARTIAL`：子场景、旧基线或单分支已通过，但尚未覆盖完整交叉矩阵、存在待修缺陷/待签 Waiver，或尚未在合并后的最新主线源码上复验。
   - `OPEN`：工具链/代码条件具备，尚待启动实施与取证。
   - `BLOCKED_EXTERNAL`：依赖目标工艺库、Foundry SRAM/ROM/IO 视图、实体 Analog-CIM Macro 交付或板级硬件选型。
2. **证据绑定与不可继承铁律**
   - 任何 RTL、Boot ROM、ABI schema、生成头文件或模型权重的变更都会产生新的源码/资产哈希；**历史分支的 PASS 证据不能自动继承为合并后新源码的整机签核结论**。
   - 最终前仿真与硅前 Sign-off 必须在**唯一冻结的源码 + Boot ROM + 固件 + 模型镜像 SHA** 快照上完成全套必选回归。
3. **口径隔离原则**
   - 严格区分：有限语句（finite）离线准确率与持续滑窗（continuous STR1）事件指标；软件 QAT/Q20 参考与硬件 ABI2 W8A8 逐位语义；行为级 Macro/SRAM/FLL 仿真与实体硬核后仿；逻辑周期/访问字节代理（proxy）与门级 SAIF 物理功耗（mW）。

---

## 2. 当前分支拓扑与多轨收口态势（截至 2026-12-03）

| 轨道 / 分支 | 最新锚点 | 所在工作区 | 核心职责与最新状态 | 后续合流与保护边界 |
|---|---|---|---|---|
| **验证与 RTL 修复分支 `codex/kws-parallel-verif-r1`** | 2026-12-03 最新提交 | `build/worktrees/kws-parallel-verif-r1`（及根工作区 4 个 RTL 同步） | `DONE（P1–P6 + B-01/B-02 修复）`：Questa 44 模块代码覆盖率、90/90 多维 Cross + SVA 负测、合并态 SoC 静态 CDC 审计、活跃期变频、OOC 综合 + Zero-delay GLS；**已完成 `B-01` 同拍报错死锁与 `B-02` 协作 `flush_i` 对称性修复并通过新旧差分与全套回归** | 待与 `d141908` 合流建立统一主线 |
| **整机冷启动与门控唤醒分支 `codex/flash-uart-wake-r1`** | `d141908` (2026-11-29) | `build/worktrees/flash-uart-wake-r1` | `DONE（待合流）`：Questa **8/8 整机用例（F1–F3、P1–P4、Flash-P2）通过**，覆盖无 JTAG SPI Flash 冷启动 99.4 KB KWS 固件/模型、唤醒已关 `PER` 打印 UART0 CSV 后 `57.3 µs` 重回 `CLOSED` 及 `CLOSING` 相位扫描（536 笔 APB 读） | 待与 `codex/kws-parallel-verif-r1` 合并后复跑新 RTL SHA |
| **扩充录音与读出训练分支 `codex/vq01-expanded-r5`** | `5a31494` (2026-11-29) | 根工作区关联研究分支 | `DONE（候选评估完成）`：扩充 2,700 条训练录音（+220 步），独立留出集首次按时正确 **338/400（84.50%，95% CI [80.51, 88.12]%）**，词表外误触发由 245 降至 186/800，v0.01 单段 Top-1 达 **2918/3081（94.71%）** | 待确认是否冻结导出为下一版硬件生产镜像 |
| 紧凑协议与串口覆盖底座 `codex/str1-compact-uart-coverage-r1` | `0afa155` (2026-11-24) | `build/worktrees/str1-compact-uart-coverage-r1` | `DONE`：STR1 ABI 1.2（16B 紧凑记录）、UART0 逐帧 CSV、Questa 12/12 整机与 23/23 功能 bin | 已被 `d141908` 与 `codex/kws-parallel-verif-r1` 继承 |
| 主检出冷启动 M1 分支 `codex/kws-batch-irq-r1` | `1119084` (2026-11-24) | 根工作区 `achieve_memory/` | `DONE`：Boot ROM 栈 16B 对齐修复（已合入 `d141908`）；根工作区含未提交研究资产，切勿重置清理 | 保护根工作区未提交研究文件 |
| 默认远端同步分支 `origin/feature/nc-a0-abi2-w8a8-e2e` | `a16bf09` (2026-11-22) | 远端 / 发布 worktree | 停留在 11-22 交接状态；待本地多轨合流并通过统一回归后按用户授权发布 | 遵循 `REMOTE_PUBLISH.md`，未经授权不推送 |

---

## 3. 七阶段 Sign-off 门禁总表与最新进度对账

### G-V1：规格冻结、ABI 契约与需求追溯（Spec & VPlan Traceability）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V1.1 | ABI2 W8A8 数值契约与因果流式时间语义（`lag=0, n=100, n=216`） | `DONE` | 见 [V3 架构](../architecture/kws_v3_str1_architecture.md)、[因果迁移计划](kws_causal_rtl_migration_v1.md) |
| G-V1.2 | SoC STR1 会话契约（1.2 16B 紧凑记录、批量 IRQ、PER 门控、D08 `flush` 保留模型） | `DONE（待合流锁版）` | `0afa155`、`d141908` 与 `B-02` 修复已统一 STR1 1.2 及运行期 `flush_i` 保留已发布模型的契约 |
| G-V1.3 | V3 生产态统一需求追溯矩阵（Requirement $\rightarrow$ Test $\rightarrow$ Checker $\rightarrow$ Cov） | `DONE（子系统基线）` | `tools/audit_kws_v3_vplan.py` 已建立 8 大需求簇与全部 12 个 `ERR_*` 错误码到 TB/SVA 的 SHA 映射（0 漏测错误码） |
| G-V1.4 | 低功耗静音门控（VQ）生产模型与唤醒后处理（延迟确认/去抖/门限）契约 | `PARTIAL（候选已达 84.5%）` | `5a31494` 已完成 2,700 条扩充训练与一秒首次确认评估（独立集 338/400）；待最终拍板生产部署权重与门限后冻结 |

### G-V2：IP 与子系统数字前仿真（Unit / Stream / Wrapper Functional Verification）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V2.1 | 69 算子执行、N32/M4 分包、固定 Hamming FE 连续流逐位比对 | `DONE` | 299 帧/199 条 logits、逐列/pre-LUT/GAP/logits 零差异；Checker 负向变异命中通过 |
| G-V2.2 | I2S 49-bit 异步 FIFO 跨频、回绕、停钟、共同复位与消费 `valid` 保护 | `DONE` | 4/8/512 槽 $\times$ 4 种子压力矩阵、6 组变频及正反向变异通过；代码覆盖率达 **100%** |
| G-V2.3 | STR1 结果环 writer、CU 资源生命周期、紧凑记录边界与单点异常恢复 | `DONE` | `str1_lifecycle_tb`、`kws_soc_top_tb`、`str1_compact_tb` 通过 |
| G-V2.4 | **STR1 + CU 多因子并发随机压力（CRV）与全位置总线错误矩阵** | `DONE` | `str1_crv_cross_tb` 完成 11 类故障 $\times$ 背压（22 bin）+ 4 阶段 $\times$ 取消（8 bin）+ `RID/BID/early-RLAST/missing-RLAST` **100% 命中** |
| G-V2.5 | **运行期多模型热重载、同拍 Macro 报错（`B-01`）与运行期 `flush_i` 恢复（`B-02`）** | `DONE` | **2026-12-03 已修复并通过新旧差分验证**：旧 RTL 在 `B01-A` 卡死于 `ST_DRAIN (macro_compute_outstanding_q=1)`，新 RTL（`abi2_execute_fabric` SHA `25f5546c...`、`abi2_cim_dense_engine` SHA `7a3f7b71...`、`abi2_kws_axi_top` SHA `d3b8a23e...`、`kws_soc_identity_csr` SHA `e5e3d4da...`）通过同拍计算/编程报错排空及免重装 `flush_i` 恢复，全套 11 项回归全绿 |
| G-V2.6 | **静音门控（VQ）硬件状态机极端边界压力（与具体权重解耦）** | `DONE（门控模块级）` | `str1_crv_cross_tb` 完成 `4 状态 × 3 活动度 × 背压`（24 bin **100% 命中**）、满队列同拍 pop+push 及反相阈值报错；`kws_quiet_frame_gate` 语句覆盖率 **98.73%** |

### G-V3：SoC 软硬协同整机前仿真（Full-SoC Co-Simulation & Boot）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V3.1 | 真实 CPU + FPU + I2S + 批量 IRQ16 + WFI + PER 根门控开关对照 | `DONE` | Linux Questa 6 组真实 CPU（9 会话、705 条记录）及 48k 门控开/关对照通过（`cb9c492`） |
| G-V3.2 | STR1 1.2 紧凑环 + UART0 115200 8N1 逐帧输出整机回归 | `DONE` | 分支 `0afa155` 完成 Questa 12/12 整机用例、940 行/44,935 B 引脚捕获核对 |
| G-V3.3 | **生产无 JTAG 冷启动完整 KWS 固件/模型 $\rightarrow$ 连续监听端到端闭环** | `DONE（单分支已通）` | `d141908`（F1/F2/F3/Flash-P2）完成 30 笔 SPI 读、99,432 B L2 物理写口核对、48k 连续流 199 条记录及双次上电复位重装验证 |
| G-V3.4 | **PER 根门控关闭下 CPU 按需唤醒开 UART0 打印、排空后再关钟恢复睡眠** | `DONE（单分支已通）` | `d141908`（P1–P4、Flash-P2）验证 `CLOSED` 唤醒打印 10 帧后 `57.3–57.9 µs` 重回 `CLOSED`、同会话二次唤醒及 `CLOSING` 相位 536 笔 APB 读零丢笔 |
| G-V3.5 | **整机输出活跃期异步时钟变频/频偏扫描** | `DONE` | `run_active_output_cdc_fullsoc.py` 在 `records >= 1` 活跃期完成 6 次变频（`16.0/10.5/13.5/12.288 MHz`）、16 槽环 3 次回绕、5 次批量 IRQ16 + WFI，49 条记录全通过 |
| G-V3.6 | **多分支合流后的统一主线快照全量整机复跑** | `OPEN` | 待将 `d141908` 与 `codex/kws-parallel-verif-r1`（含 `B-01/B-02` 修复）合流后，在单一源码 SHA 下一次性复跑整机矩阵 |

### G-V4：前仿真完备性闭环（Code Coverage / Cross Coverage / SVA & Formal）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V4.1 | **生产 RTL（`rtl/kws/`）原生代码覆盖率采集、死逻辑清理与 Waiver 闭环** | `PARTIAL（已升至 61.13%，待清分母）` | `B-01/B-02` 修复后重采合并总覆盖升至 **61.13%**，活跃流模块语句 **88%–100%**、核心 FSM 状态 **100%**；**剩余未覆盖项主要来自 `B-05`（`kws_stream_profile.svh` 约 6,490 条未调用函数、`abi2_copy_engine` 死引擎及 `abi2_kws_csr` 旧有限模式逻辑），需拆分头文件并签正式 Waiver** |
| G-V4.2 | **多维交叉功能覆盖率（Cross Functional Coverage）100% 闭合** | `DONE` | 子系统 4 组多维 `cross` 共 **90/90 bins 100% 命中** + 整机 `0afa155` **23/23 bins** + `d141908` Flash/PER 唤醒 **6/6 bins** 全命中 |
| G-V4.3 | **核心握手/仲裁/跨时钟边界 SVA 全挂载与负向自检** | `DONE（STR1 核心库）` | `kws_str1_sva_binds.sv` 挂载 5 大模块 SVA，全回归零违例，且 `+SVA_NEG_TEST=1` 负向变异捕获验证通过 |
| G-V4.4 | 随机种子扩跑（Multi-seed CRV）与 Bug 收敛率归零验证 | `OPEN` | 待合流及清理 `B-03/B-04/B-05` 后执行 $\ge 30$ seeds 扩跑 |

### G-V5：静态签核（RTL Lint / CDC / RDC）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V5.1 | 合并裁剪后 `pulp_soc` 与 49-bit FIFO 最新静态 CDC 扫描基线 | `DONE` | 实测确认原 NPU/I2S 及已裁剪外设在 `pulp_soc` 中跨域报错降为 **0**；导出 V4 JTAG 诊断与 UART 新增跨域总账（**193 Error / 143 Warning**） |
| G-V5.2 | **193 条合并态 CDC/RDC Error 清零（修复 `B-03` 真硬件风险 + 协议 Waiver）** | `OPEN（根因已清）` | 待实施 `B-03` 修复：① `soc_debug_controller.v:239` 补 `soc_clk_i` 域 `trst` 同步释放；② `udma_uart_top`（`sync.sv:28`）改接 `per_rstn_synced_i`；③ 剥离 `jtag_diag_transport` 与 `kws_i2s_async_fifo` 同步器首级 `D` 端同步清零门控；补齐 JTAG 静态握手约束 |
| G-V5.3 | **全芯片顶层（含 `pulpissimo` 父级 `rstgen`/padframe）VC SpyGlass RDC 签核** | `OPEN` | 切换服务器 **VC SpyGlass RDC** 完成全顶层 Lint + CDC + RDC 零未豁免错误签核 |

### G-V6：硬核替换、DFT 与门级网表后仿（Hard IP / DFT / GLS）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V6.1 | 实体 N32/M4 CIM Macro、Foundry SRAM/ROM、真实 FLL 与 IO Pad 替换 | `BLOCKED_EXTERNAL` | 依赖工艺交付视图；需同步推进 `B-04`（将 `kws_i2s_async_fifo` 改为同步读存储结构以便映射 SRAM/BRAM） |
| G-V6.2 | DFT（Scan 链、SRAM MBIST、JTAG 边界扫描）插入与功能验证 | `OPEN` | 待硬核与综合网表固定后开展 |
| G-V6.3 | **无内部层次探针/无 `force` 的纯引脚级门级测试台（GLS-ready TB）** | `DONE` | `tb/v1/soc/str1_pin_only_gls_tb.sv` 已实现，内置主输出引脚未知态（`$isunknown`）实时断言 |
| G-V6.4 | **综合网表零延时后仿（Zero-delay GLS）**与 P&R 后多工艺角 SDF 时序后仿 | `PARTIAL（Zero-delay GLS 已跑通）` | `abi2_kws_axi_top` 门级功能网表已在 Questa 64-bit 通过首轮 **Zero-delay GLS**（`PIN_ONLY_GLS_PASS samples=320 checks=11446`，零 X 态传播）；长流与全 SoC SDF 时序后仿待硬核到位推进 |

### G-V7：物理时序、门级功耗签核与系统级产品验收（STA / Power / Board）

| 子项 ID | 验证目标与签核要求 | 当前状态 | 已有证据 / 关键缺口与待办动作 |
|---|---|---|---|
| G-V7.1 | 综合约束（SDC/XDC）与 `abi2_kws_axi_top` 时序/面积审计 | `PARTIAL` | `constraints/kws_axi_top_signoff.xdc` 下 25 MHz `WNS = +20.122 ns`、`WHS = +0.168 ns`、0 违例；待解决 `B-04` FIFO 面积膨胀并清理全 SoC pad 三态告警 |
| G-V7.2 | 目标工艺多模多角静态时序分析（MMMC STA）闭合 | `BLOCKED_EXTERNAL` | 依赖目标 ASIC 工艺库与正式主频指标 |
| G-V7.3 | 门级网表真实翻转率（SAIF/VCD）动态功耗与漏电签核 | `OPEN` | 纯引脚激励台已就绪；待最终 KWS/VQ 模型与存储硬核到位后导出 SAIF 测算 mW |
| G-V7.4 | 唤醒事件级指标（FAR/h、FRR、首词正确率、响应延迟）锁定与 FPGA 板级实测 | `PARTIAL` | 软件候选首词正确率已推进至 338/400（84.50%）；修复 `B-04` BRAM 推断与 L2 BRAM 封装后推进 FPGA 原型上板 |

---

## 4. `B-01`～`B-05` 问题跟踪与闭环状态表（2026-12-03 更新）

| 编号 | 类别与严重度 | 源码位置 | 当前状态 | 根因与最新闭环/待办详情 |
|---|---|---|---|---|
| **B-01** | **RTL 死锁 Bug（高）** | `abi2_execute_fabric.sv:817-825`、`abi2_cim_dense_engine.sv:311,319` | **`DONE（已修复验证）`** | **2026-12-03 已闭环**：旧 RTL 在 `ST_COMPUTE_READY` 同拍单脉冲报错时卡死 `ST_DRAIN (macro_compute_outstanding_q=1)`；现已用 `!macro_err_valid_i` 门控发射脉冲并令错误清零具 `if/else if` 最高优先级，通过 `B01-A/B` 差分复现与全套 11 项回归 |
| **B-02** | **RTL 契约不对称（中）** | `abi2_kws_axi_top.sv:732`、`kws_soc_identity_csr.sv:4,70` | **`DONE（已修复验证）`** | **2026-12-03 已闭环**：对齐 D08 与 `abi2_kws_csr` 契约，移除 `u_identity.invalidate_i` 上的原始 `flush_i`，新增 `flush_i(safe_flush)` 仅清在途响应与未完成 `loading_q`；运行期协作 `flush_i` 后已发布模型与 `generation` 完整保留，下一会话免重装直接通过 |
| **B-03** | **SoC 真 CDC/RDC 缺陷（高）** | `soc_debug_controller.v`、`udma_uart_top.sv`、`udma_spim_top.sv`、`udma_core.sv`、`jtag_diag_transport.v`、`kws_i2s_async_fifo.sv` | **`DONE（pulp_soc & FIFO49 CDC 0-Error 核签，VCST RDC 首通）`** | **2026-12-04 已彻底清零 CDC Error（`193 -> 12 -> 0`）**：修复 `udma_spim_top`（`u_clockgen` 与全部 `s_clk_spi` 域改接 `periph_rstn_i`）、`udma_core`（`i_clk_gate_per` 分域复位）、`udma_uart_top`（6 处源域寄存打拍消 `Ac_glitch03`）及 `W-CDC-04`/`W-FIFO-01..02`，SpyGlass `pulp_soc`（625 文件）与 `fifo49` 均为 **0 Errors**；VC SpyGlass RDC 首通确认 `rtl/kws/` 0 条 RDC 违规；整机 `Flash-P2`（455 B UART0）与 FIFO12+JTAG 全通 |
| **B-04** | **综合面积/时钟扇出膨胀（高）** | `rtl/kws/soc/kws_i2s_async_fifo.sv` | **`DONE（已修复验证）`** | **2026-12-03 已闭环**：重构为 `(* ram_style="block" *)` 同步读双口 RAM + 1-word FWFT 预取；Vivado OOC 实测 `RAMB36E1` +1（精准映射），**FF 59,427$\rightarrow$34,436（-42.1%）**，**LUT 65,055$\rightarrow$57,947（91.40%，落入 xc7a100t 容量内）**，**F7/F8 Mux 降 87%–91%**，**`i2s_clk` 扇出 25,141$\rightarrow$48（-99.81%）**，0 时序违例，12 组 FIFO 压力与全套回归 PASS |
| **B-05** | **代码覆盖率分母污染（中）** | `kws_stream_profile.svh`、`abi2_copy_engine.sv`、`abi2_kws_csr.sv` | **`DONE（已去污染并建 Waiver）`** | **2026-12-03 已闭环**：`kws_stream_profile.svh` 包裹 `pragma coverage off/on` 并建立 `kws_v3_codecov_waivers_20261203.json`；实测 `kws_npu_stream_top` 3.17%$\rightarrow$**100%**，`kws_soc_identity_csr` 1.26%$\rightarrow$**80.70%**，`kws_stream_ctrl` 55.11%$\rightarrow$**91.41%**，全 44 模块语句覆盖 **53.89%$\rightarrow$90.87%**（活跃 V3 模块 **93.07%**） |

---

## 5. 阶段性里程碑与最终 Sign-off 检查清单（Checklist）

本检查清单遵循**“先补齐验证组件与死角 Pattern $\rightarrow$ 再合流单一主线 SHA 收敛六维前仿指标（RTL Freeze）$\rightarrow$ 后推进静态清零、硬核替换与门级/物理签核”**的递进门禁纪律。任何勾选项必须具备独立仿真/工具报告、非零比对计数（`checks > 0`）、零未决事务（`pending == 0`）及源码/资产 SHA-256 绑定记录。

### M-A1：前仿真基础功能、单点特性与核心 RTL 缺陷修复基线（Foundation & Defect Fix Baseline）
- [x] V3 默认 `VB31/VP31`、`N32/M4`、`STR1-only` 69 算子与连续 Hamming FE 逐位回归通过（299 帧/199 条 logits 零差异）
- [x] I2S 49-bit 异步 FIFO 12 组跨频压力与消费端 `valid` 正反向变异通过（模块语句/分支/表达式覆盖率 100%）
- [x] SoC 合并版（SYS-I2S + PER 根门控 + 外设裁剪 + JTAG 仲裁修复）Questa 6 组真实 CPU 回归通过（9 会话、705 条记录）
- [x] Boot ROM 二阶段栈 16B 对齐修复与 84B 最小镜像 SPI Flash 冷启动 M1 通过
- [x] STR1 ABI 1.2 紧凑 16B 记录与 UART0 逐帧 CSV 12 组整机回归（分支 `0afa155`）及 23/23 功能 bin 通过
- [x] **[已收口 `d141908`]** SPI Flash 无 JTAG 自主冷启动完整 KWS 固件与模型（99.4 KB）端到端通过（F1–F3、Flash-P2）
- [x] **[已收口 `d141908`]** `PER` 根门控关闭下 CPU 唤醒开 UART0 发送、排空移位器后重关叶时钟恢复睡眠及 `CLOSING` 相位扫描通过（P1–P4、Flash-P2，6/6 专项 bin 命中）
- [x] **[并行 P1]** Questa 原生代码覆盖率（`-cover sbcef`）全 44 模块基线打通并完成逐模块未覆盖根因定位
- [x] **[并行 P3/P4]** STR1 子系统 4 组覆盖组 **90/90 bins 100% 命中** + `bind` SVA 库全绿及 `+SVA_NEG_TEST=1` 负向变异自检捕获通过
- [x] **[并行 P6]** 整机真实 CPU 输出活跃期（`records >= 1`）6 次动态变频 + 3 次环回绕 + 批量 IRQ16 回归通过，V3 12 项 `ERR_*` 错误码 VPlan 基础映射完成
- [x] **[已修复 2026-12-03]** 修复 **B-01**（`abi2_execute_fabric` / `abi2_cim_dense_engine` 同拍报错死锁）与 **B-02**（`flush_i` 模型状态对称保留），通过新旧 A/B 差分复现与回归验证
- [x] **[已验证 2026-12-03 `a3b2cd3`]** 修订 `VQ03` 固件为严格 32-bit 对齐访存（消除 `0x1C00FF9D` 子字写保护异常），JTAG fastboot 整机跑通静音恢复与跨批 10 帧确认（`go/178`、`stop/321`）
- [x] **[已验证 2026-12-04 `a7a9a61`]** 部署连续会话第 24 轮 `VQ04/PQ04` 模型及配套学习模板至 STR1 SoC（`abi2_kws_pulp_adapter` 白名单与成套校验），通过 XSim 229 条稀疏记录逐字节检查与 7 组真实 CV32E40P 整机回归（软件首词认对新集 284/330 = 86.1%、旧集 844/1,000 = 84.4%，单段 PCM 推理 SRAM 访问净降 4.56%）

### M-A2：验证平台/UVM 组件完备性与子系统深度边角 Pattern 闭环（TB/UVM Architecture & Subsystem Corner Gate）
- [x] **[TB/Scoreboard 数值闭环 2026-12-05]** 已为 `tb/v1/soc/str1_crv_cross_tb.sv` 的 `u_top` Gen1 与免重装 Gen2 正常会话（`16,600` 样本）补挂**独立逐帧 A8 Logits + `window_end` + `startup` 数值比对器**并全绿通过（同时升级 `cg_wrapper_multicross` 100% 命中）
- [x] **[UVM 组件树与 V3 接口对齐 2026-12-05]** 已在 `tb/v3/str1_uvm/` 完成面向生产 `rtl/kws/soc/abi2_kws_axi_top.sv`（`N32/M4`, `STR1 1.2`）的标准化 UVM 1.2 重构：严格分离 `uvm_component` 层次树与 `uvm_object` 数据，建成可复用 `kws_v3_str1_env`、`kws_v3_virtual_sequencer`、6 套 V3 接口 Agent（AXIL / L2 Reactive AXI4 + 16B Ring Extractor / CU + Reactive RM Slave / PER 4-Phase Gate / Async I2S / N32M4 CIM Macro）、Schema 自动生成的 `kws_v3_uvm_ral_pkg`（`hw_reset` / `bit_bash` / 有限孔 `SLVERR` 扫描通过）、`kws_v3_stream_ref_model` 与 `kws_v3_ring_scoreboard`（含负向变异精确捕获 `SB_REC_LOGIT`）
- [x] **[Pattern `SCN-SUB-01`：`kws_soc_resource_ctrl` 34 步全路径闭合 2026-12-05]** 由 `kws_v3_resource_race_test` + `kws_v3_corner_closure_tb`（Block 1）+ `kws_soc_resource_tb` 全部通过，覆盖 `CLAIM` no-op/`RELEASE` reclaim 竞态、`FLUSH (op=4)` 事件恢复与 `step_q=29` 硬件隔离态（`A_RC_ISOLATION_SILENT` 零违例），模块 FSM 状态 `33.33% -> 100.00% (3/3)`、FSM 跳转 `0% -> 83.33%`、分支 `71.24% -> 91.50%`、条件 `19.04% -> 63.09%`
- [x] **[Pattern `SCN-SUB-02`：会话启动窗口取消与首错保留闭合 2026-12-05]** 由 `kws_v3_fault_and_macro_test` + `kws_v3_corner_closure_tb`（Block 2）全通，覆盖 `kws_soc_pcm_session` 早期取消与 `0x43` 异常防错（FSM 状态 `69.23% -> 100.00%`）、`kws_soc_stream_session` 首错锁存（`ERR_PCM` 先行不被后续 `ABORT` 覆盖，语句 `76.66% -> 87.91%`，FSM `19/19 = 100%`）
- [x] **[Pattern `SCN-SUB-03`：N32/M4 计算核异常与算术/FE 极值闭合 2026-12-05]** 纳入 15 个既有 `abi2_*` 单元 TB + `kws_v3_cim_fabric_closure_tb` + `kws_v3_corner_closure_tb`（Block 3）+ `kws_v3_fault_and_macro_test`，实现 `abi2_program_preflight` / `abi2_param_program_reader` / `abi2_nfu_engine` / `abi2_shared_postop` 全部 FSM 状态 **100%**，`abi2_cim_dense_engine` 可达 FSM 状态 **27/27 = 100%**（含 4 个 `ST_ABORT_*` 与 `W-COV-04` `ST_EMIT_HI`），`kws_fe_log_frame` 条件 `5.55% -> 60.00%`、`kws_fe_power_mel` 条件 `21.21% -> 54.28%`
- [x] **[Pattern `SCN-SUB-04`：`B-04` 同步读 BRAM + FWFT 预取专属压力 2026-12-05]** `kws_v3_corner_closure_tb`（Block 4）+ 12 组 `kws_fifo_cdc_stress_tb` 矩阵（`ADDR_BITS=2/3/9 × SEED=1..4`）全通，覆盖空态穿透、持续背压单拍消费、`511<->512` 满边界抖动 + `seq[15:0]` 回绕与多相位异步复位撤离
- [x] **[Pattern `SCN-SUB-05`：静音门控 4,839 拍模板恢复在途并发异常 2026-12-05]** `kws_v3_quiet_mid_restore_test`（`QUIET_ENABLE=1` + `VQ04` 真实调度与模板）4/4 模式全绿：Mode 0 逐字节核对 55,360 样本 **229/229 稀疏记录**（`checks=3214, uvm_errors=0`）；Mode 1/2/3 在第 283 帧 4,839 拍原子恢复中途注入 `cu_abort_req_i`、`live flush_i`、`i2s_fault_i`，全部安全中止并免重装模型恢复出分

### M-A3：SoC 整机跨子系统正交组合与软硬协同场景闭环（Full-SoC Orthogonal Scenarios Gate）
- [ ] **[Pattern `SCN-SOC-01`：生产全形态“终极组合”端到端回归（`PARTIAL`）]** 统一源码（`409770c + VQ04`）已通过干净 `out_fullsoc_flash_p2_clean`（无 JTAG SPI Flash 99.4 KB 冷启动 + `PER CLOSED` 推理 + 按需唤醒 UART0 输出 455 B + 重关钟，`passed=True`），`a7a9a61` 已通过 7 项 `VQ04` JTAG 整机回归；待合并 R2 确认固件与 Flash 打包脚本，完成单一“Flash 冷启动 `VQ04` + PER 唤醒 UART 打印确认词 + 活跃变频”一体化整机跑通
- [x] **[Pattern `SCN-SOC-02`：非满批尾帧硬件超时整机 WFI 唤醒 2026-12-05]** 统一源码已通过干净 `out_fullsoc_timeout_tail_clean`（`PER CLOSED` + `10 ms` 硬件 `IRQ_TIMEOUT=7` + 尾批 `IRQ_TAIL=1` 唤醒 WFI CPU 排空 14 条记录，`passed=True`, `production_source_unchanged=True`）
- [x] **[Pattern `SCN-SOC-03`：Access Guard、总等待争用与 JTAG 诊断专项 2026-12-05]** 统一源码已通过 `SOC_AUX_ALL_PASS`（`soc_cpu_subword_guard_tb` 5,586 项检查 + `tb_jtag_diag` 85 项检查 + 12 组 FIFO）与 `out_fullsoc_recovery_buswait_r2`（`axi_wait_cycles=[435]`, `passed=True`）；后续整机发版阶段补充运行期异步 TCK 并发轮询
- [ ] **[Pattern `SCN-SOC-04`：Flash 启动异常与中断/满环整机边界（`PARTIAL`）]** 统一源码已通过干净 `out_fullsoc_recovery_buswait_r2`（非法描述符 `0x100` 恢复 + 满环 `ERR_RING_FULL 0x104` 两次恢复 + 4 次环回绕，`passed=True`）及 `d141908` F3 双次冷启动；尚待补测 SPI Flash 搬运半途异步硬复位（Mid-boot POR）与损坏镜像头兜底

### M-A4：前仿真六维客观完备性与 RTL Freeze 最终签核门禁（6-Dimension Pre-Silicon Closure & RTL Freeze Gate）
- [x] **[维度 1：VPlan 100% 追溯与最新 SHA 绑定 2026-12-05]** `tools/audit_kws_v3_vplan.py` 已升级并输出 `v3_vplan_traceability_20261205.json`，覆盖 10 大需求簇（含 UVM RAL、资源控制器、Flash 冷启动、PER/UART、VQ04 静音模板、Access Guard、JTAG CDC）与全部 12 项 `ERR_*` 错误码，**0 漏测、0 过期 SHA**
- [ ] **[维度 2：原生代码覆盖率（补齐 Toggle）与行级 Waiver 闭环（`PARTIAL`：71-UCDB 已大幅收敛）]**
  - 已全面升级 `+cover=sbceft`（开启 Toggle）并合并 71 个同源 UCDB（UVM + 32-Seed CRV + 2 定向补洞 + 25 既有单元/流式/SoC TB），应用 `W-COV-01/02/04`（`kws_v3_codecov_waivers_20261204.json`）后实测 45 活跃 DU：**可达 FSM States = `265/265 (100.00%，23/23 模块全满贯)`**、DU 视图总覆盖 **`80.07% (sbcef)` / `77.69% (sbceft)`**、Statements **`92.50%`**、Branches **`87.81%`**、Toggles **`63.43%`**（核心算术模块 `90%–99.86%`）；
  - **剩余缺口**：若签核要求总 Statement/Branch/Toggle 跨过 `98%/95%`，需对 64-bit AXI 高位地址（L2 区间 `[63:28]` 恒 0）、固定常量/ID 端口与 `abi2_execute_fabric` 遗留 COPY/finite 死路径签署细粒度行/信号级 Exclusion 并并入长流 UCDB
- [x] **[维度 3：子系统与整机多维 Cross 功能覆盖率 100% 闭合 2026-12-05]** 71-UCDB 合并实测全部 **8 组功能覆盖与多维 Cross 100.00% 命中**（`cx_fault_bp` 22/22、`cx_phase_term` 8/8、`cx_state_act_bp` 24/24、`cp_op` 8/8、`cx_op_wake` 8/8、`cx_ap_rw` 12/12、`cx_outc_bp_per` 36/36、`cp_rc_mode` 7/7，**0 未命中普通 bin、`illegal_bins = 0`**），叠加整机 23+6 bins 闭合
- [x] **[维度 4：Checker 独立性与负向变异 100% 捕获自证 2026-12-05]** `kws_v3_ring_scoreboard` 与 `str1_crv_cross_tb` 均采用独立冻结 Golden Oracle 且终态 `pending == 0`；UVM 负向自检 `kws_v3_sb_neg_selftest` 精准捕获 `SB_REC_LOGIT`，SVA 负向自检精准捕获 `A_WRITER_PRESSURE_IMPLIES_PUB`
- [x] **[维度 5：全回归 8 模块 SVA 100% 挂载 2026-12-05]** `kws_str1_sva_binds.sv` 已扩展至 8 大核心模块（新增 `abi2_execute_fabric` B-01 守恒、`kws_soc_resource_ctrl` step-29 隔离、`kws_soc_stream_session` `per_sleep_ok_o`），全部 71 次回归 100% 挂载零违例（Formal 证明 `tcdm_arbiter_2x1` / 小深度 FIFO 作为可选加分项保留）
- [ ] **[维度 6：模型锁定 + 主线单一 SHA 大合流 + $\ge$ 30 Seeds CRV 零 Bug 收敛（`PARTIAL`：32/32 Seeds 已达标）]**
  - [x] **32/32 随机种子 CRV 零 Bug 收敛（2026-12-05）**：`kws_v3_crv_seed_test`（`sv_seed = 1037..2184`，192 个并发会话 + 32 次逐字节 Golden Anchor）**32/32 全部 `pending=0 uvm_errors=0`，0 新 RTL Bug、0 SVA 违例**；
  - [ ] 待拍板冻结最终生产模型（当前 `VQ04` 新集 86.1% / 旧集 84.4%）、完成 `codex/kws-v3-uvm-signoff-r1` 与最终 `VQ04` 固件/Flash 打包的单一主线提交并打上 `RTL-Freeze` 标签

### M-B：静态检查签核门禁（Lint / CDC / RDC Static Sign-off Gate）
- [x] **[并行 P2]** 完成合并裁剪版 `pulp_soc` 与 49-bit FIFO 最新 SpyGlass CDC 扫描，确认原 NPU/I2S 内部数据跨域清零并导出 193 条全芯片待清零清单
- [x] **[已修复 2026-12-03]** 完成 **B-03** 核心 3 处 CDC/RDC RTL 修复（`kws_i2s_async_fifo` `Ac_unsync02` 清零、`pulp_soc` Error `193 -> 116`，`-39.9%`，`tb_jtag_diag` 85 项检查通过）
- [x] **[已清零 2026-12-04 | `pulp_soc` & `fifo49` SpyGlass CDC 0-Error 核签]** 完成剩余 QSPI（`udma_spim_top` 全 `s_clk_spi` 域）、`udma_core`（`i_clk_gate_per`）跨复位域修复与 UART 6 处源域寄存打拍，修正 `W-CDC-04` 与 `W-FIFO-01/02`，SpyGlass `pulp_soc`（625 文件）与 `kws_i2s_async_fifo` 均达成 **`cdc_verify_struct` = 0 Errors（`193 -> 12 -> 0`）**；洁净快照整机 `Flash-P2`（455 B UART0）与 FIFO12+JTAG 全通；并首次跑通 **VC SpyGlass RDC + Lint**（确认 `rtl/kws/` 0 条 RDC 错误）
- [ ] **[RTL Lint 清零]** 在冻结 RTL 快照上完成全芯片综合前 RTL Lint 扫描（零 Latch 推断、零组合逻辑环、零多驱动冲突、零未对齐位宽截断高危 Error；已获 VCST Lint 基线，待按模块收口）
- [ ] **[全芯片顶层 VC SpyGlass RDC 最终签核]** 将静态检查顶层从 `pulp_soc` 提升至包含 `pulpissimo`、`soc_clk_rst_gen`、FLL 与 IO Padframe 的**全芯片顶层**，收口 `pulp_soc` 外设/集群桥 10 簇 `RDC_CORRUPT_OBSERVED` 复位序约束（`set_reset_order`），完成全芯片 Lint + CDC + RDC **0 未豁免 Error、0 高危 Warning** 签核归档

### M-C：硬核替换、DFT 与门级网表后仿签核门禁（Hard IP / DFT / GLS Sign-off Gate）
- [x] **[并行 P5]** `abi2_kws_axi_top` 多时钟 XDC 建立（25 MHz `WNS = +20.122 ns`、`WHS = +0.168 ns`），纯引脚无探针/无 `force` 门级测试台 `str1_pin_only_gls_tb` 跑通首轮短样本 **Zero-delay GLS**（`samples=320`，11,446 项检查零 X 态传播）
- [x] **[已优化 2026-12-03 B-04]** 将 `kws_i2s_async_fifo` `512×49b` 重构为同步读 RAM + 1-word FWFT 预取，Vivado 实测 FF 降 24,991（`-42.1%`）、LUT 降至 57,947（`-10.9%`）、`i2s_clk` 扇出由 `25,141` 骤降至 `48`（`-99.81%`），12 组跨频压力全通过
- [ ] **[`B-04` 新网表真实出分长流 Zero-delay GLS]** 基于合流冻结及 `B-04` 修复后的最新 `abi2_kws_axi_top` 综合门级网表，运行 `str1_pin_only_gls_tb` 且 **`+SAMPLES>=16500`（跨越 `n=100` 首帧门槛，实际触发 L2 紧凑环写出与 IRQ）**，并覆盖开启 VQ 静音模板 4,839 拍恢复的门级网表比对，确保 `published >= 1` 且门级 A8 Logits 与 Golden 100% 逐位一致、全引脚零 X 态
- [ ] **[未初始化 SRAM / 寄存器 X-态传播门级免疫验证]** 在门级后仿中开启存储器上电随机/全 `X` 初态（模拟真实硅片 SRAM 上电未知态），验证模型装载覆盖检查、FE 环形缓冲预热、因果状态 RAM 初始化及 `B-04` FIFO 预取路径绝不向控制面、AXI 总线或最终有效输出传播 `X` 态
- [ ] **[实体硬核视图全量替换与 Boot ROM 固化]** 完成实体 `N32/M4` Analog-CIM Macro 数字/时序行为视图、Foundry SRAM/ROM Compiler 宏单元（含 L2 分 Bank SRAM 与 NPU 状态/权重 SRAM）、真实 FLL 与 IO Pad 替换（消除当前 47 条 Pad 三态转换 Critical Warning），重生成生产 Boot ROM 硬核编码并通过等价性检查（LEC Formality/Conformal 100% 通过）
- [ ] **[DFT 插入与测试模式后仿]** 完成全芯片 Scan 链插入、SRAM MBIST、CIM Macro BIST/测试旁路接口与 JTAG IEEE 1149.1 边界扫描集成；跑通 ATPG Scan Shift/Capture 门级仿真、MBIST 全 Bank 测试及功能模式隔离验证（DFT 信号绑死功能态下复跑 KWS 门级主链路 PASS）
- [ ] **[全芯片 P&R 后多工艺角 SDF 时序后仿（Timing GLS）]** 基于布局布线（P&R）提取的寄生参数与反标 SDF，在 **Setup 最差角（SS / Low-V / High-T）** 与 **Hold 最差角（FF / High-V / Low-T）** 下跑通全芯片 SPI Flash 冷启动 + I2S 连续流推理 + PER 门控唤醒 UART0 输出 + 异步跨时钟域（开启同步器 `$setuphold` notifier 豁免核对）时序后仿，**0 时序违例、0 X 态锁死、逐字节结果与 RTL 完全一致**

### M-D：物理时序、门级功耗签核与系统/板级产品最终验收门禁（STA / Power / System Sign-off Gate）
- [ ] **[全芯片目标工艺 MMMC STA 签核]** 在目标工艺全模式（Functional / Scan Shift / Scan Capture / MBIST / JTAG）$\times$ 全工艺角（SS/TT/FF 多温多压及 OCV/POCV）下完成 PrimeTime / Tempus 静态时序签核：全部同步路径 `WNS >= 0`、`TNS = 0`、`WHS >= 0`、`THS = 0`，全部 `max_transition / max_capacitance / max_fanout` 与时钟门控 `clock_gating_setup/hold` 零违例，跨时钟域约束（`set_clock_groups` / `set_max_delay -datapath_only`）经逐条审计无过约束掩盖真同步路径
- [ ] **[门级网表真实音频负载 SAIF 物理功耗签核]** 使用 P&R 网表与真实音频激励导出门级翻转率文件（SAIF/VCD），分别在**① 纯静音门控休眠态（`PER CLOSED` + `QG_SLEEP` + `CPU WFI`）**、**② 背景噪声抗误唤醒态**、**③ 连续关键词唤醒 + UART 上报活跃态**三类典型工况下完成 PrimePower / Voltus 功耗签核，输出包含 `CIM Macro + SRAM + FE + NPU Logic + CPU/L2 + Clock Tree + IO` 的分模块动态功耗与静态漏电（mW / µW）正式账本，达成目标功耗指标
- [ ] **[连续流产品级唤醒算法与声学鲁棒性终验]** 在严格隔离的大规模多说话人连续对话盲测集与真实信噪比（SNR `20 dB / 10 dB / 5 dB`、混响、OOV 近似发音干扰词）条件下，锁定最终整数模型与 C 确认固件的**首词按时正确率、漏报率（FRR）、每小时误唤醒率（FAR/h）及词尾响应延迟（P50 / P95 / Max）**全部达到产品立项规格
- [ ] **[FPGA 原型板物理硬件长时烤机验收]** 完成 L2 SRAM 与 NPU 存储的 FPGA BRAM 封装映射及全芯片 Bitstream 时序闭合，在目标 FPGA 开发板上连接**真实物理 I2S MEMS 麦克风 + 外部物理 SPI Flash（无 JTAG 独立上电冷启动）+ 物理 UART 串口终端**，完成连续 $\ge 24$ 小时真实声学环境长流稳定性烤机（零死机、零环溢出挂死、唤醒事件与离线整数参考一致）
- [ ] **[最终 Tape-out / Release 归档与可恢复演练]** 生成唯一绑定源码 Commit/Tag、网表、GDS/DEF、SDF、Boot ROM、生产固件 ELF/SREC、模型镜像、VPlan、UCDB、SpyGlass/STA/Power 报告的 SHA-256 总清单（`manifest.json`），在全新洁净目录通过独立恢复与复验脚本验证 100% 字节级可重现

