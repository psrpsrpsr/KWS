# ABI2 UVM W3c：连续真实输入、collector 自测与地址端点核查

日期：2026-09-16。本轮生产 RTL 保持 D04 快照不变；修改范围为 UVM、host runner/fixture 与文档。未 commit/push。

## 1. 已完成的阶段成果

### 连续任务与跨 4 KiB

先运行已有 W3 的同样本连续两任务：[报告](../build/abi2-uvm-w3-20260916-005629-3d36bcb6/report.json)，PASS。该运行发生在本轮 collector 修复前，源哈希独立保留，不冒充最终快照。

随后在修复后的 collector 上运行**两个不同的真实输入**：[最终 pair 报告](../build/abi2-uvm-pair-20260916-010259-d06fa621/report.json)，XSim 2021.1/UVM 1.2，seed=1，PASS。

| 项目 | 结果 |
|---|---|
| 模型装载 / publish / COMMIT | 各一次；两任务间无 reset、reload 或重新 publish |
| 输入身份 | 第一条为冻结 W3 sample0；第二条为历史 100-audio fixture index 1，输入不同，独立 packed reference 重算匹配离线 golden |
| accepted / expected / actual / matched | 2 / 2 / 2 / 2；软件 job ID 均为 0xbee0，以独立 submission UID 配对 |
| 总数据量 | 输入 1,010 beats / 8,080 bytes；输出 4 beats / 32 bytes，24 logits + 8 padding bytes 全部一致 |
| 第一次 DMA | 32 AR、1 AW、1 B |
| 第二次 DMA | 33 AR、2 AW、2 B；输入基址 0x1234567800003ff8、输出基址 0x2345678900004ff8，实际跨页拆分 |
| 完成顺序 | 每任务 core-before-B 与 no-early-status 见证成立；final B/IRQ cycles 为 2,856,881/2,856,883 和 5,511,531/5,511,533 |
| 其余检查 | 输入保持、前后 guard、IRQ mask/W1C、同 job ID 复用均通过；Macro compute 总计 33,334 |
| 普通 UVM | checks=28,485,692，observed=28,992，pending=0，UVM_ERROR/FATAL=0/0 |

pair 子判定另要求第一/第二输入各绑定一次、零拒绝和模型只发布/提交一次；其 checks 与 W3 有重叠，不相加解释为用例数。TB 结束 55,116,230 ns 包含装载、背压、推理、状态读回和清除，不是纯推理延迟。

[pair fixture helper](../tools/abi2_uvm_pair_fixture.py)固定核验历史 100-audio manifest、inputs.bin、golden_logits.bin 和所选 slice 的哈希，以及模型 ID/program ID/image identity。第二输入 SHA 为 `80b1121ff2b093dd07b551c76bac3086ed919100f36b3f38e163ba807c08bdb3`；12 logits SHA 为 `e6527f89b656fcd58c583a1c1509dd354a302c2dacbc7eb9c317fcc7e25dcccd`。

只复用认证量化输入和离线输出，没有重新运行原 WAV 的音频前端。第二样本 source 记录来自冻结 manifest，不把历史 100 条 RTL PASS 继承为本轮证据。

### Actual collector 顺序问题与负测

发现并复现：如果 STATUS/ERROR_STATUS/JOB_ID 已齐，而 IRQ 观察最后到达，collector 只在 CSR 回调尝试提交，导致此时缺少 terminal result。[修复前失败报告](../build/abi2-uvm-actual-20260916-005857-ccd1bb72/report.json)保留；未改 RTL。

[修复](../tb/v1/abi2_uvm/collectors/abi2_uvm_w3_actual.svh:128)：status 回调更新状态后也调用 `maybe_publish()`；terminal 标记仍保证不重复发布。最初失败报告打印日志还暴露 Windows GBK 无法输出替换字符的问题，新增 runner 用 errors=replace 保留日志并正常完成失败报告，不改 verdict。

[最终 collector 自测报告](../build/abi2-uvm-actual-20260916-010553-7e5252d9/report.json)：

- 两种 CSR/IRQ 到达顺序 × seed 1/7 = **4 个普通正测 PASS**；各 5,215 checks、549 观察事件、pending=0、UVM_ERROR/FATAL=0/0。
- **10 个精确负测**：AR 地址、AW 地址、输入字节、输出 strobe、无 owner DMA、重复 accepted、提前 IRQ、提前 DONE、未支持 reset、错误 job ID。各恰好一个预期 W3_JOB 错误，普通判定为 FAIL，外层 harness 验证准确拒绝后才通过。
- 中间一轮 AW 负测额外命中自测 sink 的正常地址断言，严格 harness 判失败：[保留报告](../build/abi2-uvm-actual-20260916-010249-a806b4d9/report.json)。最终 sink 明确验证“错误 AW 地址被原样收集”，而 W3_JOB 仍负责拒绝它与请求地址不符；不是删除 collector 地址检查或泛化错误豁免。

