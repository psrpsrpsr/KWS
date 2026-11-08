# L2 SRAM 临时 FPGA 替代与整机综合试验（2026-11-08）

本试验沿用上一轮 Linux 权威源码快照、KC705 `xc7k325tffg900-2` 顶层和 pad/外部时钟适配。正式生产 RTL 不修改。只通过 filelist 将原 `tc_sram.sv` 替换为独立的 `tc_sram_fpga_probe.sv`。

## NPU 原有存储实现

`rtl/kws/compute/abi2_model_mem.sv` 的权重数组按 bank/byte 分开，以仅含 `posedge clk_i` 的进程同步读写，并带 `ram_style="block"` 属性；控制状态另行复位。源码注释也保留了旧权重数组曾因部分字写入模式被拆成 FF 的历史。属性不是任意写法均能映射 BRAM 的保证。

`rtl/kws/stream/kws_stream_state_store.sv` 和 `rtl/kws/frontend/kws_fe_sram_sp.sv` 同样将 RAM 数据通路与控制复位分开。历史 NPU 综合顶层不含 FE，因此不能用该报告证明 FE 实体资源。

历史 `sta_npu_r1/reports/npu/utilization_hierarchical.rpt` 的映射：

| 模块 | RAMB36 | RAMB18 |
|---|---:|---:|
| abi2_model_mem | 9 | 16 |
| kws_stream_state_store | 4 | 0 |
| abi2_nfu_engine | 2 | 0 |
| NPU 合计 | 15 | 16 |

另有 64 个 LUT 用作分布式 RAM。23 个 RAMB36 等效块是物理块数量，不是精确有效模型数据字节数；也不意味着每个小 FIFO 都应该使用 BRAM。

## 临时替代的范围与语义

仅支持实际 L2 使用的 NumPorts=1、Latency=1、SimInit="none"、完整 ByteWidth 分组。其他配置故意实例化不存在的错误模块，阻止静默错误综合。

- SRAM 和读数据寄存器只在时钟上升沿更新，无异步复位。
- rst_ni 为低时禁止写入并保持读数据；last_read_addr 单独异步清零。
- 保留每周期重读最后读地址的原行为，包括 idle/write 周期；不是简单改成只在读请求时读一次。
- 同周期读写同地址保持 read-first；保留每字节写使能。
- 对照仿真采用 64-word 缩小阵列遍历地址，覆盖 10000 次随机操作、全部 16 种字节掩码、104 次复位。它是定向/随机等价检查，不是全状态形式证明或整机功能回归。

Linux Questa 对照测试 PASS，0 errors / 0 warnings。实际 16384×32-bit 单 bank 在 Vivado 2021.1 综合成功，16 RAMB36，0 RAMB18。

## 自动拆分限制解释

先尝试用专用 RAM 原语或分布式 RAM 实现数组；匹配失败后，工具可能将数组展开成独立存储位、写使能和读多路选择网络。dissolveMemorySizeLimit 限制这种回退展开的规模，避免不合适的 RTL 写法使网表、运行时间和内存开销骤增。它不是器件 BRAM 容量限制、地址空间限制或运行时限制。

上一轮错误给出的 524288 = 16384×32，262144 = 8192×32，是失败数组的位数及工具建议的允许展开值，不是日志已经报告的默认阈值。本次没有查询出默认阈值，不将其中任何数值称为默认值。

若整个 320 KiB L2 都保留且用 FF 实现，单存储位就需约 2,621,440 FF，尚未计选择/控制；KC705 只有 407,600 FF。正常 BRAM 映射约 80 RAMB36。提高拆分限制不会增加 FPGA 容量，也不替代正确的 RAM 编码。

## 本次完整顶层综合结果

Vivado 2021.1，Linux asicskl33，LSF 45423。`synth_design completed successfully`，synth_design 墙钟 26分40秒。无黑盒，CPU(cv32e40p_core)、FPU(fpnew_top)、FE、NPU 和 Macro 数字模型均在层级报告中。

| 资源 | 占用 | KC705 可用 | 比例 |
|---|---:|---:|---:|
| LUT | 157081 | 203800 | 77.08% |
| Slice Registers | 103353 | 407600 | 25.36% |
| BRAM36 等效块 | 110.5 | 445 | 24.83% |
| DSP48E1 | 107 | 840 | 12.74% |

寄存器项包含 102269 FF 与 1084 latch，不能全部写成 FF。BRAM 由 100 RAMB36 + 21 RAMB18 构成。

| 层级 | LUT | 寄存器资源 | RAMB36 | RAMB18 | DSP |
|---|---:|---:|---:|---:|---:|
| L2 l2_ram_multi_bank | 512 | 82 | 80 | 0 | 0 |
| NPU 核 kws_npu_stream_top | 21709 | 11232 | 15 | 16 | 91 |
| FE kws_fe_continuous_top | 4567 | 4297 | 3 | 5 | 4 |
| 含 FE/会话/接口的 abi2_kws_axi_top | 70125 | 69725 | 18 | 21 | 95 |
| Macro 数字行为模型 | 5088 | 1416 | 0 | 0 | 0 |

各行存在父子包含关系，不可直接相加。NPU 核 LUT 与旧 A100T 独立综合有差异，不能将不同器件/集成上下文的差异直接当成 RTL 退化。FE scratch SRAM 本次确认为 1 RAMB36，FE 总资源另含 PCM ring 和 ROM 表。

本次证明：临时 SRAM 写法可在完整顶层中映射 320 KiB L2 至 80 RAMB36；当前试验配置的综合资源总量没有超出 KC705。并未证明布局布线可收敛或该配置能直接上板。

## 仍需区分的限制

- 47 条 critical warnings 全为 Synth 8-5799：pad 三态被转换为逻辑。临时 pad 不是完成验收的 FPGA IO 实现，必须做 IOBUF/管脚/上下拉适配。
- 无板级时钟/管脚 XDC；OOC 综合不插入正常板级 IO Buffer，IOB=0 不是实际板上无 IO。
- 1084 个 latch 和门控时钟仍需 FPGA 实现审查；没有布局布线或目标频率保证。
- Macro 是验证模型：5088 LUT、0 DSP 是本次工具映射结果，不代表真实 ASIC CIM 面积、功耗或通用 Macro 完整行为。
- 完整顶层没有因替换 SRAM 而重跑 CPU/PCM 功能回归；本次功能检查仅针对 SRAM 原模型与替代模型。
- 并非所有数组使用 BRAM。kws_i2s_async_fifo 在此配置中占 9712 LUT、33444 寄存器资源、0 BRAM；这与 L2 不同，后续若优化资源需要保留 CDC/读延迟语义单独处理。未在本轮扩展修改。
- LUT 已达 77.08%，后续板级适配、时序与调试逻辑余量需要实测，不能只看 BRAM 余量。
