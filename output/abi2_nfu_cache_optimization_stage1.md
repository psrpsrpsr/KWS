# ABI2 结构优化第一阶段：NFU 权重缓存

日期：2026-09-10。状态：已更新主工作区 RTL；最终版功能回归通过；综合对比完成，时序仍未收敛。

## 结论与范围

本阶段消除了 NFU 权重缓存的动态多字节写入和大范围异步选择结构，并在缓存与 MAC 之间增加 W8 寄存边界。未修改 MAC 的数值算法、AGU、post-op、AXI wrapper、UVM 或 100 条语音测试。

FPGA 综合只用于同工具条件下的结构风险对比。Slice LUT 从 105,373 降至 2,134（约减少 98%），不代表 ASIC 面积减少 98%。最差 setup slack 仅从 -16.278 ns 改善到 -15.608 ns，不能宣称达到 100 MHz，更不是 ASIC STA 签核。

## RTL 改动

- [abi2_nfu_engine.sv](E:/24212020150/intern/achieve_memory/rtl/v1/abi2/abi2_nfu_engine.sv:59)：将 800×8-bit 字节数组改为 51×128-bit 物理行缓存。800 字节加最大 15 字节起始偏移需要最多 51 行，不增加权重对齐要求。
- 权重响应每次整行写入。读写共享地址总线、互斥使能，每拍最多一次缓存访问；缓存数组及同步读数据不复位、不初始化，不使用厂商原语或 `ram_style` 属性。
- 同步读取首行，跨行时再读相邻行；仅提取有效 lane 的连续 W8，锁存后进入原来的 SPAD 请求/响应与 MAC 流程。权重地址仍为 `weight_base + (tap_h*kernel_w + tap_w)*Cin + channel`，不按四通道补齐权重布局。
- 对一个非 padding tap，相对旧状态机：不跨行增加 1 cycle，跨行增加 2 cycles；padding 跳过路径不变。这是状态机结构差值，不是整个网络的吞吐量承诺。
- 原 A8×W8、ACC32/33-bit 溢出检查、lane mask、packet/completion 握手及外部未完成响应的 flush/drain 行为保留。
- 新增非法输入防护：`weight_end > WEIGHT_BYTES` 在物理行地址缩窄前拒绝；有效 lane 窗口越出本命令权重区或已加载行时返回 `DETAIL_WEIGHT`。不新增 Cin==Cout 或对齐限制。直接绕过 decoder 的非法命令不能再消费整行中的范围外字节。

ASIC 实现仍需按目标工艺绑定 SRAM 宏。本轮 RTL 提供可由单端口 1RW SRAM 封装实现的访问契约，但没有实例化或签核真实 SRAM 宏。Vivado 实际将缓存映射到 2 个 RAMB36，报告中仍使用 A 写/B 读两个物理端口；不能把逻辑互斥访问等同于已完成物理 1RW 宏绑定。未为 FPGA 映射进一步特化 RTL。

## 最终版功能验证

在隔离候选目录中顺序运行 XSim 2021.1；通过后更新主树，并将主树源文件逐一与四份测试记录进行 SHA256 对照：100 次文件哈希比较全部一致。

| 测试 | 结果 |
| --- | --- |
| 原 `abi2_nfu_engine_tb` | PASS |
| 新 `abi2_nfu_weight_cache_tb` | PASS，556 个完成/取消场景 |
| `abi2_execute_fabric_tb` | PASS |
| `abi2_kws_full69_e2e_tb` | PASS，19 checks，418,588 个 A8 值，16,667 次 Macro computes |
| ABI2 RTL policy | PASS，24 个源文件 |
| `git diff --check` | PASS |

专项测试采用公开接口及独立字节地址卷积参考，没有使用 DUT cache 内容计算期望值。覆盖：

- base 低位 0..15 × Cin 1..32，共 512 个组合；总计构造 1,161 个跨行权重窗口。
- 800 字节/51 行、尾 lane、范围外 poison、`weight_end=8192`、连续任务替换权重和长任务后短任务。
- SAME/stride/dilation、SSN 参数索引以及完整 ACC32 packet 字段；AVG/GAP/两种 RESADD smoke。
- weight/SPAD 错误、缺失响应 lane、错误长度、物理地址越界和有效窗口越界。
- 两个存储接口分别在请求阻塞、响应待返回、响应已有效三个阶段 flush；另在最后一行 preload 响应握手后的偏移 0..4 逐拍 flush，覆盖新增内部缓存状态。每次取消后重新运行命令核对数据。
- 请求、packet、completion 背压稳定性。

