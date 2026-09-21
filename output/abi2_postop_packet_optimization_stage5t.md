# ABI2 shared post-op：packet 检查流水化（阶段 5T）

日期：2026-09-12。状态：实际代码修改、9 个候选定向测试、5S 对照测试和同条件 STA 完成；经过验证的 7 个文件已同步主工作区并通过发布后哈希审计。packet 检查 setup 目标达到，整体仍未时序收敛。

## 1. 结果摘要

- 全局 setup WNS：**−8.128 ns → −4.547 ns**，改善 3.581 ns。
- 不限定起点的 control 捕获组：**−8.128 ns → +2.801 ns**；architectural error 捕获组：**−7.725 ns → +2.044 ns**。
- 五组新增检查寄存器（base/group/offset/contract/index）的 D/CE setup、hold 均为正；检查标志到 state/error 的补充路径也为正。
- Slice LUT：9,147 → **9,262（+115）**；FF：4,390 → **4,462（+72）**；DSP=56、BRAM=0 不变。
- 每个 packet 检查增加 **4 拍**；full69 TB 总结束时间增加 **7.6684%**。不是无延迟代价的改进。
- full69 的 **418,588 个 A8 输出全部逐项一致**。新增 packet-check TB 共 **4,406** 个场景全部符合预期。

## 2. 原因与 RTL 切分

5S 最差输入路径为 `acc_i.h[0] → SSN group → group*Cout → 参数索引加法/比较 → state_q[1]/D`，数据路径 16.861 ns、25 级逻辑，逻辑/未布局布线估计分别 7.727/9.134 ns。寄存器起点 `cmd_q.hout[0] → state_q[1]/D` 为 −6.803 ns。

采用 verilog-pipeline-design 的逐边沿对齐和事务所有权规则，以及 rtl-timing-optimization 的真实关键路径拆分、局部错误寄存与 D/CE 分开检查。保留单 packet 所有权；不复制宽 packet/ACC/RESADD 数据，不引入 skid buffer、多包并发、MCP 或 false-path。

| 边沿 | 状态 / 工作 | 寄存结果 |
|---|---|---|
| E0 | ST_PACKET：只接受并冻结 packet/RESADD sideband | 复用 packet_q、原 sideband 寄存器 |
| E1 | ST_PACKET_BASE_CAPTURE（22）：并行基础检查、SSN group、lane base | 4×12-bit base、3-bit group、6-bit identity/height/channel 错误 |
| E2 | ST_PACKET_OFFSET_CAPTURE（23）：group×Cout，非 SSN 置零 | 9-bit offset |
| E3 | ST_PACKET_INDEX_CAPTURE（24）：base+offset 后逐 lane 比较 | 4-bit index 错误 |
| E4 | ST_PACKET_CHECK_APPLY（25）：使用寄存标志分发 | ERROR / PARAM_REQ / NUM / RESADD_MUL |

E0 是公开 packet 握手边沿。状态编号表示该边沿执行的状态；比如 E1 捕获的数据在 E2 执行状态 23 时读取检查。E1～E3 不由当拍检查结果改变正常推进；flush/reset 保持最高优先级。

核心新增检查存储为 70 位。实际综合净增 72 个 FF，还包含现有寄存器的保留、合并和控制映射变化；不能把净增量全部机械归因于新声明。

语义保持：

- 错误优先级：IDENTITY（0x02）→ METADATA（0x03）→ PARAMETER_INDEX（0x07）。
- 只有有效 lane 参与 oc/index 检查；空 packet 仍检查身份和 h。
- AFFINE/SSN 的 base 是 param_base+1+oc；SCALE 为 param_base+1；SSN 再加 group×Cout。
- 保留完整 12 位期望索引，与零扩展后的 11 位 packet 索引比较；**不是 modulo-2048 检查**。完整字段编码的最大值 2047+1+4×63+63=2363，小于 4096；偏移为完整 9 位。
- RESADD 不校验 packet 参数索引，仍校验身份及有效 h/oc；命令阶段 SCALE/LUT 预加载不变。
- 检查完成前不产生该 packet 的参数/LUT 请求、commit 或饱和计数更新。错误 packet 不清除以前已提交的计数。
- 握手后所有检查依赖冻结的 packet_q/cmd_q；新级 async reset 清零，flush 通过 FSM 使 token 失效，原响应 drain 保持。

代码入口：[基础/索引组合逻辑](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:332)、[四个检查状态](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:873)、[新增测试](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_packet_check_tb.sv:5)、[回归注册](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py:167)。

