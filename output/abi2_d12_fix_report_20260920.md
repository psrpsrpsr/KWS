# D12：错误 BID 写侧隔离与恢复验收

日期：2026-09-20。用户批准方案 1 后执行。工具：XSim 2021.1 / UVM 1.2。

## 结论

错误 BID 不再关闭原写事务；core 输出收尾后只报告一次失败，同时保留必要 BUSY/owner 并拒绝 START。匹配 BID=0 的 B 握手或满足 D03/D08 的共同恢复才能清理旧事务。生产修改仅涉及 DMA；不新增 watchdog、不回滚已生效 W、不重试输出、不改变 D09 首错锁存。

新增 `ST_DRAIN_WRITE`，独立记录匹配 B 是否未收、core 输出是否收尾、失败结果是否已消费。三者可能不同顺序发生，不能把结果消费当作总线释放；只有三个退出条件均满足才回到 IDLE。重复错误 BID 不释放 owner、不推进 split burst、不增加结果。匹配但非 OKAY 的 B 仅用于旧事务收尾，不覆盖首错或变成成功。

实现：[DMA](../rtl/v1/abi2_axi/abi2_axi_dma.sv)。当前 [D12 baseline](../docs/verification/abi2_verification_baseline_d12.json) 的 43 个文件相对 D11 只有 DMA 改变。DMA SHA256：`1acf313655ff682523561747e979626506a1943f29f7b94f25eeac99ad59d5bc`。

统一规范：[Spec MD v1.6](../spec/abi2/abi2_interface_contract_spec.md) / [PDF v1.6](pdf/abi2_interface_contract_spec_v1_6.pdf)。PDF 15 页已逐页渲染检查。D01-D11 不变。

## 本轮执行结果

| 层级 | 实测结果 | 范围 |
|---|---|---|
| 修复前反证 | 预期失败保留 | D11 在错误 BID 后释放 owner，定向断言失败 |
| D12 DMA 定向 | 36/36 PASS，3,307 checks | split × 首错 × 匹配 BRESP × B/结果/core 收尾顺序及共同 flush；每例下一 mock job 成功 |
| 读侧回归 | 10/10 PASS，560 checks | D11 首/中/末错误 RID、LAST 与首错组合 |
| AXI smoke | 2/2 PASS | DMA 和 AXI top；不是完整数值推理 |
| 新增 UVM | 2/2 PASS | 错 BID、重复错 BID、拒绝 START、匹配 B / 共同 flush、同 job ID 下一完整 sample0 |
| 既有 UVM 在 D12 重跑 | 3/3 PASS | BRESP 错误、D11 错 RID 的匹配 LAST / 共同 flush 恢复 |
| host 自测 | 78/78 PASS | runner、证据门禁、fixture、基线；不算 RTL 功能覆盖 |
| 联合审计 | PASS | 43-file baseline、输入不可变、退出码/超时、精确矩阵和 UVM 计数 |

5 条 UVM 每条都含一个失败任务和一个完整成功任务；error/fatal/pending 均为 0。新增 D12 两条的第一个失败任务仍计算并检查已写入的 16 字节，不要求回滚。每条累计 1,010 R beats、4 W beats；late 场景 5 次 B（含两次错误 BID），flush 场景 4 次 B，且有一次共同恢复取消旧写 ownership。第二任务输入/输出均跨 4 KiB，模型只装载和发布一次，程序只 COMMIT 一次。

| UVM case | checks | observed | pending |
|---|---:|---:|---:|
| d12late | 28,497,620 | 28,984 | 0 |
| d12flush | 28,495,464 | 28,984 | 0 |
| writeerror | 28,500,760 | 28,992 | 0 |
| d11fault | 15,171,128 | 28,497 | 0 |
| d11flush | 15,170,614 | 28,492 | 0 |

这些 checks 包含逐周期断言计数，不是覆盖率百分比。

## 可复现入口及保留证据

```powershell
python scripts/run_abi2_dma_d12.py
python scripts/run_abi2_dma_d11.py --baseline docs/verification/abi2_verification_baseline_d12.json
python scripts/run_abi2_axi_smoke.py --keep
python scripts/run_abi2_uvm_d12.py
python scripts/run_abi2_uvm_d12_regression.py
```

- [修复前 FAIL](../build/abi2-dma-d12-20260920-215303-a6eaabd9/report.json)：不可改写为修复后证据。
- [36 组单测](../build/abi2-dma-d12-20260920-215457-b8fee8e2/report.json)，[10 组读侧回归](../build/abi2-dma-d11-20260920-215920-df31b7bd/report.json)。DMA-only 使用 24-byte 输入和 mock core，不能当真实推理。
- [D12 UVM 两场景](../build/abi2-uvm-d12-20260920-215845-a8798cb2/report.json)，[既有 UVM 三场景](../build/abi2-uvm-d12-regression-20260920-220007-66b16394/report.json)。源码/工具输入分别绑定 127/138 项。
- 三场景回归 JSON 的顶层 `scope` 简述沿用了 D11 flush 模板标题；实际范围以 `runs` 的 writeerror/d11fault/d11flush、逐条命令和本报告为准。保留原执行文件，不为文字修订改写证据。
- [审计 JSON](../build/abi2-d12-audit-20260920.json)，[host 日志](../build/abi2-d12-host-tests-20260920.log)。审计入口 `scripts/audit_abi2_d12.py`。
- smoke 保留目录：`C:/Users/15127/AppData/Local/Temp/achieve_memory-abi2-axi-smoke-32502e4b8db344a8b06418d9eaa35418`。
- UVM 刺激：[D12 test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_d12_fault_test.svh)，[限定错误 slave](../tb/v1/abi2_uvm/agents/memory/abi2_uvm_d12_fault_agent.svh)，[被动 collector](../tb/v1/abi2_uvm/collectors/abi2_uvm_d12_fault_collector.svh)。合法 memory UVC 不改；违规只在指定地址、次数与相位允许，其余检查保持开启。

## 当前边界与后续

这是 TP-ERR-02/03、TP-RESET-01 的新增子场景证据，不关闭整个 M3。不是最新版全量 RTL 回归或 AXI/UVM 100-audio 通过，也没有新 STA 结果。固定 AXI ID 不能区分任意跨任务同 ID 陈旧响应，系统仍须保证共同恢复的 slave/互连一致性。

已继续完成 TP-LOAD-03 的 11 类 COMMIT 拒绝、原 active 保留和修复后两次完整推理；TP-PREF-01 的首/中/末非法 opcode 失败及修复后完整推理也通过。详见[独立扩展报告](abi2_uvm_config_preflight_report_20260920.md)，不混入上述 D12 数据。后续还需非法参数等 preflight 扩展、剩余 abort/reset 交叉、有界随机和最终快照回归。
