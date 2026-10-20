# ABI2 / W8A8 系统验证 Testplan

2026-10-13 KWS 执行观察增量：TP-NUM-02 / R03 / R10 的固定程序指令映射获得[真实 DUT 证据](../../output/abi2_kws_execution_coverage_20261013.md)，独立 138/138 个 descriptor 接受/成功退休 bins 命中，完整数值 scoreboard 与来源审计通过。该分母与下述 129 bins 分开；17 个边界标签不是中间 tensor 数值比较，算术边界、其他程序/模型与整个 TP-NUM-02 仍不据此整体关闭。

2026-10-13：[功能覆盖闭合报告](../../output/abi2_functional_coverage_progress_20261013.md)与独立审计确认，76/76 次通过运行命中当前声明的 **129/129 项功能义务（100%）**，没有通过豁免减少分母。补齐错误 beat 位置、abort/reset 恢复、实际在途配置取消、跨 epoch job ID 同/异及 model/program generation 变化；mixed seed 1/7/19/73 与五种定向背压 profile 均有实际事件证据。此前一次 simulator exit=3 的失败尝试保留，原 case 同冻结源码真实重跑 PASS，失败日志不贡献覆盖。此节点仅关闭这 129 项有界义务；不是全 NPU/KWS、全量算子/数值交叉、本轮 100-audio 或整体 M3/M4 签核。生产 RTL 未改。

2026-10-12：[本轮功能覆盖报告](../../output/abi2_functional_coverage_progress_20261012.md)将第 5 节的首批投影落实为 129 个原生 covergroup bins 与独立事件计数；9/9 项固定快照真实 UVM 通过，实际命中 63 项并经审计。CSR/START/DMA 本轮投影全命中，不代表完整需求交叉已闭合；66 项未命中且未自动豁免。statement/branch 原始库已探测，报告/退出工具故障尚未解决；toggle/FSM 本机选项不可用，均不以自制比例替代原生指标。生产 RTL 未改。

2026-09-22：TP-AUDIO-02 本轮固定 100 条 AXI/UVM 集合已验收，见[验收清单](abi2_audio_closure.md)与[最终报告](../../output/abi2_uvm_audio100_report_20260922.md)。100/100 任务、1200/1200 logits bytes、400/400 padding bytes 通过；分类 97/100 单独统计。50 个两任务批次均施加五通道有界随机延迟，每批只装载/COMMIT 一次；不是单次连续 100-job。数据重认证、6 项参考正负测、65 项 host、两任务零背压 smoke 及联合源码/原始日志审计通过。生产 RTL 和 D01–D12 未改。TP-AUDIO-01 core-only 重跑、最终全量 RTL suite 和完整 M3/M4 仍不据此签核；下文旧日期的“100-audio 未关闭”保留历史范围，以本条增量为准。

2026-09-21 后续有界随机背压节点已验收：[阶段报告](../../output/abi2_bounded_backpressure_report_20260921.md)与[验收清单](abi2_backpressure_closure.md)。TP-DMA-02 的本轮预声明 60/60 项实际命中、新增 19/19 次真实 DUT 仿真（14 正常 + 5 恢复）、12 项 UVC/checker 自测、重跑 59 项定向 DUT 与 45 项 host 均通过，五通道独立性、同 seed 重放及联合源码/原始日志审计通过。生产 RTL 和 D01–D12 未改。仅关闭清单列出的有限背压与恢复交叉，不关闭所有随机错误组合、最终全量 RTL suite 或最新版 AXI/UVM 100-audio；历史条目的待办应结合此增量阅读。

2026-09-21 已完成本轮有界定向异常／恢复节点：[阶段报告](../../output/abi2_exception_matrix_report_20260920.md)与[59 项用例索引](abi2_exception_matrix_cases.md)。同一 recovery-final 基线的 59/59 项真实 DUT UVM（55＋4）、23 项 RTL 单测、58 组 DMA-only、21 项 checker 自测、28 项 host 测试通过，联合源码／原始日志审计通过。共同 hard flush 的 loader、preflight 与执行子模块永久等待缺陷已修复，D01–D12 不变。本结论仅关闭报告列举的定向集合；随机交叉、任意配置半事务组合、全量最终 RTL suite 与最新版 100-audio 未关闭，整个 M3/M4 不整体签核。下文旧状态均保留其历史日期范围。

配置推进（2026-09-20）：D12 基线新增 TP-LOAD-03 的 11 类 COMMIT 拒绝、原 active 推理及修复重提交后推理；TP-PREF-01 新增首/中/末 descriptor 非法 opcode 的 accepted START 失败和修复后第四项完整推理，两个 DUT suite 均 PASS。详见 [配置/preflight 报告](../../output/abi2_uvm_config_preflight_report_20260920.md)。未修改 RTL，不关闭非法参数/全部 reset/随机矩阵。

