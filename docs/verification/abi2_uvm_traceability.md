# ABI2 UVM 需求追溯与执行判定

2026-10-13 KWS 独立增量：[执行覆盖报告](../../output/abi2_kws_execution_coverage_20261013.md)及[采样方法](abi2_kws_execution_coverage.md)将 TP-NUM-02 / R03 / R10 的固定 69 条指令映射连接到真实 command/retire 握手，按 job/descriptor/op tag 匹配，138/138 bins 命中。W3 完整数值 scoreboard 及独立审计通过；这仅补充执行映射证据，不能替代算术边界和逐层 tensor 比较，也不与下述 129-bin 统计合并。

2026-10-13：[功能覆盖闭合报告](../../output/abi2_functional_coverage_progress_20261013.md)记录 76/76 次真实通过运行及独立审计，当前声明的 **129/129 项功能义务全命中（100%）**。对应增量追溯如下；未把局部义务全命中外推为整个系统 case、全 NPU/KWS 数值功能或本轮 100-audio 签核。

| 计划范围 | 本轮实际观察与检查证据 | 关闭边界 |
|---|---|---|
| TP-CSR / TP-JOB / TP-COMP | CSR 类别与 AW/W 顺序、START 接受/拒绝、结果与重叠 START；独立 CSR/作业 scoreboard | 129 项集合中的对应义务 |
| TP-DMA / TP-ERR | 4 KiB 拆分及首/末 burst；RID/RRESP/RLAST/BRESP/BID 位置、排空和后续数值成功 | 固定 sample0/full69 的声明错误与传输组合 |
| TP-ABORT / TP-RESET | 各阶段取消、hard/flush、job ID 同/异；配置 reset 必须有真实在途 COMMIT，parameter reset 有实际响应握手证据 | 取消、pending、内存 guard、后续成功作业均检查 |
| TP-LOAD / TP-JOB | 实际 publish/COMMIT 形成的 model/program generation 变化；hard reset 后完整重载 | generation 关系覆盖不等于所有加载方式已验证 |
| TP-DMA-02 | mixed seed 1/7/19/73，zero/short/medium/long/edge profile；另列 60/60 背压观察投影 | 不与 129 项累计，不代替任意随机错误交叉 |

采集器实际为 15 个原生 covergroup（含 `checkpoints`）、25 个 coverpoint、8 个 cross；命名组是相同义务的重复投影。每次运行核对原生覆盖与观察计数，汇总使用稳定 bin ID 并集，不声称原生数据库合并。历史 simulator exit=3 失败尝试保留，原 case 同冻结源码实际重跑 PASS 后才纳入，失败尝试不计覆盖。statement/branch/toggle/FSM 原生代码覆盖百分比仍为 N/A。以下历史结果与当时未关闭项保持原日期范围。

2026-09-22：TP-AUDIO-02 的[固定 100 条多语音 AXI/UVM 节点](../../output/abi2_uvm_audio100_report_20260922.md)已联合验收。100/100 任务、1200/1200 logits bytes 和 400 padding bytes 正确；50 个两任务批次，50 普通/50 跨页布局，五通道 mixed 0..31 周期延迟。TP-E2E-01/02、TP-JOB-01/02、TP-DMA-02 获得选定正常路径增量证据；参考 6 项正负测、65 项 host 和两任务 smoke 通过。分类 97/100 不作为 RTL 门槛。生产 RTL/规则未改；不关闭 core-only TP-AUDIO-01、单次连续 100-job、任意模型/错误交叉或整体 M3/M4。范围见[验收清单](abi2_audio_closure.md)。

2026-09-21 后续随机增量：TP-DMA-02 的[有界背压验收清单](abi2_backpressure_closure.md)已通过；[阶段报告](../../output/abi2_bounded_backpressure_report_20260921.md)记录 60/60 必需实际命中、19 次新增 DUT 仿真、12 项 UVC/checker 自测、59 项重跑定向回归和 45 项 host 测试。独立被动 timing monitor 的观测进入 subscriber，host 联合审计检查命中、五通道独立性、同 seed 重放及原始证据。五种恢复交叉为 TP-ABORT-01/02、TP-RESET-01 提供增量证据，不关闭任意错误/配置交叉或最新版 100-audio。生产 RTL、独立数值 oracle、D01–D12 不变。