新增测试：[abi2_nfu_weight_cache_tb.sv](E:/24212020150/intern/achieve_memory/tb/v1/unit/abi2_nfu_weight_cache_tb.sv)。已注册到 [run_abi2_rtl_regression.py](E:/24212020150/intern/achieve_memory/scripts/run_abi2_rtl_regression.py:112)，后续默认回归也会运行。

复现功能测试，在仓库根目录执行：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_nfu_engine_tb --test abi2_nfu_weight_cache_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
```

完整模型测试使用已有的 sample 0 固定 fixture，manifest SHA256 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`。这是完整模型单样本回归，**不是重跑或替代 100 条真实语音回归**；本轮没有更改其数据、脚本和结果。

最终测试记录目录：`build/abi2-nfu-cache-opt-20260910/candidate/build/abi2-rtl-regression-515e7c70589842ef83ca65c75e92d2db/`。每个测试保留 `xvlog/xelab/xsim.output.log` 与包含命令、退出码、用时、输入源 SHA256 的 `*.verification.json`。

## 综合/STA 对比

相同工具和器件：Vivado 2021.1、xc7a100tcsg324-1、OOC synthesis、10 ns 时钟、单线程；没有添加 MCP 或 false path。这里 100 MHz 对应 10 ns 周期，STA 不需要运行一亿个仿真周期。

| NFU 指标 | 原基线 | 本阶段 |
| --- | ---: | ---: |
| Slice LUT（site 口径） | 105,373 | 2,134 |
| FF | 6,994 | 765 |
| F7 / F8 MUX | 10,864 / 5,336 | 0 / 0 |
| DSP primitive | 8 | 11 |
| RAMB36 primitive | 0 | 2 |
| 最差 setup slack / ns | -16.278 | -15.608 |
| setup TNS / ns | -29,227.648 | -2,770.583 |
| setup 违例端点数 | 6,976 | 485 |
| 寄存器间最差 setup slack / ns | -10.334 | -9.987 |
| 最差 hold slack / ns | -0.197 | -0.389 |
| latch / blackbox | 0 / 0 | 0 / 0 |

DSP 数量增加也如实保留；工具仍在映射地址/窗口算术，不能将这些 DSP 数量当成四路 W8 MAC 的数量。TNS 和端点数随网表规模变化，不能单凭它们证明所有关键路径均已改善。Hold 仍存在违例，且此次是未布局布线、临时 I/O 预算下的估计。

原基线：`build/abi2-sta/baseline-20260909-100mhz/`。原 XDC 曾有不受支持的默认值 `if` 提示；其实际时钟已核对为 10 ns，I/O 与 uncertainty 预算不变。本阶段使用已修正 XDC，清除了该解析提示。因此这些数字适合作结构诊断对比，不是严格物理 PPA A/B 或签核结论。

本阶段报告：`build/abi2-nfu-cache-opt-20260910/sta-final/`，其中 [analysis.json](E:/24212020150/intern/achieve_memory/build/abi2-nfu-cache-opt-20260910/sta-final/analysis.json) 确认：快照完整、实际时钟 10 ns、自动约束覆盖检查通过；无无时钟/缺少 I/O delay/未约束内部端点/组合环。仍保留环境级 `Common 17-741` Tcl store 写权限提示，不涉及本轮时钟约束；不存在约束/设计级 critical warning。`coverage_valid=true` 不等于 timing met。

最终 NFU 源 SHA256：`2a38d46fba78510f7f5fba0ad7f0d1b64eaacebeacea7320a9e3b26d7917c81b`。专项 TB SHA256：`314eeae8b461ec080f6041b1865dfdf92efedc023cd42610b4381d63ed498175`。

## 剩余瓶颈与下一优先级

1. NFU 地址生成与缓存访问控制：全局最差仍为 `kernel_w -> 地址算术 -> spad_rd_addr_o`，slack -15.608 ns；内部最差转为 `kernel_w -> 权重窗口算术/合法性判断 -> RAM enable`，slack -9.987 ns。下一阶段优先预计算不变项、限制已验证算术位宽，并用真实寄存器/FSM 阶段拆开地址及校验链。
2. Post-op 的缩放/对齐、加法、RNE、饱和及计数长链仍未改动，继续作为独立优化阶段处理，每阶段重跑对应位精确数学测试和集成回归。
3. 再按剩余证据决定 MAC 是否拆拍。当前 NFU accumulator 捕获路径最差为 `spad_rd_rsp_data_i -> 乘加/溢出 -> accumulator CE`，slack -1.294 ns，仍有风险，但已不是 NFU 当前最差路径。未提前通过 MCP 放宽约束。

本阶段只修改 NFU RTL、注册新单测的回归入口，并新增专项 TB 和本报告。未修改其他未提交工作，未更改 UVM/语音任务的输出目录，未启动完整 core 综合，未提交或推送 GitHub。
