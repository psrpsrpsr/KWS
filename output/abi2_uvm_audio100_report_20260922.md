# ABI2/W8A8 多语音 AXI/UVM 端到端回归

状态：2026-09-22 本轮 100 条多语音 AXI/UVM 节点验收通过，联合审计 PASS。验收范围见[清单](../docs/verification/abi2_audio_closure.md)。不是整个 M3/M4 签核。

## 最终结论

| 指标 | 实测结果 |
| --- | --- |
| 当前 RTL 的 AXI/UVM 端到端任务 | **100/100 PASS**，fixture index 0–99 各一次 |
| RTL logits 与独立整数 golden | **1200/1200 bytes bit-exact** |
| 输出零 padding | **400/400 bytes** 正确 |
| 模型分类准确率 | **97/100（97%）**，单独统计，不作为 RTL PASS 条件 |
| 地址场景 | 50 条普通地址、50 条输入/输出跨页布局 |
| 批次连续性 | 50 个两任务批次；每批装载/COMMIT 一次，批内不 reset/flush/reload |
| 预检 | 参考组件 6/6 正负测、host 65/65、零背压 smoke 2/2 任务通过 |
| 联合验收 | 当前源码/工具/资产、原始日志和汇总一致，`errors=[]` |

[全量联合审计 JSON](../build/abi2-uvm-audio-20260922-150354-3c91af2c/accepted-audio-audit.json)明确记录 `passed=true`。正式集合所有批次 UVM_ERROR/FATAL=0、无 timeout、末尾 pending=0。本轮没有生产 RTL 修复，也没有新增需要用户决定的接口规则。

## 本轮与旧语音测试的区别

旧 2026-09-09 报告是 core-only 历史快照；本轮在当前 recovery-final RTL 上通过实际 `abi2_kws_axi_top`、AXI-Lite portal 装载、AXI64 memory UVC、独立数值 scoreboard 和被动完成/IRQ 检查运行。生产 RTL、43 项基线和 D01–D12 未改。

真实语音的 WAV→log-mel/A8 在 host 执行；NPU 接收 4040-byte A8，不是直接读取 WAV。CIM 仍使用既有行为模型。本轮不会将软件分类错误算作 RTL 数值错误，也不会把 UVM 运行数当作原生代码覆盖率。

## 实现

- 新增 opt-in audio package/test/reference/runner；既有背压与定向测试文件不改动。
- 数值 reference component 根据 accepted request 的冻结输入字节匹配本批离线结果，并复用原 weights/parameters/LUT/descriptors/metadata 全字节绑定。test 序号不选择 reference golden；DUT 读回和输出不进入期望路径。
- actual collector、任务 scoreboard、协议 monitor、被动 timing monitor 和 DONE-before-final-B 检查保留；外部内存的实际 16-byte 输出还写入原始日志，由 host 再次独立核验。
- 正式集合为 50 个两任务批次，batch 内只装载/publish/COMMIT 一次，不 reset/flush/reload。所有 100 条使用 mixed 0..31 周期五通道延迟；偶数普通地址、奇数输入/输出跨页。单条 AXI burst 仍严格不跨 4 KiB。
- `start_to_checked_cycles` 从提交 START 前量到状态/错误/job ID 读回完成，含软件访问；不是严格的 START→DONE 硬件 latency，也不与旧 core-only cycles 直接比较为性能变化。

## 数据与检查器预检

[数据认证报告](../build/abi2-audio-assets-20260922-144753-4c357deb/report.json)重新检查 3081 条 deterministic dataset index、100 条 WAV→A8、固定模型镜像及 checkpoint，并重新计算 100/100 packed-image integer logits。导出资产逐项保存 SHA-256。

预检已通过：参考组件 [1 正测 + 5 精确负测](../build/abi2-uvm-audio-20260922-145416-f47da46a/report.json)、[65 项 host 检查](../build/abi2-audio-host-20260922-145038-dd6f7839/report.json)、[零背压两样本 smoke](../build/abi2-uvm-audio-20260922-145406-68696a4b/report.json)。自测与 smoke 已各自通过当前源码/原始日志复审。

正式 100 条集合的[运行报告](../build/abi2-uvm-audio-20260922-150354-3c91af2c/report.json)记录全部 50 个两任务批次、2 workers；全量仿真与联合审计均已通过，smoke 不重复计入。每个 worker 编译/展开一次，随后复用 snapshot，批次之间启动新仿真进程。

## 事务守恒与执行记录

- 正式集合 accepted/expected/actual/matched 各 100；COMMIT 和 publish 各 50（每批一次，不是整个集合只装载一次）。
- AXI 合计 AR=3250、R=50500、AW=150、W=200、B=150；Macro compute=1666700。每批还有独立守恒检查，不能只靠这些总和掩盖遗漏。
- 正式 50 批汇总非空检查计数 1,421,135,174；这是 checker 执行计数，不是代码覆盖率。
- 100 条 `start_to_checked_cycles` 为 2,654,198–2,654,565，测量定义见上文。没有据此宣称 RTL 时序/频率优化。
- 正式 runner 本地时间约 15:03:54–17:37:43（Asia/Shanghai）；各仿真进程耗时合计 18,063.922 秒，两个 worker 并发，因此该和不等于用户等待时间。
- 正式报告保存 470 项源码/资产输入与 8 项安装输入的哈希；其前后复核和最终独立审计均通过。
- 正式 `report.json` SHA-256：`a8d1ce5dd022958479a22409ff9d3b4b7b4a4a546dc87ba66373b3f2f251019f`。
- `accepted-audio-audit.json` SHA-256：`76f196c2995a765e430f32cce7eaeb1b7fefd399e4b139f96647273c0e7d3b68`。

