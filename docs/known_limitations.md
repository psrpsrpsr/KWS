# v0.1 当前限制

当前仓库已经具备单 Macro 的控制流行为闭环，但还不是最终真实数据通路。交付和日报中应区分以下边界。

## 已具备

- AXI-Lite descriptor 配置、START、sticky DONE/ERROR、IRQ pending 和清除；
- descriptor 队列及单任务在途约束；
- weight DMA、input DMA、Macro、量化、writeback 的顺序控制；
- signed INT24 到 INT8 的取整、zero-point 与饱和；
- 行为模型 writeback 与生成的 golden output 自动比较；
- 软件寄存器、驱动、host mock smoke、向量生成及比较器正反例；
- XSIM 的独立 `xvlog`/`xelab`/`xsim` 回归入口，以及量化单测、单 Macro
  smoke 和 golden writeback 比较；
- 无外部 HDL 工具时可运行的结构检查，并明确报告 RTL 仿真为 `INCOMPLETE`。

## 尚未具备

- `dma_engine` 尚未连接真实 AXI memory master，也不读取 `.hex` payload；
- `macro_behavior_model` 使用输入、权重地址低字节作为确定性数据种子；
- 尚未输出 RTL actual trace，因此还没有完成 Jackey 软件 trace 与 RTL trace 的 M4 对比；
- 控制器等待 DMA/Macro 的状态尚未实现阶段 timeout，`NPU_ERR_TIMEOUT` 当前不可达；
- 顶层 testbench 尚未覆盖 AW/W 分离、B/R 反压、WSTRB、非法地址、重复 START 和错误注入；
- VCS 后端命令已经预留，但尚未在授权 Linux/VCS 环境完成首次验证；
- 尚未接入真实 Macro RTL，也未进行 2/4 Macro 扩展。

## 下一步顺序

1. 在授权 Linux 环境执行 `make regress SIM=vcs`，完成 VCS 后端首次验证并纳入每日回归。
2. 为 DMA 增加 memory adapter/模型，让输入和权重 payload 真正进入 Macro 接口。
3. 定义并输出 RTL actual trace，接入 `compare_trace.py`。
4. 加入每阶段 timeout、错误注入、反压与非法 descriptor 回归。
5. 用真实 Macro RTL 替换行为模型，并重跑同一套向量与比较流程。
