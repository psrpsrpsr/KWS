# ABI2/W8A8 NPU：架构讲解与当前实现进展

2026-10-20 因果迁移增量：[因果RTL实现](architecture/kws_causal_rtl_v1.md)已支持显式causal_w、ABI2.1及零未来依赖的持续调度；用户选择保留固定FE后，CAF1模型已重新校准并测量完整v0.01验证/测试集。[v0.2记录](versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)保存本次实际RTL/PCM、资源与恢复证据，[迁移计划](plans/kws_causal_rtl_migration_v1.md)第15节给出最新门禁状态。[非因果架构快照](architecture/kws_current_rtl_baseline_20261020.md)和`kws-noncausal-baseline-r1-20261020`仍保留迁移前58-hop前视的历史含义；默认旧ROM保留，因果运行须显式选择CAF1资产。每轮变更与恢复入口见[版本总账](versioning/CHANGELOG.md)及[版本管理](versioning/README.md)。下文日期条目保留各自历史范围。

同日 KWS 增量（2026-10-13）：[独立执行覆盖报告](../output/abi2_kws_execution_coverage_20261013.md)确认真实 DUT 的 69 条 descriptor 接受/成功退休 **138/138 bins（100%）**；19 CIM/50 NFU、完整作业数值检查和独立审计通过。这是新增的 1 个 covergroup、2 个 coverpoint、1 个 cross，与下述 ABI2 129-bin 指标分开。17 个网络边界只标记对应指令退休，不是中间 tensor 数值签核，也未关闭完整数值 corner case 或 100 音频覆盖。

最新（2026-10-13）：[功能覆盖闭合报告](../output/abi2_functional_coverage_progress_20261013.md)记录 76/76 次真实 UVM 通过运行，独立审计确认当前声明的 **129/129 项功能义务全命中（100%）**，超过本轮 95% 目标。新增定向错误位置、abort/reset/config 恢复、跨 epoch job ID 同/异和真实 generation 变化；mixed 背压使用 seed 1/7/19/73，并补 zero/short/medium/long/edge 五种 profile。单独的背压 60 项观察投影也全命中，不与 129 项相加。

当前采集器含 15 个原生 covergroup（含 `checkpoints` 总账）、25 个 coverpoint、8 个 cross；命名组是相同义务的属性/交叉投影，不能按数量累加为更大分母。76 次运行均核对原生覆盖与观察计数，跨运行结果按稳定 bin ID 取并集，不是原生数据库合并。一次工具中断的 FAIL 保留，原 case 在冻结源码下真实重跑通过后才计入。生产 RTL 未改；statement/branch/toggle/FSM 原生代码覆盖率仍为 N/A。该 100% 仅覆盖声明的接口、任务及恢复义务，不表示全 NPU/KWS 算子/数值边界覆盖，也未在本轮重跑 100 条语音或完成整体 M3/M4 签核。以下旧日期条目保留历史范围。

最新（2026-10-12）：[功能覆盖采集推进报告](../output/abi2_functional_coverage_progress_20261012.md)完成 9/9 项固定快照真实 UVM、23 项 host 和独立审计；新增 129 项计划投影命中 63 项，CSR/START/DMA 三组本轮投影全命中，其余未闭合。生产 RTL 未改。statement/branch 已做原生库探测，但 xcrg 报告生成及一次 native 退出存在访问冲突，百分比 N/A；本机 toggle/FSM 选项实测不可用。默认功能覆盖回归已与该工具故障隔离；不是全部 KWS 功能覆盖或 M3/M4 签核。

最新（2026-09-22）：[多语音 AXI/UVM 回归](../output/abi2_uvm_audio100_report_20260922.md)已完成并通过联合审计：100/100 任务、1200/1200 logits bytes、400/400 padding bytes 正确；模型分类为 97/100。50 个两任务批次均包含普通/跨页地址和五通道有界随机延迟，每批只装载一次。数据重认证、参考模型 6 项正负测、65 项 host 和两任务零背压 smoke 通过。生产 RTL/规则未改；这关闭本轮 TP-AUDIO-02 固定集合，不证明单次连续 100-job，也不代替 TP-AUDIO-01 或整个 M3/M4 签核。以下旧日期条目保留历史范围。

