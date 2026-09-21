# ABI2 STA 脚本与约束使用说明

核对日期：2026-09-10。这里检查的是 **100 MHz（10 ns 周期）** 下的静态时序，不是运行一亿个仿真周期。当前流程是 Vivado FPGA OOC 综合后估算，不进行布局布线，也不代表 ASIC STA/PPA 签核。

## 1. 先看哪些文件

| 文件 | 实际职责 |
| --- | --- |
| [run_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_sta.py) | 创建独立运行目录；冻结 RTL、filelist、Tcl 和 XDC；记录 SHA256、文件大小及 Git 状态；按选定 top 顺序启动 Vivado，保存日志和执行状态。 |
| [check_abi2_sta.tcl](E:/24212020150/intern/achieve_memory/scripts/check_abi2_sta.tcl) | 读取快照中的 SystemVerilog 和 XDC，执行 `synth_design -mode out_of_context -flatten_hierarchy rebuilt`，输出综合网表、资源、覆盖检查以及 setup/hold 和定向路径报告。 |
| [analyze_abi2_sta.py](E:/24212020150/intern/achieve_memory/scripts/analyze_abi2_sta.py) | 不启动 EDA；核验快照完整性、时钟、覆盖检查和告警，汇总 slack。仅接受必需参数 `--run-dir`，生成或更新该目录的 `analysis.json`。 |
| [abi2_100mhz_ooc.xdc](E:/24212020150/intern/achieve_memory/constraints/abi2_100mhz_ooc.xdc) | 定义时钟、uncertainty 和临时同步 I/O 预算；不使用 MCP 或 false path 隐藏违例。 |

Tcl 应由 runner 调用：runner 会传入快照根目录、报告目录、top、器件、周期和线程数，Tcl 再设置 XDC 所需的周期变量。不要直接孤立读取这份 XDC。

## 2. 建议命令与实际默认值

以下是 PowerShell 命令示例，运行前应确认与当前 UVM/语音任务的资源安排不冲突。使用明确的 NFU 范围、单线程和全新目录：

```powershell
$staRunDir = Join-Path 'E:\24212020150\intern\achieve_memory\build\abi2-sta' ('nfu-' + [guid]::NewGuid().ToString('N'))
python 'E:\24212020150\intern\achieve_memory\scripts\run_abi2_sta.py' --tops nfu --threads 1 --period-ns 10 --part xc7a100tcsg324-1 --vivado-bin 'E:\vivado2021.1\Vivado\2021.1\bin\vivado.bat' --run-dir $staRunDir
python 'E:\24212020150\intern\achieve_memory\scripts\analyze_abi2_sta.py' --run-dir $staRunDir
```

runner 的实际默认值是 `--tops nfu postop core`、`--threads 1`、`--period-ns 10.0`、`--part xc7a100tcsg324-1`。不指定运行目录时自动创建带 UTC 时间戳和随机后缀的目录。不指定 Vivado 时搜索 PATH、`XILINX_VIVADO` 和本机 2021.1 安装。

可选 top 映射如下；每次调用只选本轮需要的范围：

| `--tops` 值 | 实际综合模块 | 边界说明 |
| --- | --- | --- |
| `nfu` | `abi2_nfu_engine` | 当前 NFU 局部结构比较；外部 SPAD/weight 接口按临时 I/O 预算约束。 |
| `postop` | `abi2_shared_postop` | 独立 post-op 数据与控制路径。 |
| `fabric` | `abi2_execute_fabric` | 执行单元互连；不等同于包含完整存储系统的 core。 |
| `core` | `abi2_kws_core` | 集成 core 及其 RTL 存储/执行逻辑；Macro-CIM 外部引脚仍是临时预算，不是实际宏时序模型。 |

例如把示例中的 `--tops nfu` 改为 `--tops core` 可检查集成 core，但必须换新目录。core 可能显著增加内存与运行时间。runner 串行启动选定 top，在 Windows 使用较低进程优先级；**单线程不等于内存上限**，脚本没有自动 RAM 限额或超时终止机制，不应与已有重型任务无协调并跑。省略 `--tops` 会连同 core 一起运行。

`--dry-run` 只准备快照和命令，不启动 Vivado，但会创建文件；正式运行不能复用这个已非空的目录。runner 拒绝覆盖非空运行目录，不会清理其它任务。

快照根目录来自被执行的 runner 所在仓库，当前没有 `--source-root` 参数：上述绝对路径命令检查的是主工作区 RTL，不会自动选中 `build` 下的候选 RTL。

## 3. 当前 XDC 的具体预算

所有数值单位均为 ns。这是探索性 OOC 边界，尚不是板级或 ASIC 接口契约。

