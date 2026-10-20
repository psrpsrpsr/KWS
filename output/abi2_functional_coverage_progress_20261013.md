# ABI2 功能覆盖进度与审计结果（2026-10-13）

实测功能覆盖 **129/129 = 100.00%**；最终纳入统计的 76 个 case/seed 均通过并完成独立审计。达到所声明 129-bin 范围的 95% 目标。

最后完成时间：2026-10-13 04:06:49 +0800。该百分比不代表完整 NPU/KWS 功能签核；statement/branch/condition/toggle/FSM 代码覆盖率均为 **N/A**。

## 统计范围与实际执行

| 项目 | 已核实结果 |
| --- | --- |
| 独立功能义务 | 129 个；无豁免，未命中项保持开放 |
| 原生 SV 结构 | 15 个 covergroup、25 个 coverpoint、8 个 cross |
| 统计关系 | checkpoints 与 14 个命名组为同一 129-bin 集合的两个视图，不能相加 |
| 合并方法 | 通过运行的稳定 bin ID 命中并集；不是百分比平均，也不是 xcrg 原生数据库合并 |
| 定向计划/实测 | 67 个计划 case / 67 个实测 case/seed |
| mixed 随机种子 | 1, 7, 19, 73 |
| 额外等待 profile | edge@1, long@1, medium@1, short@1, zero@1 |
| 样本边界 | 认证的 sample0/full69 fixture；本轮不代表重新跑完 100 音频或完整数值边界集 |
| 旧诊断结果 | 源码变化、旧模型及 observer-only probe 均未合入本次 DUT 统计 |

模型口径：首次接受作业只建立代次比较基线，不计 reload；恢复成功仅绑定紧接的 accepted 作业；configuration reset 必须有实际未完成配置事务，idle reset 不计该类。跨硬复位代次数字相同不表示配置保留。

## 命名 covergroup 覆盖

| covergroup | 检查内容 | 命中/总数 | 覆盖率 |
| --- | --- | --- | --- |
| csr_write | CSR 写类别 × AW/W 顺序 | 24/24 | 100.00% |
| csr_read | CSR 读类别 | 4/4 | 100.00% |
| start_decision | START 接受/拒绝 | 3/3 | 100.00% |
| terminal_result | 结束结果 × 重叠 START | 6/6 | 100.00% |
| dma_boundary | DMA 方向 × 4 KiB 边界 × 首尾 burst | 8/8 | 100.00% |
| read_response_error | RRESP 错误 × beat 位置 | 6/6 | 100.00% |
| read_id_error | 错误 RID 位置 | 3/3 | 100.00% |
| read_last_error | 提前/缺失 RLAST | 3/3 | 100.00% |
| write_response_error | BRESP 错误 × burst 位置 | 6/6 | 100.00% |
| write_id_error | 错误 BID | 1/1 | 100.00% |
| abort_recovery | ABORT 阶段 → 紧接作业成功 | 7/7 | 100.00% |
| reset_recovery | 复位类型 × 阶段 × job ID 复用 → 紧接作业成功 | 36/36 | 100.00% |
| reload_generations | 上下文 × 模型/程序代次变化 | 12/12 | 100.00% |
| backpressure_recovery | 中断方式 × 背压通道 → 紧接作业成功 | 10/10 | 100.00% |

交叉组的边缘 coverpoint 权重为 0，组分母由 cross 决定；每轮原生组百分比已与对应稳定 bin 计数校对。

## 未命中的独立检查点

该 129-bin 集合没有未命中点；这不扩展为完整 testplan 已关闭的结论。

## 原始失败与恢复执行历史

保留 1 次原始失败 attempt，失败事件不计覆盖命中。下面的通过 witness 是后续独立重试；重试通过不代表根因已查明或消除。

| case/seed | 原始失败 | 原始/归档日志 | 后续通过 witness |
| --- | --- | --- | --- |
| covconfig_hard_0@seed=1 | exit=3; timeout=False; Simulator command interrupted; Simulation engine not responding; terminated in an unexpected manner; 根因未知 | [原始](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_0/run_1_covconfig_hard_0.log) / [归档](../build/abi2-recovery-pilot-20261013-012830-3709838a/failed_attempt_3_covconfig_hard_0.log) | [covconfig_hard_0@seed=1](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covconfig_hard_0_seed1/simulation.log) |

| checkpoint | 保留 PASS/剩余重跑/原计划 | 执行并发限制 |
| --- | --- | --- |
| [原始失败报告](../build/abi2-uvm-exception-20261013-010320-92c9f367/report.json) | 5/63/68 | 2; runtime ThreadPoolExecutor cap; full snapshot inventory retained |