当前增量（2026-09-20）：D12 错误 BID 写侧隔离已批准、实现并验收：36 组写侧单测、10 组读侧单测、2 项 smoke、5 条完整 UVM 恢复、78 项 host 与联合审计通过。见 [D12 报告](../../output/abi2_d12_fix_report_20260920.md)。错误 BID 保留 owner，匹配 B 或共同恢复后才能释放；首错/单次结果保持。当前生产基线 D12，下述“BID 待决”是修复前历史，不再是待决项。完整 M3/M4 仍未关闭。

最新增量（2026-09-20）：D11 普通读错误 RID 后不提供匹配 LAST、共同 flush、同 job ID 完整恢复推理已通过；74 项 host 检查及联合哈希审计通过。另完成错误 BID 的 6 组 DMA-only 现状刻画，发现旧 owner 释放与迟到 B 串入下一任务风险，写侧隔离规则待用户决定，生产 RTL 未修改。见 [增量与 BID 决策报告](../../output/abi2_d11_flush_bid_review_20260920.md)。对应 TP-ERR-02/03、TP-RESET-01 的部分证据，不关闭矩阵。

D11 已批准（2026-09-20）：普通 ST_READ_DATA 错误 RID 立即终止 core 输入并保留 AXI owner，不计拍、不以错误 RID LAST 关闭原事务；仅匹配 RID LAST 或共同恢复可释放。DMA 已修改，使用独立 D11 基线。新增定向单测、完整 UVM 恢复及既有用例重跑状态见 [D11 执行报告](../../output/abi2_d11_fix_report_20260920.md)。对应 TP-ERR-02/03、TP-RESET-01 的部分覆盖，不关闭完整矩阵。[此前八组复现](../../output/abi2_read_id_early_last_review_20260920.md)保留为修复前历史证据。

D11 实测收尾：24 组 DMA 单测、2 项 AXI smoke、4 项完整 UVM 恢复、70 项 host 检查通过，联合哈希审计通过。4 项 UVM 各为独立的“失败任务 + sample0 成功任务”，error/fatal/pending 均为 0；不代表随机覆盖闭合或最新版 AXI/UVM 100-audio 通过。

D10 批准与执行（2026-09-20）：用户选择仅匹配 RID 的 late RLAST 释放 poisoned-drain；已修改 DMA，使用独立 D10 基线。12 组单测、2 项 AXI smoke、3 项完整 UVM 恢复、66 项 host 测试及独立审计均通过，见 [D10 报告](../../output/abi2_d10_fix_and_uvm_progress_20260920.md)。对应 TP-ERR-02/03、TP-RESET-01 的部分证据；不关闭完整矩阵，不升级历史报告为当前全量回归。下文待决描述保留历史上下文，不表示 D10 仍待批准。

新增待决项（2026-09-20）：[late-RLAST RID 复现](../../output/abi2_dma_late_rid_review_20260920.md)。DMA-only 四组定向刻画确认 ST_DRAIN_READ 的错误 RID 终止拍也会释放 owner。TP-ERR-01/03、TP-RESET-01 的恢复判据需用户选择；不是新增 UVM/语音通过，不改变 D01-D09，也不关闭矩阵。

执行补充（2026-09-20）：[D08 配置在途 flush 报告](../../output/abi2_uvm_d08_config_flush_report_20260920.md)记录 COMMIT 发布前、发布后响应前、BVALID 背压和 metadata 已生效四场景，以及合法地址 metadata 加强版，5 次独立恢复推理全部通过；checker 自测、62 项 host 测试和联合哈希审计通过。TP-RESET-01 / TP-LOAD-01/03 获得部分证据，完整矩阵不关闭。同一 burst 首拍 RRESP 错误后末拍缺 RLAST 的现状已刻画，用户现已批准 D09 保留首错锁存；原运行与审计保留批准前标记，不视为新回归。

执行补充（2026-09-17）：[DMA 恢复报告](../../output/abi2_uvm_dma_recovery_report_20260917.md)记录 7 个新增真实 DUT 场景全部通过：AW/W/split 取消、missing-RLAST 的 late-last/共同 flush 两种恢复、首拍 RRESP 错误、输出 BRESP 错误，均含下一任务成功。TP-ABORT-01/02、TP-ERR-01/03、TP-RESET-01 获得部分新增证据，不关闭完整矩阵。D08 已获用户批准：共同 flush 不回滚已生效配置，恢复后先读回状态再决定重用或重装；配置在途重叠用例仍待执行。

最新（2026-09-17）：D07 已获用户批准，CSR 的 accepted-abort 结果汇合已修复；[修复与执行报告](../../output/abi2_d07_abort_join_fix_report.md)记录实际回归状态。[修复前竞态报告](../../output/abi2_uvm_abort_completion_race_report.md)保留历史 FAIL，D06 拒绝规则不变。

