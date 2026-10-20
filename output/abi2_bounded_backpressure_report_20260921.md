# ABI2 有界随机背压与实际命中统计

状态：本轮有界随机背压节点验收通过。2026-09-21。不是整个 M3/M4 签核。

## 结论范围

本轮实现 AXI64 memory UVC 的五通道有界随机策略，以及基于被动总线观察的等待统计。生产 RTL、43 项 recovery-final 基线、数值 oracle、D01–D12 规则均未改动。

这不是最新版 100-audio 结果，也不是原生代码覆盖率或整个 M3/M4 签核。普通随机测试均使用冻结真实语音 sample0，每次仿真连续运行两个任务（普通地址、跨页地址），不能称为两个不同语音。

## 实现与检查

- 每个 channel 使用独立、显式 seed 的随机流；每次 eligible transfer 只抽取一次有限延迟，VALID 提供后保持到握手。
- zero / short / medium / long / edge / mixed 分别为 0 / 1..3 / 4..15 / 16..31 / 31 / 0..31 cycle。它们是 TB 环境策略，不是 DUT watchdog 或硬件超时合同。
- AR/AW/W 统计实际 VALID&&!READY；R/B 统计具备响应前提后到第一次 VALID offer 的空拍数，不包括 offer 那拍。
- RVALID&&!RREADY 与 BVALID&&!BREADY 作为 master-side 等待独立输出，不计入 slave delay bound。
- 每拍原有协议 monitor 检查 ID/LAST、载荷稳定、地址、4 KiB burst 边界和响应 owner；新 monitor 对仍在等待的义务检查上界，subscriber 检查完整等待的范围和分类，取消等待不冒充完整命中。
- 独立 golden/guard/CSR/IRQ checker 保留；新增只读 DONE 见证，不允许两拍 W 和最后 B 接受前 DONE。
- 不沿用固定 B=512 cycle 时的“此时 CSR 读一定尚未完成”假设；随机测试改用被动完成顺序检查。旧定向测试不变。
- 随机 driver 不读取原 driver 的 read_gap_cycles/write_gap_cycles/b_delay_cycles，继承场景中保留的旧固定延迟配置不会改变 BP profile；以实际观察的范围检查为证。

## 最终验收证据

[联合审计 JSON](../build/abi2-uvm-bp-20260921-223406-5324c2f3/accepted-bp-audit.json)：`passed=true`，`errors=[]`，`missing_bins=[]`。审计复核当前源码/工具输入哈希、原始日志、退出码、用例类别、任务守恒及实际命中，拒绝重复计入同一次运行。

| 集合 | 最终结果 | 原始报告 |
| --- | --- | --- |
| UVC/checker 自测 | 12/12；含 5 个精确预期报错负测 | [self](../build/abi2-uvm-bp-20260921-220214-a89adf6c/report.json) |
| 六种 profile，普通地址后跨页地址 | 6/6；12 次完整推理匹配 | [profiles](../build/abi2-uvm-bp-20260921-220224-85f90cc5/report.json) |
| 五种单通道 mask，long profile | 5/5；10 次完整推理匹配 | [single-channel](../build/abi2-uvm-bp-20260921-222125-b5bb7381/report.json) |
| mixed，seed 1/7/19 | 3/3；6 次完整推理匹配 | [mixed/replay](../build/abi2-uvm-bp-20260921-223406-5324c2f3/report.json) |
| 随机等待与恢复交叉 | 5/5；flush_read、flush_w、flush_b、abort_read、abort_w | [recovery](../build/abi2-uvm-bp-20260921-220547-c081b3ce/report.json) |
| 既有定向 DUT 回归 | 59/59，本轮重新执行 | [55 项](../build/abi2-uvm-exception-20260921-214249-841c0353/report.json)、[4 项配置恢复](../build/abi2-uvm-configreset-20260921-222945-c7281c4e/report.json) |
| Host/parser/audit 测试 | 45/45（既有 28 + 新增 17） | [host](../build/abi2-bp-host-20260921-223850-75d9d3e4/report.json) |

新增共 19 次真实 DUT 仿真：14 次正常背压仿真包含 28 个成功任务；5 次恢复仿真包含 5 个恢复后的成功任务、2 个正确报告 ABORT 的任务和 3 个共同 flush 取消任务。不是 19 条或 33 条不同语音。

预声明的 60 项必需可达命中全部满足：20 项 channel×delay、28 项 beat-position×delay、12 项 page-boundary。原始 custom bins 共观察到 72 种组合；这是自定义协议命中统计，不是原生代码覆盖率。五通道独立性直方图全部匹配；mixed/seed1 的两次独立运行统计完全一致，seed7/19 也通过。

