# D05：保留保守地址范围规则

日期：2026-09-16。用户已批准选项 1，**生产 RTL 不变**；参考模型、测试和文档已同步，XSim 定向回归通过，D05 本轮实现与验证完成。

## 冻结规则

张量基址非零、按 8 bytes 对齐，且数学意义的 `base + length`（末尾后一地址）必须不大于 `2^64 - 1`。使用固定 input=4,040 bytes、output=16 bytes。

| 张量 | 最大合法对齐起点 | 下一个对齐起点（拒绝） |
|---|---|---|
| input | 0xfffffffffffff030 | 0xfffffffffffff038 |
| output | 0xffffffffffffffe8 | 0xfffffffffffffff0 |

后列的实际最后一个字节虽可表示，但末尾后一地址为 2^64，因此按本 NPU 任务合同拒绝。真正回绕、零地址及不对齐仍拒绝。通用 AXI memory monitor 的逐 burst 规则不变，不把 NPU 限制冒充 AXI 协议规则。

## 实现

- [reference](../tb/v1/abi2_uvm/reference_models/abi2_uvm_fixture_reference.svh)：增加 `tensor_addresses_legal()`，`mismatch()` 使用该函数。以前允许两个端点等号，现在严格排除；pair reference 继承该规则。
- [边界 test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_address_edge_test.svh)：SV 中直接检查 reference 的两个端点拒绝、两个合法相邻地址、两个回绕拒绝、零/不对齐拒绝，共 8 项；随后通过真实 CSR 检查两个 START=SLVERR、无额外 job/DMA，再恢复普通地址完成真实 sample0。
- [runner](../scripts/run_abi2_uvm_address_edge.py)：新报告记录 `address_edge_contract_approved=true`，要求 D05 八项 marker、两处真实拒绝证据及普通 W3 完整任务判定同时满足。
- [audit](../scripts/audit_abi2_uvm_w3c.py)：批准后的报告必须包含新增 reference 检查证据，不能仅用旧 characterization marker 接受新结论。
- wrapper README、testplan、traceability、当前进展索引同步用户决定；[旧 W3c 报告](abi2_uvm_stage_w3c_report.md)保留批准前证据，不重写旧报告。

按 UVM 功能验证/架构技能保持参考独立及 contract/checker 一致，按 Vivado 技能固定 XSim 2021.1/UVM 1.2、独立 workdir 和源/工具哈希。43 项 D04 RTL/资产基线重新核验，**0 项变化**。

## 验证

- [host 日志](../build/abi2-d05-host-tests-20260916.log)：47/47 PASS；不计作 SV 场景或语音条数。
- [本轮 XSim 报告](../build/abi2-uvm-address-edge-20260916-120155-629bfa28/report.json)：XSim 2021.1/UVM 1.2、seed=1，通过。8 项 reference 检查通过；两次真实 START=SLVERR，无额外 job/DMA；恢复普通地址后完整 sample0 成功，505 输入/2 输出 beats，12 logits+4 padding 一致，guard/IRQ 顺序检查通过。
- UVM_ERROR/FATAL=0/0，pending=0，checks=15,080,650，observed=28,479。checks 包含逐周期协议检查，不是独立用例数。未出现工具超时或失败。
- 最终只读 audit 重读日志、重新执行判定并核对全部 116 项源/资产/工具输入，全部一致；changed_inputs=[]、baseline_mismatches=[]。历史报告不改写为当前源码快照。

reference 的合法相邻地址检查不等于实际 DUT 已在这些最高合法地址完成 DMA。真实推理用普通高地址执行；未重跑两不同输入、100-audio、全部错误恢复或 STA，不把旧通过证据升级为本轮回归。未改旧 UVM、模型/语音资产或其它工作区；未 commit/push。

## 复现

```powershell
python scripts/run_abi2_uvm_address_edge.py --seed 1 --stage-timeout 900
python scripts/audit_abi2_uvm_w3c.py build/abi2-uvm-address-edge-20260916-120155-629bfa28/report.json
```
