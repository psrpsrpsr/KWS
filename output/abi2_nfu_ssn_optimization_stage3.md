# ABI2 NFU 阶段 3：SSN 参数索引流水重构

日期：2026-09-10。状态：最终代码已同步主工作区，六项功能回归、2B 周期对照、同条件综合/STA 和发布哈希核验完成。**SSN 定向路径达成目标，整体 NFU 时序尚未收敛。**

## 结果与范围

使用 `rtl-timing-optimization` 的实际关键路径证据，以及 `verilog-pipeline-design` 的逐拍对齐、显式位宽和握手约束实施重构：把原 packet 输出中的 SSN 分组、乘法及多项加法分散到已有准备状态，不增加 FSM 状态或外部事务，不使用 MCP / false path，也不放宽 XDC。

- SSN 参数输出最差 setup：**−5.460 ns → +2.056 ns**。最终全部 44 个输出位均有 setup / hold 路径报告。
- 五组 SSN 流水寄存器捕获端点的 setup / hold 均为正；捕获集合包含数据及使能 pin。
- 全 NFU setup WNS：**−5.460 ns → −1.525 ns**；剩余最差路径转移至 MAC / overflow / 累加器使能控制。
- 相同 full69 测试台总仿真时间保持 **22,598,175 ns**，未增加周期。此值包括初始化及完成确认，不是纯推理延迟或 ASIC 执行时间。
- Slice LUT：2,396 → 2,415（+19）；FF：1,130 → 1,221（+91）；DSP 12、BRAM 2 不变。

修改对象是 [abi2_nfu_engine.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_nfu_engine.sv)。没有改动 MAC 数值计算、AGU 递推、权重缓存、共享 SSN helper、post-op、AXI wrapper 或模型格式。

## 实现与逐拍关系

原有效 packet 的参数索引语义保持为：

```text
P = param_base + 1
oc = channel_group * 4 + lane
fuse_ssn:       index = (P + ssn_group(h, Hout) * Cout + oc) mod 2048
非 SSN DW:     index = (P + oc) mod 2048
非 SSN 其它算子: index = P mod 2048
无效 lane:     index = 0
```

`fuse_ssn` 的优先级高于 opcode，包括直接送到 NFU 的非 DW 命令；系统级合法性检查仍由原 decoder / post-op 负责，不借本次优化收紧或放宽检查规则。

| 既有捕获状态/边沿 | 本次增加的计算与寄存 | 位宽 |
| --- | --- | --- |
| CMD_GEOMETRY | `P=param_base+1`；`per_channel=fuse_ssn || DW` | 12 / 1 |
| ELEMENT_BEGIN，E0 | 用原 helper 计算当前输出的 SSN group | 3 |
| ADDR_COORD，E1 | 并行计算 `offset=group*Cout`、`channel_base=P+(per_channel ? channel_group*4 : 0)` | 9 / 12 |
| ADDR_PRODUCT，E2 | `lane_base=channel_base+(fuse_ssn ? offset : 0)` | 12 |
| ADDR_SUM，E3 | 四个 lane 的最终常数增量、尾 lane 掩码及 11-bit 截断 | 4×11 |
| 原 EMIT 状态 | packet 使用已寄存的四个索引；保留原 lane 输出掩码 | 不增加状态 |

中间加法保留 `param_base=2047` 时加一的进位。SSN helper 的有效 group 为 0～4；按完整 6-bit Cout 编码而不只按系统允许的 Cout≤32 定宽。保守和上界 2363 小于 4096，12 位足够；最后才截为 11 位，保持原 modulo-2048 语义。9 位乘积足以覆盖 group×Cout。

每个输出的 h、channel group、命令身份在上述阶段之间不变。DW 后继 tap 会再次进入 SUM，但同一输出的索引上下文未变，因此只重捕获相同值。AVG/GAP 后继 reduction、RESADD 后继 branch 不需要重新计算索引。K1、全 padding、最短无 SPAD 请求路径也必须先走完 E0～E3，因而不需要额外等待。

