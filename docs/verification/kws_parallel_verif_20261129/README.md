# KWS V3 并行验证推进实测报告（P1–P6）与新发现问题账本

日期：2026-11-29  
隔离分支 / 工作区：`codex/kws-parallel-verif-r1`（基于 `0afa15568736eec1506b61ce3c9ea3dc24f5f4fa`）  
服务器执行目录：`/home/xxypro/xyxue/Members/srpeng/kws_parallel_verif_20261129_r1`（LSF `asicskl33`，Questa Sim-64 `2021.4_2`，SpyGlass `X-2025.06-SP2`）  
本地综合工具：Vivado `2021.1`（`xc7a100tcsg324-1` OOC 综合及功能网表导出）

---

## 1. 六项并行任务完成情况概览

1. **P1（Questa 原生代码覆盖率 `-cover sbcef` 破冰与逐模块审计）**：已完成。首次获取 `rtl/kws/` 全部 44 个生产设计单元的 Statement / Branch / Condition / Expression / FSM 覆盖率（`per_du_codecov.txt`），定位出拉低总分母的三大结构性原因（头文件函数重复统计、V3 无 `COPY` 算子的死引擎、CSR 残留有限模式死逻辑）。
2. **P2（合并裁剪后 `pulp_soc` 与 49-bit FIFO 静态 CDC/RDC 检查）**：已完成。在 `0afa155` 最新源码上运行 SpyGlass，确认原 NPU/I2S 及已裁剪外设跨域错误归零，但首次检出 V4 合并引入的 JTAG 诊断子系统（`jtag_diag_transport.v`、`soc_debug_controller.v`）及 UART 跨复位域等 **193 条 Error / 143 条 Warning**（`../kws_merged_soc_cdc_audit_20261129.json`）。
3. **P3（STR1 子系统多维 `cross` 功能覆盖与并发异常 CRV）**：已完成。`str1_crv_cross_tb` 全部 **90/90 个覆盖点与多维交叉 bin 100.00% 命中**，完成 **34,758 项检查**、**73 次 PER 门控唤醒**（`crv_cross_cvg_pass.txt`）。
4. **P4（非侵入式 `bind` SVA 协议断言库与负向自检）**：已完成。`kws_str1_sva_binds.sv` 绑定 `writer`、`axi_transfer`、`ctrl_master`、`i2s_async_fifo`、`quiet_frame_gate` 共 5 大模块；全量回归零违例，且 `+SVA_NEG_TEST=1` 负向变异准确触发 `SVA_FAIL A_WRITER_PRESSURE_IMPLIES_PUB`。
5. **P5（多时钟 SDC/XDC、综合检查与纯引脚级零延时门级后仿 Zero-delay GLS）**：已完成。`abi2_kws_axi_top` OOC 综合 0 锁存器、0 组合环，`sys_clk`（25 MHz）`WNS = +20.122 ns`、`WHS = +0.168 ns`；导出 65,055 LUT / 59,427 FF / 28.5 BRAM36 / 95 DSP48E1 功能网表并在 Questa 64-bit 上通过无探针/无 `force` 的 **Zero-delay GLS**（`PIN_ONLY_GLS_PASS samples=320 checks=11446`，零 X 态传播）。
6. **P6（整机真实 CPU 输出活跃期动态变频 + V3 机器可核验 VPlan）**：已完成。24,000 样本真实 `CV32E40P` + C 固件整机在 `n >= 100` 结果活跃发布期（`records = 10, 20, 30`）完成 **6 次异步频点切换**（`16.0 / 10.5 / 13.5 / 12.288 MHz`）、**3 次物理环回绕**与 **5 次批量 IRQ16 + WFI 唤醒**，49 条紧凑记录全部逐位通过（`p6_active_cdc_report.json`）；12 个 `ERR_*` 错误码 100% 建立 VPlan 映射（`../kws_v3_vplan_traceability_20261129.json`）。

---

## 2. 推进过程中发现的 5 项具体设计缺陷 / 风险与工具阻碍