| 项目 | 当前约束 |
| --- | --- |
| 主时钟 | `clk_i` 上创建 `abi2_clk`；周期由 `--period-ns` 传入，默认 10.000。 |
| 时钟 uncertainty | setup 0.200；hold 0.100。 |
| 输入 delay | 除 `clk_i` 外所有输入：`-max 2.000`，`-min 0.200`。 |
| 输出 delay | 所有输出：`-max 2.000`，`-min -0.200`。负的 min 对应当前零板级偏斜假设下接收端 0.2 ns hold 要求。 |
| reset | `rst_ni` 也在输入预算内；没有用 false path 排除 recovery/removal 检查。真实复位释放和 CDC 仍需集成约束及验证。 |
| 例外 | 不添加 generated clock、case analysis、false path 或 multicycle path。流水切分按真实寄存器边界接受逐拍检查。 |

综合 Tcl 要求且核验唯一时钟 `abi2_clk` 及其实际周期。若后续增加其它时钟域或真实外部宏，应重建相应约束，不能直接套用本预算。降低频率或添加 MCP 不是本轮结构优化的通过方式。

## 4. 如何读结果，避免把“运行完成”当成“时序通过”

每个运行目录保存以下证据：

- `snapshot/` 和 `manifest.json`：用于综合的 RTL、filelist、Tcl、XDC 原样快照及逐文件 SHA256/字节数、Git HEAD/工作区状态。当前不包含 runner/analyzer 两个 Python 文件本身的源码快照，不能称为所有工具源码均已哈希冻结。
- `summary.json`：工具命令、top、器件、周期、线程数、退出码和执行状态。
- `reports/<top>/`：`launcher.log`、`vivado.log`、`vivado.jou`、`post_synth.dcp`、`applied_constraints.xdc`、`metrics.tsv`。
- 同目录中的 `timing_summary.rpt`、`setup_paths.rpt`、`hold_paths.rpt`、`register_setup_paths.rpt`、`check_timing.rpt`、`clocks.rpt`、`exceptions.rpt`、`utilization.rpt`、`utilization_hierarchical.rpt`、`high_fanout.rpt`；适用 top 另有 AGU、缓存使能、SPAD 地址及其它功能端点定向报告。
- `analysis.json`：快照完整性、执行状态、约束覆盖检查、告警和时序判断。分析脚本会写此文件，但不修改 RTL 或已有综合快照。

`completed` 和进程退出码 0 仅表示运行/分析成功；runner 明确不判定时序闭合，analyzer 即使读到负 slack 也可正常退出 0。必须查看 `timing_assessment` 和实际 WNS/TNS、WHS/THS。缺失数据应视为未知，不是零。

`coverage_valid=true` 只表示当前自动覆盖检查未发现问题；仍需复核未约束路径、关键告警、reset、锁存器/黑盒、功能端点集合与实际接口契约。全局 timing 报告不能由少数定向路径的正 slack 代替；某类定向集合为空也不能直接解释为该路径通过。

资源比较应使用相同工具、器件、约束及统计口径：`utilization.rpt` 的 Slice LUT 与 `metrics.tsv` 的 LUT primitive 数不一定相同；DSP 数包含地址算术等逻辑，不能直接当作 MAC 路数。FPGA LUT/BRAM/DSP 变化不是 ASIC 门面积或 SRAM 宏绑定结论。

## 5. 已完成的 2A 报告示例

详细结论见 [2A 优化报告](E:/24212020150/intern/achieve_memory/output/abi2_nfu_agu_optimization_stage2a.md)、[已核验分析结果](E:/24212020150/intern/achieve_memory/build/abi2-nfu-agu-stage2a-20260910/sta-verified/analysis.json) 和 [原始 metrics](E:/24212020150/intern/achieve_memory/build/abi2-nfu-agu-stage2a-20260910/sta-verified/reports/nfu/metrics.tsv)。这是固定的 2A 快照证据，不是正在推进的 2B 结果。

在 Vivado 2021.1、同一器件和 10 ns 周期下：SPAD 地址 setup slack 为 +5.341 ns，缓存使能为 +6.135 ns；但全局 WNS 仍为 -5.460 ns、内部寄存器路径最差为 -1.113 ns，WHS 为 -0.389 ns。该运行的 `completed`、快照校验与覆盖检查均通过，仍被判定为 `post_synth_timing_violated`，不能宣称 NFU 已达到 100 MHz。

后续即使综合估算全部非负，也还需要 FPGA 布局布线后的 setup/hold、真实 I/O/复位约束检查；若目标是 ASIC，则需对应工艺库、SRAM/Macro-CIM 时序模型、PVT/RC 角与物理实现后的正式 STA。功能回归与静态时序互不替代。
