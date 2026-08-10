# 单 Macro NPU v0.1 接口契约

本文件是软件、RTL 和 testbench 的共同接口基线。C 侧常量位于 `sw/include/npu_regs.h`，SystemVerilog 类型位于 `rtl/common/npu_types_pkg.sv`；修改任一方时必须在同一变更中同步另一方及相关测试。

## 1. 基本总线约定

- 控制面为 32-bit AXI-Lite，寄存器地址按 byte 编址，合法访问自然 4-byte 对齐。
- 数据面为 64-bit address、32-bit data 的 single-outstanding AXI4 功能子集；
  当前只发 single-beat byte narrow transfer，详见
  [data_path_spec.md](data_path_spec.md)。
- 当前寄存器值按 little-endian CPU/MMIO 约定表达。
- descriptor 中的系统地址为 64-bit byte address；软件先写 low word，再写 high word。
- descriptor shadow 寄存器可分多次更新，只有成功接受 START 时才原子快照到执行队列。
- 写只读、未映射地址，或在 busy/queue full 时 START，返回 AXI-Lite `SLVERR`，且不得覆盖已提交 descriptor。

## 2. 寄存器表

| Offset | 名称 | 访问 | 定义 |
|---:|---|:---:|---|
| `0x00` | `VERSION` | RO | `0x0001_0000`，编码为 major `[31:24]`、minor `[23:16]`、patch `[15:0]` |
| `0x04` | `CONTROL` | RW/W1P | bit 0 START；bit 1 IRQ_ENABLE；bit 2 IRQ_CLEAR；bit 3 STATUS_CLEAR |
| `0x08` | `STATUS` | RO | bit 0 BUSY；bit 1 DONE；bit 2 ERROR；bit 3 DESC_QUEUE_FULL |
| `0x0c` | `IRQ_STATUS` | RO | bit 0 PENDING |
| `0x10` | `INPUT_ADDR_LO` | RW | input byte address `[31:0]` |
| `0x14` | `INPUT_ADDR_HI` | RW | input byte address `[63:32]` |
| `0x18` | `WEIGHT_ADDR_LO` | RW | weight byte address `[31:0]` |
| `0x1c` | `WEIGHT_ADDR_HI` | RW | weight byte address `[63:32]` |
| `0x20` | `OUTPUT_ADDR_LO` | RW | output byte address `[31:0]` |
| `0x24` | `OUTPUT_ADDR_HI` | RW | output byte address `[63:32]` |
| `0x28` | `ELEMENT_COUNT` | RW | `[15:0]` 有效，必须非 0 |
| `0x2c` | `QUANT_MULTIPLIER` | RW | `[15:0]` 为 signed two's-complement multiplier |
| `0x30` | `PARAMS` | RW | 量化、opcode 和 tag 打包，见下表 |
| `0x34` | `ERROR_CODE` | RO | `[7:0]` 有效；无错误为 0 |

所有未定义位读为 0，软件写入时必须为 0。

### CONTROL 语义

| Bit | 名称 | 语义 |
|---:|---|---|
| 0 | START | write-one pulse。成功时快照全部 descriptor 字段并开始任务 |
| 1 | IRQ_ENABLE | retained RW。控制外部 IRQ，不阻止 `IRQ_STATUS.PENDING` 记录 completion |
| 2 | IRQ_CLEAR | write-one pulse。只清 `IRQ_STATUS.PENDING` |
| 3 | STATUS_CLEAR | write-one pulse。清 DONE、ERROR 和 ERROR_CODE；也可称 DONE_CLEAR |

成功接受 START 时硬件自动清旧 DONE、ERROR、ERROR_CODE 和 IRQ pending。若 START 因 busy/queue full 被拒绝，则返回 `SLVERR` 且不清旧状态。

### PARAMS 位域

| Bits | 字段 | 类型/范围 |
|---:|---|---|
| `[4:0]` | `quant_shift` | unsigned，0–31 |
| `[7:5]` | reserved | 写 0 |
| `[15:8]` | `output_zero_point` | signed 8-bit，-128–127 |
| `[17:16]` | `opcode` | 2-bit enum；v0.1 只接受 DOT |
| `[23:18]` | reserved | 写 0 |
| `[31:24]` | `tag` | unsigned 8-bit，原样随命令和响应传播 |

Opcode 编码必须与 `macro_opcode_e` 一致：

