# ABI2 shared post-op 流水化：阶段 5A 实施与验证

日期：2026-09-12（隔离目录建立于 2026-09-11）。

## 1. 结论与范围

阶段 5A 已实现、完成定向验证，并将经过验证的同一版本同步到主工作树。功能验证通过；同条件 Vivado OOC 综合后 WNS 从 −30.997 ns 改善至 −13.686 ns，Slice LUT 从 15,561 减少至 10,992，FF 从 1,193 增加至 1,650。

**这不是 100 MHz 时序闭合：setup 和 hold 均仍有违例，也不是 ASIC 或布局布线后签核。** 本轮评估用于识别 RTL 组合逻辑深度及切流水效果，没有添加 MCP、false path 或放宽 XDC。

本轮仅完成 5A：拆分 numerator、round/clip、apply，并预计算 RESADD shift。未继续拆分 numerator 内部乘加或重写 RNE。未运行完整 29 项 RTL suite、100 条语音测试或 AXI 顶层完整任务；没有修改 UVM、100 条语音 agent 的目录、AXI RTL 或 NFU RTL。未提交或推送 Git。

按 `verilog-pipeline-design` 与 `rtl-timing-optimization` 的方法，重点保持数据/控制对齐、位精确算术、错误原子性，以及分别检查新寄存器的 D/CE setup/hold。使用隔离候选、冻结 STA 快照和输入哈希核对，避免覆盖并行工作。

## 2. 发布文件

| 文件 | 本轮变化 |
|---|---|
| [abi2_shared_postop.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:735) | RESADD 参数准备两拍；三段式数据路径 |
| [abi2_postop_pipeline_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_pipeline_tb.sv) | 新增独立参考模型、协议/错误/flush/延迟测试 |
| [run_abi2_rtl_regression.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py:152) | 在原有条目上仅注册新 TB；保留已有修改 |
| [check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl:132) | 增加 11 组 post-op 捕获点及 D/CE/other 覆盖和 setup/hold 报告；不改变 NFU 分支 |

本轮没有修改 [abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc)、`abi2_output_math.sv`、`abi2_postop_lane.sv`、接口定义、宏模型或 fixture。

## 3. RTL 结构

原来的 ST_MATH 同时计算宽位乘加、溢出、RNE、ReLU、A8 饱和，并决定写结果/错误/计数。现在拆为：

```text
参数/数据已就绪
    → NUM_CAPTURE：寄存每 lane 的 64-bit numerator、shift、error
    → ROUND_CLIP_CAPTURE：RNE → ReLU → A8 saturation，寄存结果、饱和增量、错误
    → APPLY：依据上一拍寄存的 error，原子提交或报错
    → LUT（若需要）/OUTPUT
```

RESADD 在所有 SCALE 记录接收完成后另走 `CFG_MAX → CFG_DELTA → PACKET`。先寄存有效分支的最大 shift，再寄存各分支 delta；RESADD2 不读取上个命令残留的第三分支。最后一条参数响应后的独立状态确保使用的是已经更新的寄存器值。

主要寄存器：

- `num_candidate_q`：4 × 64 bit；`num_shift_q`：4 × 6 bit；`num_error_q`：4 bit。
- `result_candidate_q`：4 × 8 bit；`result_saturation_q`：3 bit，范围 0…4；`result_error_q`：1 bit。
- `common_shift_q`、`branch_delta_q`：将配置计算移出每包算术路径。

NUM 和 ROUND 的候选寄存器不由本拍算术错误门控；错误作为数据寄存，下一拍 APPLY 才决定是否产生外部副作用。这样避免本拍宽位 overflow 又串到结果寄存器使能。FSM 从 4 bit 扩为 5 bit，保留原有状态编码，新增状态追加编码。

这仍是单个在途 packet 的多周期流水处理，不是每拍接收一个 packet 的吞吐流水线。`cmd_q` 和 `packet_q` 在处理期间保留 descriptor、地址、lane mask、last 等上下文；内部状态表达有效性，不允许下一 packet 覆盖当前上下文。

### 保留的语义

- AFFINE 的 33-bit bias add / 65-bit product guard、SSN 的 64-bit product / 65-bit offset guard 保留。
- RESADD 使用 40-bit product、128-bit 对齐，并保留按分支顺序的 INT64 **前缀和**溢出检查。没有改成逐项 INT64 检查，也没有只检查最终和或重排加法。
- signed RNE 函数与 ReLU → A8 clip 顺序不变；inactive lane 不产生错误、饱和增量或多余请求。
- 任一有效 lane 算术错误抑制整个 packet 的提交和饱和增量；先前已成功 packet 的计数保留。错误 detail 仍为 normal `08` / RESADD `0B`。
- 饱和计数采用原来的 32-bit 饱和累加，且在 LUT 之前只累加一次；随后 LUT 报错不回滚已经累计的计数。
- 空 mask 仍作为合法 token 处理。背压期间请求、结果和错误保持稳定。
- 新增内部状态可被 flush 取消；已有 PARAM/LUT outstanding-response 排空规则保留。flush 通过状态撤销所有权，不必清空宽数据寄存器。