后续读侧恢复执行（2026-09-16）：[读突发取消报告](../../output/abi2_uvm_read_abort_report.md)记录首个 burst 中途 ABORT、排空期间 START 拒绝、旧任务 ABORTED 及下一次完整数值任务；新增 collector drain 注错。此为 TP-ABORT-01/02 子场景，不包含 missing-RLAST 或写侧取消，不关闭整体 M2。

执行更新（2026-09-16）：[W3c 报告](../../output/abi2_uvm_stage_w3c_report.md)记录两不同输入连续任务、跨 4 KiB、collector 顺序修复及正负测。D05 现已获用户批准：保留 CSR 的保守限制，base + length（末尾后一地址）必须能用 64 bit 表示；参考模型和边界测试同步，RTL 不变。决策关闭不代表整个 testplan 闭合，下文历史记录保留各自范围。

版本：1.16（新增固定 100 条 AXI/UVM 语音节点验收记录；D01–D12 不变）。更新日期：2026-09-22。统一规则见 [Spec MD](../../spec/abi2/abi2_interface_contract_spec.md) / [PDF](../../output/pdf/abi2_interface_contract_spec_v1_6.pdf)。

最新执行：[busy 配置/staging 报告](../../output/abi2_uvm_busy_config_report.md)已通过受保护 busy 写拒绝、inactive staging、idle recommit 和连续两任务；下文早期阶段“尚未闭合”保留历史范围，当前未闭合项仍包括完整异常恢复、随机交叉及最新版 100-audio。

后续执行：[计算阶段 abort 后再次成功](../../output/abi2_uvm_abort_lifecycle_report.md)通过；core 已完成但最终 B 未返回时的 ABORT 被拒也已实际复现。D06 已批准保留该拒绝行为；批准不代表 TP-ABORT-01/02 整体关闭，原始批准前 report.json 不改写。

最新：用户已批准 D04 的 metadata 零 WSTRB 严格无副作用规则，CSR 与配置 shadow 已同步修复，[定向验证通过](../../output/abi2_d04_metadata_noop_report.md)。[修复前 W3 报告](../../output/abi2_uvm_stage_w3_report.md)保留原始观察，不将旧结果改写为修复后证据。新执行基线为 [D04 baseline](abi2_verification_baseline_d04.json)，仅替换原 43 项中的 CSR 哈希。整体 M2、连续两任务、错误恢复及当前 RTL 100-audio 尚未闭合。

v0.1/v0.2 是无新仿真的规划快照。用户现已批准分阶段 UVM 构建和验证；本文件是验收合同，不以文档版本号表示测试通过。实施与实际运行状态单独记录，只有对应运行报告满足门槛才能标记 PASS；生产 RTL、旧 UVM 与历史语音回归不因本阶段自动改变。

早期执行记录：[W1及基础CSR结果](E:/24212020150/intern/achieve_memory/output/abi2_uvm_stage_w1_report.md)。该阶段只包含工具/UVC自测与基础CSR；最新真实任务状态见上述 W3，不将部分子场景结果升级为整个testplan关闭。

新增 [W2a 阶段结果](../../output/abi2_uvm_stage_w2a_report.md)：配置 shadow/快照、异步任务账本及真实基础 CSR collector 接入通过。组件自测不代替 TP-LOAD/TP-E2E/TP-COMP/TP-NUM 的真实任务验收，M2 尚未关闭。

同日新增 [W2b 阶段结果](../../output/abi2_uvm_stage_w2b_report.md)：真实 sample0 的 hash-bound reference adapter 已实现；完整配置快照逐字节绑定，2 个定向正测、17 个精确负测及 34 项 host 测试通过。该阶段是合成配置观察事件的组件自测，没有 DUT/真实 AXI 推理；TP-LOAD/TP-E2E/TP-COMP/TP-NUM 的系统验收和 M2 仍未关闭。下一项是实际 portal 装载、memory UVC 与 top 接合，以及 AXI/CSR/IRQ actual collector。

## 1. 目标、边界和待确认项

主目标：对当前 `abi2_kws_axi_top` 的软件可见完整任务生命周期建立可复用验证，先完成一个真实语音样本的 AXI 顶层闭环，再扩展连续任务、恢复和随机场景。不等待 FPGA STA 全部清零；功能验证不绑定内部流水状态编号。