最新增量（2026-09-21）：[有界随机背压与实际命中报告](../output/abi2_bounded_backpressure_report_20260921.md)已联合验收。60/60 必需命中、新增 19/19 次真实 DUT 仿真、12 项 UVC/checker 自测、重跑 59 项定向回归与 45 项 host 通过；五通道独立性及同 seed 重放通过。本轮未修改生产 RTL 或 D01–D12。使用固定 sample0 验证总线与任务生命周期，不代表最新版 AXI/UVM 100-audio 或整个 M3/M4 完成；下一节点建议多语音端到端回归。下列同日定向报告属于上一节点，旧日期状态保留历史范围。

最新（2026-09-21）：[定向异常／恢复矩阵闭环报告](../output/abi2_exception_matrix_report_20260920.md)已完成 59/59 项真实 DUT UVM、23 项 RTL 单测、58 组 DMA-only、21 项 checker 自测、28 项 host 测试和联合源码／日志审计。修复共同 hard flush 在 loader、preflight 和执行子模块中等待已取消响应而永久 busy 的问题；相对 D12 修改八个内部 RTL 文件，数值 ABI、顶层接口和 D01–D12 不变。[Testplan](verification/abi2_w8a8_testplan.md)与[用例索引](verification/abi2_exception_matrix_cases.md)已回填。这是有界定向节点完成，不是随机交叉、最终全量 RTL suite 或最新版 AXI/UVM 100-audio 签核。以下条目保留历史日期范围。

同日继续推进：[配置与 preflight 报告](../output/abi2_uvm_config_preflight_report_20260920.md)已完成 11 类 COMMIT 拒绝、原 active/修复后两次推理，及三个非法 opcode 的 accepted START 失败、第四项修复后完整推理。两组 DUT suite、12 项组件正负自测、81 项 host 和联合审计通过；该扩展不修改 RTL，仍不关闭全部 M3/M4。

当前（2026-09-20）：生产已推进至 D12 错误 BID 写側隔离，D10/D11 读侧 owner 修复保持。D12 的 46 组 DMA 单测、2 项 smoke、5 条完整 UVM 恢复及 78 项 host/联合审计通过；见 [本轮报告](../output/abi2_d12_fix_report_20260920.md)。统一规则：[Spec v1.6](../spec/abi2/abi2_interface_contract_spec.md) / [PDF v1.6](../output/pdf/abi2_interface_contract_spec_v1_6.pdf)。当前仍是 M3 异常恢复/配置覆盖推进，未宣布最终快照全量或 AXI/UVM 100-audio 通过。以下旧日期条目是历史快照。

最新（2026-09-17）：D07 用户已批准，CSR accepted-abort 结果汇合已修复，[本轮报告](../output/abi2_d07_abort_join_fix_report.md)列出执行证据与边界；[原竞态报告](../output/abi2_uvm_abort_completion_race_report.md)保留历史 FAIL。统一规则更新为 [Spec v1.1](../spec/abi2/abi2_interface_contract_spec.md) / [PDF v1.1](../output/pdf/abi2_interface_contract_spec_v1_1.pdf)，D06 SLVERR 规则不变。

读侧恢复推进（2026-09-16）：[读突发取消与恢复报告](../output/abi2_uvm_read_abort_report.md)新增有 outstanding 的合法读 burst 排空、期间拒绝新 START、随后不 reset/reload 的完整 sample0 任务。未修改生产 RTL，不代表 missing-RLAST、写侧取消或全部恢复闭合。

规则更新（2026-09-16）：用户已批准 D06 保留 too-late ABORT 拒绝，不改 RTL。D01-D06、staging/IRQ 和恢复规则统一收录于 [Spec MD](../spec/abi2/abi2_interface_contract_spec.md) / [同版 PDF](../output/pdf/abi2_interface_contract_spec_v1_0.pdf)。批准不等于新增仿真或完整覆盖关闭；下述报告保留批准前的历史状态。

