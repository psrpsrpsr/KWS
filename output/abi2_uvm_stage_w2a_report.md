# ABI2 UVM W2a：配置快照与异步任务账本

日期：2026-09-15。状态：**W2a 组件自测及真实 DUT 基础 CSR collector 集成通过**。
这是 W2 的阶段性成果，不是 W2/W3 全部完成，也不是 M2 单样本 AXI E2E 验收通过。

## 1. 新实现及意义

- [配置 collector](../tb/v1/abi2_uvm/reference_models/abi2_uvm_config_collector.svh)：从被动观察事务的成功首次响应更新 CSR/portal shadow；处理 WSTRB、descriptor 双 bank/有效字节、staging CLEAR/COMMIT、模型 publish 和 Weight/Parameter/LUT PUSH。SLVERR 不作为成功写提交，读回值不反向修补 shadow。
- [快照与事务对象](../tb/v1/abi2_uvm/reference_models/abi2_uvm_job_types.svh)：独立 input/model/program byte state、深拷贝与冻结；未写字节保持 unknown，不能静默当成零。START 在 AW/W 配对时保存候选快照，在第一次成功 BVALID 时确认；不等 BREADY，也不在后续响应握手时重复发 job。
- [任务 scoreboard](../tb/v1/abi2_uvm/scoreboards/abi2_uvm_job_scoreboard.svh)：用 epoch/submission UID/model generation/program generation/job ID 匹配 expected/actual，支持任一流先到和相同 job ID 多次提交。检查地址、字节、数量、状态、成功结果的 final-B 顺序、重复与旧 epoch；共同 reset 的取消单独计数。
- [真实 CSR 接入](../tb/v1/abi2_uvm/pkg/abi2_uvm_w2_csr_pkg.sv)：复用 W1 实际 DUT/Macro HDL wiring 和 36 次 CSR 刺激，将同一个被动 monitor 接入新 collector。旧 CSR scoreboard 仍独立检查 stimulus intent，未使用 driver 返回值作为 actual。
- [独立 runner](../scripts/run_abi2_uvm_w2.py)：复用并记录 W1 判定 helper 哈希，新增独立 `w2`/`w2csr` 入口，不改变旧 runner 的代码或接受规则。

按 UVM 架构技能区分：collector、scoreboard、bridge、test sink 是 components；request/result、byte shadow 是 objects；analysis port/imp 是成员。sink 只是自测接收器，**没有把它称为数值 reference model**。

## 2. 最终实际运行结果

XSim 2021.1 / UVM 1.2，EDA 顺序运行，每个 invocation 编译/展开一次，随后复用 snapshot。

| 最终 suite | seed | 每次 checks | observed | pending | 结果 |
|---|---|---:|---:|---:|---|
| w2 组件合同自测 | 1、7 | 3,080 | 1,075 个合成观察事件 | 0 | 两次普通运行 PASS，UVM_ERROR/FATAL=0/0 |
| w2csr 真实 DUT 基础 CSR | 1、7 | 712 | 36 个真实完成事务 | 0 | 两次普通运行 PASS，UVM_ERROR/FATAL=0/0 |

`w2` 正测每次有 359 个合成请求：358 个首次响应/完成、1 个明确由 reset 取消的请求；3 个确认 START、1 次 COMMIT、2 次 publish。任务账本配对 4 个结果，记录 3 次 actual-first 到达；另有各 1 个 expected/actual 被显式共同 reset 取消。4 个配对结果是合成账本场景，不是 4 次真实 NPU 推理。

`w2csr` 每次真实观察 36 个请求/首次响应/完成，8 个 SLVERR、1 次 POR、0 个 accepted job。固定独立 intent 检查 tensor 高地址、job ID、model/program 寄存器和 descriptor 字节 shadow。仿真结束于 3,200 ns，payload/compute VALID 为零。这证明新 collector 可以接真实 monitor，不证明模型装载或数值任务。

另外 16 个独立负测均为精确预期拒绝：byte、padding、unknown data、address、少 beat、多 beat、byte size、status、提前 completion、duplicate、stale epoch、含糊 recovery、两端同时 unknown status、两端同时 unknown address、unknown job identity、empty success。
每个子运行均被普通 verdict 判 FAIL，且恰好 1 个指定 UVM_ERROR、0 UVM_FATAL、无超时/工具错/其它 checker 错、pending=0；外层 harness 才记录预期拒绝通过。没有降级或全局屏蔽错误。

Host 单元测试 **21/21 PASS**：W2 runner 7 项、既有 runner 5 项、既有证据审计 9 项。Host 测试不计作 SV 仿真。

## 3. 本轮补强与失败记录

