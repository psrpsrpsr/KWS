# ABI2 NFU 结构优化 2A：命令预计算与 AGU 流水切分

日期：2026-09-10。状态：2A 已更新主工作区，五项 RTL 回归通过，综合/STA 对比完成。2B 地址递推尚未实施；整个 NFU 时序仍未收敛。

## 本阶段结论

原 SPAD 地址输出路径从 -15.608 ns 改善到 +5.341 ns；原缓存使能路径从 -9.987 ns 改善到 +6.135 ns。补查了被综合吸收进 DSP 的乘积寄存器后，命令准备、坐标、乘积、加法/检查的各端点集合均为正 setup slack。

NFU 全局 WNS 从 -15.608 ns 改善到 -5.460 ns，剩余最差路径为 `hout -> SSN 分组/参数索引 -> packet_o.param_index`，不是本轮地址输出链。内部最差为 W8 到乘加溢出/完成控制的 -1.113 ns；hold 仍为 -0.389 ns。因此不能宣称整个 NFU 达到 100 MHz。

代价同样明确：固定 10 ns 时钟下，同一完整 69 层 TB 的总仿真时长增加约 35.5%。本轮完成真实寄存器切分、验证功能，下一步 2B 用地址递推减少重复计算并回收准备周期；不能把周期增加本身当作性能收益。

这些数据来自 Vivado OOC 综合后估算，仅用于结构比较，不是 FPGA 上板结果、布局布线结果或 ASIC STA/PPA 签核。

## 实现范围

按 `rtl-timing-optimization` 的关键路径证据和 `verilog-pipeline-design` 的逐边沿/握手原则实施；`vivado-skills` 用于隔离仿真证据，`fpga-xdc-timing` 用于约束覆盖与估算口径核查。未导入第三方 RTL，未使用 FPGA 专用原语，未增加 MCP、false path 或修改时钟预算。

修改 [abi2_nfu_engine.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_nfu_engine.sv:214)：

1. `ST_CMD_GEOMETRY`：寄存输出位置数、kernel tap 数、源/目标通道组数和 dilation。
2. `ST_CMD_COUNTS`：使用上一拍结果寄存 expected count、weight count、`Hin × Gsrc` 行步长和 padding，再进入原验证逻辑。命令准备新增两拍，未把串联乘法搬进一个新状态。
3. `ST_ADDR_COORD`：捕获输入坐标、tap 索引、所选步长、buffer 和 lane mask。
4. `ST_ADDR_PRODUCT`：并行计算并寄存 h/w 地址乘积、tap 权重偏移乘积和 destination 乘积；寄存 padding 结果。
5. `ST_ADDR_SUM`：寄存最终 SPAD/destination 地址、cache row/offset/cross-row/合法性，再进入原请求流程。

SPAD 地址、buffer、lane mask 现在均由寄存值输出。缓存地址及 enable 使用已寄存的地址和检查结果，不再直接接完整地址算术。destination 地址也随同一输出元素寄存。

统一准备流程覆盖 DWCONV、AVGPOOL_H、GAP_W、RESADD；非 DW 的求和算法与 RESADD 分支顺序不变。四路 A8×W8、ACC32/33-bit guard、SSN 参数索引算法和 post-op 算术未修改。

### 数值、边界与握手契约

- 保留 32-bit signed 中间计算，包括负 padding 坐标。SPAD/destination 最终仍截低 13 位，未新增本地 SPAD 拒绝规则。
- NFU 公共 command 端口不完整重复 decoder 检查，本轮不新增 Cin==Cout、stride-W=1、权重对齐等限制。
- DW 的顺序仍是 padding skip 优先于 weight window error；SPAD error/missing lane 优先于 ACC overflow；四路累加仍原子更新。
- 非 padding tap 只在 SPAD 响应握手且成功后推进；padding tap 只在 skip 时推进；group/position/produced count 只在 packet 握手时推进。
- 准备三拍内迭代上下文冻结，分拍捕获的 buffer/lane/address 对齐。外部请求受阻时 payload 稳定。
- flush 取消新增内部状态并屏蔽请求，已接受的外部请求仍由原 abort states 排空；保留旧 overflow 故障注入测试接口。

## 逐拍时序和周期代价

下表从进入 `ST_ADDR_COORD` 的采样边沿 E0 开始；没有背压时：

