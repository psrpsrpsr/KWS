# ABI2 NFU 结构优化 2B：地址递推与下一项预计算

日期：2026-09-10。状态：2B 已更新主工作区；五项功能回归、补充故障测试、2A 对照、综合/STA 和发布哈希核验全部完成。整体 NFU 时序尚未收敛。

## 结论与范围

按 `rtl-timing-optimization` 的关键路径证据及 `verilog-pipeline-design` 的逐拍、握手原则推进 2B。每个输出元素的首次地址初始化仍保留 COORD / PRODUCT / SUM 三个寄存器切口；同一输出内后续 DW tap、AVG/GAP reduction、RESADD branch 改用递推或已准备地址。没有添加 MCP、false path 或放宽时钟。

相同完整 69 层测试台的总仿真时间：26,750,145 ns（2A）→ 22,598,175 ns（2B），减少 4,151,970 ns / 415,197 个 10 ns 周期，即 **15.52%**。恢复了约 59.19% 的 2A 相对阶段 1 增加的测试台周期；相对阶段 1 的 19,734,935 ns 仍增加约 14.51%。这里包含初始化和完成确认，不是 inference-only latency、Fmax 或实际 ASIC 执行时间。

SPAD 地址输出、缓存使能及新增地址递推寄存器端点集合均为正 setup slack；全 NFU 最差仍是 SSN 参数索引输出的 -5.460 ns。MAC 溢出到迭代/完成控制仍有违例，不能声称 NFU 已整体收敛。

## RTL 的具体修改

实现文件：[abi2_nfu_engine.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_nfu_engine.sv)。

以下 `Gsrc = ceil(Cin/4)`、`Gdst = ceil(Cout/4)`。

1. `ST_VALIDATE` 捕获 `dw_h_step_q = dilation × Gsrc`、`dw_w_step_q = dilation × Hin × Gsrc`。`Hin × Gsrc` 已在上一 CMD_COUNTS 状态寄存，未增加串联乘法组合长链。
2. 每个输出的首次 PRODUCT 保存首列 W 坐标与其地址乘积。DW 后续同一 kernel 行只加 dilation 和 W 步长；kernel 换行时 H 项加 H 步长，W 项重装首列，不做 kernel-width 乘法或反向减法。
3. DW 每个后继 tap 的权重偏移加 Cin，包括被 padding 跳过的 tap；每次 SUM 仍用完整偏移检查权重窗口、跨行、cache row，并寄存 padding 和请求地址。
4. AVG/GAP 同一输出内每次后继读取的地址加 `Gsrc`，最后截低 13 位。保留源通道组与目标通道组不相等、零源步长以及直接 NFU 命令原有的地址回绕行为。
5. RESADD branch 0 使用原 broadcast/aux 地址；branch 1/2 使用独立寄存的 `src_base + position_index × Gdst + group`。该源地址不能用 destination address 替代，因为 src_base 与 dst_base 可以不同。branch 2 只需相同地址和 ACT_SRC buffer。

MAC、ACC32/33-bit overflow、SSN 参数索引和 post-op 数值算法未修改。缓存仍为单端口同步读写的 51 行结构，未重新展开为字节寄存器阵列。

### 关键修正：将地址准备与架构退役分开

初版把地址递推也放在“成功响应且未溢出”条件下。它通过功能测试，但 STA 暴露 SPAD data → MAC → overflow → AGU 寄存器 CE 的 -1.596 ns 新路径；这不是可接受的单纯周期收益。初版完整证据保留在 `sta-first/`，没有修改或删除旧报告。

最终版本将下一项地址作为内部暂存提前计算：

