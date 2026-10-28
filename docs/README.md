# Documentation index

- [当前 V3 架构](architecture/kws_v3_str1_architecture.md) / [生产 RTL 目录与构建入口](architecture/kws_rtl_layout_r1.md)。以下带日期的旧基线/计划反映历史状态，不代表当前实现。

- [当前 RTL 架构基线（2026-10-20）](architecture/kws_current_rtl_baseline_20261020.md)：完整记录 ABI2 整窗、持续特征流、连续 PCM、模块/存储/数值/恢复及现有验证边界。
- [全因果网络 RTL 迁移计划 v1](plans/kws_causal_rtl_migration_v1.md)：供新对话接手的逐文件修改计划、时间/数值契约及 G0–G6 门禁；历史计划；因果实现已在后续版本完成，当前状态见 V3 架构。
- [版本管理与恢复](versioning/README.md) / [变更总账](versioning/CHANGELOG.md)：代码基线 tag、模型资产恢复、历史对比及每轮迭代记录要求。

- [KWS 固定程序执行覆盖](../output/abi2_kws_execution_coverage_20261013.md)：2026-10-13，独立真实 DUT 作业与审计通过，69 条 descriptor 的接受/成功退休共 138/138 bins；19 CIM/50 NFU 与最终数值匹配。新增 1 个 covergroup、2 个 coverpoint、1 个 cross，与 ABI2 的 129 bins 分开统计；17 个网络边界标签不代表中间 tensor 数值覆盖。配套[方法与范围](verification/abi2_kws_execution_coverage.md)。

- [ABI2 功能覆盖闭合与 XSim 工具结论](../output/abi2_functional_coverage_progress_20261013.md)：2026-10-13，同一兼容快照的 76/76 次通过运行及独立审计，当前声明的 129/129 项功能义务全命中（100%）；包含定向恢复和 mixed seed 1/7/19/73。实现 15 个原生 covergroup、25 个 coverpoint、8 个 cross，同一义务的重复投影不累加。原生代码覆盖百分比仍为 N/A；这不是整个 NPU/KWS 或本轮 100-audio 签核。历史失败尝试保留，仅真实通过运行计入。

- [ABI2 功能覆盖推进与代码覆盖工具评估](../output/abi2_functional_coverage_progress_20261012.md)：2026-10-12，9/9 项真实 UVM、23 项 host 和独立审计通过；新定义投影 63/129，完整计划未闭合。配套[采集说明](verification/abi2_functional_coverage_collection.md)与[bin 清单](verification/abi2_functional_bins_v1.json)。原生代码覆盖报告存在工具故障，不提供未经验证的百分比。

- [ABI2 多语音 AXI/UVM 回归报告](../output/abi2_uvm_audio100_report_20260922.md)：2026-09-22，100/100 任务、1200/1200 logits bytes、400 padding bytes 及联合审计通过；分类 97/100 单独统计，50 个两任务批次，生产 RTL/规则未改。配套[验收清单](verification/abi2_audio_closure.md)与[Testplan](verification/abi2_w8a8_testplan.md)。

- [ABI2 有界随机背压与实际命中报告](../output/abi2_bounded_backpressure_report_20260921.md)：2026-09-21，60/60 必需命中、19 次新增真实 DUT 仿真、59 项定向回归及联合审计通过；生产 RTL/规则未改，不代表 100-audio 完成。配套[验收清单](verification/abi2_backpressure_closure.md)与[Testplan](verification/abi2_w8a8_testplan.md)。

- [ABI2 定向异常／恢复矩阵闭环报告](../output/abi2_exception_matrix_report_20260920.md)：2026-09-21，59/59 项真实 DUT UVM、内部硬取消修复与联合审计通过；包含未关闭范围和下一节点。配套 [Testplan](verification/abi2_w8a8_testplan.md)／[59 项用例索引](verification/abi2_exception_matrix_cases.md)。下列旧“待决”报告保留历史状态，当前已确认规则以 Spec v1.6 为准。

- [普通读 RID / early-RLAST 待决报告](../output/abi2_read_id_early_last_review_20260920.md)：8 组隔离复现，普通读状态恢复策略待确认，D10 RTL 未改。

- [D10 修复与 UVM 当前进度](../output/abi2_d10_fix_and_uvm_progress_20260920.md)：匹配 RID 恢复、当前测试状态与历史证据边界。

- [late-RLAST 错误 RID 恢复判据待决报告](../output/abi2_dma_late_rid_review_20260920.md)：2026-09-20，四组 DMA 隔离复现，尚未修改 RTL 或批准新规则。

- [ABI2 UVM D08 配置 flush 最新报告](../output/abi2_uvm_d08_config_flush_report_20260920.md)：2026-09-20，四个边界及 metadata 加强版全部通过；包含组合 DMA 错误的已批准 D09 首错锁存策略。

- [ABI2 UVM DMA 恢复最新报告](../output/abi2_uvm_dma_recovery_report_20260917.md)：2026-09-17，7 个新增真实 DUT 场景、写取消检查器自测、证据审计及已批准 D08 配置 flush 边界。

- [ABI2 接口与已确认规则 Spec](../spec/abi2/abi2_interface_contract_spec.md) / [PDF](../output/pdf/abi2_interface_contract_spec_v1_6.pdf)：D01-D12、staging、IRQ 和恢复边界的统一复查入口，2026-09-20 已批准版。

- [abi2_current_progress.md](abi2_current_progress.md)：当前 ABI2/W8A8 架构讲解入口、阶段 5T RTL 优化与 UVM W1 进展；以下 v0.1 文档不作为最新状态汇总。

- [architecture.md](architecture.md)：v0.1 范围、模块边界、端到端状态流和完成标准。
- [interfaces.md](interfaces.md)：descriptor、寄存器、opcode、错误码及 ready/valid 契约。
- [data_path_spec.md](data_path_spec.md)：上游未冻结部分的 provisional payload、AXI、buffer、Macro 与 trace 契约。
- [integration.md](integration.md)：目录职责、统一命令、模块交付清单和 M0–M6 里程碑。
- [known_limitations.md](known_limitations.md)：当前真实 payload 闭环的验证边界和下一步缺口。

发生冲突时，应先暂停集成并同步修正 C 常量、SystemVerilog package、本文档和测试，不以任何单一副本默认为真值。