| 边沿 | DW 非跨行 | DW 跨行 |
| --- | --- | --- |
| E0 | 捕获坐标、tap、buffer/lane | 相同 |
| E1 | 捕获乘积和 padding | 相同 |
| E2 | 捕获地址、cache row/offset/check | 相同 |
| E3 | 检查已寄存标志，缓存同步读首行 | 相同 |
| E4 | 首行数据提取并锁存 W8 | 保存首行，同时同步读第二行 |
| E5 | 最早 SPAD 请求握手 | 拼接并锁存 W8 |
| E6 | 等待/接收外部响应，依实际协议 | 最早 SPAD 请求握手 |

padding 在 E3 跳过，不发 cache/SPAD 访问。AVG/GAP/RESADD 在 E2 后进入请求状态，最早 E3 握手。外部响应延迟未假定为固定一拍。

相对阶段 1，命令准备 +2 cycles；每个 DW tap（含 padding）、每次 AVG/GAP reduction、每个 RESADD branch 均 +3 cycles。背压和完成交付的额外等待另计。当前仍是单笔串行执行，不是每拍启动一个 tap 的满吞吐流水。

同一 AGU TB 在阶段 1 和 2A 上均通过。227 个成功命令的“命令接受到观察到 completion valid”周期数之和：740,813 -> 1,176,894（约 +58.9%）。该工作负载含大量 padding 和周期性背压，不代表整个模型或峰值吞吐；统计定义保持一致。

同一 `abi2_kws_full69_e2e_tb` 的 `$finish` 仿真时间：19,734,935 ns -> 26,750,145 ns（+7,015,210 ns，即 +701,521 个 10 ns 周期，约 +35.5%）。这是包含 TB 初始化和完成确认的总仿真时间，不冒充单独的 inference handshake latency 或实际 ASIC 执行时间。

## 功能验证

| 验证项 | 结果 |
| --- | --- |
| 原 `abi2_nfu_engine_tb` | PASS |
| 阶段 1 `abi2_nfu_weight_cache_tb` | PASS，556 场景 |
| 新 `abi2_nfu_agu_pipeline_tb` | PASS，227 成功任务 / 75 取消任务 |
| `abi2_execute_fabric_tb` | PASS |
| `abi2_kws_full69_e2e_tb` | PASS，19 checks / 418,588 A8 values / 16,667 Macro computes |
| 同一 AGU TB 对阶段 1 RTL | PASS，作为独立参考及周期比较基线 |
| ABI2 RTL policy | PASS，24 个源文件 |
| STA runner/analyzer Python 单测 | 30 项，29 通过、1 项 Windows symlink 能力跳过 |
| `git diff --check` | PASS |

新 [abi2_nfu_agu_pipeline_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_nfu_agu_pipeline_tb.sv) 在命令启动前，用独立逻辑 tensor/tap 循环生成期望请求序列，不使用 DUT 地址生成期望值。

覆盖 144 个 kernel/dilation/pad/H-W-stride 组合，矩形 kernel、Cin 尾组、权重跨行、SPAD 8191/weight_end 8192 边界、AVG H=40、GAP W=101、两种 RESADD。逐握手核对 buffer/lane/address、packet 所属边界、完整 ACC32 packet、三条 RESADD 分支及 completion identity/count。

75 次取消覆盖 command acceptance、最后 preload response、首次 SPAD response 三种公开锚点之后的逐拍偏移，每次取消后不复位重跑；包含准备阶段、padding、跨行、请求背压、延迟响应及 drain。原 cache TB 的短 offset sweep 不再单独承担新增状态覆盖。

阶段 2A 共检查 66,770 次已接受 SPAD 请求、9,624 个 packet。阶段 1 对照中的请求数为 66,794：取消发生在公开事件之后的固定拍偏移，两个时序版本在取消前已接受的请求数可以不同；成功命令都独立通过请求/响应/packet/count 守恒检查，不要求被取消任务有相同执行进度。

