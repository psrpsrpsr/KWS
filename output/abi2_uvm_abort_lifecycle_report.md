# ABI2 UVM：soft-abort 生命周期与晚到 ABORT 边界

后续批准记录（2026-09-16）：用户已选择方案 1，保留晚到 ABORT 的拒绝行为；规则已固化到 [Spec MD](../spec/abi2/abi2_interface_contract_spec.md) / [PDF](pdf/abi2_interface_contract_spec_v1_0.pdf)。以下是批准前的执行报告，保留其“待决定”语境及原始 JSON，不将历史 characterization 改写成批准后重跑。

日期：2026-09-16。XSim 2021.1 / UVM 1.2；生产 RTL 保持 D04 的 43 文件基线。本轮沿用 UVM functional verification、architecture discipline 和 Vivado/XSim 策略，将独立预期、被动 actual 观察和错误注入自测分开；没有用清空账本或全局抑制错误来结束失败任务。

**实际 DUT compute-abort → 成功推理已 PASS；late-abort 当前行为已完成 characterization。D06 晚到 ABORT 合同仍待用户决定，未修改生产 RTL。**

## 实际 DUT：计算阶段取消后再次成功

[最终 report](../build/abi2-uvm-compute-abort-20260916-123550-93b9ee4d/report.json)、[日志](../build/abi2-uvm-compute-abort-20260916-123550-93b9ee4d/run_1_positive.log)。seed 1，compile/elaborate/sim 正常退出，无超时；117 项源/资产/工具输入重新读取并审计一致。

第一任务实际命中：505 个 R beats 完成、发生过 Macro compute、busy=1、尚无输出 AW、无 outstanding AXI。CONTROL.ABORT 被接受，最终一次 ABORTED/error code 0x0e、零输出写，保留 64 个时钟观察无迟到 DMA/IRQ 丢失。随后清状态/IRQ，不 reset、不 reload，复用 job ID 0xbee0、改用跨 4 KiB 地址，完成第二项 sample0 推理。

| 项目 | 实际结果 |
|---|---:|
| accepted / aborted / successful / matched | 2 / 1 / 1 / 2 |
| 输入 R / 输出 W / B | 1,010 / 2 / 2 |
| 模型 publish / program COMMIT | 1 / 1 |
| checks / observed / pending | 15,280,026 / 28,978 / 0 |
| UVM_ERROR / UVM_FATAL | 0 / 0 |

第二任务 12 logits + 4 padding 与独立参考逐字节一致，输入/输出 guards 保持，Macro compute 为该成功任务应有的 16,667 次。最终 B cycle=2,873,731，IRQ cycle=2,873,733。第一项是取消任务，不能把它计作一个成功数值样本；本报告也不涵盖 R/W burst 中途取消或任意取消拍。

## 已完成的 collector 自测

新增 `abi2_uvm_compute_abort_collector` 是 UVM component，接收候选/接受任务、AXI、CSR、status 观察及独立 fixture reference 的 expected 结果。

- 第一项任务的预期策略固定为：已收完 505 个输入 beat、输出前计算阶段接受 abort，最终 ERROR=ABORTED (0x0e)，零输出 beat；不从 DUT 状态或 WDATA 反推预期。
- actual 路径要求实际观察到 ABORT 的成功 AXIL 响应、IRQ、idle ERROR、error code 和相同 job ID，且只产生一个结果；额外写、reset、重复接受、提前 IRQ 均报错。
- 第二项任务沿用已有 W3 actual collector 和独立数值 golden，通过 epoch/submission UID/generation/job ID 匹配；不会因 job ID 相同而复用第一项结果。
- 当前 collector 仅覆盖这个具体计算阶段取消场景，不是通用 R/W drain、missing-RLAST 或 flush 对账实现。

[组件自测 report](../build/abi2-uvm-abort-selftest-20260916-122931-7db39118/report.json)：4 个正测（IRQ/CSR 两种先后顺序 × seed 1/7），8 个精确负测通过外层 harness；35 项源/工具输入哈希重新审计通过。每个正测 5,176 checks、546 events、pending=0、UVM_ERROR/FATAL=0。每个负测普通 verdict 为 FAIL，且恰好一个指定 checker 报错，无其它错误、fatal、超时或 pending；不把负测子运行写成普通 PASS。

