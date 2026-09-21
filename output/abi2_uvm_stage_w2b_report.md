# ABI2 UVM W2b：真实 sample0 的配置快照与数值参考绑定

日期：2026-09-15。状态：**W2b 实现、最终正/负测、host 测试和交付前日志/输入哈希复核全部通过**。工作收束于可复现的组件级阶段，无需用户新增决策。

## 1. 阶段成果与边界

W2a 已有配置 collector 和任务账本，但没有数值 reference adapter。本阶段补上固定 sample0 的独立参考适配器：只有实际收到的 accepted-request 中模型、程序、输入字节与认证 fixture 一致，才允许发布 expected logits。

这是 **W2b 组件级成果，不是 W3/M2 的真实 AXI 任务验收**。本测试使用真实模型/程序/input，但由 test 产生合成的 monitor-shaped 配置事件，没有实例化 DUT。两个配对结果不是两次真实 NPU 推理，合成周期不是实际总线延迟或性能指标。

## 2. 新实现

- [Host fixture 认证](../tools/abi2_uvm_fixture.py)：固定已有 sample0 manifest/image/sidecar SHA256，检查全部 fixture 文件及解码字节哈希、物理 bank 与镜像 section 的一致性；使用独立 packed-image integer executor 重新计算 12 个 logits，必须与冻结的 descriptor 68 offline golden 相同，再发布仿真资产。
- [SV 参考组件](../tb/v1/abi2_uvm/reference_models/abi2_uvm_fixture_reference.svh)：匹配 publication、model/program/profile/count、job identity、地址合法性、冻结状态及所有有效范围的字节；匹配失败不输出 expected。成功结果采用 accepted request 的输出地址，包含 12 logits+4 zero padding、505 输入 beat/2 输出 beat 的预期计数。
- [配置到参考自测](../tb/v1/abi2_uvm/tests/w2/abi2_uvm_w2b_selftest.svh)：通过 portal/descriptor 合成事务重建整个配置，而不是把一个预制 request 直接当成正测。接通 collector→reference→scoreboard；actual 自测摘要独立读取认证 offline golden，不从 reference 的 expected 复制。
- [独立 runner](../scripts/run_abi2_uvm_w2b.py)：复用未修改的 W1 verdict/helpers，新增独立 filelist/package/top。一次编译展开、多次顺序仿真，保留输入哈希、工具版本、退出码、超时、普通判定及负测外层判定。除非精确场景计数也满足，否则即使通用 marker 非空仍不接受。

按 UVM 架构纪律，reference/collector/scoreboard/sink/test 是 components，fixture/byte snapshot/request/result 是 objects；analysis port/imp 是连接成员。reference 不接收 DUT 输出、DMA 返回数据或 trace，不能用观察结果反向修补 golden。

## 3. 首版固定 fixture 的绑定范围

每个 accepted request 比较 **49,176 字节**：

| 内容 | 字节数 | 映射/约定 |
|---|---:|---|
| 权重 | 8,192 | 全部 4 个物理 bank；portal location={row,bank}，byte address=location×4+byte |
| 参数 | 32,768 | 全部 4 个物理 bank；byte address=location×16+byte |
| LUT | 3,072 | 连续字节地址 |
| 当前程序 | 1,104 | 69×16 字节 descriptor；不以未激活的 staging 内容代替 |
| 输入 | 4,040 | 从本次 accepted input address 查找独立冻结输入 |

第一版要求物理 bank 的未使用 padding 也显式装载，不能假设未写 RAM 为零。它只支持该固定模型/sample0，并不声称已支持任意模型、缺省初始化、部分装载或 100 个语音样本。

Host 重算和文件认证属于验证基础设施，不是新增硬件镜像校验或硬件 watchdog。

## 4. 最终接受结果

工具：XSim 2021.1 / UVM 1.2。

| 验证 | 最终结果 | 范围 |
|---|---|---|
| W2b 定向正测，seed 1/7 | **2/2 PASS**；每次 322,043 checks、83,853 个合成事件、pending=0；UVM_ERROR/FATAL=0/0 | 每次 27,951 配置请求，两个 accepted/expected/actual 配对，actual-first=1 |
| SV 负测 | **17/17 预期拒绝通过** | 每次普通 verdict 为 FAIL，恰好 1 个指定 UVM_ERROR、0 FATAL，无额外 expected、pending=0 |
| Host 单测 | **34/34 PASS** | 本轮 13 项、既有 W2 runner 7 项、W1 runner 5 项、审计 9 项；不是 SV/DUT 仿真 |
| 数值参考 | **12/12 logits 一致** | Host 从认证 packed image/input 重新执行，与独立冻结 offline golden 比较 |
| 交付前复核 | **PASS** | 重读 19 次 run 及 compile/elab 日志、重新判定正负测、核对 89 项源码/资产/基线输入及 8 项工具/库输入 |

