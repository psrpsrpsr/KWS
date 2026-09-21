# KWS-NPU ABI2/W8A8 阶段进展汇报

汇报日期：2026-09-15。范围：当前工作区 ABI2/W8A8 RTL（优化至阶段 5T）、历史真实语音回归、UVM W1/W2a。本文汇总已有验证证据，本次文档整理没有重新运行仿真或 STA。

## 一、总体结论

目前已经完成从 NPU 核心功能跑通，到关键 RTL 路径重构，再到 UVM 基础环境及任务检查框架的建设。历史 100 条真实语音测试中，RTL 功能通过率为 **100%**，该样本集的分类准确率为 **97%**。NFU 的主要 setup 长路径已在当前 OOC 条件下消除，shared post-op 的最差 setup 裕量由 −30.997 ns 改善至 −4.547 ns，但整体时序尚未收敛。UVM 已完成总线验证组件、真实基础 CSR 验证及 W2a 配置快照/任务账本验证；下一步重点是从真实 AXI 顶层跑通一个完整数值任务，再扩展连续任务和异常恢复回归。

需要明确：**历史语音通过、最新 RTL 定向回归通过、UVM 组件测试通过，是三组不同层级和版本的证据，不能合并表述为“最新版 NPU 已通过 UVM 的 100 条语音验证”。**

## 二、设计背景与当前实现范围

本设计面向 BCResNet-1 关键词识别，采用 descriptor 驱动的 Macro-CIM 与数字 NFU 协同架构。当前完整网络映射为 69 个算子，其中 19 个 dense 算子由 Macro-CIM 执行，其余 50 个由 NFU 执行，不使用数字 dense fallback 替代 CIM 路径。

已实现的主链路包括模型/程序装载与发布、任务预检查、算子调度、CIM/NFU 执行、activation SPAD、shared post-op、算子退休与任务完成。对外采用 AXI-Lite 配置、64-bit AXI DMA 传输 tensor；输出写响应与 core completion 汇合后，才向软件报告完成/IRQ。

每个样本输入为 4,040 个 A8 值，输出为 12 个 A8 logits，总线输出另带 4 字节 padding。Macro 验证使用 pin-level 行为模型，并不代表实际 Macro 电路已完成验证。

## 三、真实语音测试：通过率与准确率

证据日期：2026-09-09；工具：XSim 2021.1；层级：core-only、output-only 真实语音回归。

| 指标 | 结果 | 含义 |
|---|---:|---|
| RTL 样本功能通过率 | **100/100，100%** | 每个样本的输出及任务/协议检查均符合参考 |
| logits 字节位精确一致率 | **1,200/1,200，100%** | 100 个样本 × 12 个 logits，逐字节匹配独立整数参考 |
| 模型 top-1 分类准确率 | **97/100，97%** | 预测类别与真实标签一致；仅代表该 100 样本集合 |
| 执行方式 | 两批，每批 50 个任务 | 每批内部不 reset/flush、不重新装载模型、不重复 COMMIT |

3 个分类错误样本的 RTL logits 仍全部与 golden 一致，因此属于模型预测错误，不是 RTL 计算错误。输入由真实 WAV 经前端生成，并核对输入、模型及 fixture 来源；参考 logits 由独立 packed integer reference 重新计算。

除 logits 外，还检查输出两拍的 KEEP/LAST、padding、job ID、69 个算子退休、19 次 CIM/50 次 NFU 调度、barrier、SPAD role swap 及完成应答。

证据边界：

- 这是历史 RTL 的 core 回归，不是当前 5T RTL 的 100 条复验，也不是 AXI/UVM 完整任务测试。
- 两批各 50 条不等于 100 条完全无间断连续运行。
- 97% 不能外推为完整语音数据集的准确率。

原始说明：[100 条真实语音测试报告](abi2_rtl_logits_100_test_report.md)。

## 四、RTL 结构与时序改进

### 4.1 评估口径