- DW 在 `ST_DW_NEXT` 只准备一次下一 tap 的坐标/乘积；当前 tap 的 request address、cache row/offset/cross/valid、padding 已由上一 SUM 冻结，缓存和 SPAD 继续消费当前项。
- `advance_dw_tap` 只在 padding skip 或成功响应后推进 tap 计数器并开放 SUM。无第二次递增；末 tap 不准备下一项。
- AVG/GAP 和 RESADD 在当前请求握手边沿预装下一地址/buffer；接收方采样的是边沿前的当前 payload，随后 RSP 状态令 request-valid 为低。响应仍按当前 reduction index / branch 解释，仅成功响应能开放下一请求。
- flush 或错误只丢弃内部下一项暂存，不发投机外部事务。已有外部响应仍按原 drain 协议排空；新命令/元素重新走初始化切口覆盖暂存。

因此缩短地址寄存器使能路径，没有提前更新架构累加器、输出计数或 packet，也没有增加外部 outstanding 数量。预计算不等于发出下一笔请求。

## 逐拍周期收益

第一次地址初始化与 2A 相同。后继项在无额外外部背压时：

| 边界 | 2A 的准备状态 | 2B 的准备状态 | 每个后继项节省 |
| --- | --- | --- | ---: |
| DW successful response / padding skip → 下一 tap | COORD → PRODUCT → SUM | SUM（使用已准备的递推结果） | 2 cycles |
| AVG/GAP successful response → 下一 reduction | COORD → PRODUCT → SUM | 直接进入 REQ（地址已寄存） | 3 cycles |
| RESADD successful response → 下一 branch | COORD → PRODUCT → SUM | 直接进入 REQ（地址/buffer 已寄存） | 3 cycles |

以 DW 成功响应边沿 R 为例：R 推进 tap；R+1 捕获 SUM；R+2 同步读当前 cache 首行并准备后继 tap；非跨行 R+3 锁存 W8，R+4 最早接受 SPAD 请求。跨行额外一拍。padding 连续跳过时每个后继 tap 需要 SUM / DW_NEXT 两拍。真实外部响应延迟及背压单独计算。

同一增强 AGU TB 在 2A / 2B 上的固定响应延迟对照如下。命令接受、首个 SPAD 请求、最后 packet 和首次 completion-valid 都采样于公开接口 posedge。表中周期为“命令握手 → 首次 completion-valid”；无请求及 packet 背压，memory 从请求握手到响应握手固定两拍；不包括之后人为延迟的 completion 确认。

| 场景 | 2A / cycles | 2B / cycles | 减少 |
| --- | ---: | ---: | ---: |
| DW K1 对照 | 199 | 199 | 0 |
| DW K3 VALID | 2,065 | 1,585 | 480 |
| DW K5 dilation=4，含 padding | 13,363 | 7,891 | 5,472 |
| AVG H=7 | 268 | 160 | 108 |
| GAP W=17 | 212 | 116 | 96 |
| RESADD 两分支 | 172 | 136 | 36 |
| RESADD 三分支 | 244 | 172 | 72 |

上述差值与每个后继 tap 节省 2 拍、每个后继 reduction/branch 节省 3 拍逐项吻合。K5 的首个实际 SPAD 请求提前 24 拍（85 → 61），来自首个有效 tap 前的 padding 跳过更快，不是冷启动或内存响应延迟改变。

含周期性背压的全部 251 个成功任务，沿用原 TB 统计口径的完成周期数之和为 1,215,911 → 921,966，减少约 24.17%；该 workload 不是全模型。两版成功 packet 数、padding 与跨行窗口数一致。总请求数 69,261 → 69,271 包含固定事件偏移下被取消任务的部分请求；时序变快使取消前进度不同，不要求取消任务具有相同请求前缀长度。成功任务和故障任务均分别检查事务守恒。

## 功能验证

最终 RTL 已通过原 NFU、556 场景权重缓存、AGU、execute fabric、完整 full69 五项回归。full69 为 19 checks、418,588 个逐项一致的 A8 数值、16,667 次 Macro compute；使用未修改的 sample 0 固定 fixture，并非重跑 100 条语音。

| 验证项 | 最终结果 |
| --- | --- |
| 原 NFU TB（增强确定性 completion 背压） | PASS；同一 TB 对 2A 也 PASS |
| weight-cache TB | PASS，556 场景 |
| 最终 AGU TB | PASS，251 good / 75 aborted / 8 faults |
| 最终 AGU TB 对 2A 参考 | PASS，同样 251 good / 75 aborted / 8 faults |
| execute fabric | PASS |
| full69 | PASS，418,588 个 A8 数值一致 |