2026-09-21 已完成本轮有界定向异常／恢复节点：[阶段报告](../../output/abi2_exception_matrix_report_20260920.md)与[59 项用例索引](abi2_exception_matrix_cases.md)。同一 recovery-final 基线的 59/59 项真实 DUT UVM（55＋4）、23 项 RTL 单测、58 组 DMA-only、21 项 checker 自测、28 项 host 测试通过，联合源码／原始日志审计通过。共同 hard flush 的 loader、preflight 与执行子模块永久等待缺陷已修复，D01–D12 不变。本结论仅关闭报告列举的定向集合；随机交叉、任意配置半事务组合、全量最终 RTL suite 与最新版 100-audio 未关闭，整个 M3/M4 不整体签核。下文旧状态均保留其历史日期范围。

2026-09-20 配置增量：[配置/preflight 报告](../../output/abi2_uvm_config_preflight_report_20260920.md)。TP-LOAD-03：11 类拒绝 + active 保留推理 + 修复 COMMIT 后推理 PASS。TP-PREF-01 / TP-JOB-02：descriptor 0/34/68 非法 opcode 的三次 accepted START 失败、精确 code/detail/index、零 payload/compute、第四次修复后数值任务 PASS。仅覆盖这些子场景；参数记录/形状错误与全矩阵未关闭。

2026-09-20 当前增量：TP-ERR-02/03、TP-RESET-01 新增已批准 D12 错误 BID 保留 owner、重复错误 B、匹配 B / 共同 flush 及下一完整数值任务。36 组写侧单测、10 组读侧单测、2 项 smoke、5 条完整 UVM 恢复、78 项 host 与审计通过；[D12 报告](../../output/abi2_d12_fix_report_20260920.md)。当前生产基线 D12，完整矩阵未关闭。[D11 flush 与 BID 评审](../../output/abi2_d11_flush_bid_review_20260920.md)是修复前历史，不再表示 BID 待决。

TP-ERR-02/03：D11 普通 ST_READ_DATA 错误 RID 隔离方案已获批准，DMA 已修改。独立 D11 基线与实测状态见 [D11 报告](../../output/abi2_d11_fix_report_20260920.md)。此前 8 组 DMA-only 刻画保留为历史证据；matching-RID early-LAST 行为不变。完整错误位置/随机交叉矩阵仍未关闭。

D10 已批准（2026-09-20）：poisoned-drain 中错误 RID 不释放 owner；12 组 DMA 单测及 D10/D03/D09 三项完整恢复 UVM 均通过，各有后续成功推理，独立审计通过。TP-ERR-02/03 定向结果及未关闭范围见 [当前报告](../../output/abi2_d10_fix_and_uvm_progress_20260920.md)。旧待决记录和旧快照不改写为最新 RTL 回归。

新增待决项（2026-09-20）：[错误 RID 的 late-RLAST 恢复判据](../../output/abi2_dma_late_rid_review_20260920.md)。四组 DMA 单元刻画、294 checks，已确认错误 ID 也释放 owner；属于 TP-ERR-01/03、TP-RESET-01 的合同边界审查，不是 UVM E2E 验收。生产 RTL 不变，等待用户决策。

执行补充（2026-09-20）：[D08 报告](../../output/abi2_uvm_d08_config_flush_report_20260920.md)给出 4 个配置在途 flush 场景及 1 个合法地址 metadata 加强版，均包含恢复后的完整 sample0 推理；对应 TP-RESET-01、TP-LOAD-01/03 的部分闭合证据。checker 正/负自测、62 项 host 测试及 source-bound 联合审计通过。首拍 RRESP 错误叠加末拍 missing-RLAST 的刻画完成后，用户已批准 D09 保留首错锁存（Spec v1.3）；原始报告及审计保留批准前状态，不改写为批准后的新运行，不关闭完整异常矩阵或最新 100-audio。

执行补充（2026-09-17）：[写取消及 DMA 恢复报告](../../output/abi2_uvm_dma_recovery_report_20260917.md)给出 7 个 DUT 子场景、6 个 collector 正测、10 个精确拒绝负测、58 个主机测试与独立哈希审计。missing-RLAST 已有 late-last 和配置静止条件下共同 flush 的实际证据；硬复位、配置中途 flush 和其他错误位置仍未关闭。D08 不回滚规则已获用户批准并写入 Spec v1.2；批准不是重叠测试通过。早期下文“未测试”描述保留其历史阶段范围。

