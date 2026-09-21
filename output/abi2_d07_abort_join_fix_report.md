# D07：已接受 ABORT 的结果汇合修复

日期：2026-09-17。用户已批准修复；D01-D06 不变。本轮不 push，不改 NFU/post-op/core/DMA，也不新增 watchdog 或硬件镜像校验。

## RTL 改动

仅修改 `rtl/v1/abi2_axi/abi2_kws_csr.sv` 的最终结果分支：在原有 DMA 错误、core 失败判断之后，增加 `aborting_q` 分支。core/DMA 都成功但已有 accepted ABORT 时，返回 ABORTED，而不是 SUCCESS。

- 复用已有的 job-owned `aborting_q`，没有增加新的状态寄存器。
- 仍由 `combined_result_c` 控制退休，继续等待 DMA 结果及必要的最终 B；不改 held core completion，不回滚 W。
- 补报字段：architectural error `0x0e`、detail `0x5a`、source=2（wrapper）、address=0；descriptor index 为 retired-1，零退休时为 0。
- 原 DMA/core 错误优先级及诊断字段不变；D06 拒绝条件不变。

CSR SHA256：`9315e774f166a22aa71af0370a28b5325e569fba52dc38899d035b23484e4fb9`。新基线 `docs/verification/abi2_verification_baseline_d07.json` 只替换 D04 的 43 个输入中的 CSR 一项；D04 和更早基线保留。历史失败报告不改写为修复后 PASS。

## 已完成验证

### 1. CSR 定向单测（非 UVM）

`python scripts/run_abi2_csr_abort_join.py`

报告：`build/abi2-csr-d07-20260917-003250-11c8e4a6/report.json`。

修复前源码副本 SHA 与 D04 一致；同一 TB 先证明普通成功通过，然后在同拍 accepted-abort 的终止分类检查失败。修复后 6 个场景、150 项检查通过：普通成功、同拍取消、core 错误优先、DMA/core 同时错误的 DMA 优先、D06 late 拒绝、零退休取消索引边界。每个场景检查 DMA 尚未完成时不提前退休/IRQ，及 STATUS_CLEAR 与 IRQ ACK 的区别。

这是 CSR 输入端口驱动的独立模块级测试，不冒充完整 AXI 错误注入。修复前子运行保留 FAIL，外层报告表示“失败复现且修复后通过”。

### 2. 实际 AXI 顶层 UVM 同拍取消与下一任务

`python scripts/run_abi2_uvm_d07.py`

运行目录：`build/abi2-uvm-d07-20260917-003050-e95337e2/`；XSim 2021.1 / UVM 1.2，seed=1。同一编译快照分次运行 completion/read/compute/late，仿真之间有 POR，不是单次七任务连续运行。

`run_1_completion.log` 已通过：

- 与修复前相同的 2,856,366 拍命中 CSR 接受/core 完成同拍；2,856,367 拍 core 看到脉冲时已完成。内部信号仅只读记录，刺激通过 AXI-Lite。
- 第一个任务 ABORT=OKAY，中间 STATUS=0x1b1；最终 STATUS=0x1d4、error=0x0e，唯一取消结果与独立 expected 匹配。
- 不 reset/reload，复用 job ID=0xbee0、不同 submission UID，第二个完整 sample0 成功；第二任务跨 4 KiB。
- 两任务都检查实际 AXI 地址/字节、完整 12 logits+4 padding、guard、最终 B/IRQ 顺序。取消发生得很晚，已呈现 W 完整写出是允许且本场景预先约定的，不由 DUT 结果反推 golden。
- 2 accepted / 1 aborted / 1 successful / 2 matched；1,010 R / 4 W / 3 B；33,334 Macro compute，publish=1、commit=1。
- checks=28,477,635、observed=28,993、pending=0；UVM_ERROR/FATAL=0。

新 expected policy 是 component，复制独立 reference 的结果对象，只按预定场景修改首任务的 success/error；不使用 DUT 输出进行预测。actual collector 增加默认关闭的 full-output-error 观察选项，状态来自被动 CSR 观察；普通成功模式不变。本次没有抑制 UVM_ERROR，也没有沿用旧探索模板的错误 STATUS 期望。

同快照的 read 和 compute 回归也已通过：read 为 521 R / 2 W / 2 B，checks=15,158,843、observed=28,491；compute 为 1,010 R / 2 W / 2 B，checks=15,280,026、observed=28,978。两次仿真均为首任务取消、第二任务同 job ID 完整数值成功，UVM_ERROR/FATAL=0、pending=0。

late 回归通过：core 已完成、最终 B outstanding 时 ABORT 仍返回 SLVERR，原任务完整数值成功；505 R / 2 W / 1 B；checks=15,079,920、observed=28,468，UVM_ERROR/FATAL=0、pending=0。

最终 `report.json` 为 PASS，四组场景全部通过，运行前后输入未变化；共执行 7 个 accepted 任务（3 个取消、4 个成功），分属 4 次独立仿真，不是 7 个不同语音样本。独立审计重新检查编译/工具/运行日志、四组非空场景证据和当前源/资产/工具哈希，结果为 PASS：`build/abi2-d07-final-audit-20260917.json`。这是定向修复回归，不是完整系统 coverage 签核。

### 3. Collector 与 host 自测

`build/abi2-uvm-actual-20260917-003444-24fe4b0b/report.json`：4 个正向运行（seed 1/7 × 两种 callback 顺序）通过，10 个精确注错运行仅命中指定 checker 并被普通 verdict 拒绝；外层自测通过。独立重查 14 个日志和 34 项当前输入哈希通过。

54 项 host 单测通过，日志 `build/abi2-d07-host-tests-final-20260917.log`。最初 host 运行有一项仍把 D04 当当前 CSR 基线，已更新为保留 D04 历史差异检查、另按 D07 核对所有当前输入；原失败日志保留。这不是放宽 RTL 基线检查。

## 规范与边界

统一合同：`spec/abi2/abi2_interface_contract_spec.md` v1.1；同版 PDF 为 `output/pdf/abi2_interface_contract_spec_v1_1.pdf`。旧 v1.0 PDF 保留。D07 补充取消仲裁与诊断字段，D06 SLVERR 规则不扩窗。新 PDF 共 8 页，逐页渲染检查通过，文档元数据中的 MD 源 SHA 与当前源一致。

不宣称完整 TP-ABORT/M2 闭合、全部总线错误/共同 reset/flush 覆盖、当前 RTL 的 100-audio UVM 验证或新的 STA 签核。CSR 单测中的错误优先级证据不等同于真实 AXI RRESP/BRESP 故障任务。
