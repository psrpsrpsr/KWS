# ABI2：已接受 ABORT 与 completion 邻边竞态（待用户决定修复）

后续更新（2026-09-17）：用户已批准推荐方案，实际修复和验证见 [D07 报告](abi2_d07_abort_join_fix_report.md)。以下保留发现时的原始分析及 FAIL 状态，不因后续修复改写历史报告。

日期：2026-09-16。生产 RTL 未改；D06 too-late SLVERR 规则未变。

## 结论

真实 AXI 顶层出现 **ABORT 返回 OKAY，但原任务最终报告 SUCCESS**。这不是 D06 允许的“取消返回 SLVERR，原任务继续”；因此不能作为正常取消 PASS。

复现使用真实模型/程序装载、sample0 和 AXI-Lite CONTROL 写，在首个输出 W handshake 后发出 ABORT。内部信号仅用于只读边沿记录，没有 force、绕过 AXI-Lite 或以 DUT 数据替代数值 golden。

## 实际边沿

| 时钟边沿 | 观察 |
|---|---|
| 2,856,366 边沿前 | CSR 本地握手接受 CONTROL.ABORT，core completion valid=0，符合现有接受条件 |
| 同边沿更新后 | core completion valid=1；CSR 寄存的 soft-abort pulse=1 |
| 2,856,367 | core 采样 soft-abort 时已处于完成态，不重新执行取消 |
| 随后 | AXI-Lite ABORT 响应为 OKAY；中途 STATUS=0x1b1，确实置位 ABORTING |
| 2,856,881 / 2,856,883 | 最终 B handshake / IRQ；最终 STATUS=0x1d2、错误码=0，原任务按成功配对 |

完整原任务：505 R、2 W、1 B；12 logits + 4 padding 独立比对及 guard 检查无额外错误；1 accepted/expected/actual/matched，pending=0。数值正确不消除取消语义错误。

## 根因范围

- `rtl/v1/abi2_axi/abi2_kws_csr.sv`：ABORT 接受条件使用当前 completion valid；`soft_abort_pulse_o` 经寄存后才到达 core。`aborting_q` 已记住接受，但最终 combined-result 分支不利用它阻止 SUCCESS。
- `rtl/v1/abi2/abi2_kws_job_controller.sv`：`ST_RESULT` 不接受新的 soft abort，避免随意修改已经保持的结果。
- `rtl/v1/abi2_axi/abi2_axi_dma.sv`：`cancel_q` 用于停止/排空传输，不自动生成 ABORTED error。

因此接受判断与取消生效之间存在一拍空隙；core 在这一拍完成时，取消记账与结果汇合不一致。

## 原始证据与测试限制

```text
python scripts/run_abi2_uvm_abort_race.py --seed 1 --stage-timeout 1200
python scripts/audit_abi2_abort_race_failure.py build/abi2-uvm-abort-race-20260916-215522-55392322/report.json
```

原始报告：`build/abi2-uvm-abort-race-20260916-215522-55392322/report.json`，状态 **FAIL**；仿真器正常退出、无 timeout、UVM_FATAL=0、UVM_ERROR=3。

其中 1 条 `ABORT_ACCEPTED_SUCCESS` 为本次目标异常；另外 2 条 `CHK-CSR-RESPONSE` 是继承普通成功模板后，STATUS 的首次可见响应及握手均期待 0x191，而实际含合法 ABORTING 位为 0x1b1。后两条是探索用例期望问题，不另计成两个 RTL 缺陷，也不能据此宣称已具备干净的单错误回归。

原 runner 的 `bug_reproduced=false` 是其“恰好一个 UVM_ERROR”严格筛选未通过，并不否定日志中的接受/完成边沿及成功结果。原 JSON 不改写。独立失败审计精确检查上述三条错误、连续边沿、完整成功观察、工具状态及 116 项当前输入哈希；输出 `evidence_verified=true`、`accepted_abort_success_observed=true`、`regression_passed=false`，见 `build/abi2-abort-race-failure-audit-20260916.json`。没有把 DUT 失败提升为负测 PASS。

## 推荐方案（尚未实施）

保持 D06 的拒绝窗口不变，修复“已接受取消必须参与结果汇合”的责任：

1. 使用 CSR 已有的 accepted-abort 记账（评估复用 `aborting_q`），使已接受 ABORT 的任务不能在没有其它错误时变成 SUCCESS。
2. 保留现有 DMA / core 错误优先级；原有真实错误不能被取消标志掩盖。只有原 core/DMA 都成功但有 accepted abort 时，补成 ABORTED。补充明确错误 detail/source/descriptor 字段。
3. 不修改已经等待消费的 core completion payload，不扩大取消窗口；已返回 SLVERR 的 ABORT 不产生取消副作用。
4. 仍等待旧 AXI 事务和最终 B，不回滚已接受 W，不承诺 ABORT 能替代共同域恢复。
5. 修复前先把探索用例改为明确的取消期望，修正中间 STATUS 检查；修复后检查唯一 ABORTED、无提前 IRQ、同 job ID 后续任务成功，并重跑读阶段/计算阶段取消、D06 late-reject 和普通成功任务。

另一方向是收紧接受条件并返回 SLVERR，但需要可靠的同拍完成仲裁，且会改变可取消边界；不建议仅依赖内部状态猜测或把软件 OKAY 重新解释为“可能未取消”。

需用户确认：是否按上述推荐修复 RTL。当前停在此处，不改生产实现或接口 Spec/PDF。
