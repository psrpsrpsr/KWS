# ABI2 NFU 阶段 4A：候选累加结果与正式提交分拍

日期：2026-09-11。状态：代码已更新主工作区，七项相关功能回归、同条件综合/STA、阶段 3 对照和发布哈希核验完成。

**阶段目标达成：NFU OOC 的 setup 违例已归零；但 hold 违例增加，整体时序仍未收敛。本版本不是 FPGA 或 ASIC 时序签核版本。**

## 结果摘要

| 指标 | 阶段 3 | 阶段 4A |
| --- | ---: | ---: |
| NFU 全局 setup WNS / ns | −1.525 | +0.329 |
| 内部寄存器间 setup WNS / ns | −1.112 | +0.329 |
| setup TNS / ns | −286.530 | 0.000 |
| setup 违例 / 总端点 | 197 / 4,528 | 0 / 4,927 |
| 全局 WHS / ns | −0.389 | −0.389 |
| hold THS / ns | −115.886 | −116.804 |
| hold 违例 / 总端点 | 486 / 4,528 | 598 / 4,927 |
| Slice LUT | 2,415 | 2,180 |
| FF | 1,221 | 1,354 |
| DSP / RAMB36 primitive | 12 / 2 | 12 / 2 |
| full69 测试台总仿真时间 / ns | 22,598,175 | 24,063,185 |

full69 总时间增加 1,465,010 ns，即 146,501 个 10 ns 周期，约 **6.48%**。它包含初始化和完成确认，不是 inference-only latency，也不是实际 ASIC 执行时间。数值结果没有改变：19 checks、418,588 个 A8 数值逐项一致、16,667 次 Macro compute。

按用户批准的第一步实施，未继续插入 product16 寄存级。候选算术 D 路径已有 +1.505 ns setup 裕量，当前证据不要求为这一路继续增加拍数。

## 修改对象及机制

使用 `verilog-pipeline-design` 确认边沿、位宽、反馈及末项语义，使用 `rtl-timing-optimization` 针对实际算术到控制路径设置寄存切口。验证采用 Vivado/XSim 独立目录与源码快照策略，并按 `fpga-xdc-timing` 检查 setup 和 hold，不放宽约束。

修改 [abi2_nfu_engine.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_nfu_engine.sv)。原路径位于 NFU 自身的 `p_accumulator_math` / `ST_DW_RSP`，不是独立 `abi2_mac4_acc32` 模块的实例：

```text
原实现：A8 × W8 → product16 → ACC32 的 33-bit 候选和
                    → 各 lane overflow → 汇总 / 错误优先级
                    → ACC 写使能 / tap 或 reduction 推进 / completion

阶段 4A：A8 × W8 → 33-bit 候选和 → acc_candidate_q
                                          [寄存边界]
             acc_candidate_q[32:31] → overflow / 查错 → 正式更新 ACC / 状态
```

AVG/GAP 使用相同提交阶段，但候选值是 ACC32+A8，不经过乘法。RESADD 和 padding 跳过路径保持原样。

具体实现：

1. 增加共享的 packed `acc_candidate_q[3:0][32:0]`、4-bit `acc_candidate_mask_q` 和 1-bit `acc_candidate_spad_error_q`。
2. DW/REDUCE 在响应握手边沿 R 一次性捕获完整候选向量和元数据。即使响应包含错误，也捕获后进入提交阶段；**捕获使能不依赖当前 overflow 或 SPAD 错误**，避免把旧长链移到新寄存器 CE。
3. 新增 `ST_ACC_COMMIT`，在 R+1 从已寄存候选的第 32/31 位判断溢出。SPAD 错误优先于 overflow；任意有效 lane 出错，全部四路 ACC 都不写，tap/reduction 不推进，只生成错误 completion。
4. 成功时，所有有效 lane 原子写入候选低 32 位，然后推进 tap/reduction 或进入 EMIT。最后一个乘积已经包含在候选中，不能再次累加或遗漏。
5. 当前命令、h/channel/tap 等上下文在 R 到 R+1 之间不推进；提交阶段不读取已失效的 SPAD data/lane-valid/error 输入。
6. COMMIT 是单周期、无自环、不可背压的内部状态，且只由上述响应握手进入，因此状态本身就是 pending-valid；不额外复制 job/tag 或增加 outstanding 数量。新状态追加在 enum 末尾，原 RTL 状态编码顺序保持。