更新（2026-09-17）：D07 用户已批准，TP-ABORT-02 的 [accepted-ABORT/completion 邻边](../../output/abi2_uvm_abort_completion_race_report.md)已实施 CSR 修复，使用独立取消期望替代探索模板；[本轮报告](../../output/abi2_d07_abort_join_fix_report.md)记录干净回归结果。原 FAIL 不改写，D06 不扩窗，TP-ABORT 整体尚未关闭。

## 读突发 abort 执行补充（2026-09-16）

[本轮报告](../../output/abi2_uvm_read_abort_report.md)：TP-ABORT-01/02 新增首个 R burst 中途取消、旧 owner 排空期间 START 拒绝，以及不 reset/reload 的下一次完整数值任务。读侧为合法 16-beat burst，不能算作 TP-ERR-03 / D03 missing-RLAST 已验证。具体计数与最终运行状态以报告和独立日志为准，整个恢复 testplan 尚未关闭。

## 计算阶段 abort 执行补充（2026-09-16）

D06 已于 2026-09-16 获用户批准保留拒绝：TP-ABORT-01/02 的 core-complete/B-outstanding 窗口预期 ABORT=SLVERR，随后按原任务结果收尾；不能算作取消成功。统一合同见 [Spec](../../spec/abi2/abi2_interface_contract_spec.md)。下述原始记录的 `late_abort_contract_approved=false` 保留批准前历史状态，不改写为新运行证据。

[实际 DUT 与 collector 自测](../../output/abi2_uvm_abort_lifecycle_report.md)：TP-ABORT-01 的无 outstanding 计算阶段、TP-JOB-02/TP-ABORT-02 的先取消后同 job ID 成功通过；2 accepted / 1 aborted / 1 success / 2 matched，不 reset/reload，pending=0。第二项跨页并逐字节匹配独立 logits。collector 4 正测、8 精确负测通过。不能据此关闭整个 TP-ABORT-01/02；R/W drain、missing-RLAST、flush 等仍待测。

## busy 配置与 staging 执行补充（2026-09-16）

[实际 DUT 报告](../../output/abi2_uvm_busy_config_report.md)：TP-LOAD-02/TP-CSR-02 的 29 次 busy 拒绝、276-word inactive staging 读写、第一任务结果不变、idle COMMIT generation 1→2、第二任务完整推理通过；不 reset/reload，复用 job ID，第二任务跨 4 KiB。此处 staging 是同程序重填，不代表任意模型 reload；异常恢复仍需独立报告。TP-LOAD-02 的文字按既有架构指南澄清为允许 busy inactive staging，未更改 RTL 行为。

## W3c 执行补充（2026-09-16）

[报告与范围](../../output/abi2_uvm_stage_w3c_report.md)：TP-JOB-01 两不同输入无 reset/reload、TP-JOB-02 同 job ID 不同 UID、TP-DMA-01 高地址/跨页主场景通过，未关闭异常与随机组合。D05 用户批准保留 RTL 的 exclusive-end 必须可表示规则；对应 TP-CSR-02，reference/边界测试已同步，[D05 定向回归通过](../../output/abi2_d05_address_contract_report.md)：8 项参考检查、两次真实拒绝及恢复普通地址后的完整推理。

## W3 执行补充（2026-09-16）

[W3 报告](../../output/abi2_uvm_stage_w3_report.md)提供真实单任务及 D04 的证据，不以历史组件自测代替 DUT 验证。

| 需求/用例 | 实际证据 | 状态边界 |
|---|---|---|
| R02/R03、TP-LOAD-01 | 全 bank/LUT/descriptor 真实 AXIL 装载；publish 后 COMMIT；active generation/ID 读回；W2b 完整字节绑定 | 固定 sample0 正向主链路通过；异常装载待测 |
| R03/R04、TP-E2E-01 | 505 R / 2 W、12 logits+4 padding、guard、冻结输入与外部内存、16,667 Macro compute | 单任务通过；不同输入/连续任务/跨页尚未执行 |
| R01/R05、TP-E2E-02/TP-COMP-01 | 185 R 在 START B handshake 前；core-before-B=1；无提前 DONE/IRQ CSR 读；final-B→IRQ 两拍 | 定向有界延迟通过，不代表随机覆盖闭合 |
| R06、TP-COMP-02 | IRQ mask/unmask、pending 保持、STATUS_CLEAR 不 ACK IRQ、重复 W1C、最终 idle | 这些子场景通过，全部交叉仍未关闭 |
| R01、TP-CSR-01 / D04 | 六地址零 WSTRB 保持数据/有效状态；非零 mask 仍失效；不重新 publish 直接完整推理 | 用户已批准；[修复后定向回归通过](../../output/abi2_d04_metadata_noop_report.md)。修复前 characterization 仅保留历史证据 |

