# ABI2 定向异常／恢复矩阵闭环报告

执行期间：2026-09-20～2026-09-21。最终验收：2026-09-21。

## 结论

本报告枚举的定向异常／恢复大节点已完成：**59/59 项真实 DUT UVM 场景通过，联合输入与原始日志审计通过**。没有遗留的本节点失败，也没有新增需要用户批准的接口规则。

仿真器为 XSim 2021.1，UVM 1.2，seed=1。真实 W8A8 sample0 经 AXI-Lite 装载模型／参数／descriptor，经 AXI64 搬运输入输出；恢复任务逐字节匹配独立 frozen golden 的 12 logits、4 padding bytes，并检查 guard、状态、IRQ 和任务身份。59 是场景数，不是语音样本数或分类准确率，一项可包含多次失败任务和恢复推理。

| 验证层级 | 结果 | 计数口径 |
|---|---:|---|
| 真实 DUT UVM | 59/59 PASS | 统一 runner 55 项＋独立配置硬复位 4 项；普通用例 UVM_ERROR/FATAL=0、pending=0 |
| RTL 单测 | 23/23 PASS | 选定单测入口，含 29 个新增 hard-cancel 边界；不是整个 ABI2 suite |
| DMA-only 定向组合 | 58/58 PASS | D10 12、D11 10、D12 36；mocked-core 单元层，不冒充完整推理 |
| Checker 自测 | 21/21 PASS | 参数 12 项、矩阵 9 项；合成事务，负测精确命中预定错误 |
| Host 测试 | 28/28 PASS | fixture／oracle 绑定、缺失或重复证据、错误计数等门槛 |
| 联合源码／日志审计 | PASS | 场景集合完整、原始日志重算、当前输入哈希一致；host 原始日志及当前哈希另行复核 |

## 发现并修复的 RTL 问题

共同 hard flush 会取消响应方的旧请求／返回；部分消费者却仍按 soft ABORT 语义等待旧返回，造成 BUSY 永不清除。三次系统级复现暴露的是同一类语义混用，而非三种新接口规则。

| 路径 | 原问题 | 修复 |
|---|---|---|
| input loader | DMA 已共同取消，loader 仍在 ST_DRAIN 等待不会再到达的 LAST | 内部同步 hard_flush_i 直接取消；原 soft drain 保留 |
| program preflight／parameter reader | descriptor store／model memory 已取消返回，检查器仍在 abort-drain 等待 | 明确传递 hard cancel，清除在途所有权和未消费结果 |
| CIM／NFU／shared post-op | fabric 已硬取消，但子模块仍等待 Macro、weight、SPAD、parameter 或 LUT 的旧返回 | fabric 分别接入 hard_flush_i；硬取消直接 idle，并禁止旧请求／输出和响应握手 |

相对 D12，八个 RTL 文件变化：`abi2_input_loader.sv`、`abi2_kws_core.sv`、`abi2_program_preflight.sv`、`abi2_param_program_reader.sv`、`abi2_cim_dense_engine.sv`、`abi2_nfu_engine.sv`、`abi2_shared_postop.sv`、`abi2_execute_fabric.sv`，均位于 `rtl/v1/abi2/`。

按照流水线取消原则，本轮修改状态／valid 和内部接线，不改算术、数值 ABI 或正常流水拍数。先通过模块级数值恢复测试，再验证完整任务。模块级新增取消边界：loader 12、preflight 5、CIM 4、NFU 4、post-op 4；后三者每次取消后均有数值恢复检查，NFU／post-op 还覆盖 soft drain 中再发生 hard cancel。

AXI／AXI-Lite 顶层端口、寄存器、DMA RID/BID 所有权和 D01–D12 不变。共同恢复仍要求响应方／Macro 与 NPU 一起取消旧事务；不能只复位 NPU 后继续允许旧响应存活。软 ABORT 仍必须排空已接受事务。

原始失败证据保留：

- loader：`build/abi2-uvm-resetmatrix-20260920-224859-11e89173/run_1_flush_read.log`。
- preflight：`build/abi2-uvm-prefreset-20260920-231318-9edaee59/report.json`，descriptor／parameter 两场景报 PREFRESET_BUSY。
- compute flush：`build/abi2-uvm-exception-20260920-232537-388bf4a7/run_1_reset_flush_compute.log`。
- 独立 CIM 旧缺陷复现：`build/abi2-cim-cancel-probe-20260921-001142-9f74f8eb/sim/report.json`，busy=1、ready=0、state=20、Macro 返回已取消；其中 PASS 仅表示成功复现旧缺陷，不计验收。

早期 v2 未完成长回归已停止并保留日志，没有继承为本轮 PASS。测试平台的 ERROR_INFO 全字零期望也已纠正：正常高位可含 controller phase，独立 actual／scoreboard 检查低八位 error_code，并保留状态／IRQ／任务身份检查；此项不是 RTL 缺陷。早期 runner、计数和 checker 自测问题同样保留失败日志，修复后重跑。

## 已完成的可执行矩阵

| 组 | 结果 | 覆盖范围 |
|---|---:|---|
| config | 8/8 | metadata 零 WSTRB、非法地址、busy/staging、11 类 COMMIT 拒绝、配置在途 flush 四边界 |
| input | 3/3 | 非法 opcode 首/中/末；12 种参数 version/type × header/body × 首/中/末；18 种 RRESP 位置组合 |
| ownership | 8/8 | D10/D11 RID、D12 BID、missing/late RLAST、首错锁存、匹配响应和共同恢复 |
| abort | 8/8 | AR/R/compute/AW/W/split、晚到拒绝、取消与完成邻边；均检查适用的下一任务 |
| write | 6/6 | SLVERR/DECERR × 单 burst／跨页首 burst／跨页末 burst |
| last | 6/6 | early/missing RLAST × 首／中／最终短 burst |
| reset_hard／reset_flush | 12/12 | 共同 reset/flush × AR/R/compute/AW/W/B |
| prefreset | 4/4 | reset/flush × preflight descriptor／parameter 待响应 |
| configreset | 4/4 | COMMIT 发布前／后、BVALID 背压、metadata 生效后的硬复位，配置失效读回、重装和推理 |

