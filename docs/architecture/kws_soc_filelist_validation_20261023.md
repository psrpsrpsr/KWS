# CAF1 NPU 的 SoC 文件清单与边界运行检查

历史说明：本文为升级前检查，保留旧 mailbox 拒绝 STR1 等证据。
新版正式清单、协议和连接已按[2026-10-24 实施记录](../plans/kws_str1_soc_upgrade_20261024.md)
修改；当前架构见[STR1 ABI 1.1](kws_soc_str1_v1_1.md)。本页旧测试不证明新源码。

日期：2026-10-23。结论：新 NPU 已能通过现有 SoC 的普通张量任务接口运行；
现有默认 SoC 清单和任务协议尚不能直接启动 CAF1 持续监听。用户提供的 SoC 源文件保持原样。

## 实际检查范围

读取 `soc/pulp_npu_v2/rtl.json`、`sim.json`、两份 `sources.txt` 和对应 RTL。
RTL 清单包含 57 组、677 个文件；仿真清单包含 79 组、778 项（777 个不同文件）。
所有源文件存在，TXT 与 JSON 顺序一致。审计记录保存清单和逐源文件 SHA-256。
JSON 的组级宏定义、include 路径、依赖顺序仍是构建输入，不能只复制 TXT 就当作完整编译命令。
仿真清单包含 TARGET_VCS 等配置，本次没有将整份清单强行作为 XSim 工程运行。

原清单引用 `rtl/pulpissimo/working_dir/npu_v1/` 下的旧 NPU；新生产入口为
根仓库 `rtl/v1/soc/files.f`。审计工具仅在 build 中生成候选替换清单：保留 adapter，
将其余旧 NPU 源替换为根仓库版本，避免同名 package/core/top 重复定义。
候选 RTL / SIM 清单分别为 703 / 804 项；这只是接入材料，不代表完整工程编译通过。

## 已执行任务

`tb/v1/soc/kws_soc_boundary_tb.sv` 实例化用户提供的原版 `soc_task_mailbox`、
`abi2_kws_pulp_adapter`、`soc_npu_dma_guard`、AXI interface/package，以及新 NPU top。
测试平台经公开 AXI-Lite portal 装载 CAF1 模型及 69 条有限窗指令，随后经 mailbox
提交两条普通任务；每条从 L2 读取 4040 B 特征并写回 16 B 结果。
两条任务全部完成，12 个 INT8 logits 均与冻结参考值逐字节一致，完成结果被正常 ACK。
没有通过层级改写模型 RAM 来替代装载协议。

同一测试继续提交两种 STREAM 请求：

| 请求 | 实际结果 | 含义 |
|---|---|---|
| STR1、input_bytes=0、output_capacity=0 | mailbox 错误 4 / BAD_LENGTH | 旧准入固定要求 4040/16 |
| 改成旧长度，但保留 STREAM flag | mailbox 错误 6 / BAD_RESOURCE | 旧协议不接受该 flag/资源合同 |
| NPU audio capability bit1 | adapter 后为 0 | 旧适配器只保留 bit0 |

该测试共 35 项检查、7,627,661 个仿真周期，通过记录为
`build/kws-stream-rtl-20261023-173152-743a7a8f/report.json`。
周期包含模型装载、指令装载和测试驱动开销，不能当成单次算法延迟。

另一个 NPU 顶层混合测试通过“普通任务 → 异步 I2S PCM 流 → 普通任务”：
16,416 个选中声道样本产生 102 帧 FE 特征，4080 个特征字节及 2 组 logits 与参考一致。
该测试的 CU 资源管理器、L2 和 I2S 并行源由行为模型提供，证明 NPU 侧功能；
它不等于真实 SoC mailbox 已能提交 STREAM。

## 完整 SoC 仍需修改的位置

1. 正式构建采用根仓库新 NPU 清单；保留现有 adapter，移除旧 NPU 重名源。
2. 在专用 CAF1 配置显式打开 CU、AUDIO_TASK、I2S_STREAM 三开关，并逐层传递 I2S PER_ID。
   现默认 N_I2C=0、N_I2S=1 对应 PER_ID=3，与新 NPU 默认值一致，但不应依赖隐式默认。
3. mailbox 增加版本化 STR1 分支：独立检查 descriptor、长度、资源；STREAM 最终 bytes=0，
   普通任务仍为 16。每窗口记录写 L2 ring，不产生每窗口邮箱完成。
4. adapter 与 interconnect 放行 audio capability bit1，并允许持续任务只占用 I2S bit4，
   不沿用旧有限音频同时要求 UART 的路径。
5. 修正 DMA guard 的 quiesce 封口时机：先允许已接管任务完成必要尾部事务，
   backend 排空后再阻止新地址；不能在 STOP/结果写回前阻断 AXI，造成回收死锁。
6. 按真实时钟、最大音频积压和 AXI 延迟配置资源回收预算。默认 65535 周期在 25 MHz
   下仅 2.62 ms；目前没有证明它覆盖最坏尾部。
7. 将 Macro 接口连接到实际仿真模型/实体，补 CPU 软件、I2S PCM 位格式及 16 kHz 时钟配置。

现有 `tb_pulp_simple` 未显式启用上述 NPU 开关，也没有提供本任务需要的 Macro 连接。
本次未运行完整 CPU 固件启动、全局互连、中断与缓存一致性验证，未进行 SoC 综合、
CDC/STA 或物理 Macro 签核。因此不能宣称“默认 SoC 已开箱运行持续识别”。

## 重现入口

```text
python tools/audit_kws_soc_filelist.py
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/boundary_files.f --top kws_soc_boundary_tb --fixture build/kws_soc_v1/fixture --include-dir soc/pulp_npu_v2/rtl/axi/include --timeout 1200
```

先恢复本版 release 资产及所需用户 SoC 文件。归档保存本次使用的 SoC 边界源码原字节，
完整 SoC 工程仍由用户目录管理。本报告建议下一步实施上述 1–6 项集成改动，
再通过真实 mailbox 提交 STR1 跑通资源 CLAIM、PCM、L2 ring、STOP/ABORT 的闭环。