最终索引使用一个完整的组合 next-vector，SUM 中仅一次整体非阻塞赋值。EMIT 背压期间不会更新索引，packet/sideband 必须稳定。

### flush 与实现迭代

flush 仍即时屏蔽所有请求/输出 valid，按原 FSM 转入 IDLE 或 abort-drain，已有响应按原规则排空；下个任务的每个输出都重新经过上述准备边沿。SSN 数据保留异步 reset 初始化，但无需在 flush 时同步清零，因为无效数据不能被消费者握手接收。

首轮通过功能回归的实现额外清零了最终索引，STA 暴露 `flush_i → LUT3 → ssn_param_index_q/D` 的 **−0.174 ns hold**。最终删除这条不必要的数据清零，保留 valid/FSM/reset/drain，索引捕获组最差 hold 恢复为 **+0.233 ns**。这是根据时序证据简化数据控制，没有添加 timing exception。无效周期 payload 可以保留旧值；本次不声明每个无效周期的所有输出位与旧实现一致。

更早的逐 lane 多次 NBA 写法在 XSim 2021.1 首轮回归中出现索引未按预期更新；原 NFU、缓存和 AGU 测试均捕获到错误。按 `rtl-ip-pipeline-debug` 做逐拍诊断后，改为组合生成完整向量、时序整体写入并重新完成全部回归。失败日志保留，但没有独立仿真器/语言最小复现，不将该现象直接定性为工具 bug。诊断 trace 的完成标记不计作功能通过证据。

## 功能与周期验证

使用 Vivado/XSim 2021.1，同版本编译、elaboration 和仿真；独立工作目录、低进程优先级，EDA 顺序执行。最终同一 RTL SHA256 上六项回归全部通过：

| 测试 | 结果 |
| --- | --- |
| 原 NFU TB | PASS；原算子、参数及协议检查 |
| 权重缓存 TB | PASS：556 场景，1,161 跨行窗口，最多 51 行 |
| AGU TB | PASS：251 成功任务、75 次取消、8 个故障；69,271 请求、10,033 packets；周期合计 921,966 |
| 新 SSN 索引 TB | PASS：341 成功任务、65 次取消重放；52,057 请求、51,419 packets |
| execute fabric TB | PASS |
| full69 E2E TB | PASS：19 checks、418,588 个 A8 数值逐项匹配、16,667 次 Macro compute |

新测试文件：[abi2_nfu_ssn_index_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_nfu_ssn_index_tb.sv)，已注册到 [run_abi2_rtl_regression.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py)。参考模型在任务发出前构建期望请求及 packet，通过数学整数除法求 group，不读取 DUT 私有状态、不调用 DUT helper。

定向覆盖包括：

- 252 个扫描命令覆盖 Hout=1～63 及每个 h；Cout=1/3/4/5/31/32/33/63 在四类 param_base 中轮换。不是 Hout×Cout×base 的全笛卡尔积。
- param_base=0、2047−5×Cout、2046、2047，覆盖进位、索引回绕、尾 lane；非 SSN DW 及非 DW fuse 开关兼容性。
- AVG/GAP Hout=0/1 的直接 NFU 命令、RESADD 多通道/多列、DW K1 全 padding；这些直接接口边界不代表全部是系统合法模型描述符。
- 确定性请求/packet 背压、completion 延迟接收、稳定 stalled payload 断言、请求/响应/产出守恒。
- 相对命令、首 SPAD 响应、最后权重响应的取消偏移扫描；取消后改变 base/Hout/Cout，不插入 reset，检查 drain 后跨任务无残留。

同一新增 SSN TB 在冻结的 2B 原 RTL 上也通过：六行周期指标及总计数与最终版本完全一致。以下以公开接口 posedge 相对命令握手计拍；固定内存响应时序、没有请求/packet 背压，不计之后人为施加的 completion 接收等待。

| 场景 | 首 SPAD 请求 | 首 packet-valid | 最后 packet 接受 | 首 completion-valid（2B=本次） |
| --- | ---: | ---: | ---: | ---: |
| DW 最短任务 | 13 | 16 | 16 | 17 |
| DW H7/C5 | 17 | 20 | 156 | 157 |
| DW K1 全 padding | 无 | 15 | 69 | 70 |
| RESADD H7/C5 | 8 | 17 | 199 | 200 |
| AVG H7/Hout0 | 8 | 29 | 55 | 56 |
| GAP W13/Hout0 | 8 | 47 | 91 | 92 |