## 4. 延迟变化

以最后一条 lane 参数响应（RESADD 则以 packet 接收）为 E0：E1 捕获 numerator，E2 捕获 round/clip，E3 APPLY 后产生输出 valid，最早在 E4 被外部上升沿握手采样。旧版最早 E2，因此每包额外 2 拍。RESADD 命令准备另外增加 2 拍。

以下为同一 TB 在无随机背压的固定测量模式下，从公开握手采样得到的周期数；PARAM/LUT 服务仍有固定延迟，因此不是单纯算术延迟。

| Profile | cmd→ACC ready，旧/新 | packet→result，旧/新 | cmd→result，旧/新 | PARAM / LUT 请求数，旧新一致 |
|---|---:|---:|---:|---:|
| AFFINE | 1 / 1 | 10 / 12 | 12 / 14 | 4 / 0 |
| SSN | 1 / 1 | 10 / 12 | 12 / 14 | 4 / 0 |
| SCALE | 1 / 1 | 10 / 12 | 12 / 14 | 4 / 0 |
| RESADD2 | 5 / 7 | 2 / 4 | 8 / 12 | 2 / 0 |
| RESADD3 | 7 / 9 | 2 / 4 | 10 / 14 | 3 / 0 |
| SiLU | 3 / 3 | 18 / 20 | 22 / 24 | 5 / 4 |

full69 仿真结束时间从 24,063,185 ns 增至 24,367,755 ns，增加 304,570 ns，即 30,457 个 10 ns 周期，约 **1.266%**。这是包含加载等过程的整个 TB 仿真时间，不是推理专用延迟，更不是 ASIC 性能预测。

实际 69 条描述符产生 104,647 个 post-op packet 和 12 个 RESADD 命令，新增内部服务周期共 209,318；这不能直接加到端到端延迟，因为 NFU/CIM 准备下一 packet 等工作与 post-op 处理存在重叠，应以 full69 实测为准。

## 5. 功能验证

使用 Vivado/XSim 2021.1 的 xvlog（SystemVerilog）、xelab、xsim，在隔离目录串行运行。每个工具阶段保留命令、退出码、超时状态、输出日志、执行前后输入 SHA256。

| Test | 结果 |
|---|---|
| abi2_output_math_tb | PASS，16 checks |
| abi2_postop_lane_tb | PASS，13 checks |
| abi2_shared_postop_tb | PASS，10 checks |
| abi2_execute_fabric_tb | PASS |
| abi2_kws_full69_e2e_tb | PASS，19 checks，418,588 个 A8 值逐值一致，16,667 次 Macro compute |
| abi2_postop_pipeline_tb | PASS，52 jobs，39 packets，8 个预期错误，9 个取消场景 |

新 TB 使用独立 signed 128-bit 运算及除法/余数 RNE 参考模型，不调用 DUT 的舍入函数。覆盖：

- AFFINE/SSN/SCALE/RESADD2/3、shift 0/63、正负 tie、INT64_MIN/MAX、正负溢出、bias 溢出后乘零仍报错。
- RESADD 超 INT64 的单项但合法前缀，以及先前缀溢出后最终抵消的情况；RESADD3 第三 shift=63 后不复位直接运行 RESADD2。
- 同包一 lane 错误、另一 lane 饱和的原子抑制；同命令先成功后错误的计数保留；32-bit count clamp。
- sparse/empty mask、响应/ACC 无效期数据污染、固定种子随机背压、PARAM/LUT 请求顺序及数量、停顿稳定性。
- 5 个新增内部状态 flush，4 个 PARAM/LUT 响应排空或响应同拍 flush 场景，以及无复位重放；180 次数据污染、80 次随机化请求。
- 计数 clamp 用测试台对计数寄存器的一次定向预置，避免模拟数十亿次；没有 force DUT 错误信号。

同一最终 TB 也在旧 RTL 上使用 `REFERENCE_MODE` 通过：42 jobs、34 packets、8 errors、4 aborts、4 drains。仅跳过旧 RTL 不存在的 5 个新增状态及相应的 5 次重放，其余功能/协议场景保留，并按旧延迟断言。