[原始 failed controller](../build/coverage-closure-controller-20261013.json)：RuntimeError: directed-v3 failed; logs and partial report retained。

旧 v2 诊断曾因首次装载误记 generation 变化而被主动停止；不能把其被停止内核的 exit=3 归为本轮自然异常，也不能合入本轮统计。[superseded 说明](../build/abi2-uvm-exception-20261013-003522-52c0184e/superseded.json)。

## 独立背压观察投影与随机多样性

同一批通过日志另按预先定义的自定义模型得到 **60/60**。这 60 个观察投影不是新增原生 covergroup，不能与 129 相加。

| mixed seed | 实际等待/位置直方图 SHA-256 |
| --- | --- |
| 1 | 7fba7f32f4c28f5fda118cdc6f617718c2f548da4ec9db245927527082a3d4c9 |
| 7 | c57daa08ef3a384367fdf1a493157e06aba17875314936d30dc801ff17720550 |
| 19 | f7e82e41417e7df9795e338353e354c4aa4e03b77cafd11911524ef1b0e0681b |
| 73 | 9703d4d28eee99578440964c3e49f5d972aeda6931bc45251c06078f5af855f7 |

不同直方图数量：4。哈希基于 monitor 观察，仅证明所观察直方图的差异；不能由此声称完整随机空间已覆盖。zero/edge 为固定延时范围。

未命中的独立背压投影：无。

## 代码覆盖率与官方依据

| 类型 | 当前百分比 | 依据/限制 |
| --- | --- | --- |
| Statement / Branch / Condition | N/A | 2021.1 官方支持；本机报告进程访问冲突，未获得有效 DUT 报告 |
| Toggle | N/A | 本机 2021.1 拒绝 t；新版官方文档列出支持 |
| FSM | N/A | 本机拒绝 f；2025.2/2026.1 官方四类列表未包含 FSM |

HTML、text、相对路径 + fullfile 三种最小报告变体均在数据库恢复后进入 Terminal Report 时以 `0xC0000005` 退出；未得到可用百分比，根因未确认。[保留证据](../build/abi2-codecov-investigation-20261013/report.json)。

早先分别启用 s/b 的纯 `--R` 自动退出保存实验也在 xcrg 报告阶段失败；仿真退出为 0，没有显式 write_xsim_coverage。因此不能将显式保存视为异常的必要条件，尚无已验证的自动保存 workaround。[自动保存历史证据](../build/abi2-codecov-autosave-review-20261013/report.json)。

另将相同源内容复制到短 ASCII 目录，以 `xvlog --sv probe.sv`、`--cc_dir .` 全新编译；编译/展开/纯 --R 仿真均退出 0，但 xcrg 仍在恢复数据库后以 `0xC0000005` 失败。相对源路径尚不能解决本机问题。[单次相对源路径实验](../build/ccrel_20261013/report.json)。

另一次报告实验先通过 GetConsoleMode 确认 console stdout，再直接继承该句柄；无外部 stdout 重定向、未新建窗口，xcrg 仍返回 `0xC0000005`，无 HTML。内部工具 log 不含 Terminal Report 标题，工具 PTY 中看到的标题另存明确标注的人工转录。[单次 console 实验](../build/ccconsole_20261013/report.json) · [人工转录片段](../build/ccconsole_20261013/console_excerpt_manual_transcription.txt)。根因仍未知，已停止继续尝试 xcrg。

本机另一 2019.2 安装的 xelab help 只列 functional coverage 参数，未提供 cc_type 等代码覆盖入口；没有启动该版本的新 probe，亦未跨版本读取数据库。[只读帮助证据](../build/cchelp_2019_20261013/report.json)。

