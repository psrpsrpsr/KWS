# ABI2 UVM W3：真实 AXI sample0 闭环与 portal 语义核查

日期：2026-09-16。状态：**真实 AXI sample0 单任务闭环通过，metadata 零字节写副作用已在全部六个寄存器复现；暂停等待用户确认接口语义 D04。** 生产 RTL 尚未修改，整个 M2/testplan 未关闭。

## 1. 本轮实际推进

新环境不再只是合成事务的组件自测，而是实际实例化当前 `abi2_kws_axi_top`、未改动的 Macro pin-level 行为模型、AXI-Lite agent 和 AXI64 memory UVC。模型、参数、LUT 和 descriptor 经真实 AXI-Lite 写入，输入/输出 tensor 经实际 DUT DMA 传输。

没有层次化预填 DUT 存储器、替换 core 行为模型、强制状态或绕过 portal。唯一新增内部只读观察是 `core_completion_valid`，用于证明 core 完成早于最终 DMA B；它不参与数值 golden 或输出数据构造。

## 2. 新代码与职责

| 新增部分 | 作用 |
|---|---|
| [HDL top](../tb/v1/abi2_uvm/tb/abi2_uvm_w3_top.sv) / [filelist](../tb/v1/abi2_uvm/w3/files.f) | 连接真实 core/wrapper、Macro 模型、AXIL/AXI/status 接口；保持旧 CSR top 不变 |
| [装载/控制 sequence](../tb/v1/abi2_uvm/sequences/abi2_uvm_w3_sequences.svh) | 全物理 bank/LUT 装载、model publish、descriptor staging/COMMIT 和 CSR 生命周期操作 |
| [actual collector 与 status monitor](../tb/v1/abi2_uvm/collectors/abi2_uvm_w3_actual.svh) | 从被动 AXI AW/W/B、CSR 响应和 IRQ 重建真实结果，检查地址、字节、数量、完成顺序 |
| [真实任务 test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_w3_test.svh) | 单样本、START BREADY 延迟、final-B 延迟、guard、输入保持、IRQ mask/clear 与 pending 守恒 |
| [零字节写 characterization](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_w3_portal_zero_strobe.svh) | 在完整任务后观察已发布模型 metadata 的零 WSTRB 副作用；不是批准新的 ABI 规则 |
| [runner](../scripts/run_abi2_uvm_w3.py) / [host tests](../tools/test_run_abi2_uvm_w3.py) | 认证 sample0、独立参考重算、XSim 版本门槛、完整输入哈希、日志及严格场景接受规则 |

沿用 W2a collector/账本和 W2b 数值 reference adapter，不修改它们。Sequence/fixture/byte memory/request/result 是 objects；agents/monitors/collectors/reference/scoreboards 是 components，analysis port/imp 是连接成员。

CSR intent checker 检查被动 monitor 的实际响应；driver 返回值仅用于尽早停止异常访问。numerical reference 使用独立冻结输入与认证模型；DUT 读回的 RDATA 只用于检查传输，不用于产生参考。actual 输出从真实 WDATA 重组，而不是从 memory driver 或 expected 复制。

## 3. 首轮已执行结果

XSim 2021.1 / UVM 1.2，seed=1，固定认证 sample0，1 次完整任务。

| 项目 | 首轮实际结果 |
|---|---|
| 全模型装载、program COMMIT | 通过；实际 CSR 要求先 model publish，再 program COMMIT |
| accepted / expected / actual / matched | 1 / 1 / 1 / 1 |
| 输入 | 505 beats / 4,040 bytes；32 个 AR burst，地址及数据匹配冻结输入 |
| 输出 | 2 beats / 16 bytes；1 个 AW burst / 1 个 B，12 logits+4 zero padding 一致 |
| Macro | 16,667 次 compute，和冻结 full69 基线相符 |
| START BREADY 延迟 | first-visible 后延迟 8,000 cycles；185 个输入 R beat 在 START B 握手前完成 |
| 输出 final B 延迟 | memory 策略延迟 512 cycles；1 次 core-before-B 见证、1 次无提前 DONE/IRQ 的真实 CSR 读检查 |
| 完成顺序 | final B 在 cycle 2,856,881，IRQ 在 cycle 2,856,883 |
| Guard / 输入保持 | 输入/输出前后各 16 guard bytes 不变；4,040 输入 bytes 不变 |
| IRQ / 清状态 | IRQ disable 不清 pending；重新 enable 后重现；STATUS_CLEAR 不等于 IRQ W1C；重复 IRQ W1C 后 idle |
| 普通 UVM 结果 | PASS；15,079,869 checks，28,466 observed，pending=0，UVM_ERROR/FATAL=0/0 |

checks 含逐周期协议检查，不是独立场景或语音条数。首轮 TB 结束时间 28,569,730 ns 包含模型装载、推理、背压与完成确认，不是纯推理延迟。编译 1.703 s、展开 277.906 s、XSim wall time 约 353.31 s。

首轮证据：[report.json](../build/abi2-uvm-w3-20260916-000344-454d7d25/report.json)。补充 characterization 后的最终同版本结果另行记录，不把首轮报告的输入哈希改写成新版本。

### 最终同版本复验

[最终报告](../build/abi2-uvm-w3-20260916-001519-6697e54c/report.json)中，先完整重跑上表单任务，再执行六个 metadata case。单任务的计数、beat/时序见证、logits 和 guard 结果与首轮一致，UVM_ERROR/FATAL=0/0、pending=0；新增 characterization 也精确复现预期观察。