最终 AGU TB 在 2B 中检查 69,271 个已接受请求、10,033 个 packet，独立参考累计 81,918 个 padding tap、10,453 个跨行窗口。

原 NFU TB 首轮仅发生 completion-stall 覆盖失败：周期变化使其所有 completion 避开原周期性 ready 阻塞相位，无数值断言失败。现改为在正常命令中确定性压低 completion-ready，并保留已有 valid/payload 稳定性及覆盖断言；不是删除检查或放宽数值期望。

增强 AGU TB 在命令启动前独立生成地址/数值参考，不读取 DUT 私有状态。除原 kernel/dilation/padding/stride、跨行、尾组、stall 和 abort/replay 覆盖外，新增源/目标地址 13-bit wrap、Cin != Cout、Cin=0 非 DW、零 reduction 维度的原直接命令行为，以及七组固定延迟逐命令周期指标。这些绕过 decoder 的兼容性测试不是推荐或合法的系统 ABI 用法。

补充的 8 个错误场景覆盖 DW、AVG、GAP、三分支 RESADD 的第二次 SPAD 响应 bounds error / missing lane。每例验证仅有 2 请求、2 响应、正确身份及 `NFU / 8'h23` 完成状态、零输出；在错误 completion 背压八拍及返回 idle 后五拍均无多余请求/packet，然后不复位重放成功。原 NFU 的第二次 reduction 溢出故障测试也保留并通过。

ABI2 RTL policy：24 个源文件通过。STA runner/analyzer Python 单测：30 项中 29 通过，1 项因 Windows symlink 能力跳过。尚未执行 formal equivalence、全部 26 项 RTL suite、FPGA place/route 或 ASIC 工艺映射。

## 同条件 STA 与资源

Vivado 2021.1、xc7a100tcsg324-1、OOC post-synthesis、10 ns、单线程；XDC 原样不变。使用 `vivado-skills` 的隔离快照和日志流程，并按 `fpga-xdc-timing` 检查实际时钟、I/O、约束覆盖和 setup/hold。

| 指标 | 2A | 2B 最终 RTL |
| --- | ---: | ---: |
| SPAD 全部 52 个地址输出最差 setup / ns | +5.341 | +5.341 |
| cache 两个使能端点最差 setup / ns | +6.135 | +5.244 |
| 全局 setup WNS / ns | -5.460 | -5.460 |
| 内部寄存器间最差 setup / ns | -1.113 | -1.117 |
| setup TNS / ns | -468.344 | -466.078 |
| setup 违例端点 | 237 | 240 |
| WHS / ns | -0.389 | -0.389 |
| THS / ns | -113.872 | -115.517 |
| hold 违例端点 | 488 | 484 |
| Slice LUT（site 口径） | 2,260 | 2,396 |
| FF | 1,029 | 1,130 |
| DSP primitive | 10 | 12 |
| RAMB36 primitive | 2 | 2 |
| latch / blackbox | 0 / 0 | 0 / 0 |

2B 用额外暂存和递推控制换取周期减少：比 2A 增加 136 个 Slice LUT、101 个 FF，FPGA DSP 映射增加 2。LUT primitive 数为 2,867，不能当成 Slice LUT 数；这些资源不是 ASIC 门面积。

最终新结构定向端点集合（包含数据与使能 pin，也可能包含首次初始化路径；不是纯反馈路径集合）：

| 集合 | 捕获 pin 数 | 最差 setup / ns |
| --- | ---: | ---: |
| 命令 setup/递推步长 | 446 | +1.930 |
| 坐标/首列/buffer/lane | 224 | +3.307 |
| 地址乘积/首列乘积 | 164 | +1.797 |
| SUM/最终地址/cache 检查/padding | 104 | +0.376 |
| 地址递推相关寄存器（与上述集合重叠） | 275 | +1.797 |
| 原架构迭代计数器 | 22 | -0.746 |