XSim 2021.1 并非不支持代码覆盖：[UG900 2021.1 参数](https://docs.amd.com/r/2021.1-English/ug900-vivado-logic-simulation/xelab-xvhdl-and-xvlog-xsim-Command-Options)明确支持 s/b/c；[UG900 2026.1](https://docs.amd.com/r/en-US/ug900-vivado-logic-simulation/Code-Coverage-Support)列出 line/branch/condition/toggle。[完整调研](../docs/verification/xsim_coverage_research_20261013.md)。

## 可复核证据链

| 检查 | 审计结果/数量 |
| --- | --- |
| controller / final report / audit | completed；三个结果相互绑定，final audit 已重新计算 |
| 计划与实测 case/seed | 76 对唯一且完整；无复用同一原始日志 |
| 源码/fixture 输入 | 276 个已记录文件哈希复核通过 |
| 工具入口/已记录 UVM 库输入 | 8 个文件哈希复核通过；不声称整个安装目录全部纳入 |
| 编译快照 | 3 个 worker、24 个快照文件；编译时哈希、文件集合与 worker 对应复核通过 |
| 覆盖数据库 | 76 个非空数据库文件，哈希复核通过 |
| 原始日志检查 | UVM errors/fatals 为 0，非空独立检查、pending=0，case 专项证据与原生覆盖校对通过 |
| 随机种子 | XSim 命令、BP_SEED 与 ABI2_BP_CONFIG 实际 seed/profile/mask 一致 |
| 覆盖采样器独立自测 | 24/24 检查通过，三阶段退出 0；来源哈希不变，合成事件不进入 DUT 覆盖 |
| 联合 Python 主机检查 | 64 项检查通过；不与仿真 case 或功能 bin 相加 |

[最终原始报告](../build/abi2-coverage-extension-20261013-035346-4da676b7/report.json) · [独立审计](../build/abi2-coverage-extension-20261013-035346-4da676b7/functional_audit.json) · [控制器记录](../build/coverage-closure-resumed-controller-20261013.json) · [静态计划与范围边界](../docs/verification/abi2_functional_coverage_plan_20261013.json)

[覆盖采样器自测](../build/abi2-functional-recovery-probe-20261013-005939/report.json) · [联合主机检查日志](../build/coverage-host-20261013.log)

最终 report SHA-256：`38424f2626e94a800719aac1be418ab0fbce567dd3a76363e8bdd71a46d041c0`。

## 完整 NPU/KWS 计划中尚未编码到这 129 个 bin 的要求

下列 17 类来自静态计划清单，表示没有纳入本分母，不表示完全没有历史测试或 checker。独立背压 60-bin 结果也不能替代整类通道独立性、同种子回放或全部恢复交叉。

| 要求类别 | testplan ID | 未编码范围 |
| --- | --- | --- |
| 逐寄存器细节、写选通与响应背压 | TP-CSR-01, R01 | Per-register side effects, exact byte-enable masks, reserved/high addresses, B/R stall duration and response stability combinations; current bins collapse access into eight write/four read classes and AW/W ordering. |
| START 各拒绝原因及状态组合 | TP-CSR-02, R02 | Missing model/program publication, individual address validity failures including zero/alignment/exclusive-end overflow, and no-new-DMA behavior per reason. |
| 加载图像快照、忙时 staging | TP-LOAD-01, TP-LOAD-02, R02, R03 | Model/parameter/LUT/descriptor contents and fingerprints, each load/publish ordering, busy protected writes versus legal inactive-bank staging, atomic preservation of the active snapshot. |
| COMMIT 拒绝与预检查错误 | TP-LOAD-03, TP-PREF-01 | COMMIT rejection categories, missing descriptor bytes, metadata/profile/ID mismatch, illegal descriptor/parameter/shape/opcode at first/middle/last descriptor, and active-state preservation or invalidation. |
| 计算/最终 B/结果消费会合与 START BREADY | TP-E2E-02, TP-COMP-01, R05 | START response-visible versus response-handshake execution, expected/actual arrival order, core-completion versus final-B timing and exactly-once result production. |
| IRQ 屏蔽、STATUS_CLEAR 与 W1C 顺序 | TP-COMP-02, R06 | IRQ enable/mask/unmask, STATUS_CLEAR versus W1C ordering, repeated clear, sticky status and next START combinations. |
| 多作业身份、不同输入及失效响应隔离 | TP-JOB-01, TP-JOB-02, R09 | Different successive inputs/addresses without reload, same-ID different-UID matching within an epoch, actual-first versus expected-first arrival, stale/duplicate response isolation and failed-next-job outcomes. |
| 全部 burst 长度、地址边界及字节选通 | TP-DMA-01, R04 | Every burst length 1..16, short first/tail length, high-address and maximum legal address boundaries, byte lanes/strobe patterns, address/byte conservation. |
| 等待时长 × beat/burst 位置及通道独立性 | TP-DMA-02 | Per-channel zero/short/medium/long delay buckets, individual beat/burst positions, simultaneous channel independence and all recovery phase intersections. |
| 错误位置/类型、LAST 及首错优先级交叉 | TP-ERR-01, TP-ERR-02, R08 | RRESP beat-position crossed with first/middle/last burst, RID crossed with LAST value, BID placement, combinations of multiple errors and preservation of first-fault code/detail/address. |
| 错误后事务归属保留与各种恢复方式 | TP-ERR-03, R07, R08 | Missing LAST/wrong RID/wrong BID ownership retained after error, matching late response versus repeated wrong responses versus common reset/flush recovery, and B/core/result-consumption ordering. |
| 握手临界点 ABORT 接受/拒绝及后继失败 | TP-ABORT-01, TP-ABORT-02 | Before/same/after R/W/B handshake edges, accepted versus too-late rejected ABORT, next accepted job error/aborted/reset outcomes, filler/drain ownership intersections. |
| 部分 AW/W、配置发布细分窗口与跨复位隔离 | TP-RESET-01, R07, R09 | Partial AW/W requests, loader push types, configuration before publication/after publication/BVALID backpressure/metadata side-effect windows, and cross-epoch stale completion isolation. |
| 代次 × 真实重载方法 × 不同模型/程序内容 | TP-LOAD-01, TP-LOAD-02, TP-JOB-01 | Model/program generation crossed with actual reload method, full image replacement versus republish/recommit, genuinely different model/program payload and failed reload outcomes. |
| 舍入、溢出、算子/层与张量映射边界 | TP-NUM-01, TP-NUM-02, R03, R10 | RNE ties/negative values/shift 0 and 63, ACC32/INT64 overflow, SSN groups, RESADD prefixes, SiLU pre-LUT, operator/layer/tensor mapping anchors and oracle mutation rejection. |
| 100 音频、类别/输入分布及连续批次 | TP-AUDIO-01, TP-AUDIO-02 | Per-sample coverage across the designated 100 audio inputs, different input/class distribution, batch reset/reload policy and continuous-job boundaries. |
| 环境负测、checker 自测与完整最终回归 | TP-ENV-01, TP-ENV-02, TP-REG-01 | Environment self-test/checker rejection coverage and complete final-snapshot RTL/AXI/UVM suite execution are not bins in this percentage. |

## 每个 case/seed 的实际证据

| 索引 | case | seed | 命中独立 bin 数 | 原始日志 |
| --- | --- | --- | --- | --- |
| 0 | abort_aw | 1 | 20 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/abort_aw_seed1/simulation.log) |
| 1 | abort_completion | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/abort_completion_seed1/simulation.log) |
| 2 | abort_compute | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/abort_compute_seed1/simulation.log) |
| 3 | abort_read | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/abort_read_seed1/simulation.log) |
| 4 | abort_w | 1 | 20 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/abort_w_seed1/simulation.log) |
| 5 | ar_abort | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/ar_abort_seed1/simulation.log) |
| 6 | busy | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/busy_seed1/simulation.log) |
| 7 | covbp_edge | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-035346-4da676b7/covbp_edge_seed1/simulation.log) |
| 8 | covbp_long | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-035346-4da676b7/covbp_long_seed1/simulation.log) |
| 9 | covbp_medium | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-035346-4da676b7/covbp_medium_seed1/simulation.log) |
| 10 | covbp_mixed | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covbp_mixed_seed1/simulation.log) |
| 11 | covbp_mixed | 7 | 16 | [log](../build/abi2-coverage-extension-20261013-034522-7a73640b/covbp_mixed_seed7/simulation.log) |
| 12 | covbp_mixed | 19 | 16 | [log](../build/abi2-coverage-extension-20261013-034522-7a73640b/covbp_mixed_seed19/simulation.log) |
| 13 | covbp_mixed | 73 | 16 | [log](../build/abi2-coverage-extension-20261013-034522-7a73640b/covbp_mixed_seed73/simulation.log) |
| 14 | covbp_short | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-035346-4da676b7/covbp_short_seed1/simulation.log) |
| 15 | covbp_zero | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-035346-4da676b7/covbp_zero_seed1/simulation.log) |
| 16 | covconfig_flush_0 | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covconfig_flush_0_seed1/simulation.log) |
| 17 | covconfig_flush_1 | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covconfig_flush_1_seed1/simulation.log) |
| 18 | covconfig_hard_0 | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covconfig_hard_0_seed1/simulation.log) |
| 19 | covconfig_hard_1 | 1 | 17 | [log](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_1/run_1_covconfig_hard_1.log) |
| 20 | coverage_abort_b | 1 | 17 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/coverage_abort_b_seed1/simulation.log) |
| 21 | coverage_csr | 1 | 40 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/coverage_csr_seed1/simulation.log) |
| 22 | coverage_early_first | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/coverage_early_first_seed1/simulation.log) |
| 23 | covreload_flush_1_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_flush_1_1_seed1/simulation.log) |
| 24 | covreload_flush_2_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_flush_2_1_seed1/simulation.log) |
| 25 | covreload_flush_3_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_flush_3_1_seed1/simulation.log) |
| 26 | covreload_hard_1_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_hard_1_1_seed1/simulation.log) |
| 27 | covreload_hard_2_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_hard_2_1_seed1/simulation.log) |
| 28 | covreload_hard_3_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_hard_3_1_seed1/simulation.log) |
| 29 | covreload_none_2_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_none_2_1_seed1/simulation.log) |
| 30 | covreload_none_3_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreload_none_3_1_seed1/simulation.log) |
| 31 | covreset_flush_ar_0 | 1 | 14 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_ar_0_seed1/simulation.log) |
| 32 | covreset_flush_ar_1 | 1 | 14 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_ar_1_seed1/simulation.log) |
| 33 | covreset_flush_aw_0 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_aw_0_seed1/simulation.log) |
| 34 | covreset_flush_aw_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_aw_1_seed1/simulation.log) |
| 35 | covreset_flush_b_0 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_b_0_seed1/simulation.log) |
| 36 | covreset_flush_b_1 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_b_1_seed1/simulation.log) |
| 37 | covreset_flush_compute_0 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_compute_0_seed1/simulation.log) |
| 38 | covreset_flush_compute_1 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_compute_1_seed1/simulation.log) |
| 39 | covreset_flush_descriptor_0 | 1 | 13 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_descriptor_0_seed1/simulation.log) |
| 40 | covreset_flush_descriptor_1 | 1 | 13 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_descriptor_1_seed1/simulation.log) |
| 41 | covreset_flush_parameter_0 | 1 | 13 | [log](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_2/run_1_covreset_flush_parameter_0.log) |
| 42 | covreset_flush_parameter_1 | 1 | 13 | [log](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_2/run_1_covreset_flush_parameter_1.log) |
| 43 | covreset_flush_read_0 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_read_0_seed1/simulation.log) |
| 44 | covreset_flush_read_1 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_read_1_seed1/simulation.log) |
| 45 | covreset_flush_w_0 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_w_0_seed1/simulation.log) |
| 46 | covreset_flush_w_1 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_flush_w_1_seed1/simulation.log) |
| 47 | covreset_hard_ar_0 | 1 | 14 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_ar_0_seed1/simulation.log) |
| 48 | covreset_hard_ar_1 | 1 | 14 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_ar_1_seed1/simulation.log) |
| 49 | covreset_hard_aw_0 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_aw_0_seed1/simulation.log) |
| 50 | covreset_hard_aw_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_aw_1_seed1/simulation.log) |
| 51 | covreset_hard_b_0 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_b_0_seed1/simulation.log) |
| 52 | covreset_hard_b_1 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_b_1_seed1/simulation.log) |
| 53 | covreset_hard_compute_0 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_compute_0_seed1/simulation.log) |
| 54 | covreset_hard_compute_1 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_compute_1_seed1/simulation.log) |
| 55 | covreset_hard_descriptor_0 | 1 | 13 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_descriptor_0_seed1/simulation.log) |
| 56 | covreset_hard_descriptor_1 | 1 | 13 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_descriptor_1_seed1/simulation.log) |
| 57 | covreset_hard_parameter_0 | 1 | 13 | [log](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_1/run_1_covreset_hard_parameter_0.log) |
| 58 | covreset_hard_parameter_1 | 1 | 13 | [log](../build/abi2-uvm-exception-20261013-010320-92c9f367/worker_0/run_1_covreset_hard_parameter_1.log) |
| 59 | covreset_hard_read_0 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_read_0_seed1/simulation.log) |
| 60 | covreset_hard_read_1 | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_read_1_seed1/simulation.log) |
| 61 | covreset_hard_w_0 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_w_0_seed1/simulation.log) |
| 62 | covreset_hard_w_1 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covreset_hard_w_1_seed1/simulation.log) |
| 63 | covrid_0_1 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covrid_0_1_seed1/simulation.log) |
| 64 | covrid_7_0 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/covrid_7_0_seed1/simulation.log) |
| 65 | d11fault | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/d11fault_seed1/simulation.log) |
| 66 | d12_late | 1 | 20 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/d12_late_seed1/simulation.log) |
| 67 | last_early_first | 1 | 15 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/last_early_first_seed1/simulation.log) |
| 68 | last_missing_first | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/last_missing_first_seed1/simulation.log) |
| 69 | readmatrix | 1 | 21 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/readmatrix_seed1/simulation.log) |
| 70 | write_aligned_2 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_aligned_2_seed1/simulation.log) |
| 71 | write_aligned_3 | 1 | 18 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_aligned_3_seed1/simulation.log) |
| 72 | write_first_2 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_first_2_seed1/simulation.log) |
| 73 | write_first_3 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_first_3_seed1/simulation.log) |
| 74 | write_last_2 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_last_2_seed1/simulation.log) |
| 75 | write_last_3 | 1 | 16 | [log](../build/abi2-coverage-extension-20261013-012911-ad0f4aaa/write_last_3_seed1/simulation.log) |