reset 取消未完成任务与错误 completion 分开记账；取消必须由被动 monitor 观察的共同恢复事件授权，不能凭 sequence 意图清空 scoreboard。Checker 自测故意引入错误时，子 verdict 仍是失败，只允许外层 harness 在精确命中一个指定 checker error、无额外错误／超时时接受；真实 DUT 普通用例不允许 UVM_ERROR/FATAL。

## 集中记录的默认处理

- 保留全部已确认规则，尤其首错锁存、matching ID 才能释放 owner、missing-RLAST 不承诺有限拍自动恢复、D06 晚到 ABORT 拒绝、D08 flush 不回滚已生效配置。
- 三处硬取消缺陷按 [Spec §3](../spec/abi2/abi2_interface_contract_spec.md) 既有合同修复，不新增 D13；Spec MD/PDF v1.6 的规范规则不变。
- 输出固定为 16 bytes／两个 64-bit beat，最多两个跨页 burst；独立“中间输出 burst”结构上不可达，明确说明而非伪造覆盖。已接受 W 的效果不回滚。
- 不增加 DUT watchdog、硬件镜像校验、多 outstanding 或 ASIC 集成工作。Host 哈希和 TB 超时不属于新增硬件能力。
- 运行目录和 worker 隔离；16 GB 机器本轮用四个统一回归 worker。首个失败停止派发新用例，未跑满集合不得整体 PASS。没有修改旧 UVM 目录或接管其他 agent 的任务。

## 精确基线与证据入口

[最终输入清单](../docs/verification/abi2_verification_baseline_recovery_final.json)记录 43 个生产／模型／fixture 输入；与 recovery-v3 的文件哈希完全相同，仅整理历史证据元信息，明确不继承旧快照 PASS。相对 D12 只有上述八个 RTL 文件变化。

| 证据 | 报告 |
|---|---|
| 统一 UVM 55 项（218 项捕获输入） | [report.json](../build/abi2-uvm-exception-20260921-003141-fa1c9183/report.json) |
| 配置硬复位 4 项 | [report.json](../build/abi2-uvm-configreset-20260921-003141-9c01904b/report.json) |
| 23 项 RTL 单测 | [report.json](../build/abi2-exception-units-20260921-003141-db77059e/sim/report.json) |
| 参数 checker 12 项 | [report.json](../build/abi2-uvm-paramfault-selftest-20260921-003141-f7a312fc/report.json) |
| 矩阵 checker 9 项 | [report.json](../build/abi2-uvm-matrix-selftest-20260921-003141-a6ba27cb/report.json) |
| DMA D10／D11／D12 | [12 项](../build/abi2-dma-d10-20260921-003141-e9deb14e/report.json)、[10 项](../build/abi2-dma-d11-20260921-003141-28d5621b/report.json)、[36 项](../build/abi2-dma-d12-20260921-003146-7b93ee48/report.json) |
| 28 项 Host 门槛 | [report.json](../build/abi2-exception-host-20260921-003146-55a0010f/report.json) |
| 最终联合审计 | [accepted-exception-audit.json](../build/abi2-uvm-exception-20260921-003141-fa1c9183/accepted-exception-audit.json) |

审计保存各报告、原始日志、baseline 和审计脚本哈希。入口：`scripts/audit_abi2_exception.py`。Host 报告另经原始日志 28 tests／OK、exit=0、无 timeout 和当前捕获输入无变化复核。

完整 test 名、plusargs、源码位置和复跑命令见 [59 项用例索引](../docs/verification/abi2_exception_matrix_cases.md)。在仓库根目录运行：

```powershell
E:/miniconda/python.exe scripts/run_abi2_uvm_exception.py --workers 4
E:/miniconda/python.exe scripts/run_abi2_uvm_configreset.py
E:/miniconda/python.exe scripts/run_abi2_exception_units.py
```

DMA 和 checker 独立 runner 使用 `--baseline docs/verification/abi2_verification_baseline_recovery_final.json`。运行期间不得修改捕获输入。

## 未关闭范围与下一大节点

本节点关闭的是上述有界定向集合，不是整个 M3/M4 或所有异常交叉。[Testplan](../docs/verification/abi2_w8a8_testplan.md)仍保留：

- TP-DMA-02：独立有界随机背压、实际 stall／阶段命中统计和多 seed 稳定性；仅改变当前定向测试 seed 不能冒充随机覆盖。
- 任意 portal push、部分 AXI-Lite AW/W 与恢复时刻的所有交叉，任意模型／程序不在当前 frozen sample0 oracle 的验证范围。
- TP-AUDIO-01/02：同一最终快照的 core-only 100 条语音、AXI/UVM 小样本再扩展 100 条；不能继承 2026-09-09 的历史结果。
- TP-REG-01：同一最终快照全量 RTL suite 和更广泛回归证据。本轮 23 个入口不是全量 suite。
- 未采集本节点原生 statement/branch/toggle/FSM coverage 数据库；checks 数和场景通过率不是代码／功能覆盖率。本轮没有重跑 STA，不作新的频率或面积签核。

下一节点优先增加合法有界随机总线背压及阶段命中统计，以本轮异常矩阵作为回归门禁；之后扩展独立多语音 fixture 和连续批次任务，再做同一最终快照联合回归。
