# ABI2 shared post-op：RESADD 流水化（阶段 5S）

日期：2026-09-12。状态：代码已同步回主工作区；定向功能测试通过；10 ns OOC 综合后 STA 完成，但模块整体仍有 setup/hold 违例。

## 1. 修改内容

在 5R 基础上，将 RESADD2/3 原有 numerator 长组合路径拆成：

`MUL_CAPTURE → ALIGN_CAPTURE → PREFIX_CAPTURE → NUM_CAPTURE → 原有 RNE/CLIP/APPLY`

- MUL：A8 × signed32，保存完整 signed40 乘积。
- ALIGN：先符号扩展到 signed128，再按已缓存的 branch delta 左移。
- PREFIX：保存 `term0 + term1`；同时保存 term0 或该前缀超出 signed64 的错误。
- NUM：RESADD3 加入 term2，RESADD2 直接使用前缀；合并此前错误和最终范围检查，再进入原有后处理。
- 保留图定义的加法顺序：前缀曾溢出，即使后续项抵消也报错；单独的 term1/2 超出 signed64 不直接判错。
- 无效 lane、未使用的第三分支置零；不压缩 128 位中间值，不重排加法。
- 新级的数据和错误同步寄存；错误控制提交，不阻止当拍候选数据捕获。保留错误包原子性和此前已提交的饱和计数。
- 新寄存器异步复位清零；flush 使状态失效，沿用原有未完成参数/LUT 响应的 drain 行为。

本轮采用独立中间寄存器组，不做跨阶段存储复用。因此面积代价明显，不能将本轮描述为面积优化。

依据 verilog-pipeline-design 策略对齐数据、错误和事务有效性；依据 rtl-timing-optimization 策略保留真实单周期边界，并用分组 STA 与位精确回归验证。未添加 MCP 或 false-path 掩盖违例。

## 2. 文件入口

- [RTL：乘法、对齐、前缀和最终 numerator](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:486)
- [RTL：新增捕获状态](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_shared_postop.sv:926)
- [新增 RESADD 定向测试](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_resadd_tb.sv:7)
- [流水线、取消和复位测试](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_postop_pipeline_tb.sv)
- [回归入口注册](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py:162)
- [STA 脚本：RESADD 最终边界补充报告](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl:294)
- [未修改的 10 ns XDC](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc)

## 3. 功能验证

候选版本 8 个测试全部 PASS：output_math、postop_lane、shared_postop、postop_pipeline、postop_rne、postop_resadd、execute_fabric、kws_full69_e2e。另用相同更新后的 pipeline TB 对 5R 参考 RTL 执行对照，PASS。

| 测试 | 实测结果 |
|---|---|
| 新 RESADD 测试 | 1,035 cases；591 正常、444 预期错误，全部符合 golden |
| 内部逐级比对 | 12,420 个乘积、12,420 个对齐值、4,140 个前缀、4,140 个 numerator |
| pipeline | 69 jobs、48 packets、9 预期错误、17 aborted；10 个状态精确 flush、3 个新级 reset、4 个 drain 场景 |
| 既有 RNE 测试 | 1,951 packets、7,770 有效 lane 向量；普通路径延迟仍为 6 拍 |
| full69 | 19 项检查通过；418,588 个 A8 输出逐项一致；16,667 次 Macro compute |

RESADD golden 独立使用 signed128 运算和数值上下界检查，不调用 DUT 范围判断函数；通过真实握手加载参数，不强制 DUT 数据或状态。覆盖 delta 0–63、正负边界、RNE ties、前缀溢出后抵消、合法超宽后续项、空/稀疏 mask、输入污染和背压。逐级检查有次数断言，防止未访问状态导致空通过。

### 延迟影响

以下为固定测试场景；参数/LUT 等待已包含在相应结果中。

| Profile | cmd→ACC ready（5R/5S） | packet→首结果（5R/5S） | cmd→首结果（5R/5S） | PARAM/LUT 请求 |
|---|---:|---:|---:|---:|
| AFFINE / SSN / SCALE | 1 / 1 | 14 / 14 | 16 / 16 | 4 / 0 |
| RESADD2 | 7 / 7 | 6 / 9 | 14 / 17 | 2 / 0 |
| RESADD3 | 9 / 9 | 6 / 9 | 16 / 19 | 3 / 0 |
| SiLU | 3 / 3 | 22 / 22 | 26 / 26 | 5 / 4 |

RESADD packet 流水增加 3 拍，其余 profile 不变。full69 TB 的结束时间从 24,667,705 ns 增至 24,784,185 ns：增加 116,480 ns，即 11,648 个 10 ns 周期，约 **0.472%**。这是包含加载、检查和应答的 TB 总时间，不是纯推理延迟或 ASIC 性能数字。

## 4. 同条件 STA 与资源

Vivado 2021.1、xc7a100tcsg324-1、OOC post-synthesis、flatten rebuilt、单线程、10 ns 时钟。XDC 与 5R 完全一致：输入 max/min=2/0.2 ns，输出 max/min=2/−0.2 ns，setup/hold uncertainty=0.2/0.1 ns。不是布局布线后 STA，也不是 ASIC signoff。

