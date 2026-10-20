# XSim 代码覆盖率与 SystemVerilog coverpoint 调研

调研日期：2026-10-13（Asia/Shanghai）。范围：AMD 官方版本文档、Accellera 标准资料、Siemens Verification Academy 技术答复，以及本项目保存的本机探针结果。初始调研只读复用已有证据；后续隔离运行了下述最小工具探针，不计入 NPU 覆盖。

## 结论

**“XSim 不支持代码覆盖率”不成立。** UG900 2021.1 的 `xelab` 参数说明明确支持 Statement、Branch、Condition；同版本也提供代码覆盖数据库、报告与合并命令。本机的问题应拆成“2021.1 的能力边界”和“支持的能力在当前安装上的报告失败”，不能混为一谈。[AMD UG900 2021.1：命令参数](https://docs.amd.com/r/2021.1-English/ug900-vivado-logic-simulation/xelab-xvhdl-and-xvlog-xsim-Command-Options)、[AMD UG900 2021.1：报告生成器](https://docs.amd.com/r/2021.1-English/ug900-vivado-logic-simulation/Functional-Coverage-Report-Generator)

| 覆盖类型 | UG900 2021.1 官方说明 | 本机 2021.1 已有证据 | UG900 2025.2 / 2026.1 官方说明 |
|---|---|---|---|
| Statement / Line | 明确支持，`s` | 最小探针仿真通过并产生原始数据库；暂无有效报告百分比 | 明确支持 |
| Branch | 明确支持，`b` | 最小探针仿真通过并产生原始数据库；暂无有效报告百分比 | 明确支持 |
| Condition | 明确支持，`c` | `sbc` 联合探针仿真通过；报告进程崩溃 | 明确支持 |
| Toggle | 支持列表仅列 s/b/c，没有确认 t 支持 | `--cc_type t` 明确提示 invalid 并关闭覆盖采集 | 明确支持 |
| FSM | 没有列入支持类型 | `--cc_type f` 明确提示 invalid 并关闭覆盖采集 | 官方列出的四类仍不包含 FSM；不能承诺升级后可采集原生 FSM 覆盖 |

2021.1 官方参数行虽然带有候选字母串 `-bcesfxt`，但同一行只将 s/b/c 标为 Supported，不能把整个字母串解释成所有类型已经实现；其图形界面选项也仅列 line、branch、condition、all。[AMD UG900 2021.1：命令参数](https://docs.amd.com/r/2021.1-English/ug900-vivado-logic-simulation/xelab-xvhdl-and-xvlog-xsim-Command-Options)、[AMD UG900 2021.1：Elaboration Options](https://docs.amd.com/r/2021.1-English/ug900-vivado-logic-simulation/Vivado-Simulator-Elaboration-Options)

2025.2 和 2026.1 的独立 Code Coverage Support 章节均明确列出 line、branch、condition、toggle 四类；2026.1 文档中的命令示例使用 `-cc_type sbct`。这里的 FSM 判断是依据官方列举能力和本机诊断作出的保守结论，不是“未来所有 XSim 版本永远不支持 FSM”的断言。[AMD UG900 2025.2：Code Coverage Support](https://docs.amd.com/r/2025.2-English/ug900-vivado-logic-simulation/Code-Coverage-Support)、[AMD UG900 2026.1：Code Coverage Support](https://docs.amd.com/r/en-US/ug900-vivado-logic-simulation/Code-Coverage-Support)

## 当前崩溃意味着什么

已有本机记录为：编译、展开和最小探针仿真退出码均为 0；随后 `xcrg -cc_dir ... -cc_db combined -cc_report ...` 报告步骤退出码为 3221225477，即 `0xC0000005` 访问冲突。statement/branch 的原始 `xsim.CCInfo` 分别存在且非空。证据保存在仓库工作区的 `build/abi2-codecov-probe-20261012-204816/report.json` 与 `build/abi2-codecov-combined-20261012/stages.json`，它们是本机运行产物，未声称已上传 GitHub。

因此，崩溃证明当前报告路径不可用，不能证明 XSim 从产品层面不支持代码覆盖；也不能把原始数据库存在等同于整个 NPU 的覆盖率已经统计成功。检索没有找到与此复现条件准确匹配、足以确定根因的 AMD 官方 Answer Record。不能据此宣称这是 AMD 已确认的 Windows 通用缺陷，也不能承诺升级一定修复。

本轮又只读核对了更早的自动保存探针：`build/abi2-codecov-probe-20261012-203854/report.json` 中 statement/branch 使用 `xsim probe --R --nosignalhandlers`，没有 Tcl batch 或显式 `write_xsim_coverage`。两次仿真均正常退出并保留非空原生数据库，随后 `xcrg` 仍在 Terminal Report 阶段发生同样的访问冲突。因此，显式保存或 `--onfinish stop` 不是该崩溃的必要条件；没有证据将“重复保存”认定为唯一根因。该核查复用已有证据，没有重复启动报告工具。

另外，`build/abi2-codecov-investigation-20261013/report.json` 保留了 HTML、text、相对路径加 fullfile 三个受控报告变体；它们均返回 `0xC0000005`，原始数据库和隔离副本的哈希未变。进程错误对话框仅在这些子进程范围内抑制，未更改系统全局设置。

### 相对源文件路径实验与另一安装版本的帮助核查

为区分“报告参数相对路径”和“编译源路径相对路径”，又进行了一组新编译：将同一最小源文件逐字节复制为 `build/ccrel_20261013/probe.sv`，从该目录调用工具；source、coverage 和 report 参数全部使用相对路径，未引入 UVM 或 DUT。源文件 SHA-256 仍为 `c11ad5b08ae1f8a3a4dcec96a5bd3793f762f12dedef3c92fcaf0a8b05030be3`。

| 同一 2021.1 安装内的步骤 | 关键命令参数 | 实测结果 |
|---|---|---|
| 编译 | `xvlog --sv probe.sv` | exit 0 |
| 展开 | `xelab abi2_code_coverage_probe --snapshot probe --mt off --cc_type s --cc_dir . --cc_db probe` | exit 0 |
| 自动保存 | `xsim probe --R --onfinish quit --nosignalhandlers` | probe PASS，exit 0，生成 1,199-byte 原生数据库 |
| 报告 | `xcrg -cc_dir . -cc_db probe -cc_report report -report_format html` | 数据库恢复成功，进入 Terminal Report 后 `0xC0000005`；没有 HTML |

这组实验仅执行一次。编译/展开/仿真限时 120 秒，报告限时 60 秒；子进程隐藏窗口并继承进程局部 `SetErrorMode(3)`，结束后恢复设置。原源文件、复制源文件及已记录工具输入哈希均未变，报告前后数据库哈希相同。完整命令、日志和哈希见[相对源路径实验](../../build/ccrel_20261013/report.json)。此结果表明，相对源路径尚不能解决本机报告失败，不能据此确认具体根因。UVM 日志中 `__FILE__` 的反斜杠转义异常也不自动证明覆盖数据库中的路径损坏；未逆向数据库结构推算百分比。

随后仅验证一次“stdout 重定向或缺少 console”假设：工具 PTY 下 `GetConsoleMode(GetStdHandle(-11))` 成功，mode=7；实验自身再次检查成功后，让 xcrg 直接继承 console stdout，不传 PIPE/文件重定向，不使用 `CREATE_NO_WINDOW` 或新建 console。将上述数据库和源文件复制到新隔离目录，运行 `xcrg -cc_dir . -cc_db probe -cc_report console_report -log console_xcrg.log`，30 秒超时、进程局部 `SetErrorMode(3)`。结果在 0.785 秒以 `0xC0000005` 退出；数据库恢复成功，无 HTML，原件/副本哈希不变。此结果不支持将外部 stdout 重定向视为唯一原因，根因仍未知；此后停止更多 xcrg 尝试。

这次工具 PTY 输出显示了 `Terminal Report`，但 xcrg 自己的内部 log 未写入该标题。报告字段明确命名为 `internal_log_contains_terminal_header=false`；另存[明确标注为人工转录的工具 PTY 小段](../../build/ccconsole_20261013/console_excerpt_manual_transcription.txt)，不伪装成原生日志或程序捕获。见[console 实验报告](../../build/ccconsole_20261013/report.json)和[未修改的内部日志](../../build/ccconsole_20261013/console_xcrg.log)；字段澄清前的自动生成报告亦完整归档。

另只读调用了本机另一安装 `E:/vivado/Vivado/2019.2/bin/xelab.bat -help`，exit 0。其 Coverage options 仅列 functional 的 `--cov_db_dir` / `--cov_db_name`，全文没有 `--cc_type` / `--cc_dir` / `--cc_db` 或 code coverage 入口；因此没有明确支持 s/b 的帮助证据，未启动该版本的原生代码覆盖 probe，也没有跨版本读取数据库。这里只说明该安装帮助的内容，不扩大为对所有历史产品能力的断言。见[2019.2 帮助记录](../../build/cchelp_2019_20261013/report.json)及[完整帮助](../../build/cchelp_2019_20261013/xelab_help.log)。

**建议：**功能覆盖继续在现有可运行环境推进；原生代码覆盖单独保留工具问题。若使用其他已安装版本或仿真器，应在其环境重新编译并通过最小探针、报告与合并检查，再跑 DUT。不可用其他版本的 xcrg 读取旧数据库后直接宣称结果兼容。需要原生 FSM 覆盖时，应验证另一仿真器的实际能力；手写状态/跳转 coverpoint 应标为功能覆盖。

## coverpoint 应如何写

covergroup 是一组覆盖定义；coverpoint 采样一个积分类型表达式；bins 定义要求命中的值或区间；cross 统计有意义的维度组合。Accellera UCIS 标准给出了命名 coverpoint、显式 bins、cross 和 `sample()` 的对应示例及数据库表示。[Accellera UCIS 1.0，第 9.8.12 节](https://www.accellera.org/images/downloads/standards/ucis/UCIS_Version_1.0_Final_June-2012.pdf)

本项目适合将当前单一检查点编号之外的可解释维度显式命名，例如通道、等待周期、访问类别、错误类型、错误发生位置、复位方式、打断阶段、终止原因、代次变化、后续作业结果。示意写法如下，这是调研示例，不代表已经作为项目源码编译通过：

```systemverilog
// 输入来自 monitor 已观测完成的握手，而不是 sequence 的发送意图。
covergroup channel_wait_cg with function sample(
    int unsigned channel, int unsigned wait_cycles, bit accepted);
  option.per_instance = 1;
  option.at_least = 1;

  cp_channel: coverpoint channel iff (accepted) {
    bins ar = {0}; bins r = {1}; bins aw = {2};
    bins w = {3}; bins b = {4};
  }
  cp_wait: coverpoint wait_cycles iff (accepted) {
    bins zero = {0};
    bins one = {1};
    bins short_wait = {[2:7]};
    bins long_wait = {[8:31]};
  }
  cx_channel_wait: cross cp_channel, cp_wait iff (accepted);
endgroup
```

这组定义有 5 个通道 bin、4 个等待区间 bin，以及 20 个组合 bin。单个 coverpoint 的高分不保证 cross 闭合；最终报告应分别展示，不能把默认工具权重平均值与“所有必需 bins 的命中比例”混用。等待大于 31 的情况是否另设 bin，必须由协议和验证范围决定，不能为了容易达到目标而遗漏。

几个关键语义：

- **采样时刻：**在 monitor 已确认的事件上采样；跨多周期的恢复情景应保存中断事实，等后续作业被独立检查成功后再计入“恢复成功”。带参数的 `with function sample(...)` 可明确本次样本，避免采样变量稍后变化造成歧义；覆盖表达式在 sample 调用时求值，必要时用 clocking block 的采样值避免调度竞争。[Siemens Verification Academy：Coverage Sampling Race condition](https://verificationacademy.com/forums/t/coverage-sampling-race-condition/30154/2)
- **`iff` 只控制本次是否计数，不删除 bin，也不缩小覆盖率分母。**不能把未命中的 corner case 加上条件后当作已经覆盖。[Siemens Verification Academy：Coverage，Dave Rich 答复](https://verificationacademy.com/forums/t/coverage/38281)
- **`ignore_bins` 是模型定义中的排除，不能用作追分开关。**只有规格确认不适用或证明不可达的组合才可排除，并保留理由。cross 可以用 `binsof(...)`、集合条件等选出要排除的组合；复杂语法还需要在具体模拟器中验证支持。[Siemens Verification Academy：Ignoring array of bins in cross，Dave Rich 示例](https://verificationacademy.com/forums/t/ignoring-array-of-bins-in-cross/34929)
- **`illegal_bins` 不能取代 scoreboard/SVA。**错误行为仍须由独立 checker 判定并失败；覆盖收集只说明情景出现。Siemens 的建议是用 assertion 检查设计，illegal_bins 作为验证模型调试辅助。[Siemens Verification Academy：Illegal bins Vs assertions](https://verificationacademy.com/forums/t/illegal-bins-vs-assertions/30638)
- **transition bins 是功能覆盖模型。**可以显式定义合法状态跳转，但它们只覆盖人工列出的状态/转移，不等同于工具自动提取的全 RTL FSM 代码覆盖。[Siemens Verification Academy：FSM state transition coverage issue](https://verificationacademy.com/forums/t/fsm-state-transition-coverage-issue/31559)

## 本轮覆盖推进原则

1. 先冻结明确的功能模型与分母，再看未命中项；新增 coverpoint 应增加真实要求的可见性，不能靠重复容易命中的点稀释困难项。
2. 已存在但未触发的错误码、错误位置、abort/reset 阶段和背压恢复组合，先用定向 case 覆盖；它们通常不适合完全依赖随机碰撞。
3. 对确实参与随机化的参数增加固定可复现的 seed，并保存种子、实际观测和检查结果。若 case 完全确定，换 seed 不产生新的覆盖证据。
4. 将新增覆盖模型和旧 129-bin 基线分开标明版本；只聚合同版本、同输入指纹、检查通过的运行。原始数据库报告与按日志逐 bin 合并是不同证据形式，应分别标注。
5. 以本项目要求的 **95% 以上**作为闭合目标，但逐项检查关键 corner case 和剩余洞。工具标准并未规定所有项目统一采用 95%；百分比也不能替代需求完整性或正确性检查。Siemens 的覆盖闭合方法同样强调先建立模型、持续回归和分析，而非只看最后数字。[Siemens Verification Horizons：The Beginning Of The End For Coverage](https://blogs.sw.siemens.com/verificationhorizons/2019/06/03/the-beginning-of-the-end-for-coverage/)

本文件报告能力、方法与最小工具实验，不报告本轮 NPU 功能覆盖百分比；实际覆盖结果以带源码指纹、检查结果和逐 bin 证据的回归审计报告为准。
