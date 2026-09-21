# ABI2 100 MHz 综合 / STA 初步基线

本报告记录当前功能正确性优先 RTL 的物理实现初筛，不是 ASIC 或 FPGA 布局布线后的时序签核。只新增独立 STA 工具及报告，未修改 production RTL、Makefile、UVM 或真实语音测试环境。

当前完成范围：NFU 与 shared post-op 的独立综合/STA，以及 post-op 修正约束后的复跑；完整 core 因资源保护停止，尚未取得集成 STA。最终验收的 FPGA 型号或 ASIC 工艺/时序库仍需确认，本机 Artix-7 结果只用来定位实现风险。

## 方法与可复现性

- 工具：本机 Vivado 2021.1；目标：Artix-7 `xc7a100tcsg324-1`。
- 模式：non-project、out-of-context、post-synthesis；不绑定功能输入常量、不缩小存储容量、不加入 MCP/false path/retiming。
- 时钟：10 ns，setup uncertainty 0.2 ns、hold uncertainty 0.1 ns。另有工具自身 jitter 模型，报告中的总 uncertainty 不等于仅用户设置值。
- 临时接口预算：input max/min = 2.0/0.2 ns；output max/min = 2.0/−0.2 ns。所有非时钟输入，包括 reset、flush、Macro-CIM 输入，均使用明确的预算；实际 SoC、复位释放及宏接口仍须重新约束。
- 单任务、单线程、Windows below-normal 优先级；不停止或更改其他 EDA 进程。
- 原样复制 `rtl/v1/abi2/files.f` 及其源文件到运行专属 snapshot；manifest 保存每个输入的 SHA256、git HEAD 和 dirty 状态，拒绝复用非空输出目录。
- 分模块使用 `abi2_shared_postop`、`abi2_nfu_engine`；集成使用包含真实 SPAD、模型存储及执行互连的 `abi2_kws_core`。Macro-CIM 是外部端口，不包含行为仿真模型。

复现命令（在仓库根目录；Python/Vivado 可使用本机绝对路径）：

```powershell
python scripts/run_abi2_sta.py --tops postop nfu core --period-ns 10 --threads 1
python scripts/analyze_abi2_sta.py --run-dir build/abi2-sta/<运行目录>
python -m unittest discover -s tools -p "test_*abi2_sta.py" -v
```

每次运行自动创建 `build/abi2-sta/<UTC时间戳>-<唯一ID>/`，其中保留 `manifest.json`、`summary.json`、snapshot、各 top 的 checkpoint、实际生效 XDC、时钟/约束覆盖报告、分层面积、setup/hold 及寄存器间路径。

`execution_status=completed` 只表示工具完成；负 slack 必须保留，不能将其解释为时序通过。

独立分析器核对 snapshot 哈希、实际时钟、约束覆盖、关键警告及缺失报告；`coverage_valid` 为 true / false / unknown 三态。已运行 30 项脚本测试，29 项通过、1 项因本机符号链接权限跳过。

## 首轮诊断运行

运行目录：`build/abi2-sta/baseline-20260909-100mhz/`。

首轮 XDC 中的默认值 `if` 被 Vivado synthesis XDC 解析器报告为不支持。新版源脚本已移除该控制流，首轮 snapshot 未改写。已完成的 post-op 报告确认实际时钟为 10.000 ns，导出的 `applied_constraints.xdc` 含完整时钟及 I/O 预算，check_timing 各项为 0。该轮保留为带工具兼容性警告的诊断证据；不将警告静默删除或宣称干净签核。

| Top | Setup WNS / ns | TNS / ns | Hold WHS / ns | Slice LUT | FF | DSP | 状态 |
|---|---:|---:|---:|---:|---:|---:|---|
| shared post-op | −30.997 | −3476.256 | −0.197 | 15561 | 1193 | 56 | 综合、STA 完成；不满足 10 ns |
| NFU | −16.278 | −29227.648 | −0.197 | 105373 | 6994 | 8 | 综合、STA 完成；LUT 为器件容量 166.2%，时序也违例 |
| integrated core | 未取得 | 未取得 | 未取得 | 未取得 | 未取得 | 未取得 | 为保护并行任务而停止；集成 STA 未完成 |