同一 invocation 编译一次（1.390 s）、展开一次（117.547 s），19 次 XSim 合计 wall time 93.766 s。合成配置事件在 SV function 中产生，仿真时间为 0 的组件自测不提供硬件周期/吞吐率证据。首轮 smoke 单独保留，不作为最终补强版本的接受证据。

正测的明确场景：

1. 全部物理 bank、LUT、69 条 descriptor 装载，1 次 program COMMIT、1 次 model publish。
2. 两次成功 START，软件 job ID 相同、submission UID 不同，并迁移输入/输出地址。
3. AW/W 配对后更改原始 input 对象，冻结候选仍保持原输入。
4. 第一成功 BVALID 发出 expected，最终 B 握手不重复发出；candidate 阶段不提前预测。
5. expected-first、actual-first 各一个配对；没有未匹配账目。
6. 被拒绝的 PUSH 与零 WSTRB PUSH 不污染已发布模型。

17 类负测覆盖 weight、parameter、LUT、descriptor、input、missing byte、mutable snapshot、metadata、profile、count、publication、address relocation mismatch、unknown identity、unaligned address、wrapping range、null snapshot 和 duplicate。每个子运行应保留普通 FAIL，仅在恰好一个指定 `W2B_BIND`/`W2B_DUP` 错误、无其它错误/超时、未多发 expected、pending=0 时，外层才接受为预期拒绝。

Host 侧还验证 little-endian/bank mapping、未知或畸形 mem、缺失资产、被篡改的 image/input/weight，以及“改 golden 同时改其 manifest”和错误的参考重算结果均被拒绝。

## 5. 开发记录与保留限制

- 首轮 SV 编译、展开和正测通过。后续补上地址对齐/范围溢出/null snapshot 注错，以及 runner 的精确场景计数和认证到编译 inventory 之间的哈希复核，再启动完整回归。
- Host 单测最初使用 Python TemporaryDirectory，在当前 Windows 运行上下文中创建后的目录访问被拒绝，复制/清理失败；换成工作区 `build/` 下默认权限的唯一保留目录后通过。不修改系统 ACL，不把此问题归为 DUT 或 UVM 功能失败。
- XSim 仍保留库内 RANDC 位宽、已有 `void'($value$plusargs(...))` 和未启用 DPI name-check 的提示；不声称验证了这些未使用能力。
- 两个 seed 执行同一套定向场景；不能据此宣称随机流量覆盖闭合。没有产生 NPU 功能覆盖率百分比。
- 生产 RTL、W1/W2a SV/runner、Macro 模型和原始模型/语音资产不改；保留 missing-RLAST 约定与 W4 的 flush 持久配置对账缺口。

## 6. 复现、证据及 testplan 映射

```powershell
python scripts/run_abi2_uvm_w2b.py --seed 1 --seed 7 --all-negatives --stage-timeout 600
python -m unittest tools.test_abi2_uvm_fixture tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

完整契约见 [W2b README](../tb/v1/abi2_uvm/w2b/README.md)。运行目录保留在 `build/abi2-uvm-w2b-*/`；每次重新认证、重算参考并保存资产。Host 故障副本位于独立 `build/abi2-w2b-fixture-host-*/`，原资产不修改。

- [最终完整回归报告](../build/abi2-uvm-w2b-20260915-230120-a7418ca6/report.json)：19 次运行全部满足各自接受规则，changed_inputs=[]、baseline_mismatches=[]；认证记录包含 18 个原始 fixture/image 文件。
- [首轮 smoke](../build/abi2-uvm-w2b-20260915-225749-f7ec5fed/report.json)：历史版本正测 PASS，不替代最终报告。
- [最终 host 单测日志](../build/abi2-w2b-host-tests-20260915.log)：34 项 PASS。
- 43 项原规划基线输入未变；另独立核对 W2a 组件报告的 17 项输入和实际 CSR 报告的 50 项输入全部未变。这是保持性审计，不是重跑 W2a/DUT 仿真。

| 需求/计划 | 本阶段推进 | 仍待验证 |
|---|---|---|
| R03/R10、TP-NUM-01 | 固定 sample0 独立数值参考、完整字节绑定及环境负测 | 实际 DUT 输出 logits/错误 oracle 注入 |
| R02/R03、TP-LOAD-01 | 完整真实 fixture 的合成配置事务重建、COMMIT/publish 后快照匹配 | 真实 AXI-Lite portal 装载、实际 preflight/START |
| R01/R09、TP-E2E-02 | 候选冻结、首次响应确认、异步配对和同 job ID/不同 UID 自测 | 实际 BREADY 长背压下执行与观察 |
| R04/R05、TP-E2E-01/TP-COMP | 参考端 expected 已具备地址、字节及数量 | 真实 memory UVC→AXI top、guard、final-B/CSR/IRQ actual collector |

下一阶段直接复用本 reference component，增加真实装载 sequence、输入 memory UVC 接合和 actual collector，推进单样本 AXI E2E。系统 case 与 M2 仍不能标为 PASS。本轮不启动新 RTL 优化、STA、100-audio 或 ASIC 集成，也不执行 Git commit/push。
