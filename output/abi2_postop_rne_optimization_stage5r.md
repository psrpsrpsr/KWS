# ABI2 shared post-op：RNE／裁剪优化阶段 5R

日期：2026-09-12。基线为已发布阶段 5A，本轮按新的关键路径优先处理 RNE，未继续改动 numerator 乘加。

## 结论

本阶段已经实现、完成定向测试和同条件 STA，并将通过验证的同一版本同步至主工作树。**RNE、ROUND、CLIP 捕获组的 setup 与 hold 均为正；整个 post-op 模块仍有 setup/hold 违例，不能宣称 100 MHz 时序闭合。**

7 项候选 RTL 测试通过；另用更新后的同一 pipeline TB 在 5A RTL 上对照通过。full69 的 418,588 个 A8 值逐值一致。整段 TB 仿真时间相对 5A 增加 1.231%，不是纯推理延迟。

本轮没有改动 NFU、AXI、UVM、100 条语音测试目录、宏模型、fixture 或约束；没有运行完整 RTL suite、100 条语音、AXI 顶层完整任务或 ASIC 集成工作。未提交或推送 Git。

按 `verilog-pipeline-design` 与 `rtl-timing-optimization` 的方法，在切流水时显式处理 signedness、采样边沿、数据/错误对齐，并用裁剪前 64-bit 对照及逐捕获组 D/CE setup/hold 验证收益。Vivado/XSim 与 XDC 策略用于保持工具版本、冻结输入及约束一致；FPGA OOC 仅用于 RTL 结构初筛。

## 1. 实际修改

| 文件 | 修改内容 |
|---|---|
| [abi2_shared_postop.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:518) | 替换原 signed RNE 算法；增加 PREP、ROUND 捕获，保留 CLIP、APPLY |
| [abi2_postop_pipeline_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_pipeline_tb.sv) | 支持 5R/5A/原始版本延迟模式，增加状态 17/18 的精确 flush/replay |
| [abi2_postop_rne_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_rne_tb.sv) | 新增高密度 RNE 数值和协议测试，通过实际命令/参数驱动 DUT |
| [run_abi2_rtl_regression.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py:157) | 仅注册新增 RNE TB，保留此前测试与修改 |
| [check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl:132) | 在 5A 的 11 个捕获组上增加 4 个 RNE 组，保留严格 D/CE/other 与 setup/hold 检查 |

原 numerator 的 33/65-bit guard、RESADD 的 128-bit 对齐及 graph-order 前缀溢出检查、RESADD CFG、参数读取协议均未改变。独立 RTL diff 审查确认本轮 post-op 修改为 +82/−36 行。

### 舍入算法

原算法：取绝对值 → 右移 → 余数减法 → 判断半值 → 加一 → 恢复符号。

新算法对 s>0 使用：

```text
q = floor(x / 2^s) = $signed(x) >>> s
guard = x[s-1]
sticky = OR(x[s-2:0])；s=1 时为 0
increment = guard && (sticky || q[0])
RNE(x,s) = q + increment
```

二补码低 s 位恰为非负余数 r，满足 x=q·2^s+r、0≤r<2^s，因此该规则对正负数均为 nearest-even。负数无需恢复符号，例如 −3/2→−2、−5/2→−2、−1/2→0。

实现要点：

- s=0 时 q=x、increment=0，不求 s−1 索引。
- sticky 使用 `64'hffff_ffff_ffff_ffff >> (7'd65 - {1'b0, shift})` 掩码。移位距离保留 7 bit：s=1 时右移 64 得零，s=63 时得到低 62 位掩码。
- lane 数据显式转 signed64 再算术右移；ROUND 使用 `64'sd1/0`，不把 signed 一位的 1（即 −1）作为加数。
- s≥1 的 q+increment 不会新增 signed64 溢出；s=0 的 INT64_MIN/MAX 原样保留。舍入只执行一次，然后才 ReLU 和 A8 裁剪。

### 流水和事务语义

以最后一条 lane 参数响应（RESADD/空 mask 则以 packet 接收）为 E0：