| 决策 | 状态 | 推荐方案与影响 |
|---|---|---|
| D01：验收仿真器 | 用户已确认 | 使用 XSim 2021.1；实际 UVM 库版本和所需能力仍须通过独立 probe 验证，不能把普通 SV TB 已通过当成 UVM 已可运行。 |
| D02：硬件排除项 | 用户已确认 | 暂不增加硬件镜像校验和 DUT watchdog；host/fixture 哈希检查与测试超时保护不属于新增硬件能力。此项不包含对 missing-RLAST 恢复约定的批准。 |
| D03：missing-RLAST 恢复约定 | 用户明确批准保留 | 当前实现先报告错误、保持 busy/旧 AXI ownership、拒绝新任务，等待 late RLAST 或共同恢复域 reset/flush；不保证有限拍自动恢复 idle。 |
| D04：model metadata 零 WSTRB | 用户已批准严格无副作用，2026-09-16 | 0x808～0x81c 的 WSTRB=0 写保持字段和 MODEL_VALID；任意非零 WSTRB 仍使模型失效，即使值不变或只选中保留字节。其他访问合法性、clear/publish/loader 规则不变。对应 R01、TP-CSR-01、TP-LOAD-01、TP-E2E-01；修复与实测另见 D04 报告。 |
| D05：64-bit 张量地址端点 | 用户批准选项 1，2026-09-16 | 保留现有 CSR RTL：非零、8-byte 对齐且 base + length 必须能用 64 bit 表示。input/output 最大对齐起点分别为 0xfffffffffffff030 / 0xffffffffffffffe8；reference 同步，通用 AXI beat 合法性不收紧。 |
| D06：core 完成后的晚到 ABORT | 用户批准选择 1，2026-09-16 | 保留现状：STATUS.BUSY=1、core completion valid、最终 B outstanding 时 ABORT 返回 SLVERR；不记录取消、不替换原结果。软件检查响应，继续处理原任务结果；B 正常返回时原成功任务仍成功。已接受的 W 不回滚、B 不可跳过。D07 不改变此拒绝规则。 |
| D07：已接受取消与同拍完成 | 用户批准修复，2026-09-17 | D06 接受条件不变；已接受 ABORT 在无 DMA/core 真实错误时必须报告 ABORTED，不能落入 SUCCESS；保留真实错误优先级及最终 B 门控。对应 TP-ABORT-02/TP-COMP-01/TP-JOB-02，诊断字段与证据见 Spec 和 D07 报告。 |

D08（2026-09-17 批准，2026-09-20 增补证据）：用户选择保留共同 flush 不回滚已生效配置；软件恢复需核对 active generation/ID、模型状态，不盲目重发 COMMIT。发布前取消、发布后响应丢失、响应背压及模型失效写重叠已定向通过；任意 loader push、部分 AW/W 和共同硬复位仍未关闭。

D09（2026-09-20）：保留同一任务 DMA 首错的类别、detail 和地址；后续 missing-RLAST 不覆盖诊断，但仍保持 BUSY/owner，拒绝 START，按 D03 恢复。组合读错误定向证据见上述 D08 报告；其他组合未关闭。

D01-D09 的用户决策均已明确；决策批准不代表测试闭合。按工具自测、agent 自测、真实 DUT 控制面、装载与单样本闭环、生命周期及回归的依赖逐步实施；不得把已批准恢复策略记为已验证恢复策略。下列追溯和判定规则纳入执行基线。

默认工作边界：新环境规划在当前工作区 `tb/v1/abi2_uvm/`，独立 runner、filelist 和唯一运行目录；旧 `build/upstream_nebulacore/.../dv/uvm/` 只作为复用参考，不覆盖。第一轮用已冻结 sample0 和同一 Macro 行为模型，不扩展多 Macro、多 outstanding、CDC/RDC、板级或 ASIC 集成。

## 2. 来源、基线和证据等级

| 来源 ID | 文件 / 责任 |
|---|---|
| S-ABI | [ABI schema](E:/24212020150/intern/achieve_memory/spec/abi2/kws_npu_abi2.json)、[ABI 说明](E:/24212020150/intern/achieve_memory/spec/abi2/README.md)：冻结的字段/布局/数值规则；常量取生成绑定。 |
| S-CORE | [core 说明](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/README.md)：descriptor、preflight、packed A8、退休与内部恢复责任。 |
| S-BUS | [wrapper 说明](E:/24212020150/intern/achieve_memory/rtl/v1/abi2_axi/README.md)、同目录 RTL：当前已实现/未实现的 CSR、DMA 和外部恢复行为。 |
| S-5T | [5T 结果](E:/24212020150/intern/achieve_memory/output/abi2_postop_packet_optimization_stage5t.md)、[发布审计](E:/24212020150/intern/achieve_memory/build/abi2-postop-packet-stage5t-20260912/published-audit.json)：当前局部优化定向验证证据。 |
| S-AUDIO | [100 条语音报告](E:/24212020150/intern/achieve_memory/output/abi2_rtl_logits_100_test_report.md)：2026-09-09 的历史 core-only 测试。 |