负测类别：输入字节损坏、重复接受、提前 IRQ、错误终止 STATUS、非预期 AW、未支持 reset、错误 job ID、错误 error code。前七类由 COMPUTE_ABORT 检出，最后一类由独立 scoreboard 的 W2_JOB_STATUS 检出。

```powershell
python scripts/run_abi2_uvm_abort_selftest.py --seed 1 --seed 7 --csr-before-irq --all-negatives
python scripts/run_abi2_uvm_compute_abort.py --seed 1 --stage-timeout 1200
python scripts/run_abi2_uvm_late_abort.py --seed 1 --stage-timeout 1200
```

50 项 host 单元测试通过，日志：[host checks](../build/abi2-lifecycle-host-tests-20260916.log)。它们检查 runner、fixture 和证据审计，不计入 SV/DUT 场景通过数。

## 保留的初次失败

首次实际 DUT compute-abort 测试没有成功触发 abort。一个独立 60 ns 最小复现确认了混合 class/virtual-interface wait 在 XSim 2021.1 上不唤醒的行为；新测试改为时钟采样同一 predicate，保留阶段约束和错误检查。详见 [诊断及失败记录](abi2_xsim_wait_probe.md)。没有据此修改生产 RTL或给 RTL 登记未经证实的 abort 功能 bug。

## 待澄清的晚到 ABORT 合同

[实际 characterization report](../build/abi2-uvm-late-abort-20260916-123838-9e1b0ea9/report.json)、[日志](../build/abi2-uvm-late-abort-20260916-123838-9e1b0ea9/run_1_positive.log)：真实完成两个 W beats，故意延迟最终 B；在 busy=1、core_done=1、write_pending=1、B_count=0、IRQ=0 窗口发 CONTROL.ABORT，AXIL 实际返回 SLVERR。拒绝后仍 busy/保持旧 ownership，无新任务；B 正常返回后原任务成功完成，505 R / 2 W / 1 B，12 logits+4 padding 一致，16,667 Macro compute，pending=0、UVM_ERROR/FATAL=0。15,079,920 checks、28,468 observed；116 项输入哈希审计一致。

这是对现有行为的精确复现，runner 显式保存 `late_abort_contract_approved=false`。它不表示该接口政策已被用户批准，也不将 TP-ABORT-01/02 整体标为通过。四份最终报告的只读复核见 [独立审计日志](../build/abi2-lifecycle-audit-20260916.log)。

CSR RTL 当前要求 core busy，且 core completion 与 DMA result 都尚未有效，才能接受 ABORT。软件 STATUS.BUSY 则是 core busy 或 DMA busy。因此存在 core 已完成、最终 AXI B 仍 outstanding、STATUS.BUSY=1，但 ABORT 返回 SLVERR 的窗口。TP-ABORT-01/02 列有等待 B/邻近 core completion 的取消场景，需要对这个窗口明确预期，不能偷偷将拒绝改成取消成功。

实际 characterization 已完成，现暂停在 D06，请用户选择：

1. 保留现有拒绝边界，将 core completion 后的 ABORT 定义为 too-late；B 正常返回时任务仍报告原成功/错误结果。修改文档与 testplan，不改 RTL。
2. 扩大 CSR 可接受窗口，使该阶段的 ABORT 也记录取消；需要修改并验证 CSR/DMA completion join、错误优先级及同拍仲裁，结果在 drain 后报告 ABORTED。

方案 2 不能只删除 CSR 的 `core_completion_valid_i` 拒绝条件：core controller 在 ST_RESULT 不重新执行 soft-abort，DMA 的 cancel 标记本身也不等于 ABORTED error。因此需由 wrapper/结果汇合路径明确保留“本 job 已接受取消”的事实，避免返回 OKAY 后最终仍误报成功。当前尚未实施这种生产 RTL 变更。

两种选择都不能撤销已接受的 W 写入，也不能跳过最终 B 响应；若 slave 永久不返回 B，仍不承诺 soft-abort 有限拍自动 idle。不新增硬件 watchdog，与 D03 的 missing-RLAST 约定分开记录。

推荐方案 1：保持已实现结果生命周期，软件将这种 SLVERR 识别为取消请求过晚，继续处理原任务结果；验证侧明确划分“可接受 abort”与“too-late 拒绝”窗口。只有软件确实要求在 core 完成后仍改变任务终止类型时，再选方案 2。未将推荐当作授权。
