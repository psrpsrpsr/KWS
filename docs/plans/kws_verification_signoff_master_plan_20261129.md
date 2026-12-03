# KWS V3 NPU IP 与 PULPissimo SoC 验证推进与 Sign-off 总控计划

更新日期：2026-12-03（已完成 `B-01`/`B-02`、`B-03` CDC/RDC 核心缺陷与 `B-04` I2S FIFO BRAM/SRAM 化修复与全量验证，同步纳入 `d141908` 与 `5a31494` 最新进展）  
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
| **B-03** | **SoC 真 CDC/RDC 缺陷（高）** | `soc_debug_controller.v`、`udma_uart_top.sv`、`jtag_diag_transport.v`、`kws_i2s_async_fifo.sv` | **`PARTIAL（核心真缺陷已修复，剩余 116 条待约束/Waiver）`** | **2026-12-03 已完成 3 处核心 RTL 修复**（分支 `codex/kws-b03-b04-cdc-fifo-r1`）：`kws_i2s_async_fifo` `Ac_unsync02` **4$\rightarrow$0**（全部识别为 `Ac_sync02`）；`pulp_soc` 总 Error **193$\rightarrow$116（-39.9%）**，`jtag_diag_transport` **107$\rightarrow$30（-72.0%）**，UART TX FIFO `Reset_sync02` 清零；Questa `tb_jtag_diag`（85 checks）与 12 组 FIFO 压力全通；剩余 116 条主要为 JTAG 握手约束/Waiver 及 `s_uart_rx_clean_fifo`、`qspi` 旧路径 |
| **B-04** | **综合面积/时钟扇出膨胀（高）** | `rtl/kws/soc/kws_i2s_async_fifo.sv` | **`DONE（已修复验证）`** | **2026-12-03 已闭环**：重构为 `(* ram_style="block" *)` 同步读双口 RAM + 1-word FWFT 预取；Vivado OOC 实测 `RAMB36E1` +1（精准映射），**FF 59,427$\rightarrow$34,436（-42.1%）**，**LUT 65,055$\rightarrow$57,947（91.40%，落入 xc7a100t 容量内）**，**F7/F8 Mux 降 87%–91%**，**`i2s_clk` 扇出 25,141$\rightarrow$48（-99.81%）**，0 时序违例，12 组 FIFO 压力与全套回归 PASS |
| **B-05** | **代码覆盖率分母污染（中）** | `kws_stream_profile.svh`、`abi2_copy_engine.sv`、`abi2_kws_csr.sv` | `OPEN` | 大调度函数表被 `kws_soc_identity_csr` 等包含引入 ~6,490 条未调用函数语句，叠加 V3 无 `COPY` 算子死引擎与绑零有限 CSR；待拆分常量头文件并建立正式 Waiver |

---

## 5. 阶段性里程碑与最终 Sign-off 检查清单（Checklist）