后续恢复验证：[计算阶段 soft-abort → 同 job ID 再次完整推理](../output/abi2_uvm_abort_lifecycle_report.md)已通过实际 DUT 检查，未 reset/reload，pending=0；collector 4 个正测、8 个精确负测通过。这里只覆盖无 outstanding 的计算阶段取消，不代表全部总线错误/drain/reset 恢复闭合。

2026-09-16 后续：[busy 配置/staging 定向测试](../output/abi2_uvm_busy_config_report.md)已通过：29 次 busy 受保护写拒绝、运行中 inactive staging、idle COMMIT 换 generation、两个完整数值任务（第二项跨页）。未修改生产 RTL。下面按阶段保留的“尚未完成”仅代表各阶段当时状态。

最新执行更新：[UVM W3c](../output/abi2_uvm_stage_w3c_report.md)已通过两条不同输入连续推理、跨 4 KiB 和 collector 正负测。D05 已获批准，保留 RTL 地址范围限制，要求 base + length 的末尾后一地址可用 64 bit 表示；参考模型已同步，[D05 定向回归通过](../output/abi2_d05_address_contract_report.md)。旧 W3c 报告保留批准前观察，不改写历史证据。

更新日期：2026-09-16。范围：本任务主工作区的 ABI2 W8A8、AXI wrapper、结构优化至阶段 5T、UVM W1/W2a/W2b/W3 单任务。
这是当前进展索引，不是新的仿真或 ASIC 签核报告。阶段报告保留各自的测试日期、源文件哈希与适用范围。

最新：D04 已获用户批准，六个 metadata 寄存器的零 WSTRB 写改为保持数据及 MODEL_VALID；非零 WSTRB 仍使模型失效。CSR 和 UVM shadow 已同步修改，[修复后定向验证通过](../output/abi2_d04_metadata_noop_report.md)。[W3 修复前报告](../output/abi2_uvm_stage_w3_report.md)保留旧快照证据。连续两任务、异常恢复、最新版 100-audio 和整体 M2 尚未完成；本轮未 commit/push。

同日后续进展：本地新增 [UVM W2a](../output/abi2_uvm_stage_w2a_report.md)，配置快照/任务账本自测及真实基础 CSR collector 集成通过；完整 AXI 数值任务仍未完成。GitHub `d124937` 是此前 W1 发布，本轮 W2a 尚未 commit/push。下面 RTL/STA 与历史语音证据不因本轮自动升级。

同日再推进至 [UVM W2b](../output/abi2_uvm_stage_w2b_report.md)：真实 sample0 的独立参考重算、完整模型/程序/输入快照绑定通过；2 个普通正测、17 个精确负测及 34 项 host 测试通过。它使用合成配置观察事件，不是实际 AXI/DUT 推理；下一步接通真实 portal 装载和 AXI/CSR/IRQ actual collector。本轮不改生产 RTL、W1/W2a 源码或模型资产，也未 commit/push。

## 1. 对外讲解优先读什么

1. **整体架构主讲稿**：[架构与实现指南 v1.1 PDF](../output/pdf/kws_npu_abi2_architecture_implementation_guide_v1_1.pdf)。优先讲第 2 节总体架构、第 4 节任务生命周期、第 5～7 节算子分工/数据通路/存储，以及第 9 节 69-op 映射。这是历史 core 架构基线：其中将 AXI wrapper、进一步流水化等列为未来工作的文字不再代表当前进度，也不能替代最新 RTL 的周期级说明。对应 [TeX 源](../output/pdf/kws_npu_abi2_architecture_implementation_guide.tex) 随代码保存。
2. **当前实现与完成边界**：本文件。与 PDF 一起使用，不把计划、历史结果或单元自测说成系统签核。
3. **总线接口细节**：[AXI/AXI-Lite wrapper README](../rtl/v1/abi2_axi/README.md)。
4. **验证计划与实绩**：[系统 testplan](verification/abi2_w8a8_testplan.md)、[W1 结果](../output/abi2_uvm_stage_w1_report.md)。

旧 `kws_npu_architecture_report.pdf`、v1/v2 DV spec 适合解释设计背景和历史决策，不能作为当前 ABI2 实现进展的唯一依据。