三个分类差异如下；三者的 12-byte RTL logits 都与独立 golden 完全一致：

| Fixture index | 数据标签 | 模型预测 | RTL 数值检查 |
| --- | --- | --- | --- |
| 14 | 1 | 3 | PASS |
| 20 | 1 | 7 | PASS |
| 60 | 9 | 8 | PASS |

固定集合包含全部 12 个标签；源 WAV 路径、标签、输入/输出 SHA 与逐条结果见资产报告和正式 JSON。这是该固定 100 条集合上的统计，不外推为整个数据集的准确率。

## 已处理问题与历史证据

1. 首次资产准备在完成 WAV 和 golden 复算后，遇到 PyTorch 动态模块 `_classes.py` 没有真实文件路径，导致 host 输入清单生成失败。修正为只登记实际存在的本地 Python 模块后完整重做认证。原 [FAIL](../build/abi2-audio-assets-20260922-144513-8bf44fc9/report.json)保留，不视为数据/RTL 错误。
2. 初版新测试把 `ERROR_STATUS` 整个 32-bit 值要求为零；实际 `[23:16]` 是 controller 状态，成功时可为 `0x0b`。首次 smoke 两条 logits 均匹配，但按该错误假设触发 4 次 CSR checker 错误。改为复用原 actual collector/scoreboard 对低 8 位 architectural error code 的精确检查，并保留 STATUS 成功、ERROR=0 和全部数值检查。原 [FAIL](../build/abi2-uvm-audio-20260922-144842-e088ffe8/report.json)保留；不是修改 RTL 或放宽成功条件。
3. 初版参考自测 [6/6 记录](../build/abi2-uvm-audio-20260922-144811-ffb5bbfe/report.json)在上述 TB 修正前编译，最终验收使用重跑的新快照，不把旧源码哈希充作最终证据。

## 复现

```powershell
E:/miniconda/python.exe scripts/prepare_abi2_uvm_audio.py
# 将新生成的 report.json 路径传给下面的 --assets-report。
E:/miniconda/python.exe scripts/run_abi2_uvm_audio.py --assets-report build/abi2-audio-assets-20260922-144753-4c357deb/report.json --kind self --workers 1 --stage-timeout 600
E:/miniconda/python.exe scripts/run_abi2_uvm_audio.py --assets-report build/abi2-audio-assets-20260922-144753-4c357deb/report.json --count 2 --batch-size 2 --profile zero --workers 1
E:/miniconda/python.exe scripts/run_abi2_uvm_audio.py --assets-report build/abi2-audio-assets-20260922-144753-4c357deb/report.json --count 100 --batch-size 2 --profile mixed --workers 2
E:/miniconda/python.exe scripts/run_abi2_audio_host.py
```

本轮实际联合审计命令：

```powershell
E:/miniconda/python.exe scripts/audit_abi2_uvm_audio.py --dut build/abi2-uvm-audio-20260922-150354-3c91af2c/report.json --self build/abi2-uvm-audio-20260922-145416-f47da46a/report.json --smoke build/abi2-uvm-audio-20260922-145406-68696a4b/report.json --host build/abi2-audio-host-20260922-145038-dd6f7839/report.json --output build/abi2-uvm-audio-20260922-150354-3c91af2c/accepted-audio-audit.json
```

build 目录是本地保留证据，分享结论时应同时归档对应报告、资产和原始日志；不能只复制 PASS 摘要。

## 代码入口

- [多语音 UVM test](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_audio_test.svh)：实际 portal 装载、连续任务与外部内存检查。
- [独立 reference component / vector object](../tb/v1/abi2_uvm/reference_models/abi2_uvm_audio_reference.svh)：accepted 输入/配置绑定，不从 DUT 输出推导 golden。
- [参考正负自测](../tb/v1/abi2_uvm/tests/w3/abi2_uvm_audio_selftest.svh)。
- [数据重认证](../scripts/prepare_abi2_uvm_audio.py)、[仿真 runner](../scripts/run_abi2_uvm_audio.py)、[证据解析器](../tools/abi2_audio_evidence.py)、[联合审计](../scripts/audit_abi2_uvm_audio.py)。

实现遵循 UVM 功能验证与架构分层策略：配置/向量作为 object，参考与被动采集作为 component，expected 和 actual 走独立事务流；XSim 流程保留独立构建目录、批次边界和失败现场。

## 未包含

本轮不重跑 core-only TP-AUDIO-01，不证明单进程连续 100-job，不覆盖任意模型、全部 3081 条语音、多 seed×每语音×错误位置完整交叉，不新增 ASIC/STA 工作。原生 statement/branch/toggle/FSM coverage 未采集；整个 M3/M4 不因本节点完成而整体签核。

本轮也未重新执行此前 59 项定向 DUT 或最终全量 RTL suite；它们与本节点结果分别记录，不把历史报告冒充本次重跑。下一步建议按 testplan 补齐最终快照的 RTL/core-only 回归与剩余覆盖缺口，先不因本轮通过就继续修改生产 RTL。