### M-A：前仿真功能与覆盖率冻结门禁（RTL Freeze Gate）
- [x] V3 默认 `VB31/VP31`、`N32/M4`、`STR1-only` 69 算子与连续 Hamming FE 逐位回归通过
- [x] I2S 49-bit 异步 FIFO 12 组跨频压力与消费端 `valid` 正反向变异通过（代码覆盖率 100%）
- [x] SoC 合并版（SYS-I2S + PER 根门控 + 外设裁剪 + JTAG 仲裁修复）Questa 6 组真实 CPU 回归通过
- [x] Boot ROM 二阶段栈对齐修复与 84B 最小镜像 SPI Flash 冷启动 M1 通过
- [x] STR1 ABI 1.2 紧凑 16B 记录与 UART0 逐帧 CSV 12 组整机回归（分支 `0afa155`）通过
- [x] **[已收口 `d141908`]** SPI Flash 无 JTAG 自主冷启动完整 KWS 固件与模型（99.4 KB）端到端通过（F1–F3、Flash-P2）
- [x] **[已收口 `d141908`]** `PER` 根门控关闭下 CPU 唤醒开 UART0 发送、排空移位器后重关叶时钟恢复睡眠及 `CLOSING` 相位扫描通过（P1–P4、Flash-P2）
- [x] **[并行 P1]** Questa 原生代码覆盖率（`-cover sbcef`）全 44 模块基线打通并完成逐模块未覆盖根因定位
- [x] **[并行 P3/P4]** STR1 子系统 4 组多维 `cross` 覆盖组 **90/90 bins 100% 命中** + `bind` SVA 库全绿及负向变异自检通过
- [x] **[并行 P6]** 整机真实 CPU 输出活跃期（`records >= 1`）6 次动态变频 + 3 次环回绕 + 批量 IRQ16 回归通过，V3 12 项错误码 VPlan 对齐完成
- [x] **[已修复 2026-12-03]** 修复 **B-01**（`abi2_execute_fabric` / `abi2_cim_dense_engine` 同拍报错死锁）与 **B-02**（`flush_i` 模型状态对称保留），通过新旧差分证明与全套回归（总覆盖升至 61.13%）
- [ ] 收口 **B-05**（头文件常量拆分与 V3 死逻辑 Waiver），使有效生产代码覆盖率收敛至 $\ge 98\%$
- [ ] 锁定最终 KWS + 静音检测生产候选模型（当前 `5a31494` 独立集首词正确率 84.50%）并导出认证整数资产
- [ ] **主线大合流门禁**：合并 `d141908` + `codex/kws-parallel-verif-r1`（含 `B-01/B-02` 及后续 `B-03/B-04` 修复）+ 最终模型后，在**单一源码/ROM/固件/模型 SHA** 下全套单元 + 子系统 + 整机回归一次性 100% PASS

### M-B：静态检查签核门禁（Static Sign-off Gate）
- [x] **[并行 P2]** 完成合并裁剪版 `pulp_soc` 与 49-bit FIFO 最新 SpyGlass CDC 扫描，确认 NPU/I2S 内部跨域清零并导出 193 条全芯片待清零清单
- [x] **[已修复 2026-12-03]** 完成 **B-03** 核心 3 处 CDC/RDC RTL 修复（`kws_i2s_async_fifo` `Ac_unsync02` 清零、`pulp_soc` 193$\rightarrow$116 条，-39.9%，`tb_jtag_diag` 通过）
- [ ] 补齐剩余 116 条 JTAG 静态握手约束/Waiver 及 `s_uart_rx_clean_fifo` / `qspi` 旧路径，并切换 **VC SpyGlass RDC** 完成全顶层 Lint + CDC + RDC 零未豁免错误

### M-C：硬核、网表后仿与物理/系统最终签核门禁（Tape-out / System Sign-off Gate）
- [x] **[并行 P5]** `abi2_kws_axi_top` 多时钟 XDC 建立（25 MHz `WNS = +20.122 ns`、`WHS = +0.168 ns`），纯引脚无探针/无 `force` 门级测试台跑通首轮 **Zero-delay GLS**（11,446 项检查零 X 态传播）
- [x] **[已优化 2026-12-03 B-04]** 将 `kws_i2s_async_fifo` `512×49b` 重构为同步读 RAM + FWFT 预取，Vivado 实测 FF 降 24,991（-42.1%）、LUT 降至 57,947（-10.9%）、`i2s_clk` 扇出由 25,141 骤降至 48（-99.81%），12 组跨频压力全通过
- [ ] 真实 N32/M4 Analog-CIM Macro、Foundry SRAM/ROM、FLL 与 IO Pad 硬核视图替换集成通过，Boot ROM 源码重生成闭环
- [ ] DFT（Scan / MBIST / JTAG 边界扫描）插入与模式验证通过
- [ ] 全芯片综合网表长流 Zero-delay GLS（`>=16,500` 样本出分比对）与 P&R 网表多工艺角 SDF Timing GLS 全部通过
- [ ] 目标工艺 MMMC STA 全部时序路径闭合，门级真实音频负载 SAIF 动态/静态功耗签核完成
- [ ] 连续流产品级唤醒指标（FAR/h、FRR、延迟）达标，FPGA 原型板（真实麦克风 + SPI Flash + 物理 UART）实测通过