最终 ordinary/characterization 均无 UVM_ERROR/FATAL、pending=0；40 项 host 单测通过。W3 新 collector 只处理当前合法成功任务，不声称已实现 W4 的错误/drain/flush 对账；M2/testplan 不整体关闭。

## W2b 执行补充（2026-09-15）

[W2b 最终结果](../../output/abi2_uvm_stage_w2b_report.md)：固定 sample0 的 reference adapter 已实现并通过组件验证；系统 case 关闭门槛不变。

| 需求/计划 | 实际检查 | 证据与边界 |
|---|---|---|
| R03/R10、TP-NUM-01 | Host SHA256/image section/packed-reference 重算；SV W2B_BIND | 每个成功快照绑定 49,176 字节，12 logits 独立重算一致；不是 DUT 数值任务 |
| R02/R03、TP-LOAD-01 | W2_CONFIG/ORDER、W2B_BIND | 27,951 个合成配置请求重建真实 fixture；真实 portal 装载尚未执行 |
| R01/R09、TP-E2E-02 | W2B_DUP、候选/首次响应/握手计数、W2_JOB_* | 两个同 job ID/不同 UID 的合成任务、一个 actual-first；无实际 BREADY stall 证据 |
| R03/R10、环境自检 | 17 类 SV 精确拒绝；Host 文件/参考篡改拒绝 | SV 普通子 verdict 为 FAIL，外层按指定错误接受；34 项 host 测试不计 SV 仿真 |

`CHK-FIXTURE-BIND` 的固定 sample0 实现为 `W2B_BIND`，下方历史表中的待实现项目应结合本补充阅读。TP-E2E、TP-COMP、实际 DMA/guard/IRQ 与 M2 仍未关闭，没有新增 NPU coverage 百分比。

## W2a 执行补充（2026-09-15）

详见 [最终 W2a 结果](../../output/abi2_uvm_stage_w2a_report.md)。以下为新增已实现 checker 的实际范围；不改下文系统 case 的关闭门槛。

| 需求 | 实际 checker/自测 | 当前证据与边界 |
|---|---|---|
| R01/R02 | W2_CONFIG_ADDR/X、W2_ORDER/RESPONSE/START_CONFIG；W2_DUT_SHADOW/COUNTS | w2 合成 staging/portal/START 事件；w2csr 的 36 个真实基础事务。TP-LOAD 全模型未执行 |
| R09 | W2_JOB_ID/DUP、W2_EPOCH、W2_JOB_PENDING/ACCOUNTING、W2_SELFTEST | 深拷贝/冻结、same job ID/不同 UID、actual-first、明确 reset 取消自测。真实跨任务/恢复未执行 |
| R04/R05/R10 | W2_JOB_ADDR/BYTE/COUNTS/SIZE/STATUS、W2_COMP_AFTER_B、W2_EXPECTED_SHAPE | 合成摘要匹配与精确注错；不是实际 AXI job 的 beat/guard/completion 验证 |
| R07/R09 | W2_RECOVERY_KIND、W2_DUT_RESET | 实际 POR 识别；含糊 reset/flush 事件的预期拒绝。flush 持久状态对账仍待 W4 |

新增 runner 为 `scripts/run_abi2_uvm_w2.py`，`w2` 组件自测与 `w2csr` 实际 DUT 控制面在报告中分开记录。16 类负测保持普通 FAIL + 外层预期拒绝 PASS，不合并成正常 DUT PASS；下文 W1 原始记录和规则保留。

版本 1.0，2026-09-12。配套 [testplan](E:/24212020150/intern/achieve_memory/docs/verification/abi2_w8a8_testplan.md)。

需求/用例存在、源码存在、编译通过、仿真通过和覆盖关闭是不同状态。下表后续阶段的 checker/COV 名称是稳定规划 ID，不代表已有对应 class 或 coverage database。实际运行以独立 runner 的 `report.json`、源哈希和日志为准；部分子场景通过不得将整个 case 标为 PASS。

## 1. 需求到验证责任

