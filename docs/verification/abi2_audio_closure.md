# ABI2 多语音 AXI/UVM 验收清单

状态：2026-09-22 本轮节点验收通过。对应 TP-AUDIO-02，并提供 TP-E2E-01/02、TP-JOB-01/02、TP-DMA-02 的选定正常路径增量证据。见[最终报告](../../output/abi2_uvm_audio100_report_20260922.md)与[联合审计](../../build/abi2-uvm-audio-20260922-150354-3c91af2c/accepted-audio-audit.json)。

最终结果：100/100 真实 DUT 任务、1200/1200 logits bytes、400/400 padding bytes 通过；参考自测 6/6、host 65/65、零背压 smoke 两任务通过。分类为 97/100，差异样本 14/20/60 均为 RTL 数值 PASS。以下固定范围和门槛保持，不外推为单次连续 100-job 或整个 M3/M4 签核。

## 本轮固定范围

- XSim 2021.1 / UVM 1.2；生产目标为 recovery-final 的 43 项冻结输入，不修改生产 RTL、独立整数模型或 D01–D12。
- 固定 production image 和既有 100 条源语音 fixture；manifest SHA-256 为 `f5fb38cc143a9a5e18dbc3e934e9ea9270fbaaee7bcaba8b501967714437e5f6`。
- 重新核验 deterministic dataset index、源 WAV、checkpoint、前端源码及 WAV→4040-byte A8，重新运行 packed-image integer reference，并与既有 12-byte logits 比较。
- 每 worker 编译/展开一次，独立 snapshot；50 个 2-job 批次覆盖 fixture index 0–99。每批 reset/portal load/COMMIT 一次，批内不 reset/flush/reload/recommit，同 job ID 复用。它不证明单次连续 100-job。依据本机可用内存，正式运行采用 2 workers / batch-size 2；runner 另外支持最多 4-job 批次，但本轮不宣称验收了该长度。
- 所有正式样本施加五通道 mixed 0..31 周期有界延迟，seed=20260922+batch_first；偶数样本普通高 64-bit 地址，奇数样本输入/输出跨页布局。AXI burst 自身不跨 4 KiB。
- 零背压两样本 smoke 与正式集合分开，不重复计入 100 条结果。

## 结构与独立性

`abi2_uvm_audio_vectors` 是 object：只存 host 认证后的冻结输入/离线结果。
`abi2_uvm_audio_reference` 是 component：从配置 collector 的 accepted request 读取冻结输入字节，逐字节匹配本批 corpus，继续逐字节绑定已接受的 weights/parameters/LUT/descriptors/metadata；不接受 sequence index 或 DUT DMA/output 作为数值 oracle。输入相同且 logits 相同可匹配；输入相同但 logits 不同必须拒绝。

actual collector 从 AXI、AXI-Lite、IRQ 状态观察生成实际结果，scoreboard 按 epoch/submission UID/generation/job ID 匹配。原有被动协议和计时 monitor、实际命中 subscriber、DONE 见证保留。

## 验收门槛

1. 参考组件正测，以及错误输入、可变快照、错误模型 metadata、重复任务、歧义 oracle 五项精确负测通过。正测含 expected-first / actual-first 两种到达顺序。
2. Host 65 项检查通过，包括新增 20 项日志缺失/重复/损坏、输出字节、padding、批次守恒、DONE 和分类统计边界测试。
3. 零延迟 smoke 完成；正式 100 个 fixture index 各出现一次，100/100 任务 scoreboard 匹配，1200/1200 logits bytes 和 400 padding bytes 一致。分类准确率单独统计，不作为 RTL PASS 条件。
4. 每条有输入不可修改、两侧 guard、输出地址/字节/strobe、ID/LAST、单 outstanding 所有权、STATUS/error/job ID、IRQ mask/retention/ack 检查。每批只 publish/COMMIT 一次；末尾所有 scoreboard/collector/driver-monitor 义务清空。
5. 每条 505 R、2 W；普通地址 32 AR/1 AW/1 B，跨页 33 AR/2 AW/2 B；Macro compute 每条 16667。按批次逐项守恒，不能仅求总和掩盖缺失。
6. 原始日志无非预期 UVM_ERROR/FATAL、simulator error、timeout；源/工具/资产哈希前后一致，审计从 raw log 重建样本结果并核对 summary。

`start_to_checked_cycles` 的测量窗口为发起 START 前到读回 STATUS/ERROR/job ID 后，包含 AXI-Lite 操作，不冒充严格硬件 START→DONE latency。

## 未包含

不重跑 core-only TP-AUDIO-01，不签核所有模型/所有 3081 条数据/多 seed 全交叉，不新增错误注入矩阵、不采集原生代码覆盖率，不涉及 ASIC 集成或 STA。CIM 继续使用既有行为模型，结论不是模拟芯片精度验证。

## 入口

- [认证脚本](../../scripts/prepare_abi2_uvm_audio.py)
- [UVM runner](../../scripts/run_abi2_uvm_audio.py)
- [原始证据审计](../../scripts/audit_abi2_uvm_audio.py)
- [真实多语音测试](../../tb/v1/abi2_uvm/tests/w3/abi2_uvm_audio_test.svh)
- [独立 reference adapter](../../tb/v1/abi2_uvm/reference_models/abi2_uvm_audio_reference.svh)

实际构建目录、逐项证据、原始失败试跑处置和完整复现命令已记入[阶段报告](../../output/abi2_uvm_audio100_report_20260922.md)。