| Value | Opcode | 说明 |
|---:|---|---|
| 0 | `NOP` | 保留；v0.1 descriptor 拒绝 |
| 1 | `DOT` | v0.1 主路径点积操作 |
| 2 | `ADD` | 保留；v0.1 descriptor 拒绝 |
| 3 | `MUL` | 保留；v0.1 descriptor 拒绝 |

## 3. Descriptor 逻辑结构

```text
input_addr             u64, 4-byte aligned and non-zero
weight_addr            u64, 4-byte aligned and non-zero
output_addr            u64, 4-byte aligned and non-zero
element_count          u16 field, implemented range 1..256
quant_multiplier       s16
quant_shift            u5, 0..31
output_zero_point      s8
opcode                 u2
tag                    u8
```

v0.1 中 input/weight 都是 linear signed INT8，所以 DMA 长度（byte）与
`element_count`（element）数值相同。Macro 执行
`sum(input[i] * weight[i])`，返回一个 signed 24-bit accumulator，最终向
`output_addr` 写回一个 INT8。`tag` 用于检测响应错配；DMA 或 Macro response
tag 不同即为 protocol error。

`irq_enable` 是 C 驱动提交策略，不属于硬件 descriptor payload：驱动用它决定 START 写入时 `CONTROL.IRQ_ENABLE` 的值。

## 4. 软件提交顺序

软件应严格遵守以下顺序：

1. 读取 VERSION 并检查兼容性。
2. 确认 STATUS.BUSY 和 STATUS.DESC_QUEUE_FULL 均为 0。
3. 清理上一任务的 IRQ/status sticky 位。
4. 写完三个 64-bit 地址和所有剩余 descriptor 寄存器。
5. 执行平台所需的 MMIO/memory fence。
6. 最后写 CONTROL.START，并按需同时置 IRQ_ENABLE。
7. 检查 AXI-Lite write response；`SLVERR` 表示 descriptor 未被接受。
8. 轮询 DONE/ERROR，或在收到 IRQ 后读取状态。
9. ERROR 为 1 时读取 ERROR_CODE；消费结果后分别清 IRQ 和 status。

`sw/src/npu_driver.c` 实现了该顺序。当前回调 API 的 `write32` 不返回 AXI response，因此接入真实 AXI adapter 时，应在 adapter 层把总线写失败转化为平台错误；读 STATUS 只能降低竞态概率，不能替代 START 的 write response。

## 5. 错误码

| Code | C 名称 | RTL 名称 | 含义 |
|---:|---|---|---|
| 0 | `NPU_HW_ERROR_NONE` | `NPU_ERR_NONE` | 无错误 |
| 1 | `NPU_HW_ERROR_BAD_DESCRIPTOR` | `NPU_ERR_INVALID_DESC` | descriptor 非法 |
| 2 | `NPU_HW_ERROR_DMA` | `NPU_ERR_DMA` | AXI SLVERR/DECERR 或 DMA endpoint 失败 |
| 3 | `NPU_HW_ERROR_MACRO` | `NPU_ERR_MACRO` | Macro 返回错误 |
| 4 | `NPU_HW_ERROR_PROTOCOL` | `NPU_ERR_PROTOCOL` | tag、RID/BID/RLAST 或握手契约不一致 |
| 5 | `NPU_HW_ERROR_TIMEOUT` | `NPU_ERR_TIMEOUT` | 保留给带 drain/abort 语义的阶段超时 |

## 6. 内部 ready/valid 契约

适用于 descriptor、DMA command/read beat、Macro command/response 和 AXI 各
channel：

- 发送者只根据自身状态产生 `valid`，不得组合依赖 `ready` 才拉高 `valid`。
- `valid && !ready` 期间，发送者保持 `valid` 和所有 payload 字段稳定。
- 一次传输只发生在 `valid && ready` 同时为 1 的时钟沿。
- 接收者可任意反压；功能正确性不得依赖固定 latency。
- response 的 `tag` 必须等于当前 descriptor tag；不匹配转为 protocol error。
- `done`/`error` 事件必须与当前命令一一对应，不可重复消费。

DMA read beat 额外携带 `is_weight`、signed INT8 `data`、`index`、`last` 和
`tag`。最后一个 payload beat 被 operand buffer 接受后，DMA 才能报告 read
completion。write completion 必须等待成功 AXI B response。

若未来接口变为多 outstanding，必须新增唯一 transaction ID 和乱序规则；仅扩大 queue 深度不足以保持本契约。