规范与实现不一致时登记 issue，不能因 RTL 当前这样做就自动修改 golden。特别区分 ABI 冻结字段、wrapper 临时接口和未实现能力；D02 仅确认本阶段硬件排除项，不把临时 portal 升格为正式 ABI。

当前精确输入见 [基线清单](E:/24212020150/intern/achieve_memory/docs/verification/abi2_verification_baseline.json)：43 个源/模型/fixture 相关文件的字节数与 SHA256，含 AXI 四个模块。当地仓库分支为 main、工作树 dirty；HEAD 不能单独代表 5T，后续运行必须再次保存完整实际编译输入哈希。清单是规划时快照，不会自动锁住文件。

| 已有内容 | 可复用证据 | 不代表什么 |
|---|---|---|
| 5T 定向回归 | 9 个候选测试；full69 的 418,588 A8、19 checks 通过；发布文件当前哈希核对一致 | 不代表全量 suite、100 条语音或 AXI/UVM 已在 5T 上通过 |
| 历史真实语音 | 100/100 样本、1,200 logits bytes bit-exact；每个 50-job 批次内连续运行 | 不代表最新流水 RTL、单次连续 100-job、reload/abort 或 AXI 顶层验证 |
| AXI directed 测试 | 当前 runner 有 DMA TB 和 CSR/top smoke；已有说明记录对应范围 | top smoke 仅拒绝未配置 START；本轮未重跑，不计为新的完整任务证据 |
| 旧 UVM | 单 DOT/INT24 的组件实现和既有环境组织可供参考 | 不是 ABI2 数值模型；总线宽度/访问模式也不同 |

证据状态统一采用 PLANNED / IMPLEMENTED_NOT_RUN / PASS / FAIL / BLOCKED / WAIVED；已有历史 PASS 必须带独立 source hash、DUT 层级和模型。不得由文件存在或命令 exit=0 自动升级为 PASS。

## 3. 验证约定

| 需求 ID | 要检查的约定 | 来源 |
|---|---|---|
| R01 | AXI-Lite：12-bit byte address、32-bit data、4-byte alignment；AW/W 独立，WSTRB 合并；拒绝地址/只读/状态非法访问不得产生相应副作用 | S-BUS |
| R02 | 模型/程序 staging、发布、COMMIT 的成功/失败、active generation、START 条件和拒绝行为；执行任务持有自己的快照 | S-ABI、S-CORE、S-BUS |
| R03 | ABI2 profile 0x02；固定真实模型 69 descriptors、1,700 parameter records、3,072 LUT bytes；A8/W8、ACC32、M32、INT64、RNE 与原溢出/激活顺序 | S-ABI、S-CORE |
| R04 | DMA：64-bit 地址/数据、ID=0、8-byte INCR beat、burst≤16、4 KiB split、最多一个 outstanding；输入 4,040 bytes，输出 16 bytes=12 logits+4 zero padding | S-BUS |
| R05 | 成功结果需结合真实 core completion 与 DMA result；最终 B 响应接受前不能对外报告成功；一次任务只形成一次架构结果，IRQ 是可保持电平 | S-BUS |
| R06 | sticky DONE/ERROR、STATUS_CLEAR、IRQ W1C 和下一次接受 START 的状态变化；不把 level IRQ 连续高电平算作多次 completion | S-BUS |
| R07 | soft abort 不丢弃已接受 AXI 事务；完成必要 drain/零 WSTRB filler/B 后允许重新使用；硬 flush 仅按共同恢复域测试，不产生旧 job completion | S-CORE、S-BUS |
| R08 | RRESP/BRESP/ID/LAST 错误的报告、错误优先级和新任务隔离；missing RLAST 可先报告故障但保持 busy，等待 late RLAST 或共同恢复（D03 已批准） | S-BUS |
| R09 | reset/abort/reload/重复 job ID 下 expected/actual 不能跨任务串接；模型快照、输入引用、实际内存状态必须分开 | S-CORE、S-BUS、验证独立性规则 |
| R10 | 功能比较逐字节 bit-exact；分类准确率只做模型统计；内部精确拍数由单元测试承担，系统性能/超时与功能 scoreboard 分开 | S-ABI、S-5T、S-AUDIO |

补充边界：