AGU 的七行固定时序指标及成功/取消/故障统计也与 2B 完全一致。full69 使用同一 sample 0 固定 fixture，manifest SHA256 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`。**本次不是重跑 100 条语音。**

补充检查：24 个 RTL 源的 ASIC-safe policy 通过；STA runner/analyzer 的 30 个 Python 单测中 29 通过、1 个 Windows symlink 能力相关测试跳过；`git diff --check` 通过。未运行所有其它 RTL 测试、形式等价、布局布线或 ASIC 标准单元 STA。

## 同条件综合 / STA

与 2B 保持 Vivado 2021.1、`xc7a100tcsg324-1`、OOC、`flatten_hierarchy rebuilt`、单线程和 **10 ns / 100 MHz** 不变。这里不是“100M 个仿真周期”。I/O 预算仍为输入 max/min=2.0/0.2 ns、输出 max/min=2.0/−0.2 ns，setup/hold 用户 uncertainty=0.2/0.1 ns。XDC 未改；这些只是探索预算，并非 ASIC 宏单元或板级契约。

2B 原最差 SSN 路径为 `cmd_q.hout[0] → packet_o.param_index[2][10]`，14 级逻辑，报告数据延迟 12.252 ns（其中 route 是未布局估算）。最终输出路径仍含原 lane 掩码，最差起点是 channel_group，不声称 packet 所有位均为无组合逻辑的直接寄存输出。

| 指标 | 2B | 最终阶段 3 |
| --- | ---: | ---: |
| SSN 输出最差 setup / ns | −5.460 | +2.056 |
| SSN 44 位输出最差 hold / ns | 未单独枚举 | +0.928 |
| SPAD 52 位地址输出最差 setup / ns | +5.341 | +5.341 |
| cache 使能最差 setup / ns | +5.244 | +5.747 |
| 全 NFU setup WNS / ns | −5.460 | −1.525 |
| 内部寄存器间最差 setup / ns | −1.117 | −1.112 |
| setup TNS / ns | −466.078 | −286.530 |
| setup 违例端点 | 240 | 197 |
| WHS / ns | −0.389 | −0.389 |
| THS / ns | −115.517 | −115.886 |
| hold 违例端点 | 484 | 486 |
| Slice LUT / FF | 2,396 / 1,130 | 2,415 / 1,221 |
| DSP / RAMB36 primitive | 12 / 2 | 12 / 2 |
| latch / blackbox | 0 / 0 | 0 / 0 |

本次用约 8.05% 更多 FF 及约 0.79% 更多 Slice LUT 换取 SSN 真正的寄存切口，不是面积压缩。最终 LUT primitive=2,883，与 Slice LUT=2,415 是不同统计口径；均不能换算为 ASIC 门面积。

| 最终 SSN 捕获集合 | pin 数（含数据/使能） | setup / ns | hold / ns |
| --- | ---: | ---: | ---: |
| config：base / per-channel | 24 | +6.836 | +0.160 |
| group | 3 | +4.457 | +0.325 |
| offset / channel base | 40 | +6.608 | +0.175 |
| lane base | 22 | +6.831 | +0.203 |
| 四个最终参数索引 | 88 | +4.647 | +0.233 |

捕获 pin 数不是 RTL 位数或 FF 数；优化剪枝、共享及使能映射影响计数。Tcl 用实际寄存器捕获 pin 查询，不仅匹配 `/D`，避免漏掉使能路径；五组必须非空。44 个输出位使用精确 packed-name 匹配，并强制 setup / hold 各有 44 条覆盖记录。

最差全局 setup 为 `spad_rd_rsp_data_i[0][1] → accumulator_q[0][0]/CE`（−1.525 ns）；内部最差从 `dw_lane_weight_q[0][3]/C` 到同一 CE（−1.112 ns）。原迭代控制仍为 −0.743 ns。全局最差 hold 仍是权重响应数据到缓存 BRAM 数据输入（−0.389 ns），且 hold 违例数没有整体下降。因此不能把 SSN 的正裕量表述为整个 NFU 时序或 hold 已通过。

[最终分析](E:/24212020150/intern/achieve_memory/build/abi2-nfu-ssn-stage3-20260910/sta-validity/analysis.json) 确认 27 个快照文件完整、覆盖检查通过，结论仍是 `post_synth_timing_violated`。未发现缺时钟/I/O delay、未约束内部端点或组合环。保留环境级 `Common 17-741` Tcl store 写权限提示，没有修改系统设置来消除提示。

## 脚本、证据与复现

本次只扩展 [check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl) 的 SSN 定向报告；[run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py)、[analyze_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/analyze_abi2_sta.py) 和 [abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc) 保持不变。通用操作说明见 [abi2_sta_usage.md](E:/24212020150/intern/achieve_memory/output/abi2_sta_usage.md)。

在仓库根目录、Python 与 XSim 环境可用时可运行（每次 STA 使用新的输出目录）：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_nfu_engine_tb --test abi2_nfu_weight_cache_tb --test abi2_nfu_agu_pipeline_tb --test abi2_nfu_ssn_index_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
python scripts/run_abi2_sta.py --tops nfu --period-ns 10 --threads 1 --run-dir build/abi2-ssn-recheck
python scripts/analyze_abi2_sta.py --run-dir build/abi2-ssn-recheck
```

