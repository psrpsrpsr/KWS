# ABI2 NPU V3 的版本命名与 I2S 时钟约定

当前生产实现以 Linux `kws_v3_fullsoc_cpu_20261102` 实际仿真源码为基线；Windows 的 `soc/pulp_npu_v3` 仅为 I2S 外部模式参考资料，不作为发布目标、不替换生产模型。

统一阅读名称：**ABI2 NPU V3 / STR1 会话协议**。产品 V3、模型镜像 ABI 2.1、STR1 会话线上格式 1.1 是不同版本轴，不能为了显示一致而改为同一个数字。生产代码统一使用 `STR1_SESSION_ABI_VERSION` / `KWS_STR1_SESSION_ABI_VERSION`；生成的 `ABI_VERSION` / `KWS_ABI_VERSION` 仅作为旧源码兼容名，值仍为 0x00010001。模型和量化 ABI 不变。历史 release、标签和文档保留原始版本。

默认时钟源为 SoC 内部（CLKCFG 高 8 位为零，低 24 位为平台分频）。现有完整 SoC 固件仍使用 0x00000005。外部源必须显式填 0x30000000；低 24 位非零、混合时钟源、描述符直接开启时钟使能均拒绝。外部设备需输出 BCLK/WS；SoC 对应 pad 输出使能关闭。软件不能仅根据同名引脚判定设备是时钟输出端。

外部模式使用 SYS 域失钟监视器：SYS 必须足够快地采样 BCLK（严格大于两倍 BCLK，工程建议至少四倍），连续 65536 SYS 周期未观察到边沿即报告故障并请求 STOP。25 MHz 对应约 2.62 ms，12.288 MHz 对应约 5.33 ms；该门槛不是采样率测量。内部模式不启用监视器。

失钟恢复采用用户选择的保守语义：报告 stream/resource fault，维持 busy/所有权隔离，不伪造 drain、idle、ACK 或退休计数。外部 BCLK 恢复后，串行状态机接收 STOP，真实排空并完成回收；需要新会话才能恢复推理。若时钟永久不恢复，须系统复位，不承诺 ABORT/reclaim 可以在无 BCLK 时自行完成。保留已接受事务及 valid/ready 语义，不通过跨域组合屏蔽 valid 丢弃在途数据。

配置时 PER 必须运行；外部模式可在配置完成后停止 PER，但 SYS 必须持续运行。内部模式需保留产生 BCLK/WS 的时钟路径。门控策略和 FPGA/ASIC 时钟约束须按平台另行签核。
