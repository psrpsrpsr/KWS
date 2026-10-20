# kws-causal-characterization-v0.1-20261020

日期：2026-10-20。状态：**特征域因果 RTL 与整数数值闭环已通过；该模型未做准确率资格验收**。

起点为 `b4e670edef343a4e3cd1f12a52eb59720c72bb72`，恢复基线为
`kws-noncausal-baseline-r1-20261020` / `5c02e2def78311d01eae035d32b600bae3703b4b`。
实施分支 `codex/causal-rtl-v1`。本次未获远端发布请求，不推送。
本地源码恢复标签为`kws-causal-characterization-v0.1-20261020`，用`git rev-parse`
解析实际commit；此锚点也保存已完成的软件校准工具，CAF1实际PCM状态仍由v0.2记录独立说明。

## 模型与接口

- 源 full seed0 checkpoint SHA：
  `74696afb9df4e457e16d8df24bc14ad7c008d35f2afef150bebbfdc05311fc11`。
- model ID `0x43415531`，program ID `0x43504731`，首次用于本 characterization；
  不复用旧模型身份。
- schema revision8 SHA：
  `a42ce535663699895b324ba24a35d9a6fe212e72b58b3fa4bae2bbc101c2995b`。
- ABI2.1 header capability + W0[26] causal_w；旧 ABI2.0 严格兼容。
- image SHA：
  `fb57a0f0784c13b5603b0a8ec734c3f2bd7c1afea8555b7e9b1232263bebcee8`。
- schedule semantic SHA：
  `d3c6f330f7fa707321abc9c5da5f806a00192db08eec9f722570d1039e11fdda`。

新参数标识为 `characterization_not_accuracy_qualified`。保留原拓扑/SSN/SiLU，
按当前硬件 A8 边界重新导出；普通 BN 折叠、常数通道 bias 范围保护、缺少校准的
25 个边界解析 scale 均在 bundle provenance/报告登记。八条 down 类样例不能
构成完整精度验收。

## 当前实际证据

| 范围 | 结果/路径 |
|---|---|
| G0 | `docs/versioning/evidence/causal_v1/g0.json`：资产/源交付包检查通过 |
| ABI Python | 38 项通过；schema 生成物检查通过 |
| lowering | 19 项通过，新增14处 causal 几何和非法组合检查 |
| 旧编译/packer/reference/fixture | 52 项通过 |
| exporter/oracle | 10 项通过，报告 `build/kws_causal_v1/export_test_report_r2.json` |
| finite 8样例 | `build/kws_causal_v1/finite_comparison_r1.json`：逐边界一致，bitflip 检查器负例通过 |
| continuous软件 | `build/kws_causal_v1/stream/fixture/fixture_manifest.json`：360/173 帧逐列、pre-LUT、GAP和logits一致 |
| Python综合回归 | `build/kws_causal_v1/python_suite_r1/report.json`：155项通过、无skip |
| G3边界 | `boundary_audit_20261020_a/report.json`：533帧身份、GAP回绕、n100/n216和STOP/restart/ABORT通过 |
| 修改模块RTL | `build/abi2-rtl-regression-01e437710ee641aebc4a60591b7f3af5/report.json`：5项通过 |
| G4因果RTL | `build/kws-causal-feature-validation-20261020-214032-ec29c9dc/campaign.json`：6步通过，含两个真实数值故障注入 |
| 旧非因果RTL | 32/32 ABI单元/集成项通过；旧ROM控制器89会话通过，见下述兼容记录 |
| NPU综合 | `build/kws_causal_v1/sta_npu_r2/summary.json`：完成，物理时序未签核 |
| PCM/准确率 | 本模型未宣称通过；用户随后选择固定FE重新校准，另建v0.2模型 |

完整网络 RTL 连续运行360/173帧，分别输出260/73组logits；重启另运行8帧。
共比较2,263,212个descriptor输出A8、99,544个PRE_LUT值、17,312个GAP INT32，
333组logits；输出背压873拍。最长每帧50,866周期，在25MHz下为2.03464ms，
这是无PCM采样等待的特征域测试，不据此单独声明实时PCM服务能力。
控制器测试覆盖89会话、18次abort、18次flush、16个负例、2次stop_drain；
具体身份和非空计数见campaign的逐项报告。

