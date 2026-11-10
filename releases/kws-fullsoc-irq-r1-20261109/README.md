# STR1 结果中断 / CPU WFI 证据

本轮版本 `kws-fullsoc-irq-r1-20261109`，运行日期2026-11-09，复核归档日期11-10。
模型与数值仍为 V3 VB31/N32M4/ABI2，新增结果发布通知和裸机中断等待。

`evidence.zip` 共7443618 B、2211项文件，SHA-256：

```text
389d84a5e8ce969fb631bf591aba71b716224ed64a4f9234c8cb96e4a6ad55f9
```

`manifest.json` 保存每项大小/SHA；`summary.json` 保存实际会话记录数、中断/
睡眠计数、耗时及失败情况；本地全部校验结果见 `verification.log`。
Linux原始归档在工程的 `build/fullsoc_irq_evidence_20261109/`。

四项完整 SoC 均通过：24条/拒绝恢复/AXI等待、真实48k的199条、环满后两次
恢复24＋18＋18条，以及轮询兼容24条。真实CPU执行全部配置、IRQ处理和
逐logits校验；I2S输入、SRAM及Macro为前述仿真环境，不是板级启动或物理功耗证明。

包含最终源码、静态includes、C ELF/反汇编/SREC、生成TB、真实音频fixture、
原始与最终测试输入、单元测试、LSF记录和失败guard快照。采集脚本逐个核对
所有成功/失败报告中编译源的原始SHA均可在包内恢复。没有work库、波形或编译器发行包。
Git换行规范可能与现场字节不同，核对历史哈希应使用归档内原始快照。

重跑时使用本版本独立checkout，将fixture恢复到 `build/fullsoc_real_vb31_20261108/`，
按 [运行说明](../../scripts/fullsoc/README.md) 指定已有 RISC-V GCC，经LSF提交新输出目录。
不覆盖现有工作区，也不复用其他版本的编译库。实际命令保存在各个report和submission中。

详细改动、实际数据与限制见 [版本记录](../../docs/versioning/versions/kws-fullsoc-irq-r1-20261109.md)
和 [中断接口说明](../../docs/architecture/kws_stream_result_irq_r1.md)。旧release保持不变。
