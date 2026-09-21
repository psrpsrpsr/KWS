# Documentation index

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