| 需求 | Case ID | Checker / assertion ID（未来实现注明） | Coverage ID / 实際事件 | 证据入口 |
|---|---|---|---|---|
| R01 | TP-ENV-02、TP-CSR-01/02、TP-E2E-02 | AXIL_*_STABLE、AXIL_*_X、CHK-CSR-INTENT/RESPONSE/ORDER/NODMA；E2E检查待实现 | COV-AXIL-ORDER（aw_first/w_first/same）、COV-AXIL-STALL（B/R）、COV-CSR-ACCESS（high/rejected/zero/sparse） | axil/csr suite 日志；START运行时背压由未来E2E补充 |
| R02 | TP-CSR-02、TP-LOAD-01/02/03、TP-PREF-01、TP-JOB-01 | CHK-CSR-NODMA；待实现 CHK-LOAD-PUBLISH/COMMIT/SNAPSHOT、CHK-START-REJECT、CHK-PREF-DRAIN | COV-START-UNCONFIG；待实现 COV-START-BUSY/ADDR、COV-LOAD-GENERATION/REJECT、COV-PREF-RECOVER | csr基础；loader/job运行报告待实现 |
| R03 | TP-LOAD-01、TP-E2E-01、TP-NUM-01/02、TP-AUDIO-01/02 | 待实现 CHK-FIXTURE-BIND、CHK-JOB-LOGITS/PADDING；复用独立ABI2 scalar/full69检查 | 待实现 COV-NUM-EDGE、COV-MODEL-FINGERPRINT、COV-AUDIO-SAMPLE | 当前核心/数值回归与未来AXI任务报告分别保存 |
| R04 | TP-ENV-02、TP-E2E-01、TP-DMA-01/02、TP-AUDIO-02 | MEM_PROTOCOL（agent自测）；待实现 CHK-DMA-ADDR/BYTE-COUNT/GUARD | COV-MEM-BURST/SPLIT/LANE/STALL；待实现 COV-DMA-JOB-INPUT/OUTPUT | memory只证明UVC；DUT搬运另需AXI任务报告 |
| R05 | TP-E2E-01/02、TP-COMP-01 | 待实现 CHK-COMP-AFTER-B/ONCE、CHK-START-AVAILABLE | 待实现 COV-COMP-CORE-FIRST-B-STALLED、COV-START-BREADY-STALLED | 未来对应job账本、B/CSR/IRQ时戳 |
| R06 | TP-COMP-02 | 待实现 CHK-IRQ-LEVEL/W1C、CHK-STATUS-CLEAR/NEXT-START | 待实现 COV-IRQ-CLEAR-ORDER、COV-STATUS-NEXT-JOB | 未来CSR成功结果生命周期报告 |
| R07 | TP-PREF-01、TP-ERR-03、TP-ABORT-01/02、TP-RESET-01 | 待实现 CHK-ABORT-DRAIN/FILLER、CHK-RESET-EPOCH、CHK-MISSING-LAST-OWNER | 待实现 COV-ABORT-ACTUAL-PHASE/EDGE、COV-RESET-OWNED、COV-MISSING-LAST-RECOVER | UVC reset自测仅为基础；DUT恢复报告另存 |
| R08 | TP-ERR-01/02/03 | 待实现 CHK-FAULT-DETAIL/PRIORITY、CHK-MISSING-LAST-ONCE/OWNER | 待实现 COV-FAULT-TYPE/BEAT、COV-MISSING-LAST-LATE/RESET | 故障注入脚本、指定预期违规记录、恢复后新job |
| R09 | TP-ENV-01、TP-JOB-01/02、TP-LOAD-02、TP-ABORT-02、TP-RESET-01 | CHK_PROBE_DATA/COUNTS、AXIL_COPY/MEM_COPY；待实现 CHK-JOB-UID/SNAPSHOT/PENDING | COV-ENV-NONEMPTY；待实现 COV-JOB-ID-REUSE/EPOCH/ACTUAL-FIRST | probe/UVC对象自测＋未来跨job账本 |
| R10 | TP-NUM-01/02、TP-AUDIO-01、TP-REG-01 | runner非空/错误/哈希规则；待实现 CHK-JOB-EXACT/REG-INPUTS | COV-ENV-NEGATIVE-HIT；待实现 COV-REG-SAME-SNAPSHOT | report.json、negative子运行、独立scalar/full69/core100/AXI证据索引 |

