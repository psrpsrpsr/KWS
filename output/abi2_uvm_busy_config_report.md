# ABI2 UVM：busy 配置保护与并行 staging

日期：2026-09-16。XSim 2021.1 / UVM 1.2，seed 1，D04 的 43 文件生产 RTL 基线不变。本轮只增加验证代码、入口及文档，不修改生产 RTL。

## 已通过的实际 DUT 场景

- 第一个 sample0 任务运行期间，29 次受保护写入返回 SLVERR：重复 START、STATUS_CLEAR、5 个任务配置寄存器、MODEL CLEAR/PUBLISH、6 个 metadata、weight/parameter/LUT portal，以及具备合法 staging 内容的 COMMIT。普通寄存器逐项读回；模型有效状态、当前 generation 和任务接受计数保持。
- 在同一 busy 窗口执行 inactive PROGRAM CLEAR、重填 69 descriptors（276 个 words，逐项读回）及 4 项程序 metadata。第一项任务的实际 AXI 输出仍与独立参考一致。
- 第一项结果收尾后 COMMIT 成功，program generation 1→2；不重新装载/发布模型、不 reset，用相同 job ID 执行第二项完整 sample0。第二项的输入和输出地址跨 4 KiB，实际 logits、padding、guard、IRQ 与 completion 顺序检查通过。

这是同一个输入执行两次；两种不同输入的历史连续任务证据仍见 [W3c 报告](abi2_uvm_stage_w3c_report.md)。当前 staging 重填的是同一份合法程序，并不覆盖任意新网络或任意 descriptor 修改。

## 结果与复现

```powershell
python scripts/run_abi2_uvm_busy_config.py --seed 1 --stage-timeout 1200
python scripts/audit_abi2_uvm_w3c.py build/abi2-uvm-busy-config-20260916-121738-3797672c/report.json
```

原始 [report.json](../build/abi2-uvm-busy-config-20260916-121738-3797672c/report.json)、[仿真日志](../build/abi2-uvm-busy-config-20260916-121738-3797672c/run_1_positive.log)。编译、elaboration、仿真均正常退出，无超时；重新读取日志和 116 项源文件/资产/工具输入哈希的独立审计通过。

| 项目 | 实际结果 |
|---|---:|
| accepted / expected / actual / matched | 2 / 2 / 2 / 2 |
| 输入 R / 输出 W / B | 1,010 / 4 / 3 |
| Macro compute | 33,334 |
| 普通 W3 checks / observed / pending | 28,493,988 / 29,640 / 0 |
| busyconfig checks / observed / pending | 323,770 / 28,626 / 0 |
| UVM_ERROR / UVM_FATAL | 0 / 0 |

两个 suite 的检查数存在重叠，不能相加当独立覆盖数；不是原生 coverage 百分比。

## testplan 澄清与边界

TP-LOAD-02 原先将 busy staging 也写成拒绝，过于宽泛。架构指南已有双 bank 约定：START 固定 active bank/metadata，运行时允许准备 inactive bank，仅 active 切换 COMMIT 必须 quiescent。本轮修正文档表述，未改变 RTL 合同，也不需要新增设计决策。

对应 TP-JOB-01/02、TP-LOAD-02、TP-CSR-02 的上述定向子场景通过。模型替换/重装、非法程序 preflight、soft abort、transport fault、missing-RLAST 和共同 reset/flush 的完整恢复覆盖仍需各自证据。本报告不声明整体 M3、当前 RTL 的 100-audio 或 ASIC 签核完成。
