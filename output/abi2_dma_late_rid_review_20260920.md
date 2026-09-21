# missing-RLAST 后错误 RID 的迟到终止拍：待决事项

后续状态：用户已批准选择 1，按 D10 实施修复。当前实现、修复后测试和 UVM 进度见 [D10 报告](abi2_d10_fix_and_uvm_progress_20260920.md)；本文保留批准前复现与选项记录。

日期：2026-09-20。生产 RTL 未修改，D01-D09 不变。本项来自 TP-ERR-01/03、TP-RESET-01 的读侧恢复检查；尚未登记新的批准规则。

## 观察与风险

当前固定 ARID=0。正常 ST_READ_DATA 检查 RID；但进入 ST_DRAIN_READ 后，`rtl/v1/abi2_axi/abi2_axi_dma.sv:433` 使用 `r_fire && m_axi_rlast` 释放旧事务，不要求 RID 匹配。若先 missing-RLAST，再收到 RID=1 / RLAST=1，该拍仍使 busy/axi_outstanding 清零、job_ready 置一。

这与 D09 的诊断首错锁存不同：首错不覆盖不代表任何 ID 的 LAST 都足以证明旧事务结束。若原 RID=0 响应仍会到达，下一任务也是 ID=0，旧响应有混入新任务的风险。单 outstanding 只限制 NPU 发出的事务，不能保证异常从设备/互连不会返回错误 ID。

隔离测试在错误释放后接受第二任务，并注入 RID=0 数据 `0xdeadbeefcafef00d`，确认该数据可转发到新任务输入流。这证明 DMA 无法在释放后区分这类旧/新响应；不声称已复现完整 NPU logits 污染或 CSR START 接受。

## 已执行证据

XSim 2021.1，seed=1，默认 4040-byte 输入配置，首个 burst 16 beats；纯 SV DMA 单元测试，core completion/input-ready 由 TB 建模，不是新 UVM/真实语音测试。

| 首错 | 迟到 RID | 观察 | checks |
|---|---|---|---:|
| missing-RLAST | 0 | 保持 owner 至 late-last，随后释放 | 96 |
| 首拍 RRESP，随后 missing-RLAST | 0 | 首错保持，随后释放 | 51 |
| missing-RLAST | 1 | 错误 RID 的 late-last 同样释放 | 96 |
| 首拍 RRESP，随后 missing-RLAST | 1 | 首错保持，但错误 RID 的 late-last 同样释放 | 51 |

四个独立仿真，共 294 次检查。各自检查错误结果恰好握手一次、释放前 busy/owner 保持和 job_ready=0、释放后新任务接受及一拍输入转发。第二任务最终由本地协调 flush 清理，不是完整成功推理或系统共同恢复验证。PASS 是当前行为刻画成功，不是推荐行为验收。

入口：`python scripts/run_abi2_dma_late_id_probe.py`。

测试：`tb/v1/abi2_axi/abi2_axi_dma_late_id_probe_tb.sv`。

报告：`build/abi2-dma-late-id-20260920-163408-46cac2a4/report.json`。包含命令、工具版本、日志、退出码、超时及 10 个源/入口哈希；独立读回复核四组结果、计数和输入哈希均通过。D07 43 项 RTL 基线启动前校验通过。不是全工具安装树签名或完整回归。

保留首轮 runner 失败：`build/abi2-dma-late-id-20260920-163337-9ff21bb7/report.json`。compile/elaborate 成功，XSim 启动报 `Expected a switch but found 0`；修正 Windows batch plusarg 引号后新目录重跑。不是 DUT 失败，未删除失败记录。

## 建议与待确认选择

1. 推荐收紧恢复判据：在 poisoned drain 中，错误 RID 的拍可接受并丢弃，但不释放原 owner、不允许新任务、不覆盖首错或重复报告；等待匹配 RID=0 的 late RLAST，或共同恢复域 reset/flush。匹配 RID 的 RRESP 错误仍不能覆盖首错；是否收尾依据匹配的终止拍，不要求 RRESP 为 OKAY。此方案不保证任意恶意/损坏响应流下自动恢复。
2. 保留当前任意 RID 的 late RLAST 均释放行为，把故障后的 ID 正确性作为外部保证，并在 spec 中明确恢复局限。该保证失效时存在旧响应混入后续任务的风险。

若选择 1：先修 DMA 排空出口，补正确/错误 RID、首错组合、结果未消费/同拍消费/已消费三个时序窗口，并审查正常 ST_READ_DATA 的错误 RID+LAST 相邻路径；然后运行 DMA 单测、现有 missing-last/dual-fault UVM 及下一任务数值恢复回归。若审查涉及进一步改变错误 ID 的计拍/终止语义，单独确认，不擅自扩展。

UVM 技能要求区分合同缺口、定向复现与验收；调试技能要求保留最小复现和失败证据，因此本轮在新恢复判据待决处停止，不修改生产 RTL/正式 spec。