STA 使用 Vivado 2021.1、`xc7a100tcsg324-1`、模块级 OOC 综合后分析，时钟周期为 10 ns，即 100 MHz 分析目标。这里不是“运行 100M 个 cycle”的测试，也不是以 FPGA 上板为目标，而是借用综合与时序报告识别结构风险。

WNS 为最差 setup 裕量，负值表示存在 setup 违例。NFU 与 post-op 是不同 OOC 顶层，必须分开比较。以下 FPGA LUT/FF/BRAM 数量不能换算为 ASIC 面积；结果也不是全芯片 post-route 或 ASIC STA 签核。本轮优化没有依靠 MCP/false-path 放宽功能路径约束。

### 4.2 NFU：缓存、地址和累加控制逐步拆分

| 阶段 | 核心改进 | NFU 最差 setup 裕量 |
|---|---|---:|
| 原始结构 | 动态权重访问、地址及控制组合链较长 | −16.278 ns |
| 1：权重缓存 | 字节阵列改为 51×128-bit 行缓存；整行写、同步读、W8 寄存边界 | −15.608 ns |
| 2A：AGU 流水化 | 拆分坐标、乘积、地址求和与检查 | −5.460 ns |
| 2B：地址递推 | 用增量地址减少重复计算，降低阶段 2A 的周期开销 | −5.460 ns |
| 3：SSN 参数索引 | 利用已有准备阶段计算 group、offset、lane index | −1.525 ns |
| 4A：累加提交分拍 | 候选和先寄存，再判 overflow 并原子提交 ACC | **+0.329 ns** |

缓存重构是资源下降最明显的一步：Slice LUT 从 **105,373 降至 2,134**，FF 从 **6,994 降至 765**，映射出 2 个 RAMB36。原因是消除了大规模动态字节写入/选择网络，使权重存储更接近规则存储器结构，并非减少了权重精度或功能。该初期比较还需遵循原报告的约束修正说明，不作为严格物理 PPA 对比。

阶段 4A 的 NFU 资源为 2,180 LUT、1,354 FF、12 DSP、2 RAMB36；setup 违例端点归零，但最差 hold 裕量仍为 **−0.389 ns**，因此只能说“当前条件下 NFU setup 达标”，不能说 NFU 已完成时序签核。

功能方面，阶段 4A 的 7 项相关回归通过，覆盖缓存跨行、地址、SSN、累加溢出/原子提交、取消重放、fabric 和 full69。增加流水级保留了 A8/W8 精度、ACC32 溢出规则和末项累加语义，但存在周期代价。

### 4.3 Shared post-op：算术与 packet 检查流水化

| 阶段 | 核心改进 | post-op 最差 setup 裕量 |
|---|---|---:|
| 优化前 | 宽算术与控制集中于较长组合链 | −30.997 ns |
| 5A | numerator、舍入及结果应用建立寄存边界 | −13.686 ns |
| 5R | 拆分 RNE 商/余数判断、舍入和裁剪 | −8.778 ns |
| 5S | 拆分 RESADD 乘法、对齐、前缀和及溢出检查 | −8.128 ns |
| 5T | 拆分 packet 基础检查、SSN offset、索引比较与分发 | **−4.547 ns** |

相对优化前，最差 setup 裕量改善 **26.450 ns**。最新 5T 的 packet control 捕获路径由 −8.128 ns 改善至 +2.801 ns，新检查级 setup/hold 均为正。

最新资源为 9,262 LUT、4,462 FF、56 DSP。剩余最差路径为普通 numerator 算术到 `num_error_q`，全局仍有 setup 违例，最差 hold 裕量为 **−0.197 ns**。当前不是每拍接收一个 packet 的高吞吐流水线，仍保持单 packet 所有权。

5T 每个 packet 检查增加 4 拍；同一 full69 TB 总结束时间由 24,784,185 ns 增至 26,684,745 ns，增加 **7.6684%**。该时间包含装载、检查及完成应答，不是纯推理延迟，也不能直接作为 ASIC 性能。