原迭代计数器仍受 MAC overflow 退役条件影响，全 NFU 也仍有 SSN 和完成控制违例；未用筛选后的正 slack 替代全局报告。持久 Tcl 同时修复了旧权重缓存名称匹配失效，最终缓存数据发射集合为 218 个 pin，而不是空集合。

递推暂存集合最差路径实际为 tap-index → 乘积计算 → `agu_weight_product_q[19]/D`，不再是 MAC → CE；原迭代控制集合最差仍为 SPAD 响应数据 → `tap_h_q[0]/D`。不能将前一个集合恢复正 slack 表述为“整个 AGU/退役控制收敛”。

[最终 STA 分析](E:/24212020150/intern/achieve_memory/build/abi2-nfu-agu-stage2b-20260910/sta-lookahead/analysis.json) 确认快照完整、覆盖检查通过，判断仍为 `post_synth_timing_violated`。所有 I/O 延迟均为临时探索预算，hold 也未修复；不构成时序签核。

未发现缺少时钟/I/O delay、未约束内部端点或组合环；保留环境级 `Common 17-741` Tcl store 写权限提示，没有修改系统权限来屏蔽它。

## 脚本、约束与复现

完整命令和解释见 [STA 使用说明](E:/24212020150/intern/achieve_memory/output/abi2_sta_usage.md)。实际入口为 [run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py)，执行 [check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl)，读取 [abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc)。本轮只扩展 Tcl 定向报告，未更改 XDC 或 Python runner/analyzer。

证据根目录：`build/abi2-nfu-agu-stage2b-20260910/`。

- 最终 RTL 五项测试：`candidate/build/abi2-rtl-regression-d9453b2f05a34f129c1ee492b5e4eff2/`。
- 在同一最终 RTL 上扩展到 8 faults 的 AGU 测试：`candidate/build/abi2-rtl-regression-d688ccf0b6b741ab89dbc17f22436f69/`。
- 相同增强 NFU/AGU TB 的 2A 对照：`reference/build/abi2-rtl-regression-584654d34b9d43e6bd66338ddfb699d1/`。
- 初版控制使能问题 STA：`sta-first/`。
- 最终提前准备地址版本 STA：`sta-lookahead/`。
- 保留原 2A 对照 RTL：`reference/`。

最终 NFU RTL SHA256：`17cdc8ee1fff72ddf543c8f143c4745136bd217bd1676e89e7a2a12bc886c3d0`。

最终 AGU TB SHA256：`cf931a82be33d3cdc6ff48ec7e52d7a05b6e0b21acc130893f1d47c177f2c825`。

最终 Tcl SHA256：`465177145693b203e0231fda679bebe480ae1c123a4ea2aaf1072a58ecc2e6db`。

发布前核对四个目标文件仍是预期的 2A 版本，未覆盖并发编辑。发布后核对五项测试的 xvlog / xelab / xsim 记录，共 375 次源文件哈希对照，以及 STA 的 27 个输入文件，全部与主树一致；full69 include 的 Macro 模型另行核对一致，SHA256 为 `99969b9f760faaef36a82cb90df625f121c8436773b42f0ba24f8e24a12ed820`。fixture manifest 保持固定 SHA256 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`。`git diff --check` 通过。

本轮实际修改主 NFU RTL、原 NFU TB、AGU TB、STA Tcl，新增本报告及 STA 使用说明；未修改回归 runner。仿真和 STA 保留完整命令、退出码、日志及对应源码证据。

本阶段没有修改 UVM、100 条语音脚本/数据/报告、AXI wrapper、post-op 或其它已有未提交工作。EDA 使用独立目录、低优先级且串行执行；未提交或推送 GitHub。

后续优先级仍是 SSN 参数索引寄存切分，其次 MAC/overflow/退役控制。后续优化须单独验证 bit-exact、job 语义和相同条件的时序/周期，不把本轮视为全核闭合。