资源取自 `report_utilization` 的 Slice LUT / Slice Registers / DSPs，不将逻辑原语数量混作实际 Slice LUT 占用。所有延迟与布线项均为综合后估算，hold 特别依赖后续时钟树、布局布线及真实边界预算。

### 完整 core 的资源保护停止

完整 core 在展开 `activation_spad_a8` 时，Vivado 进程的 peak working set 达到 9059074048 bytes（约 8.44 GiB），停止前 private bytes 为 4443688960。主机 .NET GC 报告 total available memory 为 16828952576 bytes（约 15.67 GiB）。为降低与现有 UVM/语音工作的内存竞争，停止了本轮唯一匹配路径及启动时间的 core Vivado 进程 PID 6956；未操作其他进程。

`reports/core/resource_stop.json` 记录了依据。原始 runner 保留进程非零退出的事实；分析器将其明确标为 `stopped_for_resources`，而不是 RTL 编译错误或时序失败结论。该 core 没有取得 STA/面积结果，不能把独立 NFU/post-op 的结果冒充完整 core 的结果。应在缓存结构改进后或资源更充足的目标综合环境中重跑。

### 修正 XDC 后的 post-op 复跑

运行目录：`build/abi2-sta/postop-clean-20260910-100mhz/`。复跑前检查了全部 production RTL 与 filelist 哈希，与首轮完全一致；只修正了测试基础设施中的 XDC 兼容性问题，并增加了分组路径报告。

- Vivado 执行完成，实际时钟 10.000 ns；snapshot 哈希有效。
- 不再有 XDC 的 `if` 关键警告；仍保留环境 `Common 17-741`（本地 Tcl Store 写权限）及 OOC 时钟来源未指定等提示，不将其冒充布局布线签核。
- check_timing 的时钟、输入/输出预算、内部未约束端点等检查均为 0；无 latch、black box、MCP 或 false path，分析器 `coverage_valid=true`。
- `timing_assessment=post_synth_timing_violated`：WNS/TNS/面积与首轮相同，约束覆盖有效不等于时序通过。

| 分组 | 起点 → 终点 | 最差 setup slack / ns |
|---|---|---:|
| 全局/内部寄存器 | scale.shift → saturation_count | −30.997 |
| RESADD 新捕获数据 | resadd_branch0 → saturation_count | −30.005 |
| 普通参数记录 | lane_record → saturation_count | −29.570 |
| ACC32 packet 数据 | packet.lane_data → saturation_count | −29.869 |
| 最终提交数据 | scale.shift → commit.lane_data | −26.443 |
| SiLU 查表前数据 | packet.lane_data → pre_lut | −24.058 |
| 错误结果控制 | scale.shift → error.descriptor_index CE | −12.287 |

这些补充路径证明问题不只在配置源或统计终点。RESADD 数据和普通参数等来源的路径也确有两个 DSP48E1 串联及后续宽位运算；不能用“配置很早就准备好”来给整个 post-op 添加多周期例外，也不能只把饱和计数器移后一级就宣称收敛。

## post-op 的首条关键路径

- Source：`scale_record_q_reg[1][33]/C`，其中 record bit 33 是 `SCALE.shift[1]`，不是 multiplier 数据位。
- Destination：`saturation_count_q_reg[0]/D`。
- Data path delay：40.757 ns；逻辑级数 90，包含 57 个 CARRY4。
- Setup WNS：−30.997 ns；最差路径为内部寄存器间路径，不是仅由暂定 I/O 预算制造的违例。
- 全模块映射 56 个 DSP，但此路径由 shift 控制发起，不经过 DSP。不能据此推断乘法器未映射，或只通过给乘法器加寄存器解决此路径。

这条路径串联了 common_shift 选择/差值、RESADD 对齐与宽加法、RNE、饱和判断、四 lane 饱和次数统计及 32-bit 饱和计数器更新。前 30 条寄存器路径集中在该计数器的不同终点，因此后续还要分组检查 commit、pre_lut、error 等终点，不能只修计数器就宣称整个 post-op 收敛。

## NFU：面积必须先处理，地址/控制路径也违例