| 边沿 | 阶段 | 本拍捕获内容 |
|---|---|---|
| E1 | NUM，状态 6 | 原 numerator、shift、逐 lane error |
| E2 | RNE_PREP，状态 17 | floor quotient、increment、逐 lane error |
| E3 | RNE_ROUND，状态 18 | signed64(q+increment)、逐 lane error |
| E4 | CLIP，状态 15 | ReLU 后 A8、饱和增量、聚合 error |
| E5 | APPLY，状态 16 | 整包提交或拒绝；必要时开始 LUT |
| E6 | 外部采样 | 最早公开输出握手，或首 LUT 请求握手 |

保留 5A 的全部状态编码，追加 17/18；仍是单 packet 在途的多周期处理，不是每拍接收一个 packet。cmd/packet 上下文在所有阶段保持；error 经 PREP/ROUND 延拍，候选捕获不被本拍算术错误门控。APPLY 仍原子抑制错误 packet，成功时只累计一次饱和计数，且先计数再 LUT，LUT 失败不回滚。

新状态 flush 走原内部取消规则；已有 PARAM/LUT outstanding-response 排空未变。取消后重新执行 NUM/PREP/ROUND，全 lane 覆盖新数据，不依赖 flush 清空宽数据寄存器。

## 2. 功能验证

Vivado/XSim 2021.1，xvlog SystemVerilog、xelab、xsim 在独立工作目录串行运行。记录每阶段命令、退出码、超时、输入前后 SHA 和日志。所有下列测试均 PASS。

| 候选测试 | 结果 |
|---|---|
| abi2_output_math_tb | 16 checks |
| abi2_postop_lane_tb | 13 checks |
| abi2_shared_postop_tb | 10 checks |
| abi2_execute_fabric_tb | PASS |
| abi2_kws_full69_e2e_tb | 19 checks，418,588 个 A8 值一致，16,667 次 Macro compute |
| abi2_postop_pipeline_tb | 56 jobs，41 packets，8 个预期错误，11 个取消场景；7 个状态 flush、4 个响应排空场景 |
| abi2_postop_rne_tb | 1,951 packets，7,770 个有效数值向量，其中 4,096 个随机向量 |

RNE TB 对每个 shift=0…63 都发送 64 个完整 signed64 随机数，另覆盖 INT64_MIN/MAX 及相邻值、正负奇偶 quotient 的 exact/half−1/tie/half+1、ReLU/A8 边界、全部 16 种 lane mask。超出 INT64 的 198 个定向构造值被明确排除，不计为已测试向量。

数据通过实际 SSN 命令及参数响应进入 DUT：multiplier=0、offset=目标 numerator，不 force/deposit 算术、状态或错误信号。独立 signed128 参考模型使用符号幅值除法/余数；floor 商使用另一套 signed 除法/负余数修正算法。

在真实采样边沿检查：

- NUM numerator、PREP quotient/increment、ROUND 裁剪前 signed64，各 **7,804 次物理 lane 检查**；包含 inactive lane 的零值检查。
- 每个 packet 三个观察阶段各访问一次；避免检查未执行却计为通过。
- 4,333 个裁剪前超出 A8 范围的数值仍被完整比较，防止 A8 饱和掩盖错误。
- 每包公开 E0→首次输出采样严格为 6 拍，共 1,951 次断言；交易守恒、随机参数背压/响应延迟、输出背压及 7,770 次响应后数据污染通过。
- 数值覆盖统计：exact 1,508、tie 1,304、低于半值 2,421、高于半值 2,537。

更新后的 pipeline TB 还在冻结 5A RTL 上以 `STAGE5A_REFERENCE` 通过：52 jobs、39 packets、8 errors、5 个状态 flush、4 个 drain。它只跳过 5A 不存在的状态 17/18 及两次对应重放；数值 golden、协议检查没有放宽。`REFERENCE_MODE` 兼容最初版本的两拍预期，本轮未重新运行该更早版本。

### 固定无背压延迟对照

以下是同一 pipeline TB 的公开握手周期，含固定 PARAM/LUT 服务，不是单独算术延迟。

| Profile | cmd→ACC ready，5A/5R | packet→result，5A/5R | cmd→result，5A/5R | PARAM/LUT 请求数（两版一致） |
|---|---:|---:|---:|---:|
| AFFINE | 1/1 | 12/14 | 14/16 | 4/0 |
| SSN | 1/1 | 12/14 | 14/16 | 4/0 |
| SCALE | 1/1 | 12/14 | 14/16 | 4/0 |
| RESADD2 | 7/7 | 4/6 | 12/14 | 2/0 |
| RESADD3 | 9/9 | 4/6 | 14/16 | 3/0 |
| SiLU | 3/3 | 20/22 | 24/26 | 5/4 |

