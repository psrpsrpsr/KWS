# 单 Macro NPU v0.1 数据通路补充规格

## 1. 状态与来源

本文件是 `nc_a0_single_macro` 的 **provisional implementation spec**，用于在
NebulaCore 上游接口尚未冻结时建立一条可执行、可验证的端到端数据通路。

截至上游提交 `fbad3442f4758ccf9b9e218b860ed1f582748eb0`：

- `targets/nc_a0_single_macro/target.yaml` 将 `host_bus`、
  `memory_interface`、`macro_interface` 和 `completion_notification` 标记为
  `unresolved`；
- 目标 README 将 RTL、reference model 和 verification 分别标记为
  `not_available`、`not_available` 和 `not_started`。

因此，上游 `main` 不能唯一推导 payload 数据类型、memory protocol 或 Macro
接口。本文件继承已有的 AXI-Lite CSR、descriptor、量化、错误码和 sticky IRQ
约定，并冻结缺失部分。上游正式规格出现后，应通过 adapter 或一次显式版本升级
完成迁移，不能静默改变本契约。

## 2. 功能闭环

一次成功任务必须按以下顺序发生：

```text
AXI-Lite descriptor + START
  -> AXI memory 读取 weight signed INT8 bytes
  -> AXI memory 读取 input signed INT8 bytes
  -> operand_buffer
  -> Macro signed INT8 DOT，产生 signed INT24 accumulator
  -> INT24 到 INT8 定点量化
  -> AXI memory 写一个 INT8 byte，并收到成功 B response
  -> DONE + IRQ pending
```

CPU core 和系统 memory 不是 NPU RTL 内部模块。testbench 分别使用 AXI-Lite
BFM 和 AXI memory model 代表它们。

## 3. Descriptor 与数值语义

| 项目 | v0.1 约定 |
|---|---|
| input element | linear contiguous signed INT8，二进制补码 |
| weight element | linear contiguous signed INT8，二进制补码 |
| `element_count` | 同时是 input/weight 元素数和各自 DMA 字节数 |
| 实现范围 | `1..256`；超过范围为 `NPU_ERR_INVALID_DESC` |
| 合法 opcode | 仅 `MACRO_OP_DOT`；NOP/ADD/MUL 编码保留但拒绝提交 |
| DOT | `acc = sum(s8(input[i]) * s8(weight[i]))` |
| Macro result | signed 24-bit two's-complement |
| output | 量化后一个 signed INT8 byte |
| 地址 | 64-bit byte address，非零且 4-byte 对齐 |

选择 256 项是为了在不臆造 overflow 规则的前提下保证 signed INT8 DOT 落在
signed 24-bit 范围：最大单项正积为 16384，`16384 * 256 = 4194304`，小于
`2^23 - 1`。因此本版不存在合法 descriptor 的 accumulator overflow。

量化继续采用：

```text
product = accumulator * signed_multiplier
scaled  = round_half_away_from_zero(product / 2^shift)
biased  = scaled + signed_zero_point
output  = clamp(biased, -128, 127)
```

## 4. Memory master 契约

顶层暴露 64-bit address、32-bit data、1-bit ID 的 AXI4 功能子集。当前 master：

- ID 固定为 0；
- 最多一个 transaction outstanding；
- 每次只发一个 byte 的 single-beat narrow transfer；
- `AxLEN=0`、`AxSIZE=0`、`AxBURST=INCR`；
- read byte 位于由 `ARADDR[1:0]` 选择的 `RDATA` byte lane；
- write 使用由 `AWADDR[1:0]` 选择的 one-hot `WSTRB`，`WLAST=1`；
- AW 和 W 可独立反压、任意先后到达；
- read 只有在 R handshake 后完成一个 byte；
- output write 只有在成功 B handshake 后完成任务；
- `SLVERR/DECERR` 映射为 `NPU_ERR_DMA`；RID/BID/RLAST 等 channel
  契约错误映射为 `NPU_ERR_PROTOCOL`。