- 首轮模型/descriptor 通过 AXI-Lite portal/config 装载，输入预载到外部 AXI memory model；不得层次 backdoor 填 DUT memory 冒充 AXI 装载闭环。
- full69 中间 tensor 对比继续由独立深度门禁承担；UVM 首个闭环以公开总线/CSR/IRQ 和输出内存为验收口径。可选只读 bind/trace 用于定位，不用于生成数值 expected。
- 零值占位的 OP/STALL/NFU/CIM/POSTOP CSR 遥测以及未映射的 watchdog/drain-limit 寄存器按已声明能力验证，不误认为已有完整性能计数。
- 初始合法输入/输出地址不重叠、不发生 64-bit 地址空间回绕；覆盖高 32 位非零和 4 KiB 邻界。若要支持地址重叠/回绕，先做约定评审，不由测试默认新增支持。
- soft-abort/transport-error 的失败任务可能已经发生部分外部 W 写入；不能要求整块输出回滚或永远零写入。检查已接受事务收尾、filler 的零 strobe、无成功声明、无旧响应污染下一任务。
- accepted START 后的 preflight 失败与 START 被 CSR 拒绝不同。后者要求不启动 payload；前者需考虑 DMA 可能已接受预取，验证恢复而非无条件要求零 AR。

## 4. 分阶段测试矩阵

下表定义计划 case，不直接存储运行 verdict。P0 是对应里程碑的必需项；P1 是扩展阶段必需项，不是永久可忽略。名称是稳定计划 ID，不保证与 class/runner 一一同名；可追溯映射与子场景状态见 [追溯和判定规则](E:/24212020150/intern/achieve_memory/docs/verification/abi2_uvm_traceability.md)。

