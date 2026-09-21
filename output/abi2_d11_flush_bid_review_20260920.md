# D11 共同恢复补齐与错误 BID 决策点

日期：2026-09-20。XSim 2021.1 / UVM 1.2；生产 RTL 保持 D11 基线，43 个基线文件哈希一致。本轮仅增加验证代码、runner、审计和说明，不提交/推送 Git。

## 1. 已完成：错误 RID 后共同 flush 与完整恢复

新 UVM case：`tb/v1/abi2_uvm/tests/w3/abi2_uvm_d11_flush_test.svh`。

首个 burst 的 index=15 返回 RID=1、RLAST=1，前 15 拍正常。DUT 报告错误但保留 owner；CSR 架构码 0x05、detail 0x11、地址 input_base+120 核对成功，START 被拒绝。之后不提供匹配的 late LAST，而是对 wrapper/core/Macro/外部 AXI memory slave 执行共同 flush。

实际检查：恰好取消一个旧 read owner，late_count=0，无旧输出写；BUSY/IRQ 清零；配置已发布状态和 generation 保留；epoch 前进。随后不重装模型，以同 job ID 和跨 4 KiB 的新地址运行完整 sample0：505 R、2 W、2 B，16 输出字节逐字节匹配独立参考，16667 compute cycles，输入和 guard 不变。

PASS：accepted/expected/actual/matched=2/2/2/2，一个失败、一个成功；checks=15170614、observed=28492、pending=0，UVM_ERROR/FATAL=0/0。两任务总 R=521，含第一任务 16 个总线握手；错误 RID 拍计入观察事件，但不计为 DMA 合法读进度。

边界：这是已报告错误、配置无在途请求时的共同 flush；不是独立 rst_ni 硬复位、任意配置/结果背压时刻的全部交叉。继承 D11 故障 agent/collector 与既有 quiescent flush 配置桥，新增派生 lifecycle component；没有放宽通用合法 memory UVC 或复用 DUT 输出生成 expected。

复现：`python scripts/run_abi2_uvm_d11_flush.py`。

证据：`build/abi2-uvm-d11-flush-20260920-214210-3bd8afc2/report.json`，捕获 130 个源/工具/资产输入，运行前后和事后审计均未变化。

## 2. 需要用户决定：错误 BID 后的写事务所有权

现有 spec D11 明确不扩展 BID；本轮不自行增加恢复规则。隔离 probe 已证明以下现状，不将 characterization PASS 解释为安全规则验收通过。

1. DMA 发 AWID=0 并完成对应 W/WLAST，等待 B。
2. 注入 BID=1 的 B 握手。RTL 记录 PROTOCOL/detail=0x24（若同时 BRESP=SLVERR，BID 优先），却退出 ST_WRITE_RESP，axi_outstanding 变为 0。
3. core 收尾且旧错误结果消费后，job_ready 恢复；匹配原 AWID 的 BID=0 尚未到达。
4. 下一 job 完成自己的 W，进入等待 B；此时注入由 TB 标记为旧 job 迟到响应的 BID=0，DMA 把它接受为新 job 的成功完成边界。

代码原因：`rtl/v1/abi2_axi/abi2_axi_dma.sv` ST_WRITE_RESP 的 `if (b_fire)` 中，BID 错误只影响诊断/cancel；随后的终止或 split/drop 分支仍执行。最终消费 ST_RESULT 后可重新接收 job。B 通道不带地址/任务代次；当前固定 ID=0，无法在新任务等待 B 时区分这种迟到同 ID 响应。

| 探测矩阵 | 实际范围 |
|---|---|
| 普通输出 burst | core 已完成/稍后完成 × BRESP=OKAY/SLVERR，共 4 组 |
| 4 KiB 拆分输出的第一个 burst | BRESP=OKAY/SLVERR，共 2 组；未发下一 AW，丢弃剩余 core 输出后仍释放 owner |
| 结果 | 6/6 现状复现，526 checks；均观察旧 owner 释放及下一 job 接受迟到 BID=0 |

此 probe 为 DMA-only，INPUT_BYTES_P=24、OUTPUT_BYTES_P=16，core completion/output 由 TB 模拟；不是完整语音或 AXI-top UVM BID 恢复测试。迟到响应的来源由注错场景定义，线上信号本身不能携带旧 job 身份。风险是在非法 slave/interconnect 返回错误 BID、随后原响应迟到时发生，不表示合法 AXI 流量也一定触发。

源码：`tb/v1/abi2_axi/abi2_axi_dma_bid_probe_tb.sv`。复现：`python scripts/run_abi2_dma_bid_probe.py`。

证据：`build/abi2-dma-bid-probe-20260920-214423-66c3e404/report.json`。6 个独立模拟运行，10 个捕获输入；先前 smoke 单独保留在 `build/abi2-dma-bid-probe-20260920-214340-d8b2964e/report.json`。

## 3. 建议方案（未批准、未修改 RTL）

方案 1（推荐）：对错误 BID 实施写侧隔离。丢弃错误 ID 响应，不释放旧 owner；停止后续 AW、按 core 流协议收尾，保留首错并仅报告一次失败；即使错误结果已消费，仍保持 BUSY 并拒绝 START。等待握手的匹配 BID=0，或共同恢复域 reset/flush，才允许清理原总线事务。匹配 B 即使为错误 BRESP 也只是原失败事务的收尾，不覆盖首错，不变成成功；再启动需满足 core/result 的正常收尾条件。不撤销或重试已发出的输出写。

这与 D10/D11 的读侧恢复原则一致，但 B 没有 RLAST，一次匹配的 B 握手就是写响应边界。若原匹配响应永远不到，保持隔离直到共同恢复；不增加 watchdog。该方法仍依赖共同恢复/互连保证旧事务终结，不声称可识别任意跨任务同 ID 陈旧响应。

方案 2：错误 BID 后只允许共同 reset/flush 恢复，即使随后收到匹配 B 也不自动重新放行任务。更保守，但软件恢复成本更高。

选择影响外部可见 BUSY/START 与恢复要求，必须由用户确认。暂不以增加测试数量或修改 checker 接受当前风险；也不把选项写成已批准 spec。

## 4. 审计与下一步

- 74/74 host 检查通过，其中新增 4 项 D11 flush 标记缺失/重复/错误语义拒绝检查；host 检查不是 RTL 功能覆盖。日志 `build/abi2-d11-flush-host-tests-20260920.log`。
- 联合审计 PASS：`build/abi2-d11-flush-bid-audit-20260920.json`；入口 `scripts/audit_abi2_d11_flush_bid.py`。核对 43 项当前基线、运行退出/超时/版本、精确标记及所有捕获输入；BID 部分明确标记为未批准现状。
- TP-ERR-03 / TP-RESET-01 增加 D11 共同 flush 的定向证据；TP-ERR-02 的 BID 恢复规则待决定。完整异常矩阵、随机交叉、preflight 和 M4 仍未闭合。
- 用户确认后，先实现 BID 隔离并保留本轮复现为修复前证据，再做单测和完整 UVM 恢复；之后按既定顺序继续配置/preflight、abort/reset、随机和最终统一回归。无需对普通实施步骤反复询问。

使用验证技能保持现状刻画与合同验收分离；因此在未定义的 BID 恢复语义处停止修改生产 RTL，等待用户决策。