该接口优先保证功能和跨仿真器可验证性，没有实现 burst 合并、多 outstanding、
乱序或 cache/QoS 优化。接入完整 SoC AXI fabric 时，由薄 wrapper 为本目标未暴露的
固定 sideband 提供平台常量。

## 5. DMA payload 与 operand buffer

DMA read 通过 `dma_read_beat_t` 向 `operand_buffer` 交付：

```text
is_weight : 1 bit
data      : signed INT8
index     : u16, 0..element_count-1
last      : 1 on final accepted byte
tag       : descriptor tag
```

`valid && !ready` 期间整个 beat 必须稳定。DMA 只在最后一个 R beat 被
`operand_buffer` 接受后产生 read completion。buffer 分成 256-byte input bank
和 256-byte weight bank；每个任务在 compute 前覆盖 `[0, element_count)`，内容不
需要复位。

## 6. Macro 可替换边界

DMA 已经把数据搬进本地 buffer，因此 Macro command 不再携带系统地址，只包含：

```text
opcode, element_count, tag
```

command handshake 在 v0.1 中原子完成 program + start。行为模型每周期读取同一
index 的 input/weight，做显式 signed 乘法和 32-bit 临时累加，最后返回
`macro_rsp_t { accumulator:s24, tag:u8, error }`。response 在
`valid && !ready` 时保持稳定。真实 Macro RTL 应通过 wrapper 保持这一命令、
operand-read 和 response 边界。

## 7. 完成、错误与 trace

- DMA/Macro response tag 不匹配以及 AXI RID/BID/RLAST 错误优先报告
  `NPU_ERR_PROTOCOL`；
- tag 匹配后，AXI/DMA 错误报告 `NPU_ERR_DMA`，Macro 错误报告
  `NPU_ERR_MACRO`；
- `DONE` 和 IRQ 不得早于成功 output B response；
- `writeback_*` 只是已提交写的 debug copy，architectural result 必须从 memory
  读取；
- `NPU_ERR_TIMEOUT` 保留。AXI transaction 已发出后无法直接取消，所以硬件
  watchdog 必须与 drain/abort 语义一起增加，当前版本不声称 timeout recovery。
- 收到 RID/BID/RLAST 协议错误后，软件必须先复位 NPU 再提交下一项任务；本版
  尚未实现错误 transaction 的通用 drain/recovery。

成功 trace 的规范事件顺序是：

```text
DESC_ACCEPT
DMA_WEIGHT_START
DMA_WEIGHT_DONE
DMA_INPUT_START
DMA_INPUT_DONE
MACRO_PROGRAM
COMPUTE_START
MACRO_RESULT
POST_OP_DONE
WRITEBACK_START
WRITEBACK_DONE
COMPLETE
```

trace 的任务关联字段是 descriptor `tag`；`job_id` 只属于软件向量元数据，不能
与硬件 tag 混用。比较事件顺序和功能字段，默认忽略绝对 cycle，以允许 memory、Macro 和
控制面任意合法反压。

## 8. v0.1 验收

端到端 smoke 必须使用真实 vector payload，且 golden output 必须与旧的
“地址低字节 seed”模型结果不同。testbench 必须：

1. 从 descriptor 地址通过 AXI 读取恰好 `2 * element_count` 个 byte；
2. 检查 signed DOT、量化结果和 software golden 一致；
3. 从 memory 的 `output_addr` 读取结果，而不是把 debug pulse 当作结果；
4. 检查 output 两侧 guard byte 未被修改；
5. 检查一次写、关键 AXI 协议字段、AR/AW/W ready stall 和
   B-response-before-IRQ；
6. 将 RTL actual trace 与 software golden trace 比较。

本规格不包含 2/4 Macro、多 descriptor outstanding、tiling/AGU、partial-sum
buffer、burst 性能优化、CDC/低功耗或真实 Macro 物理接口。