| Case ID | 阶段/优先级 | 需求 | 刺激和检查 / 通过条件 |
|---|---|---|---|
| TP-ENV-01 | M1/P0 | R09 | 最小 UVM test 编译/展开/运行；factory、config_db virtual interface、clocking、analysis、objection、受约束 randomize 可用；保存工具/UVM 版本，主动注入 mismatch 必须非 PASS |
| TP-ENV-02 | M1/P0 | R01/R04 | agent 小型协议自测：12-bit 高地址不截断、64-bit 全字节 lane、1/16 beat、AW/W 两顺序、reset 中断等待；monitor 守恒且不重复广播 |
| TP-CSR-01 | M1/P0 | R01 | VERSION/读写/对齐/未映射/RO 写/WSTRB=0及混合字节；AW先/W先/同拍及 B/R stall；响应稳定、shadow 与实际成功写一致 |
| TP-CSR-02 | M1基础/M3完整/P0 | R01/R02 | M1先测未配置 START；busy和已配置下非法 tensor 地址需要后续装载/运行场景。被拒请求不生成 accepted job，不启动新 DMA；保持先前合法任务，不能用未配置拒绝代替其它拒绝原因 |
| TP-LOAD-01 | M2/P0 | R02/R03 | 全模型 portal 装载、descriptor staging、COMMIT、publish；读回可用 metadata，collector 重建已接受内容并匹配不可变模型/程序 fingerprint |
| TP-E2E-01 | M2/P0 | R03/R04/R05 | sample0 从 AXI 顶层跑通；输入地址/4,040 bytes/505 beats，输出地址/16 bytes/2 beats、12 logits 和 padding、job ID、状态/IRQ正确；无意外写，guard 不变 |
| TP-E2E-02 | M2/P0 | R01/R05 | START 的 BREADY 长时间拉低，允许执行早于 CPU 接受 B；expected/actual 可异步到达，不能丢观察事件或把 BREADY 当执行起点 |
| TP-COMP-01 | M2/P0 | R05 | 延迟最终输出 B，且 core 已完成；确认无提前 DONE/成功 IRQ；B 后仅一次成功，必要时用只读观测确认两侧结果到达顺序 |
| TP-COMP-02 | M2/P0 | R06 | STATUS_CLEAR 与 IRQ W1C 分开/组合，IRQ enable 控制、重复清除、下一 START；区分 result 消费、状态清除与中断确认 |
| TP-JOB-01 | M3/P0 | R02/R09 | 同一模型不 reset/reload，连续两条不同输入和地址；任务输出与 metadata 分别匹配，第二次开始前无旧 outstanding |
| TP-JOB-02 | M3/P0 | R09 | 同一 job ID 复用、先失败后成功、先 abort 后成功；用 epoch/submission UID 而非仅 job ID 匹配，零旧响应/expected 残留 |
| TP-LOAD-02 | M3/P0 | R02 | busy 时允许 inactive descriptor staging、staging CLEAR 及其 metadata 写入；模型 portal、任务配置和 active COMMIT 拒绝；任务结束后 COMMIT/new generation 再跑，验证 active 快照不被中途修改（按架构指南既有双 bank 约定澄清，非新增 RTL 行为） |
| TP-LOAD-03 | M3/P0 | R02 | 缺少 descriptor 字节、非法记录/metadata、失败 COMMIT、model/program ID/profile 不匹配；检查明确错误及原 active 是否保留/失效的已批准规则 |
| TP-PREF-01 | M3/P0 | R02/R07 | START 可接受但程序 preflight 失败；无非法计算提交，若已发 DMA 则正确 drain，最终错误且可恢复 |
| TP-DMA-01 | M3/P0 | R04 | 输入/输出分别接近 4 KiB 边界；burst 1～16，首/尾短 burst，总地址与字节守恒，高 32 位地址不截断 |
| TP-DMA-02 | M3/P1 | R04 | 对 ARREADY、RVALID 间隔、AWREADY、WREADY、BVALID 延迟独立施加有界随机干扰；每拍 stable-stall、LAST、ID、strobe 和响应所有权正确 |
| TP-ERR-01 | M3/P0 | R08 | 输入 RRESP、输出 BRESP 错误分别落在首/中/末 burst/beat 可达位置；报告映射与优先级正确，无成功，任务终止并保留必要 drain |
| TP-ERR-02 | M3/P1 | R08 | RID/BID 错误、early RLAST、missing RLAST；D11 普通读错误 RID 不计拍/不释放 owner，首中末拍与 LAST 交叉；区分非法 slave 测试与合法随机模式，检查首错及单次结果 |
| TP-ERR-03 | M3/P0 | R07/R08 | missing RLAST / D11 错误 RID / D12 错误 BID→报告错误但仍 busy→拒绝新 START→仅匹配 RID 的 late RLAST 或匹配 BID 的 B 收尾→新 job 成功；另测无匹配响应时共同恢复；D12 需交叉 core 输出收尾、B 与结果消费顺序 |
| TP-ABORT-01 | M3/P0 | R07 | AR stall、R burst 中、计算中、AW stall、W stall、等待 B 的实际命中；按 D06 区分可接受窗口与 too-late 窗口：core completion/DMA result 已有效时预期 SLVERR 并按原结果收尾，不能要求所有 busy 阶段都接受取消 |
| TP-ABORT-02 | M3/P0 | R07/R09 | abort 与 R/W/B 握手、core completion 的邻近边沿；以实际请求接受条件判定：接受取消则 drain/filler 合法、取消结果只一次、随后任务成功；D06 too-late 拒绝不得改原结果。accepted burst 不丢，两类路径均不能跳过 B |
| TP-RESET-01 | M3/P0 | R07/R09 | 全系统共同 reset/flush 在配置/输入/计算/输出阶段；旧 epoch 作废、无旧 completion；环境 memory slave 同步恢复，禁止伪造仍存活 slave 的成功清空 |
| TP-NUM-01 | M2/P0 | R03/R10 | 首轮消费 hash-bound sample0 golden；错误 oracle/输出字节/任务地址被故意改动时 checker 必须报错（验证环境自身负测试） |
| TP-NUM-02 | M4/P1 | R03/R10 | ABI2 scalar KAT、RNE tie/负数/shift0和63、ACC32/INT64 overflow、SSN五组、RESADD前缀、SiLU pre-LUT；优先复用已有非UVM单元证据，系统层做必要映射锚点 |
| TP-AUDIO-01 | M4/P0 | R03/R09/R10 | 在同一最终快照上重跑现有 core-only 100 条语音；1200 bytes bit-exact，记录批次和复位/reload策略，不能继承 9月9日状态 |
| TP-AUDIO-02 | M4/P1 | R03/R04/R09 | UVM/AXI 先扩展小样本，再100条；同一批次模型只装载一次，检查每job output/guard/IRQ/状态，单独报告AXI成本与批次连续性 |
| TP-REG-01 | M4/P0 | R10 | 同一最终源码快照全量 ABI2 RTL suite＋现有 AXI directed tests＋上述必需UVM case；记录所有退出码/marker/seed/输入哈希，无遗漏必需项 |

## 5. 覆盖率、oracle 和误报控制

2026-10-13 已执行实现：15 个原生 covergroup（含 `checkpoints` 总账）、25 个 coverpoint、8 个 cross。命名组与总账描述同一组义务的不同属性/交叉投影，不累加分母；跨运行采用兼容源码下稳定 bin ID 的命中并集，不平均百分比，也不冒充原生合并数据库。76 次通过运行均有原生百分比与事件计数一致性检查。额外背压观察集合 60/60 单独报告，不加到 129。statement/branch 仍因本机报告/退出工具问题没有有效 DUT 百分比，toggle/FSM 本机选项探针不可用，四类原生代码指标均保持 N/A。

必要功能 bins：CSR 访问类别×AW/W 顺序；任务结果×是否已有运行任务；成功/拒绝 START；输入/输出方向×4 KiB split×首末 burst；合法背压位置×恢复阶段；error 类型×实际 beat 位置；abort 命中阶段×下一任务结果；reset epoch×job ID 复用；model/program generation×reload方式。只交叉可达组合，未命中项用定向补齐；不可达必须说明原因并评审。