## 2. 首轮目标与非空通过

| 运行 suite | 对应计划范围 | 必需计数与检查 | 明确不覆盖 |
|---|---|---|---|
| probe | TP-ENV-01 | 12次已检查约束随机化、12个真实观察、12次数值比较；factory override成功；正测UVM error/fatal=0；负测仅指定checker命中并被runner拒绝 | 不是DUT或数值ABI验证 |
| axil | TP-ENV-02的AXIL部分 | 请求/首次响应/完成/取消守恒；AW/W顺序、高地址、WSTRB、背压、reset/flush确实发生；active/passive观察一致；最终pending=0 | 独立小型HDL slave，不证明真实CSR语义或完整任务 |
| memory | TP-ENV-02的AXI部分 | 独立HDL master的1/16beat、高地址、边界两burst、全/部分/零strobe、R/W/B背压、共同reset；独立byte oracle、快照deep-copy/freeze、精确事件计数与pending=0 | 不证明DUT生成正确DMA请求；暂不提供非法slave故障模式 |
| csr | TP-CSR-01基础、TP-CSR-02未配置子场景 | 真实DUT；逐次intent与被动请求比较，首次响应与完成均比对；每请求恰好1次可见响应/1次完成；最终零pending、零payloadVALID、零compute、busy/IRQ=0 | 没有有效模型/程序，不能宣称busy/已配置地址拒绝、full69、logits、completion join已通过 |

每个 suite 的 `ABI2_UVM_RESULT` 仅为必要标志；runner还需模拟器正常退出、零非预期UVM错误、计数非零、pending=0、源码运行前后稳定。stdout里的PASS或工具exit=0均不足以单独通过。

后续成功job门槛：固定sample0为1个accepted job、505输入beat、2输出beat、12 logits和4 padding逐字节比较、1个终止结果；没有重复/未匹配事件或越界写。burst数可随地址边界变化，不用固定burst数误判。失败、abort和reset采用自己的终止/取消分类，不要求成功输出数量。

## 3. 错误注入的两级结果

1. 正常运行：任何UVM_ERROR/UVM_FATAL、协议错、超时、工具异常均失败。
2. 环境负测子运行：必须被普通verdict拒绝；报告精确checker ID及次数，不能含其它checker错误、工具异常、超时、重复PASS标志、空比较或pending残留。
3. 外层harness：只有确认上述预期拒绝后，才记录该环境负测通过。子运行本身不改名为普通PASS；不使用全局report catcher把所有UVM_ERROR降级。
4. 未来DUT错误恢复：指定事务UID/阶段/次数的坏slave行为单独登记；其他检查继续启用。缺少最终RLAST、early/late RLAST和无响应分别定义。无响应测试的观察预算属于TB公平性/超时约定，不是硬件watchdog。

missing-RLAST已获用户批准：错误可见但busy保留，禁止新任务；观察后用late-RLAST或共同恢复收尾。中间持有事务不是测试失败，未按约定收尾就结束则不能PASS。

## 4. 工具能力与覆盖解释

固定 XSim 2021.1。UVM基础能力必须由真正SV UVM测试证明，并保存实际库版本。SVA与covergroup分别编译/运行探测；SVA需故意制造违反以证明断言有效，覆盖数据库导出需真实产物证据。DPI本阶段不使用。

过程式checker和observed事件计数是可审计的检查/定向覆盖证据，不冒充原生code coverage百分比。原生采集/导出不可用时明确 unavailable；即使covergroup采样可用，也不自动宣称所有数据库导出、合并和覆盖签核能力已经可用。

源码、include、实际UVM库、工具版本、runner、命令、种子和日志一起绑定每次报告。历史43文件规划基线保留原捕获时间和历史证据属性；新测试报告独立保存新输入，不将历史core100自动升级为当前AXI/UVM PASS。

可使用 [独立证据审计脚本](E:/24212020150/intern/achieve_memory/scripts/audit_abi2_uvm_runs.py) 从分次运行中选择当前源码对应的已通过suite：重新检查编译/展开/仿真日志和当前哈希，并拒绝原报告已经记录选中输入在运行期间变化的情况。必须同时具备四个suite，不能以负测或零检查补足。父报告若因另一suite失败而整体FAIL，保留该FAIL及被拒候选，只把未受影响、单独验证通过的suite纳入新审计结果；这不是覆盖数据库合并，也不把失败运行重新标记为PASS。