最终编译 1.593 s、展开 283.141 s、XSim wall time 285.078 s；最终 TB 结束于 28,572,820 ns。两次 XSim 是独立初始化运行，不证明连续两任务，更不代表两条不同语音。未将两个运行合并成兼容 coverage database。

交付前重读最终 compile/elab/run 日志、重新执行普通 UVM 与场景接受判定，核对 **103 项源码/资产/基线输入、8 项工具/库输入**均一致，changed_inputs=[]、baseline_mismatches=[]。43 项规划基线以及 W2b 既有 89 项输入保持不变。

[Host 单测日志](../build/abi2-w3-host-tests-20260916.log)：**40/40 PASS**，包括新增 W3 runner 6 项与既有 34 项，不计为 SV/DUT 仿真。开发时 host inventory 单测曾缺少 UVM include 搜索目录，修正测试配置后重跑通过；没有通过改变生产 filelist/RTL 绕过错误。

## 4. D04：已复现、待用户决定的 portal 语义

W2a 已记录：metadata 地址 `0x808`～`0x81c` 在当前 RTL 中，即使 WSTRB=0，也会执行 `model_valid_q <= 0`；字段数据自身仍按 strobe 合并。这一行为尚未被批准为正式 ABI 要求。

本轮已在真实模型装载、完整任务结束后，对六个 metadata 寄存器逐一复现。每次重新 publish 后再检查下一寄存器，以隔离因果；事务通过真实 AXI-Lite 完成，不强制 DUT 寄存器。

| 地址 | 寄存器 | WSTRB=0 后的数据 | STATUS / START |
|---|---|---|---|
| 0x808 | model ID | 不变 | 0x190→0x100；START=SLVERR |
| 0x80c | numeric profile | 不变 | 同上 |
| 0x810 | parameter used count | 不变 | 同上 |
| 0x814 | LUT used count | 不变 | 同上 |
| 0x818 | hash low | 不变 | 同上 |
| 0x81c | hash high | 不变 | 同上 |

0x190→0x100 表示 MODEL_VALID[4] 与 program-compatible[7] 清除，program-valid[8] 保留。六次 START 均被拒绝，无额外接受任务/数据读写/compute；最终重新 publish 后 STATUS 恢复 0x190，无需重写字段。实现原因见 [CSR metadata 写处理](../rtl/v1/abi2_axi/abi2_kws_csr.sv:1100)：`merge_wstrb` 保持字段数据，但 `model_valid_q <= 0` 未由 strobe 有效性限定。

characterization marker：6 cases、extra accepted/read/write=0、model republished=1；其检查计数为 536,183、累计 CSR observed=28,002、pending=0。该计数与前面的单任务 prefix 有重叠，不应相加解释为独立覆盖。

需要用户决定：

1. 建议：WSTRB=0 的 metadata 写严格无副作用；至少一个 strobe 有效时沿用当前失效规则。此选项需要修改 CSR RTL、对应 shadow 与回归预期。
2. 保留现有“任何 metadata 写事务都使模型失效”的规则，在 provisional portal 文档及软件装载约定中明确，并补齐一致的测试要求。

这不是已证明的总线协议违规判断，而是需要冻结的软件可见 provisional portal 行为。runner 将 `portal_contract_approved=false` 和 `open_contract_issue` 单独保留；“复现通过”不等于合规批准。按照 `uvm-functional-verification` 的 verification-only 边界，不直接更改生产 RTL，也不把实测行为自动写成新需求消除待决项。工作在 D04 处暂停。

## 5. 验证范围与后续

- TP-LOAD-01、TP-E2E-01 的首轮固定模型/sample0 正向主链路已有真实 DUT 证据。
- TP-E2E-02 与 TP-COMP-01 已有实际 START BREADY/输出 B 延迟顺序见证；不是合成时间戳。
- TP-COMP-02 已覆盖 mask/unmask、STATUS_CLEAR 与 W1C 分离及重复清除，但没有穷举全部交叉。
- `--jobs 2` 的连续同 sample0/同 job ID/跨 4 KiB 地址选项已写入，但尚未执行，不能报告连续任务或跨页 DUT 场景 PASS，也不是两个不同输入。
- 尚未完成实际结果 collector 的全部负测、错误/drain/abort/flush、第二真实输入、最新版 100-audio、全量 RTL 回归及覆盖闭合；不关闭整个 M2/testplan。
- 不改生产 RTL、既有 W1/W2a/W2b、Macro、原始模型/语音资产；不做新 STA、ASIC 集成或 Git commit/push。

## 6. 复现

```powershell
python scripts/run_abi2_uvm_w3.py --jobs 1 --seed 1 --stage-timeout 900
python scripts/run_abi2_uvm_w3.py --jobs 1 --seed 1 --characterize-portal-zero-strobe --stage-timeout 900
python -m unittest tools.test_run_abi2_uvm_w3 tools.test_abi2_uvm_fixture tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

实现边界见 [W3 README](../tb/v1/abi2_uvm/w3/README.md)。每次 runner 重新认证并重算 sample0 参考，在唯一 `build/` 目录保存资产/日志/工具与输入哈希。characterization 的“复现通过”不得解释为已批准 portal 语义，也不得屏蔽普通 UVM 错误。
