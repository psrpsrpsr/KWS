# kws-fullsoc-bram-probe-r1-20261108

独立 FPGA 试验，不替换正式 RTL。继承 kws-fullsoc-kc705-probe-r1-20261108 的 Linux 基线和临时 pad/时钟适配，通过 filelist 用 `tc_sram_fpga_probe.sv` 替代原 tc_sram。

## 结果

- Linux LSF 45423，normal/asicskl33，2 slots，作业 DONE；21:58:32–22:29:08，约30分36秒，包含对照仿真、单 bank 综合、整机综合与检查点写出。
- 原/新 SRAM 模型对照：10000 次随机操作、16 种写掩码、104 次复位，PASS，0 errors / 0 warnings。缩小阵列用于功能对照，实际 16384×32 阵列用于单 bank 综合。
- Vivado 2021.1 单 bank：16 RAMB36，综合成功。
- 完整 SoC + FE + NPU + CPU/FPU + Macro 数字模型：FULLSOC_SYNTH_COMPLETED，0 errors，无黑盒；157081 LUT、102269 FF + 1084 latch、100 RAMB36 + 21 RAMB18、107 DSP。
- 完整 L2：80 RAMB36；NPU 核：15 RAMB36 + 16 RAMB18；FE：3 RAMB36 + 5 RAMB18。
- 整机 synth_design 墙钟26分40秒，检查点已写出。

## 限制与后续

47 个 critical warnings 均为 pad 三态转换为逻辑。无板级 IO/时钟 XDC，无布局布线与时序签核，未用替代 SRAM 重跑 CPU/PCM 全流程。Macro 是行为模型，不代表 ASIC 面积/功耗。LUT 占77.08%，仍需板级适配和收敛验证。

本次资源总量未超出 KC705，但不能等同于可直接上板。I2S async FIFO 当前未映射 BRAM，另有1084 latch，均是后续 FPGA 实现审查项。

完整说明：[架构与试验报告](../../architecture/kws_fullsoc_bram_probe_20261108.md)。正式 RTL 和旧 release 均未修改。只本地提交，不推送远程。

## 证据

`releases/kws-fullsoc-bram-probe-r1-20261108/evidence.zip`：3129378 B，SHA-256 `37e29bcc97f14e1541cbf72e045e06014c84c4373792c85bb5cf799f76cbee96`。

包含最终试验源码、替代/原 SRAM、对照测试、构建脚本、全部本次日志、资源报告及 manifest.json。checkpoints.json 记录服务器 DCP 路径、大小及 SHA；大型 DCP 留在服务器试验目录，未纳入压缩包。复用时将 Tcl/csh 中绝对根路径替换为新的解压位置。使用 fullsoc.tcl 的替代源清单，不能将 source 中原 tc_sram 和替代模块同时编译。