## 2. 架构可以这样介绍

这是面向 BCResNet-1 关键词识别的 descriptor-driven 混合 NPU。外部控制通过 AXI-Lite 配置，输入/输出 tensor 通过 AXI DMA 传输；内部保留 bus-neutral core。程序由 descriptor store 发布，经 job controller/preflight 和 execute fabric 调度：

- 当前 full69 映射中的 **19 个 dense 算子交给 Macro-CIM**，其余 **50 个算子交给 NFU**；不以数字 dense fallback 替代 CIM 路径。
- NFU 处理 depthwise、SSN、pooling、residual 等数字算子；CIM/NFU 的结果进入 shared post-op，完成缩放、RNE、饱和及相关变换。
- model memory 提供权重/参数/LUT，activation SPAD 保存 packed-A8 中间结果；通过 A/B role、barrier 与 retirement 保持依赖关系。
- 对外任务完成需要数据面真正结束；AXI wrapper 将输出写响应与 core completion 汇合，再对软件报告完成/IRQ。

本网络输入为 4,040 个 A8 值，输出为 12 个 A8 logits；总线输出还含 4 字节 padding。Macro 接口是 N64/M8/R18/ACC24，验证使用 pin-level 行为模型，不代表真实 Macro 内部电路已验证。descriptor 可编程不等于已经证明可运行任意网络或任意依赖图。

## 3. 已实现的 RTL 与结构优化

| 部分 | 当前落地内容 | 主要参考 |
|---|---|---|
| core | descriptor/model 装载、发布与预检查、调度、CIM/NFU、SPAD、post-op、退休与 completion/IRQ；full69 路径已跑通 | [core README](../rtl/v1/abi2/README.md) |
| AXI 顶层 | AXI-Lite adapter、CSR、64-bit AXI DMA、core/wrapper 集成；独立 AW/W、WSTRB、背压、burst/4KiB 拆分、错误/drain | [wrapper README](../rtl/v1/abi2_axi/README.md) |
| NFU 权重缓存 | 动态多字节写/大选择网络改为 51×128-bit 行缓存、同步读取与 W8 寄存边界 | [阶段 1](../output/abi2_nfu_cache_optimization_stage1.md) |
| NFU 地址与控制 | AGU 分阶段、SSN 参数索引分阶段、MAC/overflow 与 accumulator commit 分离 | [2A](../output/abi2_nfu_agu_optimization_stage2a.md)、[2B](../output/abi2_nfu_agu_optimization_stage2b.md)、[3](../output/abi2_nfu_ssn_optimization_stage3.md)、[4A](../output/abi2_nfu_acc_commit_optimization_stage4a.md) |
| shared post-op | 算术流水边界、RNE、RESADD 与 packet 合法性检查逐步拆拍，保留位精确数值和事务所有权 | [5A](../output/abi2_postop_pipeline_optimization_stage5a.md)、[5R](../output/abi2_postop_rne_optimization_stage5r.md)、[5S](../output/abi2_postop_resadd_optimization_stage5s.md)、[5T](../output/abi2_postop_packet_optimization_stage5t.md) |

NFU 缓存阶段的同条件 FPGA 结构比较：Slice LUT 105,373→2,134、FF 6,994→765。这是消除大规模动态访问逻辑后的映射结果，**不是 ASIC 面积下降比例，也不是当前整个 NPU 的资源数**。

阶段 5T 为 packet 检查增加 4 拍，最新该阶段 post-op OOC setup WNS 为 −4.547 ns，相对 5S 的 −8.128 ns 有改善；新检查级的 setup/hold 均为正，但全局仍有 setup/hold 违例。剩余最差路径属于普通 numerator 算术到错误捕获。没有通过 MCP/false-path 掩盖本轮逻辑路径。full69 TB 总结束时间比 5S 增加 7.6684%，含加载、检查、完成应答，不等于纯推理时间。

STA 使用 Vivado 2021.1、FPGA OOC post-synthesis、10 ns 时钟，仅用于初步结构风险判断。既不是整个芯片的 post-route STA，也不是 ASIC 工艺库下的时序或面积签核。[执行说明](../output/abi2_sta_usage.md)、[XDC](../constraints/abi2_100mhz_ooc.xdc)、[runner](../scripts/run_abi2_sta.py)、[Tcl](../scripts/check_abi2_sta.tcl)。