相对 5A 每包增加 2 拍，RESADD 配置准备不再额外增加。full69 的仿真结束时刻为 **24,667,705 ns**，5A 为 **24,367,755 ns**：增加 299,950 ns，即 29,995 个 10 ns 周期，**1.23093%**。这里包含加载、结果检查和完成应答，不是纯 job 推理时间；也不能将每包增加两拍直接累加为端到端时间，因为存在与上游工作的重叠。

5A full69 基线三个工具阶段各 45 项记录输入，均与本轮 reference 一致，包括 RTL、TB、runner、宏模型、fixture；其成功结果可复用作本轮对照。fixture manifest SHA 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`。

## 3. 同条件 STA 与资源

基线：[5A 最终分析](E:/24212020150/intern/achieve_memory/build/abi2-postop-stage5a-20260911/sta-final/analysis.json)。本轮：[5R 最终分析](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/sta-final/analysis.json)。

均为 Vivado 2021.1、xc7a100tcsg324-1、单线程、OOC post-synthesis、flatten rebuilt、10 ns 时钟。input max/min=2/0.2 ns、output max/min=2/−0.2 ns、setup/hold uncertainty=0.2/0.1 ns。未添加 MCP/false path；冻结 [XDC](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc) SHA 相同：`970813e0dabc74312e9fbfb4e104e7484571e3307c685a144477c588fb305090`。

| 指标 | 5A | 5R |
|---|---:|---:|
| WNS（ns） | −13.686 | −8.778 |
| TNS（ns） | −1410.704 | −832.398 |
| setup 违例/总端点 | 298/5138 | 255/6542 |
| WHS（ns） | −0.197 | −0.197 |
| THS（ns） | −198.051 | −195.304 |
| hold 违例/总端点 | 1058/5138 | 1043/6542 |
| Slice LUT | 10,992 | 7,770（−3,222，−29.31%） |
| FF | 1,650 | 2,118（+468，+28.36%） |
| DSP / BRAM | 56 / 0 | 56 / 0 |
| latch / blackbox | 0 / 0 | 0 / 0 |

LUT 为 utilization 的 Slice LUT，不能混用 primitive LUT（本轮 8,549），更不是 ASIC 面积。删除宽位取负、余数减法及符号恢复链与组合资源减少相符，但未对所有门级变化逐项归因；新增寄存器造成 FF 增加。DSP 不变，本轮没有修改乘法实现。

### RNE/CLIP 定向捕获结果

表中 setup 为 D pin；hold 为该组 D/CE 合集中的最差值。所有这些组的 CE setup 也为正。

| 数据捕获 | D setup slack（ns） | 数据延迟 / 逻辑级数 | 组最差 hold（ns） |
|---|---:|---|---:|
| numerator→quotient | +6.080 | 3.680 ns / 4 LUT 级 | +0.213 |
| shift→increment | +4.921 | 4.839 ns / 6 LUT 级 | +0.175 |
| quotient→rounded | +5.847 | 3.945 ns / 16 CARRY4 | +0.203 |
| prep_error→round_error | +8.684 | 0.812 ns / 0 级 | +0.175 |
| fuse_relu→result data | +5.653 | 4.107 ns / 10 级，8 CARRY4 | +0.349 |
| fuse_relu→saturation delta | +4.494 | 5.266 ns / 12 级，8 CARRY4 | +0.156 |

round-error 组含 CE 时的最差 setup 为 +6.793 ns（flush→CE），不是表中的数据路径 +8.684 ns。原先 NUM→舍入→计数捕获的 −13.686 ns 长路径已由真实寄存边界切开。

### 剩余重点

1. **RESADD numerator／前缀溢出**：`scale_record_q[0][16] → num_error_q[0]/D`，WNS **−8.778 ns**；18.538 ns、39 级、28 CARRY4 + 2 DSP，logic/route=12.602/5.936 ns。
2. **packet 检查控制**：`acc_i[h][0] → error.detail CE / state D`，−7.297 / −7.145 ns，仍是未切断的独立检查路径。
3. RESADD numerator 数据：同一 scale 起点到 `num_candidate_q[0][63]/D` 为 −5.148 ns，14.908 ns、20 级、11 CARRY4 + 2 DSP。
4. 全局 hold 仍为 `cmd_i.cout[0] → cmd_q.cout[0]/D`，−0.197 ns。

本轮只完成 RNE 阶段并汇报，不继续修改以上路径。下一轮应优先研究 RESADD 的乘积/对齐/前缀检查切分，仍必须保留中间前缀溢出语义，不能直接重排为只看最终和的加法树。

### 报告链核对

最终 execution_status=completed、snapshot_valid=true、coverage_valid=true；timing_assessment=`post_synth_timing_violated`、signoff_claimed=false。独立审查确认 480 个指标键唯一，15 组捕获清单、21 个寄存器族匹配项及 90 份 all/D/CE setup/hold 报告一致。other=0 明确记录为不存在，未把空组当作通过。

保留 Common 17-741 的 Tcl store 权限告警和 Timing 38-242 的 OOC HD.CLK_SRC 提示，没有修改系统权限或工具环境。本报告不是布局布线后或 ASIC STA 签核。

## 4. 证据、发布与复现

全部运行保留在 [隔离根目录](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912)。显式测试目录清单见 [selected-runs.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/selected-runs.json)，没有自动挑选目录中最新 PASS 来代替版本核对。

- [RNE 最终日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/candidate/build/abi2-rtl-regression-29d2e5882804410087965e0673cda67d/abi2_postop_rne_tb/xsim.output.log)。
- [pipeline/flush 最终日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/candidate/build/abi2-rtl-regression-29d2e5882804410087965e0673cda67d/abi2_postop_pipeline_tb/xsim.output.log)。
- [5A 对照日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/reference/build/abi2-rtl-regression-52285c5892f747b9870da2768faa1f50/abi2_postop_pipeline_tb/xsim.output.log)。
- [full69 最终日志](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/candidate/build/abi2-rtl-regression-26479b1524f64bb691540ee750d811d4/abi2_kws_full69_e2e_tb/xsim.output.log)。
- [STA 最差路径](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/sta-final/reports/postop/setup_paths.rpt)、[综合资源](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/sta-final/reports/postop/utilization.rpt)。

发布前后 [audit_stage5r.py](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/audit_stage5r.py) 均 PASS。最终 [published-audit.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/published-audit.json) 检查了 723 项测试输入 SHA、27 项 STA 输入以及 109 项原始文件；主树已发布输入与所测试候选一致，不相关源文件与起始版本一致。

| 发布文件 | SHA256 |
|---|---|
| abi2_shared_postop.sv | `1ba1526d89a2e80c0b8a218072e8d6b9fe82cceb9c7ac5e24f8f2caffd05a3fb` |
| check_abi2_sta.tcl | `914022fbae7a30475b95e5322c09fca4ddb26aa22e54769a0e84b57b6f6733bf` |
| run_abi2_rtl_regression.py | `e2438afe363fe429fe7b8e9b91a582d60e8f6c5c7a9d30fc01dde9cc662b868b` |
| abi2_postop_pipeline_tb.sv | `598fe72d0569cb1695c2d74e09d9af1a274e4397cc48f3c266c736a8aa064e44` |
| abi2_postop_rne_tb.sv | `4127d8058b01db7abd7e9b73263120a2c3b7c4ca520576b63d9a49640658c37d` |

复现入口为 [verify_stage5r.py](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/verify_stage5r.py)（隔离 candidate/reference、每阶段日志和哈希）或主树 regression runner。新 RNE TB 针对新增寄存器，只在 5R 上运行；5A 对照仅跑 pipeline TB。

STA 用 [run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py) 的 `--tops postop --period-ns 10 --threads 1`，配合新的唯一 `--run-dir`，然后使用 [analyze_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/analyze_abi2_sta.py) 分析。不得覆盖本轮冻结结果；完整 Vivado 命令保存在 [summary.json](E:/24212020150/intern/achieve_memory/build/abi2-postop-rne-stage5r-20260912/sta-final/summary.json)。
