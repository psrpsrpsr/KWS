# 并行验证推进 R1：Questa 代码/交叉覆盖、合并态 CDC 审计、活跃期变频与零延时门级后仿

- **版本标识**：`kws-parallel-verif-r1-20261129`
- **分支**：`codex/kws-parallel-verif-r1`（基于 `0afa15568736eec1506b61ce3c9ea3dc24f5f4fa`）
- **生产 RTL 修改**：**零修改**（严格遵守验证独立性原则，仅新增测试台、`bind` SVA、综合约束、自动化运行器与审计报告；所有发现的生产 RTL 缺陷均原样记录待评审修复）。

## 1. 本轮实际执行的验证与关键指标

1. **Questa 2021.4_2 原生代码覆盖率（`-cover sbcef`）与多维交叉覆盖率（P1 + P3 + P4）**
   - 仅对 `rtl/kws/` 44 个生产设计单元开启 `+cover=sbcef`，运行 9 组基线定向/压力测试、1 组 SVA 负向变异自检（准确命中 `SVA_FAIL A_WRITER_PRESSURE_IMPLIES_PUB`）及新增 `str1_crv_cross_tb`。
   - `str1_crv_cross_tb` 通过 **34,758 项检查**、**73 次 `PER` 唤醒**，4 个 covergroup 共 **90/90 个功能及多维 `cross` bins 100.00% 命中**（覆盖 `writer` 11 类故障 $\times$ 背压、4 阶段 $\times$ 取消、`quiet_frame_gate` 4 状态 $\times$ 3 活动度 $\times$ 背压高频抖动、`abi2_kws_axi_top` 模型热重载 Gen 1$\rightarrow$2$\rightarrow$3、损坏发布拒绝、Macro 硬件错、I2S 故障、运行期 `flush_i`）。
   - 核心活跃模块代码覆盖率：`kws_i2s_async_fifo` 100%、`kws_pcm_format_adapter` 100%、`kws_soc_descriptor_decode` 100%、`kws_stream_result_writer` 语句 98.78% / FSM 100%、`kws_quiet_frame_gate` 语句 98.73% / 分支 95.55%、`abi2_kws_axi_top` 语句 89.74% / FSM 100%、`kws_soc_stream_session` FSM 100%。定位出总分母（语句 53.89%）被 `kws_stream_profile.svh` 重复包含的 ~6,490 条未调用函数、`abi2_copy_engine` 零算子死引擎及 `abi2_kws_csr` 旧有限模式逻辑稀释。
2. **合并后 `pulp_soc` 与 49-bit FIFO SpyGlass 静态 CDC 检查（P2）**
   - 49-bit `kws_i2s_async_fifo` 独立 `cdc_verify_struct` / `cdc_verify` 为 6 条已知结构项。
   - 首次在合并外设裁剪、SYS-I2S、PER 根门控、STR1 1.2 后的 `pulp_soc` 上完成 `cdc_verify_struct`：原 NPU/I2S 跨域报错全部消除为 **0**，但新暴露出 V4 JTAG 诊断合并引入的 **193 Error / 143 Warning**（其中 `jtag_diag_transport.v` 107 条、`soc_debug_controller.v` 23 条、`soc_access_guard.v` 11 条、`soc_resource_mgr.v` 10 条、`udma_uart_top.sv` 6 条 + 2 条 `Reset_sync02`）。
3. **Vivado OOC 综合时序/面积审计与 Questa 64-bit 零延时门级后仿（P5）**
   - `abi2_kws_axi_top` 在 `constraints/kws_axi_top_signoff.xdc`（25 MHz `sys_clk` + 12.288 MHz 异步 `i2s_clk`）下综合通过：0 latch、0 组合环，`WNS = +20.122 ns`、`WHS = +0.168 ns`（87,359 端点零违例）。
   - 发现 `kws_i2s_async_fifo` 组合读导致 `512×49b` 数组退化为 25,088 个触发器与 ~3.5 万 LUT6。
   - 纯引脚级无 `force`/无内部探针测试台 `str1_pin_only_gls_tb` 在门级网表 `abi2_kws_axi_top_funcsim.v` + `glbl` 上通过 **Zero-delay GLS**（`PIN_ONLY_GLS_PASS samples=320 published=0 checks=11446`，零 X 态传播）。
4. **整机真实 CPU 输出活跃期动态变频回归与机器可读 VPlan（P6）**
   - 修复旧变频测试仅在首帧输出前（`<420 ms`）切钟的盲区，在 `records >= 1`（`1.21 s`–`1.44 s`）输出活跃期执行 6 次时钟切换（`16.0 / 10.5 / 13.5 / 12.288 MHz`），跨 16 槽环 3 次回绕与 5 次批量 IRQ16 + WFI，49 条记录全通过。
   - `tools/audit_kws_v3_vplan.py` 核验 8 大 V3 需求簇与全部 12 个 `ERR_*` 错误码闭环。

## 2. 限制说明

- 本轮门级后仿为功能网表零延时 GLS（320 样本单帧推理与引脚 X 态门禁），尚未包含目标 ASIC 工艺库硬核（实体 CIM Macro / Foundry SRAM）及带反标 SDF 的多工艺角时序后仿。
- 所发现的 5 项 RTL / CDC / 综合问题均尚未修改生产 RTL，待用户确认修复策略后单独建立修复版本。