### 4.4 最新 RTL 功能证据

阶段 5T 的 **9/9 项选定测试通过**，包含数学、post-op 各流水模块、packet 检查、execute fabric 和 full69。

- full69 sample0：**418,588 个边界 A8 值逐项一致**，19 项检查、16,667 次 Macro compute 均通过。
- packet 检查：**4,406 个场景符合预期**，包括 1,450 个成功、2,948 个预期错误、4 个 flush、4 个 reset；预期错误不是测试失败。
- 同时检查 RNE、RESADD、背压、事务守恒、错误优先级及取消后重放。

这些是最新 RTL 的定向回归证据，尚不能替代全量 RTL suite 和 100 条真实语音复验。

## 五、UVM 环境搭建与测试进展

工具固定为 **XSim 2021.1 / UVM 1.2**；新环境位于 `tb/v1/abi2_uvm/`，不以旧 UVM 工作区的成果代替本环境证据。

### 5.1 已完成的两阶段建设

**W1：工具、总线组件与真实基础 CSR。** 已建立 AXI-Lite agent、AXI64 memory UVC、被动观察与协议/事务检查，以及真实 AXI top 的基础 CSR 测试。覆盖独立 AW/W、WSTRB、背压、burst/4KiB 边界、数据稳定性及部分 reset/取消场景。memory UVC 自测与实际 DUT CSR 当时是分开的验证切片。

**W2a：配置观察、不可变快照与异步任务账本。** 新增成功配置事务 collector、模型/程序字节 shadow、START 快照、任务身份及 generation 匹配、expected/actual 任意先后到达的 scoreboard。检查地址、字节、数量、状态、final-B 顺序、重复、旧 epoch 和明确的 reset 取消；加入未知值及空成功结果拒绝，避免“双方都错却比较一致”。新 collector 已接入真实 DUT 基础 CSR monitor。

### 5.2 实际测试结果

下表每项均运行 seed 1、7；checks 是每次运行的检查计数，不是独立推理样本数。

| 阶段/测试 | 每个 seed 的 checks | 每个 seed 的观察量 | 结果 |
|---|---:|---:|---|
| W1 工具能力 probe | 12 | 12 | 2/2 PASS |
| W1 AXI-Lite 自测 | 179 | 15 | 2/2 PASS |
| W1 AXI64 memory 自测 | 1,760 | 67 | 2/2 PASS |
| W1 真实 DUT 基础 CSR | 419 | 36 个事务 | 2/2 PASS |
| W2a 配置/账本组件自测 | 3,080 | 1,075 个合成事件 | 2/2 PASS |
| W2a 真实 DUT CSR collector 集成 | 712 | 36 个事务 | 2/2 PASS |

上述最终接受的普通运行均为 UVM_ERROR/FATAL=0、pending=0。W1 另有 **2/2** checker 预期拒绝通过；W2a 另有 **16/16** 精确负测通过，覆盖错误数据/地址/状态、缺失或多余 beat、提前完成、重复、stale epoch、未知值和空结果等。

负测子运行按普通规则应判 FAIL；只有命中指定错误且没有额外错误、超时或工具失败，外层才判“预期拒绝通过”。历史失败及修正记录保留，不宣称所有开发尝试都通过。

最新 host 单元测试 **21/21 PASS**，属于 runner/证据审计检查，不计入 RTL 或 UVM 仿真数。工具 probe 的 4-bin covergroup 达到 100%，仅说明工具探针能力，**不是 NPU 功能覆盖率**。

### 5.3 当前尚未闭合的部分

- W2a 是 W2 的部分成果；尚无完整数值 reference adapter，也没有真实 AXI 任务结果 collector 闭环。
- 组件自测中的合成 descriptor/输出只验证检查机制；真实 CSR 测试的 accepted job 为 0，不能称为完成了 NPU 推理。
- 尚未通过新 UVM 环境从 portal 装载真实模型/程序并运行完整 sample0，更未完成最新版 100 条语音验证。
- 连续任务、reload、abort/drain、共同 flush 的持久配置对账及系统覆盖闭合仍需推进。
- 保留用户批准的 missing-RLAST 恢复限制：未观察到终止 RLAST 时不能把总线视为排空；不能承诺仅靠 soft abort 即可有界恢复。相关完整 DUT 恢复场景尚待验证。

