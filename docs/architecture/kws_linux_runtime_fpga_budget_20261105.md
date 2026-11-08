# Linux 仿真耗时与 FPGA 资源评估（2026-11-05）

本页区分已测量数据、代码容量和选型预算。Linux 权威工程为 `/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_20261102`；Windows `pulp_npu_v3` 仅供 I2S 实现参考。

## 仿真耗时

本轮修复后的 Linux 实测（均冷编译、不复用旧库）：

| 用例 | 编译命令合计 | 展开及仿真 run | 所有 runner 命令合计 | 结果 |
|---|---:|---:|---:|---|
| 20k PCM，LSF 981895 | 15.83 s | 1393.71 s（23分14秒） | 1413.13 s（23分33秒） | PASS，24 records |
| CPU STOP，LSF 981896 | 14.00 s | 1231.23 s（20分31秒） | 1247.00 s（20分47秒） | PASS，9 records |

命令合计不含环境初始化和队列等待；整作业实际时间略长。两项 0 errors / 288 warnings。以下保留历史数值用于比较，不替代本轮报告。

历史冻结报告 `releases/kws-v3-fullsoc-cpu-r1-20261102/assets.zip`：

| 测试 | Questa run 命令墙钟 | 覆盖 |
|---|---:|---|
| 20,000 PCM 正常结束 | 1417.53 s，约 23 分 38 秒 | 真 CPU，24 records，全部 logits 校验，释放及 ACK |
| CPU 消费 8 条后 STOP | 1289.48 s，约 21 分 29 秒 | 最终 9 records，在途排空及 ACK |
| 80 个编译组 | 合计 28.21 s | 原始 fullsoc_lsf3 编译命令耗时，不是整次功能 PASS |

之前文字记录的 STOP “21 分 7 秒”与冻结 runner 不一致，本页以 runner 的 1289.48 s 为准。上述 run 命令含展开/启动，不含 LSF 排队；成功测试复用了编译库。规划单用例约 25–30 分钟、两例串行约 45–60 分钟；集群负载和工具版本会改变耗时。48k 整芯片长流未实测，不能用旧子系统时间替代。

原环境为 Questa 2021.4_2 64bit，LSF normal/asicskl33，1 slot、申请 8 GiB、60 分钟作业上限；8 GiB 是申请值，不是已测峰值。应通过 bsub 执行，不在登录节点直接启动 EDA。

## 已知资源

历史 V3 `kws_npu_stream_top` 在 xc7a100tcsg324-1 上的独立 OOC 综合：19,589 LUT、11,440 FF、91 DSP、15 RAMB36 + 16 RAMB18（23 个 36Kb 等效块）。来源 `build/kws_v3/sta_npu_r1/reports/npu/utilization.rpt` 及冻结 V3 release。

该顶层不包含完整 SoC、FE、padframe、CPU/FPU 或 Macro 的数字等效运算实现。不能称为“整套 SoC/NPU 占用”。报告是布局布线前结果，临时 IO hold 为负，不代表板级收敛。新 I2S 监视器尚未重做综合。

当前 SoC L2 实例：4 × 16384 × 4 B + 2 × 8192 × 4 B = 327680 B = 320 KiB。地址合法窗口大于实例容量时不能用地址范围推断实体容量。若按 1024×32 的 RAMB36 映射，L2 约需 80 个 36Kb 块，具体取决于 FPGA RAM wrapper。NPU/FE/I2S 逻辑 RAM 账本 66300 B 与这 320 KiB 分属不同层次；NPU 的 23 个实体块也不能再与其逻辑容量重复相加。

Macro 在 RTL 仿真中由行为模型提供，FPGA 上需要可综合的 DSP/BRAM 等效模块或外接真实 Macro。N32/M4 的直接并行数字实现会包含 128 个 8-bit 乘法项，但是否用 128 个 DSP、LUT 打包或复用取决于实现和时序要求；目前没有最终综合数。

## 开发板建议

首选 XC7K325T 等级的 **KC705 / Genesys 2**，约 203,800 LUT、407,600 FF、840 DSP、445 个 RAMB36（约 1.96 MiB 原始块 RAM 位容量）。这是为 CPU/FPU、FE、Macro 数字替代和 ILA 保留余量的选型建议，不是已证明的最低资源要求。

需要更大调试余量可考虑 KCU105（XCKU040）：242,400 LUT、484,800 FF、600 个 36Kb 块 RAM。选择前核对许可证、FMC/扩展 IO 电压、时钟引脚和音频模块连接。外接 DDR 容量不能直接替代本设计中的 L2/片内并行存储；那需要总线/控制器改造。

不建议依据 NPU 单核能综合到 A100T 就将 A100T 或 Zynq-7020 视为完整 SoC 的稳妥平台。下一步选定具体板卡后，应做整机综合，替换 ASIC 存储/FLL/门控单元、实现可综合 Macro 等效模块并完成布局布线；这才会得到可信的整机资源表。

官方资料：
- [AMD 7 Series DS180](https://docs.amd.com/api/khub/documents/2LByHkO~nSZXcei2D55fTg/content)
- [Digilent Genesys 2](https://digilent.com/shop/genesys-2-amd-kintex-7-fpga-development-board/)
- [AMD KCU105 资源表（仅引用 Available 列，不引用其示例设计占用）](https://docs.amd.com/api/khub/documents/o3JEZVP6v4S_hBY6g_uh_Q/content)

2026-11-08 后续实测：已在 Linux 对 KC705 进行完整顶层综合尝试，尚未成功；具体 RAM 映射及工具问题见 [综合试验报告](kws_fullsoc_kc705_synthesis_probe_20261108.md)。原资源建议仍不是整机容量验收结论。

2026-11-08 第二次试验：独立替换 L2 SRAM 后，整机 OOC 综合通过，详见 [BRAM 替代与整机资源](kws_fullsoc_bram_probe_20261108.md)。这是临时 FPGA 配置的综合证据，正式 RTL 尚未吸收适配，也未完成板级实现。