每个里程碑要求该阶段 mandatory directed bins 全命中、P0 case 通过、没有未关闭 blocker。随机探索预算按首轮运行成本和未命中高风险 bins 决定；保存每个 seed，不用固定 seed 数量作为门槛。稳定性检查同时记录实际 stall/触发次数。工具不能采集/导出的指标记为 unavailable，不能填零或用自制比例冒充原生覆盖率；工具支持时保存 statement/branch/toggle/FSM 报告并评审缺口，只合并相同兼容快照与配置的覆盖数据库。

原子提交、错误优先级、overflow 等深层内部属性由已有单元/深度 full69 检查补充；不把最终 12 logits 一致当成所有内部实现覆盖充分。

Oracle 分层：

1. 总线 monitor 只产生 observed transaction；collector 按已接受配置形成 command/model/program shadow。
2. 参考子系统使用独立输入快照和受哈希约束的 image/reference；expected 与 DUT 实际 W/R 数据流独立。
3. scoreboard 比较实际写地址、strobe、生效字节、顺序、数量及任务结果；protocol checker 管理 burst、ownership、IRQ/状态及恢复。
4. intent checker 独立比较 stimulus 意图与已接受配置，避免 driver 错写后 DUT 和 reference 同时“自洽通过”。

详细适配和参考模型演进见 [UVM 适配方案](E:/24212020150/intern/achieve_memory/docs/verification/abi2_uvm_adaptation_plan.md)。

## 6. 工具、隔离与退出门槛

- M0：文档/基线可追溯、适配差异明确；D01/D02/D03 已确认，追溯和非空通过规则作为 v1.0 执行约定。
- M1：工具能力自测和环境自身负测试通过，AXI-Lite、burst memory agent 工作；不是只把旧 test 编译成功。
- M2：真实 core＋Macro 行为模型的单样本 AXI 闭环及完成/中断检查通过；禁止 placeholder expected、绕过 portal 或替换 core 行为模型凑通。
- M3：连续任务、异常恢复、reload 必需场景和有界随机覆盖达标；确认没有跨模块协议/所有权 blocker。
- M4：同一快照回归证据齐全，waiver 清楚；仍不宣称 ASIC/形式/生产镜像完整性签核。

每次运行保存：实际 RTL/TB/UVM/工具脚本/模型文件哈希，工具与 UVM 版本，compile/elab/sim 命令与退出码，seed，case ID，fixture SHA，accepted/expected/actual/completed/aborted 计数，功能覆盖命中、首错和测试超时信息。普通正测试出现 UVM error/fatal、oracle不匹配、剩余owned事务、超时、缺失PASS标志或必需阶段未命中均不能 PASS；错误注入和环境负测试使用下述两级判定，绝不全局屏蔽错误。

环境自身负测试：故意破坏数据的子运行必须被 runner 判为失败，且只命中预定 checker、次数准确，无其它工具/协议错误或超时；外层 harness 验证这些条件后才记为预期拒绝通过。DUT 异常处理测试则只对指定事务/阶段/次数的预期 slave 违规作精确分类，其余 checker 持续开启。early RLAST、最终已握手 beat 缺 RLAST、额外 late RLAST、一直无 R 响应分别记账，不能统一按 timeout 归类。

非空通过按用例类型定义：固定单样本成功需1个 accepted job、505个输入beat、2个输出beat、12个logits和4个padding字节比较、1个匹配终止结果以及0个未匹配/重复事件；拒绝 START 需明确拒绝响应与零新 job/新 DMA；abort/reset 需记录已接受事务的完成或共同恢复取消。missing-RLAST 中间检查允许持有旧 burst，最终必须通过 late-RLAST/共同恢复明确收尾，不能清空账本凑通过。

工具 gate 固定 XSim 2021.1，实际 UVM 1.2 库/编译选项需记录和实测；factory/config_db/virtual interface/clocking/TLM/objection/randomize 是基础必需项。SVA、covergroup及数据库导出分别探测；若不可用，明确使用有自测的过程式 checker/事件计数并标记原生指标 unavailable。首版离线 golden 不依赖 DPI。

timeout 分开记录 wall-clock、job 进度和合法从设备最大响应延迟；正常随机 slave 采用有界公平响应。missing RLAST 故障测试不承诺若干拍自动 idle：观察区间内验证 busy/owner 保留后主动执行 late RLAST/共同恢复。不得无限等结束，也不得把测试 watchdog 误称为 DUT watchdog。

以后 RTL 只改流水拍数：保持事务级 scoreboard 不变，更新独立性能预算和对应 unit 精确拍数，重新绑定源哈希与回归；若改数值 ABI、CSR、任务生命周期或恢复能力，必须更新需求和用例评审，不能只调 timeout。