候选乘积保持 signed A8×W8 的完整 16 位；ACC32 和乘积/A8 均符号扩展为 33 位后相加，保留 guard bit 到提交时才检查。没有缩减 ACC 精度、改变饱和/RNE/post-op，也没有删除溢出保护。

### flush 和异常边界

- 响应握手边沿同时 flush：沿用原响应消费及 flush 高优先级，不产生待提交 token。
- COMMIT 阶段 flush：响应已经消费，直接取消内部候选并转 IDLE；不能再进入 ABORT_SPAD 等待同一响应。
- 原等待权重/SPAD 响应时的 abort-drain 规则不变。
- 候选寄存器保留异步 reset，但无需同步 flush 清零；FSM 取消其有效性，下一次响应完整覆盖数据。
- 出错时不发下一笔 SPAD 请求、不输出失败 packet，已退休 packet 的 produced_count 保留。

本轮没有改动 AGU 递推、权重缓存、SSN 索引/共享 helper、post-op、AXI wrapper 或独立 MAC 模块。

## 周期核对

在没有额外请求/packet 背压、固定响应延迟的条件下，DW/AVG/GAP 每个实际计算响应增加一拍；padding 没有响应，不增加拍数；RESADD 不增加拍数。首 SPAD 请求不变，最后 packet 的最早握手由最后响应后的 R+1 推迟至 R+2。

相同 AGU TB 的公开接口周期指标（命令握手至首次 completion-valid）：

| 场景 | 阶段 3 | 阶段 4A | 增加 | 计算响应数 |
| --- | ---: | ---: | ---: | ---: |
| DW K1 | 199 | 217 | 18 | 18 |
| DW K3 VALID | 1,585 | 1,801 | 216 | 216 |
| DW K5 dilation=4，含 padding | 7,891 | 8,317 | 426 | 426 |
| AVG H7 | 160 | 202 | 42 | 42 |
| GAP W17 | 116 | 150 | 34 | 34 |
| RESADD 两分支 | 136 | 136 | 0 | 不进入 COMMIT |
| RESADD 三分支 | 172 | 172 | 0 | 不进入 COMMIT |

SSN TB 的六个固定时序场景也验证了同样关系：DW 最短 17→18、DW H7/C5 157→171、AVG 56→70、GAP 92→118；DW 全 padding 70→70、RESADD 200→200。全部 **13 个场景**的首请求、请求数、packet 数、末 packet 和 completion 周期与模型一致。

带周期性背压的 AGU 测试中，251 个成功任务的周期合计 921,966→958,159，不能直接用“周期差等于响应数”解释，因为背压相位可以吸收或扩大差异。总请求 69,271→69,268 包括被取消任务的部分请求，取消时刻前缀允许随时序变化；成功/故障任务分别验证事务守恒，输出 packet 仍为 10,033。

## 功能验证

最终同一 RTL 已通过七项相关回归：

| 测试 | 结果 |
| --- | --- |
| 原 NFU TB | PASS；原 overflow 注入改为真实 INT32_MAX + A8=1 算术 |
| 权重缓存 TB | PASS：556 场景、1,161 跨行窗口、最多 51 行 |
| AGU TB | PASS：251 成功、75 取消、8 故障；10,033 packets |
| SSN TB | PASS：341 成功、65 取消重放；51,419 packets |
| 新 ACC COMMIT TB | PASS：29 成功、14 错误、6 取消，其中 2 个已退休前缀错误 |
| execute fabric TB | PASS |
| full69 E2E TB | PASS：19 checks、418,588 个 A8 数值、16,667 次 Macro compute |

新增 [abi2_nfu_acc_commit_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_nfu_acc_commit_tb.sv)，已注册到主回归 runner。它使用独立生成的请求、数据及 packet 参考，公开接口检查事务和数值；白盒访问仅用于注入合法工作负载难以自然达到的 ACC32 边界，以及检查捕获/提交两个边沿：

- DW K1/K3、AVG/GAP 正负极值运算、精确 INT32 上下边界、末项及新输出清零。
- masked lane 候选为零，不能引发错误；任一 active lane 正负溢出禁止四路部分提交。
- SPAD bounds / missing-lane 和 overflow 同时存在，错误码保持 SPAD=0x23 优先、ACC overflow=0x24 次之。
- 每次响应握手后下一 negedge 立即 poison data/mask/error，证明 COMMIT 不依赖 live 输入。
- capture 同拍、下一 COMMIT 边沿取消，所有错误/取消后均有无 reset 成功重放；检查请求、响应及输出守恒。
- DW/AVG 先完整退休 1 个四 lane packet，再在第二个 packet 的最后响应报错：6 请求/6 响应、只允许 1 个 packet、completion.produced_count=4，不泄漏失败 packet。
- 请求/packet 背压及 completion 延迟接收时 payload 稳定。