当前不新增硬件镜像校验或 watchdog，也不扩展 ASIC 集成工作。

## 六、下一阶段建议与验收目标

1. **补齐 W2 的数值与观察闭环。** 将 sample0 fixture 哈希绑定到冻结的模型/程序/输入快照，建立独立数值参考适配器及真实 AXI/CSR/IRQ actual collector，避免使用 DUT 输出反向构造参考。
2. **完成 W3 单样本真实 AXI E2E。** 接合 memory UVC 与实际 top，通过公开接口完成真实装载、COMMIT、START、505 个输入 beat、2 个输出 beat、12 logits+4 padding、guard 检查，以及 final-B→completion/IRQ 的顺序检查。
3. **扩大生命周期验证与回归证据。** 验证连续 job、job ID 重用、模型重装载、错误/取消/恢复；在固定当前 RTL 基线后补跑全量相关回归及 100 条真实语音，逐项更新 testplan 追溯状态。

目前优先解决“真实顶层任务是否闭环、版本证据是否一致”，而不是继续无边界插入流水级。剩余 numerator 与 hold 风险保留在问题清单中；后续结构改动需要再次评估功能、周期和接口影响。

## 七、汇报与追溯资料索引

| 用途 | 主要资料 |
|---|---|
| 本次汇报正文 | 本文：语音、时序、UVM 的统一口径 |
| 讲解架构与实现机制 | [ABI2 架构实现指南 PDF](pdf/kws_npu_abi2_architecture_implementation_guide.pdf)，配合本文说明最新验证状态 |
| 当前架构/接口导航 | [进展导航](../docs/abi2_current_progress.md)、[core README](../rtl/v1/abi2/README.md)、[AXI wrapper README](../rtl/v1/abi2_axi/README.md) |
| 真实语音 | [100 条语音报告](abi2_rtl_logits_100_test_report.md) |
| NFU 优化 | [缓存阶段 1](abi2_nfu_cache_optimization_stage1.md)、[AGU 2A](abi2_nfu_agu_optimization_stage2a.md)、[AGU 2B](abi2_nfu_agu_optimization_stage2b.md)、[SSN 3](abi2_nfu_ssn_optimization_stage3.md)、[ACC 4A](abi2_nfu_acc_commit_optimization_stage4a.md) |
| post-op 优化 | [5A](abi2_postop_pipeline_optimization_stage5a.md)、[RNE 5R](abi2_postop_rne_optimization_stage5r.md)、[RESADD 5S](abi2_postop_resadd_optimization_stage5s.md)、[packet 5T](abi2_postop_packet_optimization_stage5t.md) |
| STA 复现 | [执行说明](abi2_sta_usage.md)、[XDC](../constraints/abi2_100mhz_ooc.xdc)、[Python runner](../scripts/run_abi2_sta.py)、[Tcl](../scripts/check_abi2_sta.tcl) |
| UVM 实绩 | [W1 报告](abi2_uvm_stage_w1_report.md)、[W2a 报告](abi2_uvm_stage_w2a_report.md)、[环境 README](../tb/v1/abi2_uvm/README.md) |
| 下一阶段与需求追溯 | [testplan](../docs/verification/abi2_w8a8_testplan.md)、[适配计划](../docs/verification/abi2_uvm_adaptation_plan.md)、[追溯表](../docs/verification/abi2_uvm_traceability.md) |

阶段报告保留源码/fixture 哈希、日志路径、失败与重跑记录。`build/` 原始证据、模型及语音资产不等于已随源码上传；在其他机器复现需另备相应资产与工具。本文按各阶段实际证据日期汇总，不把历史结果改写为本日重新验证的结果。