1. **[RTL 死锁缺陷] `rtl/kws/compute/abi2_execute_fabric.sv:817-825` — `macro_err_valid_i` 与 `macro_cim_en_o` / `macro_global_rw_en_o` 同拍竞争导致永久死锁**
   - **现象与根因**：在 `p_outstanding` 时序块中，`if (macro_cim_en_o) macro_compute_outstanding_q <= 1'b1;` 写在 `if (macro_acc_valid_i || macro_err_valid_i) macro_compute_outstanding_q <= 1'b0;` **之后**，且未用 `macro_compute_ready_i` 与 `!macro_err_valid_i` 限定。当 `abi2_cim_dense_engine` 处于 `ST_COMPUTE_ISSUE`（`macro_cim_en_o == 1`，尤其在 `macro_compute_ready_i == 0` 尚未被 Macro 接收时）同拍收到单拍 `macro_err_valid_i` 脉冲时，引擎直接跳转 `ST_COMPLETE` 不再发起计算，而 `abi2_execute_fabric` 因后句覆盖前句将 `macro_compute_outstanding_q` 置为 `1'b1` 永不归零，导致 `ST_DRAIN` 等待 `resources_quiet_c` 永久死锁。`macro_program_outstanding_q` 同理。
2. **[RTL 状态不一致] `rtl/kws/soc/abi2_kws_axi_top.sv:679,732` — 运行期 `flush_i` 对模型有效性的非对称清除**
   - **现象与根因**：`u_csr` 与 `u_core` 接收 `safe_flush = flush_i && cu_idle_o`（运行期协作式 `flush_i` 期间保留已装载权重与 `MODEL_VALID = 1`），但 `u_identity`（`kws_soc_identity_csr`）的 `invalidate_i` 直接接入了未门控的原始 `flush_i`。实测运行期触发 `flush_i` 协作取消当前会话后，权重仍在、`u_csr` 仍报有效，但 `published` 已被清零，后续任务直接返回 `ERR_IDENTITY (0x103)`，必须整套重走模型装载发布流程。
3. **[SoC 真实 CDC/RDC 缺陷] V4 合并引入的 JTAG 诊断模块与 UART 存在跨域异步复位释放与同步器前组合门控**
   - `soc_debug_controller.v:239`：在 `soc_clk_i` 时钟域直接使用未经 `soc_clk_i` 同步释放的 `jtag_trst_ni` 异步复位 `init_req_sync` 与 `init_ack`（`Reset_sync02`），`TRST` 撤离瞬间存在亚稳态触发 `init_active` 误清控制器的风险。
   - `udma_uart_top.sv`（`sync.sv:28`）：`per_clk_i` 域的 UART TX/RX CDC FIFO 同步器使用了仅同步于 `soc_clk_i` 的 `soc_rstn_synced_i` 复位（`Reset_sync02`）。
   - `jtag_diag_transport.v:216` 与 `kws_i2s_async_fifo.sv:39,49`：在两级同步器首级寄存器 `D` 端引入同步清零组合逻辑（`Sync reset used in multi-flop synchronizer`），阻碍标准 `SYNC2` 硬核映射与静态签核。
4. **[综合面积/功耗膨胀缺陷] `rtl/kws/soc/kws_i2s_async_fifo.sv:15,32` — `512 × 49-bit` 组合异步读导致无法推断 SRAM/BRAM**
   - **现象与根因**：`assign dst_data_o = mem[rbin[ADDR_BITS-1:0]];` 采用零延迟组合读且未加存储属性。Vivado 综合报告证实该数组退化为 **25,088 个触发器（`i2s_clk` 扇出高达 25,141）+ 约 3.5 万个多路选择 LUT6**，使 `abi2_kws_axi_top` 总 LUT 从 ~2.5 万暴增至 **65,055**（超出 Artix-7 100T 容量 `102.61%`），同时显著推高 `i2s_clk` 时钟树动态功耗与门级仿真耗时。
5. **[覆盖率分母污染与死逻辑] 头文件函数重复计入 + V3 残留有限模式死代码**
   - 核心流式模块实际语句/状态机覆盖率已达 **88%–100%**（如 `kws_i2s_async_fifo` 100%、`kws_soc_descriptor_decode` 100%、`kws_stream_result_writer` 98.78%、`kws_quiet_frame_gate` 98.73%、几乎全部活跃 FSM 状态 100%），但总体语句覆盖率被三项结构性因素拉低至 `53.89%`：① `kws_soc_identity_csr` 与 `kws_npu_stream_top` 包含 `kws_stream_vb31_schedule.svh` 产生逾 **6,490 条未调用函数语句**；② V3 网络无 `COPY` 算子使 `abi2_copy_engine` 成为不可达死引擎（分支仅 `19.04%`）；③ `abi2_kws_csr` 保留了被绑零的旧有限任务逻辑（分支仅 `37.50%`）。
   - 工具层面：SpyGlass `X-2025.06-SP2` 已弃用旧 `clock-reset` 下的 `cdc_reset_integrity` 目标，正式全芯片 RDC 签核需切换至 `VC SpyGlass RDC`。