最终 COMMIT TB 统计为 312 次候选捕获、295 次成功提交、14 次原子错误、315 次响应后输入 poison。少于全部响应的候选数来自 capture 同拍取消；捕获后 COMMIT 取消也不计成功提交。

原 [abi2_nfu_engine_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_nfu_engine_tb.sv) 不再 force 旧组合 overflow 信号，而是在响应前 negedge 对 lane 0 ACC 做 INT32_MAX 测试 deposit，由下一次真实 A8=+1 加法触发错误。相同更新后的 TB 在冻结的阶段 3 原 RTL 上也通过，避免为了旧测试注入点保留错误的组合依赖。

所有新控制驱动与检查遵循明确的 posedge/negedge 调度；新 TB 的 cycle 计数在首次仿真前已改为 NBA，避免它组合驱动 ready 时产生边沿竞态。测试背压是确定性的，并未声称随机/形式穷举覆盖。

补充：24 个 RTL 源的 ASIC-safe policy、`git diff --check` 通过；STA runner/analyzer 共 30 个 Python 单测中 29 通过、1 个 Windows symlink 能力相关测试跳过。未运行全部其它 RTL 测试、形式等价、100 条语音回归、全核 STA、布局布线或 ASIC 标准单元 STA。

full69 使用未改动的 sample 0 固定 fixture，manifest SHA256：`098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`；这不是重跑 100 条语音。

## STA 细节及 hold 回归

与阶段 3 保持 Vivado 2021.1、`xc7a100tcsg324-1`、10 ns/100 MHz、OOC、`flatten_hierarchy rebuilt`、单线程。XDC 的输入 max/min=2.0/0.2 ns、输出 max/min=2.0/−0.2 ns、setup/hold 用户 uncertainty=0.2/0.1 ns 均未改，没有 MCP 或 false path。

新增定向报告分别覆盖候选数据、候选元数据、ACC、tap/reduction、FSM 和 completion/produced_count 六组。各组完整枚举 capture pin，再区分 D、CE 和其它可能的 DSP capture pin；避免前若干条 CE 路径掩盖 D 路径。缺少整个必检集合或已有集合无有效时序路径都会失败；综合后不存在的 CE 类别不伪造为零 slack。

| 捕获组 | D setup / ns | CE setup / ns | D hold / ns | CE hold / ns |
| --- | ---: | ---: | ---: | ---: |
| 候选数据 | +1.505 | +5.640 | −0.024 | +0.370 |
| 候选 mask / SPAD error | +5.834 | +5.640 | −0.174 | +0.370 |
| 正式 ACC | +8.388 | +6.027 | +0.156 | +0.589 |
| tap/reduction | +4.958 | +4.938 | +0.181 | +0.694 |
| FSM | +3.101 | +4.016 | −0.174 | +0.340 |
| completion / produced_count | +2.174 | +2.299 | −0.174 | +0.354 |

候选 D 最差仍从 `spad_rd_rsp_data_i[0][1]` 出发，到 `acc_candidate_q[0][32]/D`；但不再延伸到同拍 ACC CE。ACC CE 最差改为从已寄存的 `acc_candidate_q[1][31]/C` 出发。全局最差 setup 已转到 `cmd_q.cout[2] → weight_window_valid_q/D`，+0.329 ns；原 AGU iteration 集合也由 −0.743→+4.605 ns。SPAD 52 个地址输出仍为 +5.341 ns，SSN 44 个参数输出为 +2.067 ns setup / +0.928 ns hold。

资源变化为 Slice LUT −235、FF +133，DSP/BRAM 不变。综合重映射及 LUT 打包会变化，不能把全部下降简单归因于某一小段代码。LUT primitive=2,849，与 Slice LUT=2,180 不是同一口径；这些数字不能换算为 ASIC 门面积。

**hold 不能忽略，也没有在本轮修复：**

- 新候选数据：SPAD data→candidate D，−0.024 ns。
- 新错误元数据：SPAD lane-valid→candidate SPAD-error D，−0.174 ns。
- FSM / completion：仍有 flush→D 的 −0.174 ns 短路径。
- SSN group：阶段 3 的 +0.325 ns 变为 −0.174 ns，路径为 flush→ssn_group[2]/D。该寄存器的 RTL 赋值和 flush 保持语义没有改动，这是综合重映射后暴露的短路径，不是又添加了一条可删除的同步清零。
- 全局最差仍是权重响应数据→缓存 BRAM 数据输入，−0.389 ns。hold 违例端点**净增 112**，不能声称所有 112 个均已逐一归因于新候选寄存器。