full69 使用此前 stage4A 的成功日志作为旧版时间基线：24 个 RTL 源文件加 full69 TB 的 25 项 SHA 与本轮 reference 一致；宏模型及 fixture 另行比较。fixture manifest 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`，15 个 artifact 逐项一致。

### 日志位置

所有目录均位于 [本轮隔离根目录](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911)。

- 旧三个单元测试：`candidate/build/abi2-rtl-regression-2ad298e5e57e4d8681113668581c5403/`。
- fabric/full69：`candidate/build/abi2-rtl-regression-453b169a088a45159813d77aaa8e0886/`。
- [新增 TB 最终候选日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/candidate/build/abi2-rtl-regression-44acdfce689d4fd2a4b825b945b53a5d/abi2_postop_pipeline_tb/xsim.output.log)。
- [新增 TB 旧版对照日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/reference/build/abi2-rtl-regression-3a959bc4461d4d1388f04e40dedbe21c/abi2_postop_pipeline_tb/xsim.output.log)。
- [full69 最终日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/candidate/build/abi2-rtl-regression-453b169a088a45159813d77aaa8e0886/abi2_kws_full69_e2e_tb/xsim.output.log)。
- [stage4A full69 基线日志](E:/24212020150/intern/achieve_memory/build/abi2-nfu-commit-stage4a-20260911/candidate/build/abi2-rtl-regression-9a0f914886214c0fbf858cd861d382e0/abi2_kws_full69_e2e_tb/xsim.output.log)。

## 6. 同条件 STA 与资源

基线为 `build/abi2-sta/postop-clean-20260910-100mhz/`，最终运行见 [sta-final/analysis.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/sta-final/analysis.json)。

两者均为 Vivado 2021.1、xc7a100tcsg324-1、OOC post-synthesis、flatten rebuilt、单线程；时钟 10 ns，input max/min 2/0.2 ns，output max/min 2/−0.2 ns，setup/hold uncertainty 0.2/0.1 ns。XDC SHA 完全一致：`970813e0dabc74312e9fbfb4e104e7484571e3307c685a144477c588fb305090`。

| 指标 | clean baseline | 5A |
|---|---:|---:|
| WNS（ns） | −30.997 | −13.686 |
| TNS（ns） | −3476.256 | −1410.704 |
| setup 违例 / 总端点 | 186 / 3767 | 298 / 5138 |
| WHS（ns） | −0.197 | −0.197 |
| THS（ns） | −196.576 | −198.051 |
| hold 违例 / 总端点 | 1048 / 3767 | 1058 / 5138 |
| Slice LUT | 15,561 | 10,992（−29.36%） |
| FF | 1,193 | 1,650（+38.31%） |
| DSP / BRAM | 56 / 0 | 56 / 0 |
| latch / blackbox | 0 / 0 | 0 / 0 |

WNS 改善 17.311 ns，TNS 也减少，但由于捕获寄存器/端点增加，setup 违例端点数量反而增加；不能说所有路径已改善或违例数量降低。hold 整体略恶化。表中 LUT 为 utilization 的 Slice LUT，不是 primitive LUT（后者候选值为 11,837），更不能当作 ASIC 面积。

逻辑边界分离和控制门控简化与 LUT 降低相符；具体每类逻辑贡献并未做门级面积归因，不能把全部降幅归因于某一处。FF 增加则是切流水的实际代价。DSP 数未减少，也没有把乘法改成迭代式多周期单元。

### 新边界与剩余路径

| 捕获组（包含 D/CE） | 最差 setup（ns） | 最差 hold（ns） |
|---|---:|---:|
| common_shift | +2.994 | +0.317 |
| branch_delta | +6.651 | +0.216 |
| numerator data | −5.174 | +0.379 |
| numerator metadata | −8.855 | +0.323 |
| result data | −12.221 | +0.352 |
| result metadata | −13.686 | +0.156 |
| commit | +5.676 | −0.174 |
| pre-LUT | +6.111 | +0.180 |
| architectural error | −7.706 | −0.174 |
| saturation count | +4.607 | −0.174 |
| control | −7.536 | −0.174 |

新 NUM/ROUND 捕获的 CE 已为正（+6.788 / +6.843 ns）；commit 和 saturation-count setup 也为正，说明本轮确实切断了原来的一段宽算术到最终提交/使能路径。但原有包合法性/参数索引到架构错误 CE 与状态 D 的路径仍负。

下一轮应优先依据新证据处理：

1. `num_candidate_q[1][0] → result_saturation_q[0]/D`：WNS −13.686 ns，数据路径 23.446 ns、70 级逻辑、53 个 CARRY4。RNE/饱和判断已成为首要瓶颈。
2. `num_candidate_q[2][0] → result_candidate_q[2][0]/D`：−12.221 ns，说明不只是饱和计数的最终小加法有问题。
3. `scale_record_q[0][16] → num_error_q[0]/D`：−8.855 ns，含两级 DSP，numerator 生成/overflow 仍需进一步处理。
4. `acc_i[h][0] → error.detail CE / state D`：−7.706 / −7.536 ns，为独立控制路径，不能误认为已被 APPLY 解决。

最差 hold 为 `cmd_i.cout[0] → cmd_q.cout[0]/D`，−0.197 ns，仍需结合最终集成和物理实现复查。新增六组流水捕获的 hold 均正，不代表整体 hold 已通过。

### 报告链可信度

最终 snapshot 校验 27 项通过，coverage_valid=true，366 个指标键唯一；11 组均有捕获清单、D/CE 分类及 setup/hold 报告。other 明确标为映射后不存在，必要组或必要成员缺失会失败，而非空组自动通过。架构错误请读取严格的 `postop_arithmetic_error_*` 指标（23 pins），不要混用旧宽泛别名的 33 pins。

保留环境告警 Common 17-741（Tcl store 写权限）和 OOC HD.CLK_SRC 提示，没有修改系统权限或工具环境。最终 execution_status=completed 仅表示工具及报告流程完成；timing_assessment 仍为 `post_synth_timing_violated`，signoff_claimed=false。

## 7. 初轮失败与修复记录

测试/脚本问题没有隐去，也没有修改既有结果文件冒充重跑：

- 新 TB 初版在 `flush_state(13)` watchdog 失败。诊断同时观察到目标状态，但直接层次引用的 while 轮询未退出；改为反相时钟边沿显式 sampled_state 比较，保留对实际 DUT 状态和已知值的断言。此为本次仿真观察，不泛化为所有 XSim 的问题。
- 随后 5 个目标状态均被命中，但 flush 撤销后同 delta 立即检查组合 ready 产生假失败。将采样移到撤销后 1 ns、仍在下一上升沿之前；没有增加协议周期，也没有放宽断言。最终候选及 reference 均重跑通过。期间生产 RTL SHA 始终未变。
- 首次 `sta-candidate` 的 Vivado 执行完成，但 Python runner 因四个新旧指标重名拒绝结果。只修复候选 Tcl 的指标命名，再在全新 `sta-final` 目录完整重跑；最终报告链通过，时序仍失败。

相关失败日志保留于本轮 candidate 的 `abi2-rtl-regression-ac17894c74ff4b8b803acbaabea08f1c`、`abi2-rtl-regression-7ce068d3572d45099eaeddf9347cd1ad`、`abi2-rtl-regression-b081a11713054d7ca91d31f1053b39c3` 以及隔离根目录 `sta-candidate`。

## 8. 发布完整性与复现入口

通过 apply_patch 发布后，[published-audit.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/published-audit.json) 为 PASS：六项候选测试三个工具阶段的 555 项输入哈希检查、27 项 STA 输入检查均与已测试候选及主工作树一致；没有依据文件修改时间推断版本。旧 RTL 的新增 TB 对照日志单独保留，不包含在这 555 项统计中。

| 发布文件 | SHA256 |
|---|---|
| abi2_shared_postop.sv | `927275cd02c3b0fd904f27d503d2c2cf1ab3a59bae13c274da4b5ce8d269f97b` |
| check_abi2_sta.tcl | `6d2193fd1c4be543d82305a5753a0b0f660cf71d26d792884464244c22513464` |
| run_abi2_rtl_regression.py | `c5155fa5e3aee900d186d6f3e12b5c1039ad5b488be6ba369477b754c10eb05e` |
| abi2_postop_pipeline_tb.sv | `325ab2e0b0e386984099aee2946196d2835e5124aa703adedaa252e9df95b9d8` |

测试入口：[run_abi2_rtl_regression.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py)。隔离重跑和保留执行前后哈希用 [verify_stage5a.py](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/verify_stage5a.py)，旧版附加 `--source reference`，候选可附加 `--trace-flush`。

STA 入口：[run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py)、[check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl)、[analyze_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/analyze_abi2_sta.py)，约束为 [abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc)。使用 `--tops postop --period-ns 10 --threads 1` 和新的唯一 `--run-dir`，不要覆盖本轮冻结结果；最终完整 Vivado 命令记录在 [summary.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/sta-final/summary.json)。

本阶段在此停止并汇报。下一阶段建议先细分/重构 RNE 路径，再处理 numerator/overflow 剩余长路径；仍需在每次结构改变后重跑相应位精确及协议测试。