## 3. 功能与周期证据

候选 9 个测试全部 PASS：output_math、postop_lane、shared_postop、postop_pipeline、postop_rne、postop_resadd、postop_packet_check、execute_fabric、kws_full69_e2e。

| 测试 | 结果 |
|---|---|
| packet-check | 4,406 cases：1,450 成功、2,948 预期错误、4 flush、4 reset |
| packet 错误类型 | identity=81、metadata=2,189、index=678；错误不是测试失败 |
| 边界与副作用 | 2,784 个按低 11 位回绕但必须拒绝的 lane；280 空 mask、3,723 稀疏 mask；3 类错误均保留已提交饱和计数 |
| 逐级检查 | E1/E2/E3 检查次数 4,402 / 4,400 / 4,398；差异来自精确取消，正常完成用例断言每级恰好一次 |
| 协议检查 | 2,800 参数请求与 2,800 响应守恒；11,609 次输入/响应污染；请求和输出背压均有覆盖 |
| pipeline TB | 85 jobs、56 packets、9 预期错误、25 aborted；14 状态 flush、7 状态 reset、4 drain 场景 |
| RNE | 1,951 packets、7,770 有效向量；原 NUM/PREP/ROUND 数值逐级检查保留 |
| RESADD | 1,035 cases，591 正常、444 预期错误；12,420 乘积、12,420 对齐值、4,140 前缀和 4,140 numerator 比对 |
| full69 | 19 checks、418,588 A8、16,667 Macro compute 全部通过 |

packet-check golden 使用整数除法计算 group，独立求完整索引，不调用 DUT helper、不强制 DUT 状态/数据。Hout/h 扫描全部 64×64 编码组合；Cout/base/mask 轮换，不声称所有字段的完整笛卡尔积。覆盖非系统合法但接口可表达的边界编码，例如 Hout=0 和 Cout=63。非法 packet 通过真实接口注入，验证拒绝前没有 packet 访存。精确取消后立即改变 profile/base/geometry 重放；另验证错误、正常输出背压和 last_elem 所有权。

相同更新后的 pipeline TB 在冻结的 5S 参考 RTL 上，通过 STAGE5S_REFERENCE 对照运行：69 jobs、48 packets、9 错误、17 aborted、10 状态 flush、3 reset、4 drain，全部通过。

| Profile | cmd→ACC ready（5S/5T） | packet→首结果（5S/5T） | cmd→首结果（5S/5T） | PARAM/LUT 请求 |
|---|---:|---:|---:|---:|
| AFFINE / SSN / SCALE | 1 / 1 | 14 / 18 | 16 / 20 | 4 / 0 |
| RESADD2 | 7 / 7 | 9 / 13 | 17 / 21 | 2 / 0 |
| RESADD3 | 9 / 9 | 9 / 13 | 19 / 23 | 3 / 0 |
| SiLU | 3 / 3 | 22 / 26 | 26 / 30 | 5 / 4 |

固定参数服务/无输出背压的公开 posedge 采样指标。普通非空 packet 从最后参数响应到数学结果仍为 6 拍；空 packet 没有参数响应，其 packet→结果为 10 拍。新增检查错误的最早公开采样为 E5。更新 [RNE 空包延迟断言](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_rne_tb.sv:195) 没有放宽数值检查。

full69 TB 结束时间：24,784,185 ns → 26,684,745 ns，增加 1,900,560 ns，即 190,056 个 10 ns 周期（7.6684%）。包含加载、检查和完成应答，不是纯推理或 ASIC 性能；本模块仍串行拥有 packet，服务间隔也有代价。

另运行 STA runner/analyzer 30 个 Python 单元测试：29 通过，1 个 Windows symlink 能力测试跳过。

## 4. STA 条件与结果

保持 Vivado/XSim 2021.1；STA 为 xc7a100tcsg324-1、OOC post-synthesis、flatten rebuilt、单线程、10 ns。输入 max/min=2/0.2 ns，输出 max/min=2/−0.2 ns，setup/hold uncertainty=0.2/0.1 ns。[XDC](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc) 未修改。不做板级实现或 ASIC 集成，不宣称 post-route/ASIC signoff。