恢复测试均在实际观察到至少两拍等待后触发，不靠无限人工 hold。共同 flush 取消旧 owner/期望，soft ABORT 排空已接受的事务并只发布一次错误结果；之后跨页任务数值匹配。已验收 DUT 运行没有非预期 UVM_ERROR/FATAL、timeout 或遗留 pending。

[执行清单](../docs/verification/abi2_backpressure_closure.md)保留预声明门槛和测量定义。

六种 profile 中分别观察到的 master R stall cycle 为 zero=24129、short=21950、medium=13770、long=2054、edge=0、mixed=9010；master B stall 均为 0。R 的实际反压由 DUT 自身产生；B stalled-payload 检查的非空触发在 UVC 自测另行证明，不能据此宣称 DUT BREADY 背压已经命中。

## 不计入最终验收的历史试跑

- `build/abi2-uvm-bp-20260921-213905-fda5c85e`：初始短自测。
- `build/abi2-uvm-bp-20260921-214205-a7001a66`：初始 mixed/seed1 双任务 PASS，首次暴露 20 项命中缺口，用于制定定向 profile 补点。
- `build/abi2-uvm-bp-20260921-214945-73a2aa80`：中间版短自测。
- `build/abi2-uvm-bp-20260921-215135-154290c4`：中间版 flush_read 验证。
- `build/abi2-uvm-bp-20260921-215155-87a9cde4`：zero/short 先通过，medium/long 由本任务主动停止，以减少空闲时的计时检查循环开销并补充 master-side 统计后重新编译重跑。原始 report 保持 FAIL、退出码 3 的记录；这是人工停止的旧快照，不是发现 RTL 错误，也不会与最终快照合并冒充通过。

## 代码入口

- [随机 driver / timing monitor / coverage](../tb/v1/abi2_uvm/agents/memory/abi2_uvm_backpressure.svh)
- [真实双任务测试](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_bp_test.svh)
- [随机恢复交叉](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_bp_recovery_test.svh)
- [独立 runner](../scripts/run_abi2_uvm_backpressure.py)
- [联合审计](../scripts/audit_abi2_backpressure.py)

## 复现入口

在仓库根目录，以 XSim 2021.1 和 Python 执行；runner 为每批创建独立 build 目录，以下命令与验收集合对应：

```powershell
E:/miniconda/python.exe scripts/run_abi2_uvm_backpressure.py --kind self --seed 1 --seed 7 --stage-timeout 600
E:/miniconda/python.exe scripts/run_abi2_uvm_backpressure.py --kind dut --profile zero --profile short --profile medium --profile long --profile edge --profile mixed --workers 2
E:/miniconda/python.exe scripts/run_abi2_uvm_backpressure.py --kind dut --profile long --mask 1 --mask 2 --mask 4 --mask 8 --mask 16 --workers 2
E:/miniconda/python.exe scripts/run_abi2_uvm_backpressure.py --kind dut --profile mixed --seed 1 --seed 7 --seed 19 --workers 1
E:/miniconda/python.exe scripts/run_abi2_uvm_backpressure.py --kind recovery --workers 1
E:/miniconda/python.exe scripts/run_abi2_uvm_exception.py --workers 3
E:/miniconda/python.exe scripts/run_abi2_uvm_configreset.py
E:/miniconda/python.exe scripts/run_abi2_bp_host.py
```

联合验收使用 `scripts/audit_abi2_backpressure.py`：五份新增报告分别传入 `--random`，55 项定向报告传入 `--uvm`，4 项报告传入 `--config-reset`，host 报告传入 `--host`，`--output` 指定审计 JSON。上表是本轮实际输入，不混用中间快照。原始 build 证据保存在本地；移动/共享报告时需同时保留这些产物，不能只复制 PASS 摘要。

## 本轮选择与剩余范围

本轮没有发现需要改变生产 RTL 或 D01–D12 的新问题，无新增待用户决定的协议规则。验证实现按 UVM 功能验证和架构分层策略，将随机策略、被动观察、命中统计及独立数值比较分开，避免把“抽到延迟”误当“总线实际发生延迟”。

没有将所有延迟/位置/边界作全笛卡尔积签核：冻结输出只有两个 beat，W middle 不可达；DUT BREADY stall 未命中。随机恢复只覆盖上表五种组合，不外推到所有错误位置、任意配置或任意 reset 组合。原生 statement/branch/toggle/FSM coverage 未采集。

本轮没有重跑最终全量 RTL 单测，也没有执行最新版 AXI/UVM 100 条真实语音，更不代表分类准确率更新。下一大节点建议在该冻结基线上推进多语音 AXI/UVM 端到端回归，沿用独立 golden、任务守恒和可审计运行记录。