| 指标 | 5R | 5S |
|---|---:|---:|
| 全局 WNS（ns） | −8.778 | −8.128 |
| 寄存器间 WNS（ns） | −8.778 | −6.803 |
| TNS（ns） | −832.398 | −696.942 |
| setup 违例端点 / 总端点 | 255 / 6,542 | 204 / 13,358 |
| WHS（ns） | −0.197 | −0.197 |
| THS（ns） | −195.304 | −204.087 |
| hold 违例端点 / 总端点 | 1,043 / 6,542 | 1,088 / 13,358 |
| Slice LUT | 7,770 | 9,147（+1,377） |
| FF | 2,118 | 4,390（+2,272） |
| DSP / BRAM | 56 / 0 | 56 / 0 |
| latch / blackbox | 0 / 0 | 0 / 0 |

新增宽寄存器和组合逻辑使 LUT、FF 上升；整体 WNS 改善仅 0.650 ns，hold 总负裕量及违例数量变差。本轮结果是用资源和少量延迟换取 RESADD 算术路径拆分，不代表整体时序收敛。FPGA LUT/FF 也不能直接作为 ASIC 面积。

### 本轮目标路径

| 捕获边界 | setup 最差裕量（ns） | hold 最差裕量（ns） |
|---|---:|---:|
| RESADD product | +1.797 | +0.205 |
| RESADD alignment | +5.936 | +0.193 |
| RESADD prefix data | +3.849 | +0.227 |
| RESADD prefix error | +2.055 | +0.372 |
| RESADD 寄存器 → NUM 数据 D | +4.788 | +0.506 |
| RESADD 寄存器 → NUM 错误 D | +1.769 | +0.305 |

前四组覆盖各捕获寄存器 D/CE。最后两项是限定 RESADD prefix、term、prefix-error 寄存器起点的补充路径报告；不能据此声称共享 NUM 的所有输入均为正裕量。原有不限定起点的 NUM D/CE 报告继续保留。

共享 NUM 数据和 metadata 捕获组仍分别为 −3.943 ns、−4.547 ns；最差来源是普通（非 RESADD）packet lane_data 算术。全局最差路径已转移为 `acc_i[h][0] → state_q_reg[1]/D`，WNS −8.128 ns、数据路径 16.861 ns、25 级逻辑；寄存器间最差为 `cmd_q.descriptor.hout[0] → state_q_reg[1]/D`，−6.803 ns。packet 检查控制是后续重点，本轮未继续修改。

## 5. 可追溯证据与边界

隔离目录：`build/abi2-postop-resadd-stage5s-20260912/`。先在 candidate 完成测试和 STA，再通过 apply_patch 同步经过测试的文件；发布后重新核对哈希。

- [测试运行清单](E:/24212020150/intern/achieve_memory/build/abi2-postop-resadd-stage5s-20260912/selected-runs.json)：8 个候选测试和 1 个参考测试的唯一运行目录。
- [发布后一致性审计](E:/24212020150/intern/achieve_memory/build/abi2-postop-resadd-stage5s-20260912/published-audit.json)：PASS；807 项测试输入哈希、27 项 STA 输入哈希、110 项原始输入检查。
- [最终 STA 自动分析](E:/24212020150/intern/achieve_memory/build/abi2-postop-resadd-stage5s-20260912/sta-checked/analysis.json)：执行完成、快照有效、覆盖检查有效；timing_assessment 仍为 post_synth_timing_violated，signoff=false。
- [最终 STA 分组复核](E:/24212020150/intern/achieve_memory/build/abi2-postop-resadd-stage5s-20260912/sta-checked-review.json)：617 项指标、19 个捕获组、25 个 family、118 份裕量报告比较，以及 3 个 RESADD 起点 family 检查通过。

第一轮 STA（sta-final）已成功；为避免共享 NUM 最差路径掩盖 RESADD 最后一段，补充 FROM/TO 报告后重新完整运行 STA（sta-checked）。两轮 RTL 一致，最终发布的是第二轮已验证的报告脚本。保留 Tcl store 权限和 OOC HD.CLK_SRC 等环境/物理约束警告，没有通过改动环境或时序例外消除它们。

发布的 5 个文件 SHA256：

```text
rtl/v1/abi2/abi2_shared_postop.sv       4afd162d37c350c3d7ecda7c9624464a0c623cf6faf925e539898eb818d73604
scripts/check_abi2_sta.tcl             4d8d6419a985fb83a84c0ed01ec99e40f917b997b0e04675125c7ad8a4beaa51
scripts/run_abi2_rtl_regression.py     ce9cbb990d0356fdc7c9cc53aaf1b052f646ddbc40a74de7be2aa157ac098fce
tb/v1/unit/abi2_postop_pipeline_tb.sv  54727e0dcea49750da2c7ba9d69572bd2c70420297e92017026dc17a179ab013
tb/v1/unit/abi2_postop_resadd_tb.sv     f5c60d6b19294a1387d4a1d84fbc461cebfe36ab1648a21789fd7a6a6dc2e783
```

本轮没有修改 UVM、100 条语音、AXI RTL/测试及 NFU 实现；没有运行全量 RTL suite、100-audio 或 AXI 顶层完整任务。未执行 Git commit/push。工作停在阶段 5S，待评估本轮资源代价后再推进 packet 检查或普通 numerator 路径。
