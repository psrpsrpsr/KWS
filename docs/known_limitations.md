# v0.1 当前限制

当前仓库已经具备单 Macro 的真实 payload 功能闭环；行为 memory 和 Macro 可以
替换，但仍不是量产级 NPU 实现。

## 已具备

- AXI-Lite descriptor、START、sticky DONE/ERROR、IRQ pending 和清除；
- 单 descriptor 在途约束及 weight → input → Macro → quant → writeback 控制；
- 32-bit AXI4-compatible single-outstanding memory master；
- AXI read payload 到独立 input/weight operand buffer 的真实数据路径；
- 数据准确的 signed INT8 DOT Macro behavior model；
- signed INT24 到 INT8 的取整、zero-point 与饱和；
- 成功 B response 后才产生 writeback completion、DONE 和 IRQ；
- 带确定性 AR/AW/W ready stall 的 memory model、真实 memory readback、guard
  byte、逐拍读地址和精确 read/write count 检查；
- RTL actual trace 与软件 golden trace 比较；
- 故意与旧地址 seed 结果不同的混合正负 payload 向量；
- XSIM compile、量化/Macro DOT 边界单测和真实 payload 端到端 smoke 回归入口；
- VCS 编译/执行 backend 入口。

## 尚未具备

- 真实 Macro RTL 及其物理 programming/timing wrapper；
- AXI burst 合并、多 outstanding、ID/乱序、cache/QoS 等性能能力；
- timeout 后安全 drain/abort；`NPU_ERR_TIMEOUT` 当前保留但不可达；
- AXI error injection、Macro error/tag mismatch、reset during transaction 等完整
  负向回归；
- 形式化 ready/valid assertion、功能覆盖率和 gate-level/SDF 验证；
- 授权 Linux/VCS 环境的首次实机验证；
- 2/4 Macro、tiling/AGU、partial-sum buffer、算子融合和性能优化。

## 下一步顺序

1. 增加 DMA/Macro 错误注入、协议 assertion、reset 和边界回归。
2. 冻结 timeout drain/abort 契约并实现 watchdog。
3. 在授权 Linux 环境执行 `make regress SIM=vcs`。
4. 用真实 Macro RTL + wrapper 替换行为模型并重跑同一回归。
5. 增加 burst/data reuse，再扩展到 2/4 Macro。