这是合成观察事件的组件自测，不是 10 个 DUT 错误恢复场景。数值 scoreboard 原有负测不能代替这些 collector 顺序/映射检查，反之亦然。

## 2. 设计与验证结构

- [pair test/reference](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_pair_test.svh)：reference component 按 accepted request 的完整输入字节选择唯一匹配的认证样本，不按 job ID、运行序号或 DUT 输出选择 golden；模型/参数/LUT/descriptor 仍走既有完整绑定。
- 既有 reference `write()` 改为 virtual，支持类型安全的 factory override；W3 增加默认空的 prepare_job hook，原单样本行为不变。
- [actual selftest](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_actual_selftest.svh)使用独立 HDL top/package/filelist；不加入原 UVM 目录，不实例化 DUT。
- 按 uvm-functional-verification / uvm-architecture-discipline 保持独立 oracle、component/object 分工和精确负测判定；按 vivado-skills 每次独立构建、固定 2021.1、记录源/工具哈希。

Host 单测本轮 **47/47 PASS**（新增 pair/helper/runner 5 项 + 原 42 项），[保留日志](../build/abi2-w3c-host-tests-20260916.log)，不计作语音条数。

## 3. D05：64-bit 地址空间最顶端的合法范围待确认

准备 TP-CSR-02 边界用例时发现参考模型与 CSR 的范围判定不一致：

| 范围 | 最后一个实际访问字节 | 末尾后一地址 |
|---|---|---|
| input=0xfffffffffffff038，长度 4,040 | 0xffffffffffffffff | 2^64 |
| output=0xfffffffffffffff0，长度 16 | 0xffffffffffffffff | 2^64 |

两个范围都是 8-byte 对齐，实际访问字节没有越过最大 64-bit 地址。CSR 当前计算 `base + length` 并拒绝第 65 位进位，因此这两个 START 都应被拒绝；reference 当前使用 `base > 最高合法起点`，允许这两个等号端点。memory UVC 的逐 burst 检查以最后一个实际字节为准，也允许最后一拍落到最大地址。

真实 DUT characterization 已完成：[报告](../build/abi2-uvm-address-edge-20260916-010734-c07b1b27/report.json)。已配置且 STATUS=0x190 时，两处极限起点的 START 均返回 SLVERR，没有额外 accepted job 或 DMA。恢复普通地址后，不 reset/reload，完整 sample0 推理通过，pending=0、UVM_ERROR/FATAL=0/0。该问题不是普通 4 KiB split，也不表示已观察到越界访问或错误计算。“复现通过”不等于批准当前限制；报告保持 address_edge_contract_approved=false。

需要选择：

1. **建议保留 CSR 的保守限制**：规定 `base + length`（末尾后一地址）必须仍可用 64 bit 表示；明确排除上述两个极限起点，同步 reference 与地址测试。没有常见内存映射证据表明当前项目需要地址空间最后一拍，不必为此改 RTL。
2. 支持“最后一个实际字节可表示即合法”：按 `base + length - 1` 修改 CSR 范围检查，并补最顶端真实 DMA、完成/错误恢复与无回绕验证。只允许结束于最大地址，不允许真正跨越到零地址。

本轮未修改生产地址判定或 reference 的边界阈值；D05 与已批准的 missing-RLAST 恢复 D03 无关。

## 4. 复现与未完成项

```powershell
python scripts/run_abi2_uvm_actual.py --seed 1 --seed 7 --csr-before-irq --all-negatives --stage-timeout 900
python scripts/run_abi2_uvm_pair.py --seed 1 --stage-timeout 900
python scripts/run_abi2_uvm_address_edge.py --seed 1 --stage-timeout 900
```

[只读审计脚本](../scripts/audit_abi2_uvm_w3c.py)对最终报告重新读取日志、判定和输入哈希。pair 的 111 个源/资产输入+8 个工具/库输入、collector 的 26+8 项以及 address-edge 的 108+8 项已复核一致。地址 characterization 普通 UVM checks=15,080,642、observed=28,479、pending=0；全程不改变 D04 的 43 项 RTL/资产基线。现按技能的契约边界暂停，等待 D05 用户决定。

TP-JOB-01 的两个不同输入、无 reload/reset 主场景及 TP-DMA-01 的高地址/跨页主场景有真实证据；不把这些子场景升级为整体 M3 或所有 burst/随机干扰组合闭合。尚未完成 busy/非法配置全矩阵、error/drain/abort/reset/reload、新版 core100/UVM100、完整 RTL 回归、原生功能覆盖闭合。旧 UVM、原语音资产、Macro 和其它工作区未修改。旧 D04/W3 报告保留各自快照，不要求历史 UVM 源哈希等于本轮已修改的 collector/reference。
