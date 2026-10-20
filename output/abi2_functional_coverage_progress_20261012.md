# ABI2 功能覆盖推进与代码覆盖工具评估（2026-10-12）

本轮完成 **9/9 项真实 NPU UVM 回归、23 项主机测试及独立审计**。新增的
129 项功能覆盖投影命中 **63 项**，66 项仍未命中。生产 RTL、冻结的
sample0/full69 模型、数值 ABI 和 D01–D12 规则未修改。

这不是全部 NPU/KWS 功能覆盖率，也不是完整 testplan 闭合。原来的 60 项
背压清单与本轮 129 项投影定义不同，不能直接相加。没有重跑 100-audio，
没有把 PCM/FE 链路纳入本轮 UVM。

## 功能覆盖结果

| 分类 | 命中 / 本轮定义 | 状态 |
|---|---:|---|
| CSR 类别 × AW/W 顺序及读访问 | 28 / 28 | 本轮投影全部命中 |
| START 接受、idle/busy 拒绝 | 3 / 3 | 本轮投影全部命中 |
| 终止结果 × 重叠 START 尝试 | 4 / 6 | 未闭合 |
| DMA 方向 × 跨页 × 首末 burst | 8 / 8 | 本轮投影全部命中 |
| 错误类型 × 实际 beat/输出 split 位置 | 7 / 19 | 未闭合 |
| ABORT 阶段 → 下一任务成功 | 1 / 7 | 未闭合 |
| reset 类型/阶段 × 跨 epoch job ID 复用 → 恢复成功 | 4 / 36 | 未闭合 |
| reset 上下文 × model/program generation 变化 | 7 / 12 | 未闭合 |
| 实际等待通道 × 中止/复位 → 恢复成功 | 1 / 10 | 未闭合 |
| **合计** | **63 / 129** | **不代表整体功能覆盖率** |

覆盖来自 passive monitor、accepted request 和实际结果流。每次仿真的原生
covergroup 百分比与事件计数相互核对；只合并通过运行的命中，保留每个 bin
的见证 case。该汇总是按相同 schema 重算的命中并集，不冒充原生数据库合并。

定义与采样边界见[采集说明](../docs/verification/abi2_functional_coverage_collection.md)
和[129 项机器可读清单](../docs/verification/abi2_functional_bins_v1.json)。
未命中项没有自动豁免；不可达性仍需评审。后续还需扩展“下一任务失败”、
更完整的 generation × reload 方法，以及 KWS 算子/数值边界交叉。

## 实际执行的场景

| Case | 检查内容 | 结果 |
|---|---|---|
| coverage_csr | 八类 CSR 写 × 三种 AW/W 顺序、四类读、未配置 START 拒绝，随后两个完整任务 | PASS |
| reset_hard_read | 读事务在途 hard reset、重新装载、跨 epoch 复用 job ID、数值恢复 | PASS |
| abort_read | 读阶段中止、排空及重叠 START 拒绝、下一完整任务 | PASS |
| busy | 运行期间配置拒绝、idle 重提交、两次完整推理 | PASS |
| readmatrix | RRESP 2/3、首/中/末 beat 与 burst 定向矩阵，随后成功任务 | PASS |
| config_metadata | metadata 已生效时共同 flush、状态核对及完整恢复 | PASS |
| reset_flush_w | W 等待期间共同 flush、保留配置并完成下一任务 | PASS |
| write_last_3 | 跨页输出最后 burst 的 BRESP=3，错误收尾及下一任务 | PASS |
| configreset_pre | COMMIT 发布前 hard reset、配置失效、完整重装与恢复 | PASS |

九项运行均正常退出，UVM error/fatal 为 0，pending 为 0；独立 oracle 和
原有 scoreboard 保持启用。运行前后源码及安装库哈希一致。

## Statement / branch / toggle / FSM

| 指标 | 实测状态 | 可报告百分比 |
|---|---|---|
| Statement | 最小探测能生成原生库；真实 NPU 诊断保留原始库，报告生成/退出链路未验收 | N/A |
| Branch | 同上 | N/A |
| Toggle | 本机 XSim 2021.1 对 `--cc_type t` 明确输出选项无效、未启用覆盖 | unavailable |
| FSM | 本机 XSim 2021.1 对 `--cc_type f` 明确输出选项无效、未启用覆盖 | unavailable |

`xcrg.exe` 在恢复最小代码覆盖数据库后、生成 Terminal Report 时触发
Windows `0xC0000005` 访问冲突，即用户看到的“内存不能为 read”弹窗。
statement、branch 单独采集及 statement+branch+condition 的最小隔离探测
均复现报告生成故障；精确根因尚未确定，不能归因于 NPU RTL 或物理内存。
额外隔离探测仅对自身进程及子进程关闭崩溃弹窗，没有更改系统全局设置。

一次启用代码覆盖的真实 hard-reset 诊断在数值比较、UVM 汇总及保存标记
之后于退出阶段返回同一访问冲突码，按失败保留，**未计入本轮覆盖闭合**。
另外两项旧诊断分别记录了 CSR 测试准备顺序错误和覆盖库路径预期错误；
前者已将会使 publication 失效的 metadata 写移到完整装载之前，后者已
明确指定 functional database 输出路径。没有为达到覆盖率而忽略失败。

正常回归默认使用独立的 functional 模式，不调用 `xcrg`。代码覆盖
native 模式保留为诊断选项，需要解决工具故障、确认 DUT 采集范围后才可
用于验收。原始 work-library 库包含 TB/行为模型，不能直接当作 DUT 百分比。
新增的 controller state/transition 观察计数也不能冒充原生 FSM 覆盖率。

## 可追溯证据

- 固定快照回归：`abi2-uvm-exception-20261012-210302-cd237a98`。
- `report.json` SHA256：`ca145ef4e85d2a593413d3eb532152291eb45a08f373459cca04be3efce383c0`。
- 同目录 `functional_audit.json`：9 项运行、63/129、源码/库/数据库哈希及原始日志重算通过。
- 主机测试：`abi2-coverage-host-20261012.log`，23 tests，OK。
- 独立工具能力探测：`abi2-codecov-probe-20261012-204816`。
- 报告工具组合指标隔离复现：`abi2-codecov-combined-20261012`。
- 较早的失败/源码变动诊断保留在各自唯一 build 目录，未与本轮成功快照混合。

原始日志、受限模型资产和临时数据库留在本地 build 证据目录，不作为公开
仓库附件。此阶段报告不宣布 M3/M4 或原生代码覆盖签核完成。