## 每个 bin 的实际 witness

下表列出代表 witness 与数量；紧凑 JSON 的 bins[].witnesses 保存全部 run 索引，并由 runs[] 解析为 case/seed/log。

| ID | 检查点 | 事件次数 | 代表 case/seed | witness 数 |
| --- | --- | --- | --- | --- |
| 0 | write.rw.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 1 | write.rw.w_first | 1 | coverage_csr@seed=1 | 1 |
| 2 | write.rw.same_cycle | 1528 | covreset_flush_parameter_0@seed=1 | 76 |
| 3 | write.ro.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 4 | write.ro.w_first | 1 | coverage_csr@seed=1 | 1 |
| 5 | write.ro.same_cycle | 1 | coverage_csr@seed=1 | 1 |
| 6 | write.unmapped.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 7 | write.unmapped.w_first | 1 | coverage_csr@seed=1 | 1 |
| 8 | write.unmapped.same_cycle | 1 | coverage_csr@seed=1 | 1 |
| 9 | write.unaligned.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 10 | write.unaligned.w_first | 1 | coverage_csr@seed=1 | 1 |
| 11 | write.unaligned.same_cycle | 1 | coverage_csr@seed=1 | 1 |
| 12 | write.zero_strobe.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 13 | write.zero_strobe.w_first | 1 | coverage_csr@seed=1 | 1 |
| 14 | write.zero_strobe.same_cycle | 1 | coverage_csr@seed=1 | 1 |
| 15 | write.sparse_strobe.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 16 | write.sparse_strobe.w_first | 1 | coverage_csr@seed=1 | 1 |
| 17 | write.sparse_strobe.same_cycle | 1 | coverage_csr@seed=1 | 1 |
| 18 | write.descriptor.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 19 | write.descriptor.w_first | 1 | coverage_csr@seed=1 | 1 |
| 20 | write.descriptor.same_cycle | 29533 | covreset_flush_parameter_0@seed=1 | 76 |
| 21 | write.portal.aw_first | 1 | coverage_csr@seed=1 | 1 |
| 22 | write.portal.w_first | 1 | coverage_csr@seed=1 | 1 |
| 23 | write.portal.same_cycle | 2683202 | covreset_flush_parameter_0@seed=1 | 76 |
| 24 | read.rw | 414 | covreset_flush_parameter_0@seed=1 | 76 |
| 25 | read.ro | 440 | covreset_flush_parameter_0@seed=1 | 76 |
| 26 | read.unmapped | 1 | coverage_csr@seed=1 | 1 |
| 27 | read.unaligned | 1 | coverage_csr@seed=1 | 1 |
| 28 | accepted_idle | 169 | covreset_flush_parameter_0@seed=1 | 76 |
| 29 | rejected_idle | 1 | coverage_csr@seed=1 | 1 |
| 30 | rejected_busy | 13 | busy@seed=1 | 10 |
| 31 | success.overlapping_start_false | 98 | covreset_flush_parameter_0@seed=1 | 76 |
| 32 | success.overlapping_start_true | 1 | busy@seed=1 | 1 |
| 33 | error.overlapping_start_false | 30 | readmatrix@seed=1 | 13 |
| 34 | error.overlapping_start_true | 1 | covrid_0_1@seed=1 | 1 |
| 35 | aborted.overlapping_start_false | 3 | abort_compute@seed=1 | 3 |
| 36 | aborted.overlapping_start_true | 4 | ar_abort@seed=1 | 4 |
| 37 | input.split_false.first | 81 | covconfig_hard_1@seed=1 | 64 |
| 38 | input.split_false.last | 57 | covconfig_hard_1@seed=1 | 52 |
| 39 | input.split_true.first | 76 | covreset_flush_parameter_0@seed=1 | 76 |
| 40 | input.split_true.last | 76 | covreset_flush_parameter_0@seed=1 | 76 |
| 41 | output.split_false.first | 37 | covconfig_hard_1@seed=1 | 37 |
| 42 | output.split_false.last | 37 | covconfig_hard_1@seed=1 | 37 |
| 43 | output.split_true.first | 81 | covreset_flush_parameter_0@seed=1 | 76 |
| 44 | output.split_true.last | 78 | covreset_flush_parameter_0@seed=1 | 76 |
| 45 | rresp_2.first | 3 | readmatrix@seed=1 | 1 |
| 46 | rresp_2.middle | 3 | readmatrix@seed=1 | 1 |
| 47 | rresp_2.last | 3 | readmatrix@seed=1 | 1 |
| 48 | rresp_3.first | 3 | readmatrix@seed=1 | 1 |
| 49 | rresp_3.middle | 3 | readmatrix@seed=1 | 1 |
| 50 | rresp_3.last | 3 | readmatrix@seed=1 | 1 |
| 51 | wrong_rid.first | 1 | covrid_0_1@seed=1 | 1 |
| 52 | wrong_rid.middle | 1 | covrid_7_0@seed=1 | 1 |
| 53 | wrong_rid.last | 1 | d11fault@seed=1 | 1 |
| 54 | early_rlast.first | 1 | coverage_early_first@seed=1 | 1 |
| 55 | early_rlast.middle | 1 | last_early_first@seed=1 | 1 |
| 56 | missing_rlast.last | 1 | last_missing_first@seed=1 | 1 |
| 57 | bresp_2.aligned | 2 | d12_late@seed=1 | 2 |
| 58 | bresp_2.first_split | 1 | write_first_2@seed=1 | 1 |
| 59 | bresp_2.last_split | 1 | write_last_2@seed=1 | 1 |
| 60 | bresp_3.aligned | 1 | write_aligned_3@seed=1 | 1 |
| 61 | bresp_3.first_split | 1 | write_first_3@seed=1 | 1 |
| 62 | bresp_3.last_split | 1 | write_last_3@seed=1 | 1 |
| 63 | wrong_bid | 2 | d12_late@seed=1 | 1 |
| 64 | ar.next_success | 1 | ar_abort@seed=1 | 1 |
| 65 | read.next_success | 1 | abort_read@seed=1 | 1 |
| 66 | compute.next_success | 1 | abort_compute@seed=1 | 1 |
| 67 | aw.next_success | 1 | abort_aw@seed=1 | 1 |
| 68 | w.next_success | 1 | abort_w@seed=1 | 1 |
| 69 | b.next_success | 1 | coverage_abort_b@seed=1 | 1 |
| 70 | completion.next_success | 1 | abort_completion@seed=1 | 1 |
| 71 | hard.ar.epoch_id_reuse_false.next_success | 1 | covreset_hard_ar_0@seed=1 | 1 |
| 72 | hard.ar.epoch_id_reuse_true.next_success | 1 | covreset_hard_ar_1@seed=1 | 1 |
| 73 | hard.read.epoch_id_reuse_false.next_success | 1 | covreset_hard_read_0@seed=1 | 1 |
| 74 | hard.read.epoch_id_reuse_true.next_success | 1 | covreset_hard_read_1@seed=1 | 1 |
| 75 | hard.compute.epoch_id_reuse_false.next_success | 1 | covreset_hard_compute_0@seed=1 | 1 |
| 76 | hard.compute.epoch_id_reuse_true.next_success | 1 | covreset_hard_compute_1@seed=1 | 1 |
| 77 | hard.aw.epoch_id_reuse_false.next_success | 1 | covreset_hard_aw_0@seed=1 | 1 |
| 78 | hard.aw.epoch_id_reuse_true.next_success | 1 | covreset_hard_aw_1@seed=1 | 1 |
| 79 | hard.w.epoch_id_reuse_false.next_success | 1 | covreset_hard_w_0@seed=1 | 1 |
| 80 | hard.w.epoch_id_reuse_true.next_success | 1 | covreset_hard_w_1@seed=1 | 1 |
| 81 | hard.b.epoch_id_reuse_false.next_success | 1 | covreset_hard_b_0@seed=1 | 1 |
| 82 | hard.b.epoch_id_reuse_true.next_success | 1 | covreset_hard_b_1@seed=1 | 1 |
| 83 | hard.descriptor.epoch_id_reuse_false.next_success | 1 | covreset_hard_descriptor_0@seed=1 | 1 |
| 84 | hard.descriptor.epoch_id_reuse_true.next_success | 1 | covreset_hard_descriptor_1@seed=1 | 1 |
| 85 | hard.parameter.epoch_id_reuse_false.next_success | 1 | covreset_hard_parameter_0@seed=1 | 1 |
| 86 | hard.parameter.epoch_id_reuse_true.next_success | 1 | covreset_hard_parameter_1@seed=1 | 1 |
| 87 | hard.configuration.epoch_id_reuse_false.next_success | 1 | covconfig_hard_0@seed=1 | 1 |
| 88 | hard.configuration.epoch_id_reuse_true.next_success | 1 | covconfig_hard_1@seed=1 | 1 |
| 89 | flush.ar.epoch_id_reuse_false.next_success | 1 | covreset_flush_ar_0@seed=1 | 1 |
| 90 | flush.ar.epoch_id_reuse_true.next_success | 1 | covreset_flush_ar_1@seed=1 | 1 |
| 91 | flush.read.epoch_id_reuse_false.next_success | 1 | covreset_flush_read_0@seed=1 | 1 |
| 92 | flush.read.epoch_id_reuse_true.next_success | 1 | covreset_flush_read_1@seed=1 | 1 |
| 93 | flush.compute.epoch_id_reuse_false.next_success | 1 | covreset_flush_compute_0@seed=1 | 1 |
| 94 | flush.compute.epoch_id_reuse_true.next_success | 1 | covreset_flush_compute_1@seed=1 | 1 |
| 95 | flush.aw.epoch_id_reuse_false.next_success | 1 | covreset_flush_aw_0@seed=1 | 1 |
| 96 | flush.aw.epoch_id_reuse_true.next_success | 1 | covreset_flush_aw_1@seed=1 | 1 |
| 97 | flush.w.epoch_id_reuse_false.next_success | 1 | covreset_flush_w_0@seed=1 | 1 |
| 98 | flush.w.epoch_id_reuse_true.next_success | 1 | covreset_flush_w_1@seed=1 | 1 |
| 99 | flush.b.epoch_id_reuse_false.next_success | 1 | covreset_flush_b_0@seed=1 | 1 |
| 100 | flush.b.epoch_id_reuse_true.next_success | 1 | covreset_flush_b_1@seed=1 | 1 |
| 101 | flush.descriptor.epoch_id_reuse_false.next_success | 1 | covreset_flush_descriptor_0@seed=1 | 1 |
| 102 | flush.descriptor.epoch_id_reuse_true.next_success | 1 | covreset_flush_descriptor_1@seed=1 | 1 |
| 103 | flush.parameter.epoch_id_reuse_false.next_success | 1 | covreset_flush_parameter_0@seed=1 | 1 |
| 104 | flush.parameter.epoch_id_reuse_true.next_success | 1 | covreset_flush_parameter_1@seed=1 | 1 |
| 105 | flush.configuration.epoch_id_reuse_false.next_success | 1 | covconfig_flush_0@seed=1 | 1 |
| 106 | flush.configuration.epoch_id_reuse_true.next_success | 1 | covconfig_flush_1@seed=1 | 1 |
| 107 | normal.reuse | 48 | coverage_csr@seed=1 | 31 |
| 108 | normal.program_changed | 1 | busy@seed=1 | 1 |
| 109 | normal.model_changed | 1 | covreload_none_2_1@seed=1 | 1 |
| 110 | normal.both_changed | 1 | covreload_none_3_1@seed=1 | 1 |
| 111 | after_hard.reuse | 18 | covreset_hard_parameter_1@seed=1 | 18 |
| 112 | after_hard.program_changed | 1 | covreload_hard_1_1@seed=1 | 1 |
| 113 | after_hard.model_changed | 1 | covreload_hard_2_1@seed=1 | 1 |
| 114 | after_hard.both_changed | 1 | covreload_hard_3_1@seed=1 | 1 |
| 115 | after_flush.reuse | 18 | covreset_flush_parameter_0@seed=1 | 18 |
| 116 | after_flush.program_changed | 1 | covreload_flush_1_1@seed=1 | 1 |
| 117 | after_flush.model_changed | 1 | covreload_flush_2_1@seed=1 | 1 |
| 118 | after_flush.both_changed | 1 | covreload_flush_3_1@seed=1 | 1 |
| 119 | abort.AR.wait_2_to_31.next_success | 1 | ar_abort@seed=1 | 1 |
| 120 | abort.R.wait_2_to_31.next_success | 1 | abort_read@seed=1 | 1 |
| 121 | abort.AW.wait_2_to_31.next_success | 1 | abort_aw@seed=1 | 1 |
| 122 | abort.W.wait_2_to_31.next_success | 1 | abort_w@seed=1 | 1 |
| 123 | abort.B.wait_2_to_31.next_success | 1 | coverage_abort_b@seed=1 | 1 |
| 124 | reset.AR.wait_2_to_31.next_success | 4 | covreset_hard_ar_0@seed=1 | 4 |
| 125 | reset.R.wait_2_to_31.next_success | 4 | covreset_hard_read_0@seed=1 | 4 |
| 126 | reset.AW.wait_2_to_31.next_success | 4 | covreset_hard_aw_0@seed=1 | 4 |
| 127 | reset.W.wait_2_to_31.next_success | 4 | covreset_hard_w_0@seed=1 | 4 |
| 128 | reset.B.wait_2_to_31.next_success | 4 | covreset_hard_b_0@seed=1 | 4 |

所有本地证据使用仓库内相对链接；本报告不声称这些新文件已经推送到 GitHub。