完整模型使用未修改的 sample 0 固定 fixture；manifest SHA256 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`。这不是 100 条语音重跑，也不替代该任务的结果。

## 综合与 STA 证据

相同 Vivado 2021.1、xc7a100tcsg324-1、OOC、10 ns、单线程；XDC 不变。未做 place/route 或 ASIC 工艺库映射。

| NFU 指标 | 阶段 1 | 阶段 2A |
| --- | ---: | ---: |
| SPAD 地址输出最差 slack / ns | -15.608 | +5.341 |
| 权重缓存 ENARDEN 最差 slack / ns | -9.987 | +6.135 |
| 全局 setup WNS / ns | -15.608 | -5.460 |
| 寄存器间最差 setup / ns | -9.987 | -1.113 |
| setup TNS / ns | -2,770.583 | -468.344 |
| setup 违例端点 | 485 | 237 |
| hold WNS / ns | -0.389 | -0.389 |
| hold 违例端点 | 443 | 488 |
| Slice LUT（site 口径） | 2,134 | 2,260 |
| Slice FF | 765 | 1,029 |
| DSP primitive | 11 | 10 |
| RAMB36 primitive | 2 | 2 |
| latch / blackbox | 0 / 0 | 0 / 0 |

FF 增加 264，Slice LUT 增加 126，符合增加流水/控制寄存器的代价。没有重新展开权重缓存，也未复制缓存。DSP/BRAM 是 FPGA 映射结果，不代表 ASIC 单元数量或已绑定实际 SRAM 宏。

### 补全流水端点覆盖

初版定向脚本只匹配 `*_q_reg*`，会漏掉被综合吸收进 DSP 的部分乘积寄存器。先对原 DCP 导出端点与 DSP 寄存配置，再扩展持久脚本匹配范围，最终重新运行综合生成独立 `sta-verified` 快照。未改旧快照或借筛选端点隐藏违例。

最终已选端点集合（包含数据和控制捕获 pin）：

| 集合 | pin 数 | 最差 setup slack / ns |
| --- | ---: | ---: |
| 命令 setup：counts/groups/dilation/padding/stride | 414 | +1.933 |
| COORD：h/w/tap/stride/buffer/lane | 162 | +3.295 |
| PRODUCT：h/w/weight/destination/padding，含 DSP 捕获 pin | 169 | +2.824 |
| SUM：request/destination/cache row/offset/cross/check | 76 | +0.543 |
| SPAD 地址输出 | 52 | +5.341 |
| cache ENARDEN | 2 | +6.135 |

这些是本阶段明确收集的端点集合，不等同于整个 NFU 的所有路径。全局报告仍如实保留 SSN param_index、MAC/overflow/completion 等违例。

最终 [analysis.json](E:/24212020150/intern/achieve_memory/build/abi2-nfu-agu-stage2a-20260910/sta-verified/analysis.json) 验证快照完整、实际时钟 10 ns、约束覆盖检查通过；无无时钟、缺少 I/O delay、未约束内部端点、组合环或约束/设计级 critical warning。仍保留环境级 `Common 17-741` Tcl store 写权限提示。`coverage_valid=true` 不等于 timing met。

## 可复现性与工作区隔离

主 RTL SHA256：`fc9fae528a770831f61f52bf020bb14bc419bb302e8fa62acea0633ed94a5a35`。

新 AGU TB SHA256：`6c58a0baf81169ec8db25f342beb3c5e4a0cc1d1aa219935bab1ad9a20fc8b0b`。

主树与五份测试记录已完成 125 次源文件哈希对照；与最终 STA 快照的 27 个输入文件也逐一一致。每项仿真保留 xvlog/xelab/xsim 输出、命令、退出码、用时和源文件 SHA256。

证据根目录：`build/abi2-nfu-agu-stage2a-20260910/`。

- NFU/cache：`candidate/build/abi2-rtl-regression-26c190f1e34d4ac5ad3484b1c59b8263/`
- fabric/full69：`candidate/build/abi2-rtl-regression-3acba3d7e6434a2ba8d5a9fa910bfd78/`
- 新 AGU：`candidate/build/abi2-rtl-regression-b9e76c2188254a4e925966904ee693a3/`
- 阶段 1 对照 AGU：`reference/build/abi2-rtl-regression-9bd00813419d49688eda187ebea4fea9/`
- 最终 STA：`sta-verified/`；初版定向报告保留在 `sta-final/`，补查在 `pipeline-audit/`。

复现功能验证，在仓库根目录执行：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_nfu_engine_tb --test abi2_nfu_weight_cache_tb --test abi2_nfu_agu_pipeline_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
```

本阶段修改 NFU、回归入口和 STA 定向报告脚本，新增 AGU TB 与本报告。未修改 UVM、100 条语音脚本/fixture/结果、AXI wrapper、post-op 或现有其他未提交工作；未启动完整 core 综合，未提交或推送 GitHub。

## 下一阶段

按既定方案推进 2B 地址递推，重点回收逐 tap/reduction/branch 的准备开销，并保持本阶段寄存器切口。SSN 参数索引和 MAC 溢出/完成控制作为明确记录的后续时序对象；post-op 长链也尚未处理。后续仍须逐部分功能回归和同条件时序检查，不提前声明全核闭合。