这些是当前约束下真实报告的未解决违例，但其数值高度依赖 OOC 临时输入 min 预算、时钟和器件模型。不能为了报告转绿，在 RTL 加伪延迟、放宽 min delay 或使用时序例外。后续应在真实接口时序和目标 ASIC 库/PVT/CTS/RC 条件下分析，并用合适的物理优化修复 hold、同时复查 setup；不提前保证物理工具必然修好。

[最终 STA 分析](E:/24212020150/intern/achieve_memory/build/abi2-nfu-commit-stage4a-20260911/sta-candidate/analysis.json) 确认快照 27 个文件完整、覆盖检查通过，结论仍为 `post_synth_timing_violated`。未发现缺少时钟/I/O delay、未约束内部端点或组合环；保留环境级 `Common 17-741` Tcl store 写权限提示，未更改系统设置。

## 复现及交付记录

实际入口：[run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py)，报告 Tcl：[check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl)，未修改的约束：[abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc)。本轮 Tcl 只增加报告，不改变约束或综合设置。

在仓库根目录、Python/XSim 环境就绪后可运行（STA 输出目录须为新目录）：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_nfu_engine_tb --test abi2_nfu_weight_cache_tb --test abi2_nfu_agu_pipeline_tb --test abi2_nfu_ssn_index_tb --test abi2_nfu_acc_commit_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
python scripts/run_abi2_sta.py --tops nfu --period-ns 10 --threads 1 --run-dir build/abi2-commit-recheck
python scripts/analyze_abi2_sta.py --run-dir build/abi2-commit-recheck
```

证据根目录：`build/abi2-nfu-commit-stage4a-20260911/`。实际运行使用独立 candidate/reference、显式 bundled Python 路径、低进程优先级，EDA 串行执行；每个工具步骤均保留命令、退出码、日志、耗时和源码哈希。

- 最终原 NFU/cache/AGU/SSN：`candidate/build/abi2-rtl-regression-d7fe84efad3a4734b5ef0af9ba41b7d9/`。
- 最终 fabric/full69：`candidate/build/abi2-rtl-regression-9a0f914886214c0fbf858cd861d382e0/`。
- 最终扩展 COMMIT TB：`candidate/build/abi2-rtl-regression-dcc40b89ad8342b09344c214f5e9bf3f/`。
- 更新的原 NFU TB 在阶段 3 上对照：`reference/build/abi2-rtl-regression-89584e18b886456fa97219ab32e1d719/`。
- 最终 STA：`sta-candidate/`；对照为 `build/abi2-nfu-ssn-stage3-20260910/sta-validity/`。

发布前核验主 NFU / 旧 NFU TB / Tcl / runner 仍为预期阶段 3 哈希，其余共享 STA 输入未变；用增量 patch 发布，不覆盖其它未提交内容。发布后五个目标文件与已测 candidate 字节哈希一致，七项测试的 21 个 xvlog/xelab/xsim 记录合计 **525 次源文件哈希对照**、STA **27 个输入文件对照**全部通过。full69 include 的 Macro 模型另行核验一致：`99969b9f760faaef36a82cb90df625f121c8436773b42f0ba24f8e24a12ed820`。

最终 SHA256：

```text
NFU RTL:      840ee5b934725a5bc13378a14ae165888f6cef0a71acea78eedc0d246edb0bf3
原 NFU TB:    d104ef8a49815312772ce152f892f66089702af025fe4d5767ee13029fbf94d8
COMMIT TB:    2cdf478abf9ad2eea857ec6651874312881690b7a75d751574d2b35e5c3391cf
STA Tcl:      8e3141ecdd7d93290267b5a1c8c492f9b74879bef981c5cd96639f801cb359e4
Runner:       e527dd828d9e424c64d9731215ed1e4ac21ccd9d00092a98c593eefcafb5f041
XDC（未改）:  970813e0dabc74312e9fbfb4e104e7484571e3307c685a144477c588fb305090
```

主树本轮改动仅 NFU RTL、旧 NFU TB 的算术边界注入、STA Tcl、新 TB 的 runner 注册、新 COMMIT TB 和本报告。未修改 UVM、100 条语音相关脚本/数据/报告；未提交或推送 GitHub。