本轮实际运行使用隔离 candidate 和显式 bundled Python 路径。命令、退出码、耗时、源哈希及完整日志分别保存在验证 JSON、STA summary / manifest 中。证据根目录：`build/abi2-nfu-ssn-stage3-20260910/`。

- 最终六项回归：`candidate/build/abi2-rtl-regression-4097395828c84043963f1a6fa6f6ef5b/`。
- 新 SSN TB 的原 2B 对照：`reference/build/abi2-rtl-regression-24caf47f3bd14819aa090689a18668e2/`。
- 最终 STA：`sta-validity/`；`sta-final/` 是此前仍含 flush 同步清零的首轮 STA，**不是最终发布版本**，保留作问题证据。
- 首轮逐 lane 写入失败：`candidate/build/abi2-rtl-regression-112b4b10596b482ba12742c54344a057/`。
- 临时 debug TB 和 trace runner 仅留在 build 中，没有加入主测试列表。

发布前核验主 NFU / Tcl / runner 的 2B 基线哈希未变，其余共享 STA 输入未发生并发变更；使用增量 patch 发布四个文件，未覆盖其它未提交内容。发布后四个目标文件与已测 candidate 哈希逐一一致，六项测试的 xvlog / xelab / xsim 共 **450 次源码哈希对照**、STA **27 个输入文件对照**全部通过。full69 include 的 Macro 模型独立核对一致：`99969b9f760faaef36a82cb90df625f121c8436773b42f0ba24f8e24a12ed820`。

最终 SHA256：

```text
NFU RTL: ab8cdbe5d789a074d58d20905964a6ec690ec19ad52fcf81e95f8222845f87be
SSN TB:  56a2c55d492c827b8cfba70f0c975005248216c3550ece6bb871a43fea8c8b07
STA Tcl: d0a3b877bd620deb0537a8315dbd01859df824e2a81331757659cb81e792dfbc
Runner:  4ae4b224839651c472968e18a42e1fd7c9c26cc8e631ea46fc8891599193ba0e
XDC:     970813e0dabc74312e9fbfb4e104e7484571e3307c685a144477c588fb305090
```

主树本轮改动仅 NFU RTL、STA Tcl、回归 runner 中新增一项注册、新 SSN TB 和本报告。未修改 UVM、100 条语音脚本/数据/报告；未提交或推送 GitHub。

下一优先对象建议仍为 MAC / overflow 到累加器、迭代与完成控制的退役使能路径。此次没有继续扩展到该路径，以便分别评估数值、协议、周期和资源代价。