综合目标为xc7a100tcsg324-1，40ns独立NPU top、临时同步I/O预算：
20376 Slice LUT、11944寄存器、91 DSP、15 RAMB36 +16 RAMB18。
setup WNS=17.995ns；hold WHS=-0.389ns，1748端点违反，
寄存器到寄存器hold slack=0.095ns。零latch/blackbox；未布局布线、未包含Macro阵列，
不能写作时序收敛、ASIC面积或功耗结论。

早期 exporter NumPy object-divmod 失败保留在 `bundle_failed_rne`；
单测临时目录权限问题未计为 PASS，修正测试目录创建方式后重跑。
首轮 unit RTL 在 XSim 子进程启动阶段停滞，后被用户中断；
`build/abi2-rtl-regression-fedc0a1984474dd98c6513e0b6f32785/interrupted_run.json`
记录现象与边界，不当作 RTL 功能失败或通过。
STA首轮 `sta_npu_r1` 因Vivado不接受当前read_verilog的-define用法失败；
修正为fileset verilog_define后r2完成，首轮日志保留。
外层runner生命周期修复另有22项测试通过，包含真实Python父子进程超时和中断清理；
不将这些Python进程测试当作EDA/RTL测试。

旧模型兼容记录为
`build/kws_causal_v1/legacy_compat_d022ef5a3c534e92bfda8af23b5c8a9c/compatibility_summary.json`。
前述5项与其余27项使用相同DUT文件哈希；full69比较418,588个A8，
实际Macro计算16,667次。旧ROM控制器通过18次abort、18次flush、16个负例、
2次stop_drain和1,885次frame commit。旧控制器首次180秒工具超时已清理进程，
原因为未确定，保留失败记录；同一源码/fixture重跑123.85秒完成，不能删除首次失败。

## 已修改的设计范围

- schema/generator/generated、descriptor/runtime/preflight capability、CIM/NFU 时间左补零。
- 新模型导出/独立整数参考、lowering、image version/兼容检查、packed finite 执行。
- stream past/future 分开传播、startup 常量、显式 ROM/profile 选择。
- TB 的模型相关边界与完整 pre-LUT 观察、独立 causal campaign、仿真运行日志。

未改 FE 数值 profile，未实现 SoC wrapper，未引入数字 dense fallback。
旧 generated stream ROM 保持不变；因果 ROM 通过显式构建参数选择。

## 未完成与恢复

完整 GSC v2 音频缺失。用户已选择保留现有FE、用v0.01训练划分校准；
后续CAF1/CFP1参数、准确率及PCM验收见
[固定FE校准v0.2记录](kws-causal-fixed-fe-v0.2-20261020.md)。
本v0.1资产保持不动，不能将新模型结果倒写成其精度。

归档为 `releases/kws-causal-characterization-v0.1-20261020/`：
2,488个文件，原始177,975,158 B，ZIP 41,257,675 B，
SHA-256 `afbf359cb0ab7ece8deaf25c486bd50ab3a0722e190309d623e471df33eb1b89`。
`verify --check-worktree`通过；包括6个G4子run的实际源码和fixture、
完整结果及失败记录，排除模拟器缓存、波形和DCP。恢复命令及外部依赖见
[release README](../../../releases/kws-causal-characterization-v0.1-20261020/README.md)。

独立恢复演练已在`build/recovery-causal-v0.1-20261020`完成，HEAD为
`27461975576afd4527a83a100e94781ab9f28afd`：
2,488个文件全新恢复、逐SHA检查、三份ABI生成绑定检查全部通过；
重新运行8条finite样例，3,348,704个descriptor A8、148,672个PRE_LUT值、
96个logits逐位一致，故障注入按预期失败。checkout前后保持干净，未重跑EDA。
原始命令、日志及检查器输出见
[恢复报告](../evidence/causal_v1/recovery_v01_20261020_b9c1874f9483/report.json)。