| 指标 | 5S | 5T |
|---|---:|---:|
| 全局 WNS / ns | −8.128 | −4.547 |
| 寄存器间 WNS / ns | −6.803 | −4.547 |
| TNS / ns | −696.942 | −635.273 |
| setup 违例端点 / 总端点 | 204 / 13,358 | 196 / 13,574 |
| WHS / ns | −0.197 | −0.197 |
| THS / ns | −204.087 | −204.627 |
| hold 违例端点 / 总端点 | 1,088 / 13,358 | 1,091 / 13,574 |
| Slice LUT | 9,147 | 9,262 |
| FF | 4,390 | 4,462 |
| DSP / BRAM | 56 / 0 | 56 / 0 |
| latch / blackbox | 0 / 0 | 0 / 0 |

Slice LUT 不是 LUT primitive 总数：后者为 10,842。本报告比较 mapped site utilization，避免混用口径；也不把 FPGA 资源数量解释为 ASIC 面积。

| 本轮边界 | 最差 setup / ns | 最差 hold / ns |
|---|---:|---:|
| lane base 捕获 D/CE | +6.108 | +0.330 |
| SSN group 捕获 D/CE | +4.464 | +0.361 |
| offset 捕获 D/CE | +5.936 | +0.342 |
| identity/height/channel 错误捕获 D/CE | +6.655 | +0.240 |
| index 错误捕获 D/CE | +5.314 | +0.335 |
| 检查标志 → state D | +5.980 | +0.690 |
| 检查标志 → error D/CE | +5.720 | +0.376 |

原 packet_q 输入捕获组 setup=+6.076 ns，但 hold=−0.197 ns，示例为 acc_i.descriptor_index→packet_q 的直接输入路径。全体 control/error 组仍各有 −0.174 ns hold；**“新检查级正裕量”不等于整个 packet 输入/控制 hold 收敛**。总体 hold 违例数还增加 3 个。

[STA 脚本](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl:145) 增加 6 个捕获组（含既有 packet_q）并保留所有原有报告。[检查分发补充报告](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl:365) 按 4 个标志寄存器 family 限定起点，分别报告 state/error 的 D 和 CE；不是约束例外，也不替代不限定起点的原报告。

state 的 CE 不受这些 packet 合法性标志驱动，工具明确报告 no_flag_origin_path；保留警告和空集合语义，不将不存在的路径记为 PASS。state CE 的不限定起点 setup/hold 分别为 +3.692/+0.452 ns。Tcl store 权限、OOC HD.CLK_SRC 和零 RAM/latch/blackbox 查询等警告均保留，未改环境或放宽约束。

剩余全局最差路径：`packet_q.lane_data[0][1] → num_error_q[0]/D`，−4.547 ns、14.307 ns 数据路径、24 级逻辑（17×CARRY4、2×DSP48E1 等）。NUM 数据最差仍 −3.943 ns。它们属于普通 numerator 算术；本轮未继续修改。

## 5. 复现、发布与边界

隔离目录 `build/abi2-postop-packet-stage5t-20260912/`；EDA 顺序、低优先级运行，候选/参考各自独立目录。STA 只运行一次且成功。所有选中的 compile/elaborate/sim 都保存命令、退出码、超时和前后输入哈希。

- [选定的 9 个候选测试与 1 个参考测试](E:/24212020150/intern/achieve_memory/build/abi2-postop-packet-stage5t-20260912/selected-runs.json)
- [发布后审计](E:/24212020150/intern/achieve_memory/build/abi2-postop-packet-stage5t-20260912/published-audit.json)：PASS；891 项测试输入、27 项 STA 输入、111 项原始输入检查，7 个发布文件 SHA256 见该文件。
- [STA 自动分析](E:/24212020150/intern/achieve_memory/build/abi2-postop-packet-stage5t-20260912/sta-final/analysis.json)：执行完成、快照完整、覆盖检查有效，timing_assessment=post_synth_timing_violated，signoff=false。
- [STA 分组复核](E:/24212020150/intern/achieve_memory/build/abi2-postop-packet-stage5t-20260912/sta-final-review.json)：846 项指标、25 个捕获组、33 个 family、164 份裕量报告比较，以及 RESADD/packet 补充起点检查通过。

5S full69 基线的 135 项工具输入哈希、5S STA 的 27 项快照哈希均与本轮 reference 核对一致；fixture manifest 保持 098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22。

只同步 shared_postop RTL、STA Tcl、回归注册、三个已有 post-op TB 的阶段/延迟检查和新增 packet-check TB。没有改 NFU、UVM、100 条语音测试、AXI、数值 ABI 或 XDC；未运行全量 RTL suite、100-audio、AXI 顶层完整任务、形式等价或布局布线。未执行 Git commit/push。工作停在阶段 5T，后续普通 numerator 优化需单独评估。