## 4. 验证证据要分开讲

| 证据 | 已证明的范围 | 不能外推为 |
|---|---|---|
| 最新 5T 定向回归 | 9 个选定测试通过；full69 sample0 的 418,588 个边界 A8 值一致；packet-check 4,406 场景符合预期 | 最新版本全量 RTL 回归或 100 条语音均已重跑 |
| 历史 100 条真实语音 | core output-only 回归 100/100，1,200 个 logits 字节与参考一致，分两批各 50 个任务 | 当前 5T RTL 的 100 条复验、AXI 顶层/UVM 真实语音验证或总体识别准确率 |
| UVM W1 | XSim 2021.1/UVM 1.2：probe、AXIL UVC、memory UVC、真实 DUT 基础 CSR，seed 1/7 普通运行均通过，并有 checker 负测试 | 完整 NPU testplan/coverage closure 或已配置模型任务的 AXI E2E |

历史语音结果见 [100 条报告](../output/abi2_rtl_logits_100_test_report.md)。W1 实现入口是 [tb/v1/abi2_uvm](../tb/v1/abi2_uvm/README.md)，不是另一个旧 UVM 工作区的状态。W1 的 memory UVC 与 CSR DUT 是分别验证的切片，尚未在有效模型的完整任务中接合。工具探针 4-bin covergroup 的 100% 只是探针覆盖率，不能称为 NPU 覆盖率。

用户已确认保留 missing-RLAST 恢复限制：没有收到终止 RLAST 时不能仅靠 soft abort 假装总线已排空，仍需迟到的终止 RLAST 或共同 reset；完整 DUT 的该恢复场景尚待 UVM 验证。当前不新增硬件镜像校验或硬件 watchdog。

## 5. 下一步优先事项

W2 配置快照/参考与 W3 实际 sample0 主链路已完成上述定向验证。D04 已获批准，当前落实修复后回归。之后补齐 actual collector 负测、连续/不同输入任务、装载异常、错误/abort/reset、当前 RTL 的真实语音回归与覆盖闭合。当前不扩展 ASIC 集成工作。

## 6. 发布与可复现范围

GitHub target 路径为 `targets/nc_a0_single_macro/`；新 W1 位于该 target 的 `tb/v1/abi2_uvm/`。本次发布不修改根级旧 UVM，不合入另一个未提交工作区中的 rev10/watchdog/恢复分支。回归入口在保留远端 `NPU_XSIM_BIN` 配置方式的前提下合入新测试；使用 `--xsim-bin` 显式指定 2021.1 可消除工具发现差异。

源码、TB、脚本、约束、testplan、阶段报告和 PDF/TeX 属于发布内容。模型/语音资产、fixture、大型仿真日志、波形、EDA 临时目录不随源码提交；在新机器完整重跑仍需对应的已认证资产和工具。阶段报告中的本地 `build/` 路径是历史证据位置，不表示这些文件已上传。[规划基线 JSON](verification/abi2_verification_baseline.json) 保留原本地 git HEAD/分支与 SHA256，不改写成发布分支的提交号，也不把它冒充新仿真结果。

### 本次发布前检查（2026-09-15）

- 独立发布目录中 57 项 host 单元测试：49 通过、8 跳过（7 项缺少本地模型/语音资产，1 项 Windows symlink 能力限制）；合成 fixture/模拟工具测试不算新的 RTL 仿真。
- ABI2 core RTL policy 24 个源文件通过；43 个规划基线输入 SHA256 未变；52 个 core/wrapper/UVM SV 与 filelist 文件和主工作区逐字节一致。
- 对历史 W1 原始日志重新审计：四 suite 齐全，8 次普通运行及 2 次预期拒绝通过。没有重新启动 EDA 或 100 条语音回归。
- 为保持已验证源文件哈希，保留 3 个新 UVM 文件原有的 EOF 空行；默认 `git diff --check` 对此报格式提示，不是编译或仿真失败。
