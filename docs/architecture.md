# 单 Macro NPU v0.1 架构

## 1. 目标与当前状态

v0.1 的唯一端到端目标是：CPU 提交一个 descriptor 后，NPU 自动完成权重和输入搬运、单 Macro 计算、24-bit 结果量化、INT8 写回，并以 sticky 状态和中断通知 CPU。

本文定义的是首版集成契约。当前 RTL 已用 AXI memory model 跑通真实 payload
数据路径；Macro 仍是可替换的行为模型，真实 Macro RTL 尚未接入。详细补充约定
见 [data_path_spec.md](data_path_spec.md)。

v0.1 有意限制为：

- 单 Macro、单 descriptor in-flight；
- 32-bit AXI-Lite 控制面和 64-bit 系统地址；
- 每个 descriptor 从输入和权重各读取 `element_count` 个 signed INT8 元素，
  当前实现范围为 `1..256`；
- v0.1 只接受 DOT opcode；
- Macro 返回一个 signed 24-bit accumulator；
- 后处理生成一个 signed INT8 结果并写回一个字节；
- 暂不包含 2/4 Macro 调度、descriptor ring、多上下文或性能优化。

## 2. 数据与控制路径

```text
CPU / driver
    │  AXI-Lite: descriptor registers + START
    ▼
axi_lite_regs ── descriptor_queue ── npu_single_macro_ctrl
                                         │
                       ┌─────────────────┼──────────────────┐
                       ▼                 ▼                  ▼
     AXI memory ↔ dma_engine → operand_buffer → Macro behavior RTL
                       ▲                              │ signed INT24
                       │                              ▼
                       └──────── writeback ← INT24→INT8 quantizer
                                                      │
                                                      ▼
                                           completion status + IRQ
```

模块职责如下：

| 模块 | 责任边界 |
|---|---|
| `axi_lite_regs` | AXI-Lite 访问、descriptor shadow 寄存器、START 原子快照、sticky DONE/ERROR/IRQ |
| `descriptor_queue` | 控制面与执行控制器之间的一项 ready/valid 缓冲；不承担多任务排队 |
| `npu_single_macro_ctrl` | 保存当前 descriptor，按阶段发 DMA/Macro 命令，汇总错误并产生一次 completion |
| `dma_engine` | 通过 single-outstanding AXI4 narrow transfer 搬运真实 byte payload，并等待 read/B response |
| `operand_buffer` | 保存最多 256 个 signed INT8 input 和 weight，向 Macro 提供按 index 读取 |
| `macro_behavior_model` | 从 operand buffer 逐项执行 signed INT8 DOT，在真实 Macro RTL 接入前提供数据准确模型 |
| `int24_to_int8_quant` | signed 24-bit accumulator 的定点缩放、舍入、zero-point 和饱和 |
| `npu_top` | 只负责实例化和连线，不复制子模块算法或控制状态机 |

## 3. 一次任务的生命周期

控制器按以下顺序运行：

1. `IDLE` 接收并锁存一个 descriptor；`element_count == 0` 进入错误完成。
2. `WEIGHT_REQ/WAIT`：从 `weight_addr` 发起长度为 `element_count` 的权重读取。
3. `INPUT_REQ/WAIT`：从 `input_addr` 发起相同长度的输入读取。
4. `MACRO_REQ/WAIT`：向 Macro 提交 opcode、元素数和 tag；Macro 从本地
   operand buffer 读取真实 payload，并返回 signed 24-bit 响应。
5. `POST_OP`：应用 descriptor 中的量化参数。
6. `WRITEBACK_REQ/WAIT`：通过 AXI 向 `output_addr` 写一个 signed INT8，收到
   成功 B response 后才完成。
7. `COMPLETE` 或 `ERROR`：产生一次 completion，更新 sticky 状态并按配置拉高中断。
8. 返回 `IDLE`，等待 CPU 清状态并提交下一项任务。

所有请求通道遵循 ready/valid：发送者在 `valid && !ready` 时保持 payload 不变，只在 `valid && ready` 同周期完成一次传输。所有等待状态都必须接受任意周期的反压。

## 4. 数值约定

输入到后处理模块的是二进制补码 signed 24-bit accumulator。量化参数为 signed 16-bit multiplier、5-bit right shift 和 signed 8-bit output zero-point：

```text
product = accumulator * quant_multiplier
scaled  = round_half_away_from_zero(product / 2^quant_shift)
biased  = scaled + output_zero_point
result  = clamp(biased, -128, 127)
```

`quant_shift == 0` 时不做移位或舍入。饱和标志在 v0.1 中只用于可观测性，不单独作为任务错误。

## 5. 完成、错误和复位

- `BUSY` 是执行控制器的实时状态。
- 成功 completion 设置 `DONE`；失败 completion 设置 `ERROR` 和 `ERROR_CODE`。
- 每次 completion 都设置 `IRQ_STATUS.PENDING`；只有 `CONTROL.IRQ_ENABLE` 为 1 时外部 IRQ 才拉高。
- `DONE`/`ERROR` 与 IRQ pending 分别 sticky，必须显式清除；接受新的 START 也会清除上一任务的 sticky 状态。
- `rst_ni` 为低有效异步复位；复位后无任务、无中断、无错误，descriptor shadow 使用 RTL 定义的安全默认值。

错误传播遵循“首个决定性阶段错误结束当前任务”的原则。DMA、Macro/tag、descriptor、protocol 和 timeout 使用统一错误码；具体编码见 [interfaces.md](interfaces.md)。

## 6. v0.1 端到端完成标准

只有同时满足以下条件，才可宣称“单 Macro RTL 端到端完成”：

- 软件只写一个完整 descriptor 并触发一次 START；
- 输入和权重读取经过 RTL 数据路径，而非 testbench 越过接口注入最终结果；
- Macro 行为模型下的 RTL 输出与软件 golden trace 完全一致；
- signed 24-bit 到 INT8 的舍入和正负饱和边界一致；
- 输出写回预期地址，CPU 观察到 DONE/IRQ 并可清除；
- 正常、反压、非法 descriptor、DMA/Macro 错误和边界回归通过；
- 行为模型替换为真实 Macro RTL 后重新通过适用回归。

host mock、单元编译成功或顶层 stub 可 elaboration 都只是中间里程碑，不等同于上述完成标准。
