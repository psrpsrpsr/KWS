# ABI2 UVM：读突发取消与恢复验证（2026-09-16）

## 范围

本轮沿 TP-ABORT-01/02、TP-JOB-02 继续推进。固定 XSim 2021.1 / UVM 1.2；未修改生产 RTL、模型资产或 D01-D06 合同。读侧使用合法 AXI slave，不注入 missing-RLAST；不能把本报告当作 D03 故障恢复验证。

运行目录：`build/abi2-uvm-compute-abort-20260916-214449-26af5ce1/`。命令：

```text
python scripts/run_abi2_uvm_compute_abort.py --phase read --phase compute --seed 1 --stage-timeout 1200
```

## 读突发场景

首个 16-beat AR 已接受，首个 R 已返回，尚无计算/输出写时，经真实 AXI-Lite 发出 ABORT。设置合法的 64-cycle R 间隔，使取消和拒绝 START 的观察窗口可复现；不是硬件 watchdog。

1. ABORT 返回 OKAY；旧 read ownership 保持，STATUS 为 `0x1b1`（含 BUSY/ABORTING）。
2. 旧 burst 未结束时发出新 START，返回 SLVERR，accepted job 数保持 1，无额外 AR/AW。
3. 剩余 15 个 R beat 排空，16-beat burst 的末拍 RLAST 被检查；输入地址和所有字节与冻结输入比较。
4. 排空后得到唯一 ABORTED (`0x0e`) 结果，STATUS `0x1d4`，busy=0；没有输出 W，输出 sentinel 不变，并观察 64 个安静周期。
5. 不 reset、不 reload，以相同软件 job ID 再启动完整 sample0；新 UID 独立记账，输入/输出跨 4 KiB，12 logits + 4 padding 逐字节比对独立 reference，guard 不变。

`run_1_read.log` 已通过：2 accepted / 1 aborted / 1 successful / 2 matched；521 R / 2 W / 2 B；publish=1、commit=1；checks=15,158,843、observed=28,491、pending=0；UVM_ERROR/FATAL=0。

此处 16 个旧 R 是测试预先约定的 burst 长度，不从 DUT 的终止结果推导期望计数。后续成功任务仍使用原有独立数值 reference 和 W3 actual collector。

## 检查器与 host 自测

```text
python scripts/run_abi2_uvm_abort_selftest.py --seed 1 --seed 7 --csr-before-irq --read-burst --all-negatives
```

`build/abi2-uvm-abort-selftest-20260916-214556-a02d3da5/report.json`：8 个正向运行通过；11 个注错运行均被普通 verdict 拒绝，并且只命中指定 checker 一次，外层自测通过。新增 drain 字节损坏、错误 RLAST、提前 IRQ 三种注错。独立重新核查 19 个日志和 35 项输入哈希通过。

51 项 host 单测通过，见 `build/abi2-read-drain-host-tests-20260916.log`。这些不是额外 51 个 RTL 场景。

## 尚未关闭

写突发中途取消/filler、总线 RRESP/BRESP/ID/RLAST 故障、共同域 reset/flush、随机交叉、最新 RTL 的 AXI/UVM 100-audio 仍未关闭。读排空通过不等于整个 TP-ABORT 或 M2 闭合。

独立 ABORT/completion 邻边竞态检查另行保留失败或通过证据，不以正在运行代替通过。

后续已发现 [已接受 ABORT 却 SUCCESS 的邻边竞态](abi2_uvm_abort_completion_race_report.md)，其运行保留 FAIL，等待用户确认 RTL 修复。该失败不改写本报告两个已通过 phase 的结果，也不能因读/计算取消通过而忽略该窗口。

## 同快照计算阶段回归与最终审计

同一编译快照的 `run_1_compute.log` 也通过：2 accepted / 1 aborted / 1 successful / 2 matched；1,010 R / 2 W / 2 B；checks=15,280,026、observed=28,978、pending=0；UVM_ERROR/FATAL=0。两种 phase 是两次独立仿真，每次各执行一个取消任务和一个完整成功任务，不是单次连续四任务。

上述真实 RTL runner 的最终 `report.json` 为 PASS，源码/资产/工具输入运行前后未变。独立日志与当前哈希复查也通过，结果见 `build/abi2-read-drain-audit-20260916.log`。本轮新改 collector 保持原计算阶段功能，并增加了有 outstanding 的读 burst 场景；不能将历史全部 suite 自动算作当前新回归。
