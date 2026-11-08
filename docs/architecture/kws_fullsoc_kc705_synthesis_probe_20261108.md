# 完整 SoC + FE + NPU + Macro 的 KC705 综合试验（2026-11-08）

## 本次要回答的问题

此前可核对的 Vivado 资源报告仅覆盖 `kws_npu_stream_top`，并非完整芯片：19,589 LUT、11,440 FF、91 DSP、15 RAMB36 + 16 RAMB18。不能用该数字证明完整 SoC 可以装入开发板。

本次选择 KC705 器件 `xc7k325tffg900-2`，从 Linux 当前仿真工程建立隔离副本，实际提交 Vivado 综合。正式 Linux RTL 和 Windows `soc/pulp_npu_v3` 参考目录均不修改。

## 试验边界

权威工程：`/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_20261102`。

试验目录：上述目录下 `build/fullsoc_kc705_probe_20261108`。699 个显式输入源文件在试验修改前与 Linux 当前文件 SHA-256 全部一致；递归 include 缺项从 Linux 工程补入。保留 CPU/FPU 默认配置、SoC、FE、NPU，顶层连接 `abi2_cim_macro_model`。

Macro 是验证用数字行为模型，不是真实 ASIC CIM 宏，也尚不是完成验收的 FPGA 替代核。即使综合成功，其数字资源也不能换算成 ASIC Macro 面积或功耗。

使用 `EXTERNAL_CLOCK` 绕开 ASIC FLL，OOC 模式仅探索资源映射；没有 KC705 管脚约束、MMCM/BUFG 完整方案、布局布线或时序签核。pad 三态替代不实现动态上下拉，最终需要板级处理。

## 实际运行与发现

Windows Vivado 2021.1 的 Synthesis/目标器件许可证不可用；改在 Linux LSF `normal/asicskl33` 上运行，每次 2 slots、60 分钟上限，服务器 2021.1 许可证可用。

| 尝试 | LSF Job | 结果与处理 |
|---|---:|---|
| 初次 | 44754 | 冻结包遗漏 `.sv` 命名的 include，补齐依赖 |
| R2 | 44797 | 遗漏 `.v` 头文件，扩大递归依赖扫描 |
| R3 | 44819 | 仿真清单包含 DPI 测试台，从综合清单排除 tbtools |
| R4 | 44847 | `EXTERNAL_CLOCK` 去掉 `pad_ref_clk` 端口后仍有连接引用，在副本中修正 |
| R5 | 44863 | 试验包装顶层末尾逗号错误，修正生成结果 |
| R6 | 44900 | ASIC pad 的 `rpmos` 不可综合，副本改为三态 IO，无上下拉语义 |
| R7 | 44918 | L2 `tc_sram` 不能推断 BRAM，停止综合 |
| R8 | 44954 | 同样报 SRAM 推断错误，随后 signal 11 段错误，退出码 139 |

R7 第一条错误是 `[Synth 8-3391]`：单个 16384×32-bit SRAM 的 524,288 bit 未能匹配块 RAM/分布式 RAM 模板，拆成独立位的大小又超过默认限额。后续接口 `req/wen/wdata` 的层级解析失败不能脱离此首错单独判为总线设计错误。没有依据将这一失败称为 FPGA 容量不足。

2023.1.2 明确报告 RAM 对异步复位敏感，不匹配 BRAM 模板；不能因其早期日志出现 done synthesizing 就视为最终 RAM 映射成功。随后工具发生段错误，LSF 记录退出码 139，作业 21:21:30–21:27:24，峰值内存 8.1 GiB。没有 utilization 报告或成功检查点，也没有修复 fpnew 的结论。

## 如何获得可信的容量结论

需要提供 FPGA 存储映射：保留 L2 一拍响应、字节写使能和总线握手，使用能推断 BRAM 的 RTL 或 XPM，并对 RAM 适配做等价/功能检查。不能只提高 dissolveMemorySizeLimit 让 320 KiB L2 变成大量触发器。

随后完成 pad/时钟映射，验收 Macro 数字替代核，再跑保留 CPU/FPU 的整机综合；检查层级中没有黑盒或意外裁剪后，才比较 LUT、FF、DSP、BRAM。布局布线及板级约束是“资源放得下”之后的另一个验收条件。

KC705 的容量为 203,800 LUT、407,600 FF、840 DSP、445 RAMB36。仅作数量级参考：既有 NPU 的 23 RAMB36 等效块加上按 1024×32 映射的 L2 约 80 块，约为 103/445 = 23.1%；这不是整机综合结果，不含全部模块，也不证明时序可收敛。