- 总体 WNS −16.278 ns：`cmd_q_reg[descriptor][kernel_w][0]/C` → `spad_rd_addr_o[0][12]`。该数值含暂定输出预算，应与集成 core 的实际 SPAD 地址端点分开理解。
- 内部寄存器路径 WNS −10.334 ns：`tap_w_q_reg[0]/C` → `accumulator_q_reg[0][0]/CE`；数据路径 19.848 ns、27 级逻辑。CE 是时序端点，不能只查 D 端而忽略算术错误/使能控制。
- Slice LUT 105373 / 可用 63400 = 166.2%；6994 FF 中，utilization 报告有 6400 个带同步复位/使能的 FF，与 800×8-bit 权重缓存容量对应。
- 0 BRAM、10864 F7 MUX、5336 F8 MUX，结合 `dw_weight_cache_q_reg` 被展开为寄存器的综合日志，证明缓存读写选择结构是必须排查的面积热点。
- 8 个 DSP 是整个模块的映射统计，包含地址计算等算术，不能直接当作 DWCONV MAC 的 DSP 数量。
- 此结果尚未经过 opt/place/route，但当前综合映射已超过本轮 FPGA 器件容量，不能宣称这个实现已能装入该器件。也不能将 FPGA LUT 数直接换算成 ASIC 面积。

## 改进优先级与验证边界

1. RESADD 的 common_shift 和各 branch left_shift 属于命令级元数据，可在 SCALE 预加载结束后计算并寄存，移出每包热路径。最后一个参数响应采用非阻塞写入，必须增加准备状态或显式响应旁路，不能读到旧记录。随后分离算术结果/错误/每包饱和增量的产生与累计计数器更新，并给 shift/对齐、宽累加、RNE 等实测长组合段设置寄存边界。级数以重新综合后的最差路径决定，不能预先保证两级足够。
2. 保留逐分支中间溢出检查、RNE ties-to-even、ReLU/饱和顺序和 RESADD 最后只舍入一次的位精确契约。不得通过直接截窄 128-bit 临时量或调整加法顺序消除原先应报错的情况。
3. 同步延迟 packet identity、lane_valid、地址、last_elem 及错误状态，保持背压与 flush/abort 正确，出错前不能提前提交数据。
4. 面积优化另行评估四 lane 后处理单元的共享；插流水本身不保证减面积。先取得 NFU 的地址生成、权重缓存及 MAC 实测结果，再决定是否改 8×8 MAC。
5. 修改 RTL 后，先在独立验证目录运行受影响的单元/集成测试，再与基线比较 WNS/TNS、面积和每包/整网周期数；不复用或改动其他 agent 正在使用的测试输出。

根据 NFU 的实际结果，优先级新增一项：先重构权重缓存读写组织，减少动态多写端口/大选择器展开，并检查 AGU 与累加器控制路径。不能只给乘法器加寄存器或用 MCP 就解决 105k LUT 的面积问题。具体缓存组织必须保留当前允许的权重偏移、边界及尾部字节语义，不能为了 RAM 推断静默收紧 ABI。

推荐首先评估 51×128-bit 物理行缓存：`first_line=weight_base>>4`，每个权重响应仅执行一次 `cache[line-first_line] <= rsp_data`；计算时用 `weight_base[3:0]+tap_index*Cin+4*channel_group` 定位连续四字节，必要时读取相邻下一行。双读同步 RAM 或跨行时增加一次读周期均可评估。ABI 要求 4-byte 对齐，不保证 16-byte 对齐，现有单测已覆盖 base=4/Cin=5、base=24/Cin=6 等情况。只添加 `ram_style` 属性，或改成四个仍各需同拍四写的 byte bank，不足以解决原来的写端口结构。

目前没有生产 RTL 的流水化或资源共享改动。ASIC 100 MHz 收敛仍需目标标准单元库、SRAM/宏时序模型、PVT/RC 角及后续布局布线数据。

## 方法参考

- [AMD UG906：综合后与实现后的 Timing Summary](https://docs.amd.com/r/2021.1-English/ug906-vivado-design-analysis/Report-Timing-Summary)
- [AMD UG835：report_timing_summary](https://docs.amd.com/r/2021.1-English/ug835-vivado-tcl-commands/report_timing_summary)
