# XSim 2021.1：class/virtual-interface 混合 wait 诊断

日期：2026-09-16。这是 TB/tool 兼容性诊断，不是 RTL 功能失败或 DUT 恢复通过的证据。

实际 compute-abort 首轮在 `wait(memory_agent.monitor.r_count==505 && status_vif.compute_valid_cycles>0)` 停留，没有发出 abort。任务仍正常走到输出，因此生命周期 checker 报 unexpected write/IRQ。保留 [失败运行](../build/abi2-uvm-compute-abort-20260916-122720-6c4739fd/report.json)。确认异常后只终止该运行目录对应的 xsimk，runner 记录 exit=3、FAIL；没有等待 watchdog、删除失败日志或将其改写为预期 PASS。日志中的 engine-not-responding 是这次主动终止的结果，不据此判断另一种仿真器故障。

## 独立最小复现

[源文件](../tb/v1/abi2_uvm/probe/abi2_wait_vif_probe.sv)中，20 ns 修改 class 成员 `state.count=505`，40 ns 修改 virtual interface 的 `count=1`。同一 predicate 的两个等待者分别使用事件式 wait 与 negedge 轮询。60 ns 结束，实际结果为：

```text
WAIT_CLOCK woke at 40000
WAIT_PROBE event=0 clock=1 state=505 vif=1
```

XSim 2021.1 的 [compile](../build/abi2-wait-vif-probe-20260916/compile.log)、[elaborate](../build/abi2-wait-vif-probe-20260916/elaborate.log)、[run](../build/abi2-wait-vif-probe-20260916/run.log) 均 exit 0、未超时；这证明该具体表达式在该工具上不能按预期等待，不代表所有 SystemVerilog wait 或其他模拟器都有问题。

复现方式（在新的独立 build 目录运行，源路径应指向本工作区）：

```powershell
xvlog --sv <workspace>/tb/v1/abi2_uvm/probe/abi2_wait_vif_probe.sv
xelab abi2_wait_vif_probe --snapshot probe
xsim probe --R --onfinish quit --nosignalhandlers
```

## TB 修正

compute-abort 测试改用时钟边沿显式重新计算**同一条件**，并在等待期间检测是否已到输出/IRQ，错过目标阶段即 fatal。后续仍检查 busy、505 个 R beats、零 AW、零 outstanding、确实发生过 Macro compute，才允许发出 abort。不修改 DUT，不提前伪造 phase 命中，不屏蔽协议或数值检查。

collector 自测通过与实际 DUT 恢复结果分别记录；本文件不将最小复现或 TB 修正当作恢复测试已经 PASS。