1. 第一轮组件正测通过；扩展注错时，Windows Vivado batch loader 拆开了未显式引用的 `NAME=value` 参数。所有注错因此在启动阶段失败，runner 正确拒绝，没有误判成“注错命中”。按现有语音 runner 的方式将整段 plusarg 加引号，并增加 host 回归测试。旧失败报告保留。
2. 收尾检查补上“两端同为 X”和空成功 oracle 的拒绝规则，防止只用 case equality 得到虚假的一致。补强后完整重跑 2 个正测及 16 个负测，再用相同当前源码重跑 CSR 两个 seed。
3. 工具保留 UVM 库 RANDC 位宽提示、`void'($value$plusargs(...))` 提示以及未启用 DPI 的 name-check INFO；本轮不宣称验证了 DPI/name checker。负测参数确实生效，由指定 checker 与次数证明。XSim 的部分 `__FILE__` 路径仍有反斜杠转义显示问题，manifest 的实际路径和哈希完整。

当前 portal 的 metadata 写操作即使 WSTRB=0 也会清 MODEL_VALID；shadow 自测记录了这一实现行为。它不是本轮对正式 ABI 增加的要求，也不代表已经验证了真实 DUT 在已发布模型状态下的该场景；W3 装载后应继续对照接口约定检查。

## 4. reset/flush 的边界

W1 AXI-Lite observation 把 reset 与 flush 合为 AXIL_RESET。当前 RTL 的 flush 会保留已发布 model/program 配置，不能无条件调用清配置的 reset_state。新 bridge 从同一 clocking interface 识别硬 reset；没有明确恢复原因或收到 flush 时 fail closed。

这不是更改 RTL 或放弃已批准的 missing-RLAST 限制。W4 仍需实现共同 flush 的持久状态对账，包括 COMMIT 已发布但 AXIL 响应被取消的边界。本轮只验证 POR 接入及组件层显式 reset 取消，不声称该恢复场景已关闭。

## 5. 证据、源码与复现

- [最终组件报告](../build/abi2-uvm-w2-20260915-182500-302d906a/report.json)：PASS，18 次运行，17 项源码/脚本/filelist 输入和 8 项工具/库输入，changed_inputs=[]。
- [最终真实 CSR 集成报告](../build/abi2-uvm-w2-20260915-182749-a92497ae/report.json)：PASS，2 次运行，50 项源码/脚本/filelist 输入和 8 项工具/库输入，changed_inputs=[]。
- [保留的 batch 参数失败报告](../build/abi2-uvm-w2-20260915-181635-dfe61e64/report.json)：仍为 FAIL，不纳入最终接受集合。
- [W1 保持性审计](../build/abi2-w2-w1-preservation-audit-20260915.json)：PASS；没有把 W1 旧报告改写成新仿真。

交付前重新读取最终两份报告的 compile/elaborate/run 日志、普通/负测判定和全部当前输入哈希，均通过。实际库路径为 `data/system_verilog/uvm_1.2/xlnx_uvm_package.sv`，并记录安装库哈希。43 项原规划基线输入保持一致；生产 RTL、原 W1 SV/runner、Macro 模型和语音资产未变。

```powershell
python scripts/run_abi2_uvm_w2.py --suite w2 --seed 1 --seed 7 --all-negatives
python scripts/run_abi2_uvm_w2.py --suite w2csr --seed 1 --seed 7 --stage-timeout 600
python -m unittest tools.test_run_abi2_uvm_w2 tools.test_run_abi2_uvm tools.test_audit_abi2_uvm_runs
```

使用说明和完整边界见 [W2 README](../tb/v1/abi2_uvm/w2/README.md)。本轮未执行 Git commit/push。

## 6. testplan 状态与下一步

| 对应需求/计划 | 本轮新增证据 | 仍未完成 |
|---|---|---|
| R01/R02、TP-CSR-01/02 | 真实基础 CSR collector/intent 一致性；合成成功写/拒绝写、staging/portal shadow 自测 | busy/已配置地址拒绝、真实全模型装载/COMMIT |
| R09、W2 snapshot/ledger | 深拷贝、冻结、同 job ID/不同 UID、actual-first、epoch 及取消守恒自测 | 真正连续 job、reload、abort/drain/flush 交叉 |
| R05/R10、W2 checker 自检 | 16 类精确负测，拒绝提前成功、X、空结果等 | TP-COMP/TP-NUM 的真实 AXI 任务证据 |
| TP-LOAD-01、TP-E2E-01/02 | 前置组件已建立 | 仍为 PLANNED，不标记 PASS |

下一阶段补齐：hash-bound sample0 fixture adapter、collector 快照与模型/程序/输入的逐字节绑定、装载意图校验、真实 AXI/CSR/IRQ actual collector；将 memory UVC 接入实际 top，完成公开接口的 505 输入 beat、2 输出 beat、12 logits+4 padding、guard 和 final-B/IRQ 闭环。

本轮没有独立数值 reference adapter；合成 69-record descriptor 和固定输出向量仅用于组件自测。没有运行真实语音、full69 深度回归、STA 或 ASIC 集成，也没有新增硬件镜像校验、watchdog 或放宽恢复契约。当前没有需要用户新增决策的事项，工作收束在上述可复现 W2a 阶段。
