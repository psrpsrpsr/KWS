# v4 SoC JTAG 调试

`soc_jtag.py` 用 Python 3.10+ 标准库生成整链扫描向量或 SVF，并解码探针返回的扫描值。工具只输出文件内容。实际扫描、硬件 `pad_jtag_trstn` 和 `pad_reset_n` 由操作者和探针控制。执行器需能返回原始 TDO，否则只能做带预期值的 SVF 链探测。

## 建立会话

1. 冷启动时拉低业务复位 `pad_reset_n`。实际拉低并释放 `pad_jtag_trstn`，继续保持业务复位。TMS 进入 Test-Logic-Reset 可以复位 TAP 状态机，INIT 握手的上电引导需要物理 TRST。
2. 可先执行 `probe`，按位验证 RISC-V 和 PULP IDCODE。保持业务复位，执行 `send init`。SYS 停钟时，匹配 INIT 操作、序号、地址的 BUSY 表示本地已接受。读取 `READ_LOCAL` 字 3 的 bit 0 确认 TCK 已初始化，随即进入下一步。
3. 释放业务复位，让正常 SYS FLL 启动。继续提供 TCK，读取字 3，等待 bit 1 置位后提交 SYS 命令。FLL 停止时 bit 1 可以一直为零。需要外部 REF 旁路启动时使用板级现有流程。
4. 已完成初始化的会话用 TRST 或 TMS 恢复扫描时，重选诊断 IR。初始化尚在握手时发生 TRST，需要重新执行冷启动步骤。再次 INIT 会清除已保存快照、trace 与序号状态。

```sh
python soc_jtag.py probe --format svf
python soc_jtag.py send init --seq 1 --reset-held --trst-cycled --format svf
python soc_jtag.py send read-local --seq 0x101 --address 3
python soc_jtag.py send snapshot --seq 2 --polls 8
python soc_jtag.py poll --polls 8 --format svf
python soc_jtag.py decode snapshot --seq 2 <captured-hex>
```

`--reset-held` 和 `--trst-cycled` 记录调用方已完成的硬件操作。SVF 中 INIT 的 `STATE RESET IDLE` 只执行 TMS 状态转换。普通向量从 Run-Test/Idle 开始并返回 Idle。SVF 按整链生成，运行时使用无额外头尾填充的链模式。JSON 的 `tdi_lsb_first` 是执行顺序，捕获的第一位对应解码整数的 bit 0。

## 帧和响应

物理链为 TDI → RISC-V TAP → PULP TAP → TDO。复位后的 64 位 IDCODE 从 PULP `0x5fffedb3` 开始，接 RISC-V `0x50001db3`。诊断 IR 扫描 10 位，整链值 `0x3ea`，低 5 位为 PULP `0x0a`，高 5 位为 RISC-V BYPASS `0x1f`。诊断 DR 整链扫描 129 位，先 128 位诊断帧，再一位零，全部 LSB-first。

| 位 | 内容 |
|---|---|
| 127:112 | `0xd6a1` |
| 111:104 | 操作 |
| 103:96 | 请求属性或响应结果 |
| 95:64 | 请求序号 |
| 63:32 | 地址或索引 |
| 31:0 | 数据 |

提交发生在精确长度的 Update-DR。全零扫描只取响应。发命令当次读出的是该次 Capture 时的旧响应。随后发全零轮询，校验 magic、操作、序号、地址后判断结果。局部读和准入错误优先返回一次，继续 NOP 可取保留的 INIT/SYS 响应。SYS 序号必须非零递增且会话内不回绕，本地读不推进 SYS 序号。超时预算在本地字 7，以 TCK 边沿计数。超时后槽可以继续被原命令占用，等迟到完成排空后才能复用。写超时后先查现场和事务状态，原写可能已生效。

| 操作 | 编码 | 参数 |
|---|---:|---|
| INIT | 0x01 | 地址、属性为 0，数据为 `0x494e4954` |
| READ_LOCAL | 0x02 | 地址为本地字索引 |
| SNAPSHOT | 0x10 | 零 |
| TRACE_ARM | 0x11 | 地址 bit 0 选择覆盖，数据 bits 3:0 过滤事件，零选全部 |
| TRACE_FREEZE / CLEAR / EXPORT | 0x12 / 0x13 / 0x14 | 零 |
| BUS_READ32 / BUS_WRITE32 | 0x20 / 0x21 | 对齐字节地址，写时传数据和属性 bit 0 |

结果依次为 0 OK、1 BUSY、2 UNSUPPORTED、3 BAD_FRAME_OR_ARG、4 UNAVAILABLE、5 TIMEOUT、6 RESET、7 DENIED、8 STALE_SEQ、9 BUS_ERROR。`decode` 输出 `match` 与 `result`。返回码 0 表示帧匹配，执行脚本还要检查 `result`。

## 本地窗口与现场

| 索引 | 内容 |
|---|---|
| 0 / 1 / 2 | ID `0x534a4431` / CAPS / schema 1 |
| 3 | bits 0 至 6 依次为 TCK 初始化、SYS 握手就绪、槽占用、已超时、快照有效、trace 有效、存在陈旧缓存 |
| 4 | bits 0 至 5 为 pad bypass、JTAG confreg bit 8、有效选择 REF、选择有效、SYS 复位释放、PER 复位释放 |
| 5 / 6 / 7 | 最后接受的 SYS 序号 / 迟到计数 / TCK 超时预算 |
| 0x100–0x10f | 快照的 16 个 32 位字 |
| 0x200–0x257 | trace 导出的 88 个 32 位字 |

CAPS bits 0 至 5 依次为本地窗口、快照、trace、读总线、写总线、显式 INIT。时钟状态只读。bit 3 为 0 时忽略 bit 2。bits 31:6 固定为 0，本版无有效的 LOCK 或源活动观测。

快照字 0–3 为 schema、业务复位 epoch、SYS 时间戳、请求序号，4–7 为状态，8–11 为对应有效位掩码。

| 快照字 | 位 | 观测内容 |
|---|---|---|
| 4 | 0 / 1 / 3:2 | PER sleep 请求 / ready / 门控状态机 |
| 4 | 4 / 5 / 6 / 7 / 8 | uDMA wake / CU wake / 管理器 wake / CU 允许睡眠 / PER 相关资源仍在使用 |
| 4 | 9 / 10 / 14:11 / 15 / 16 | NPU busy / NPU IRQ / 公开 4 位 phase / 任务 IRQ / SoC 控制故障 IRQ |
| 4 | 17 / 18 / 19 / 20 | CPU debug 请求 / I2S 活动 / I2S 故障 / I2S stream 可用 |
| 5 / 6 | 31:0 | 活动 uDMA 槽的时钟门控配置值 / 确认值 |
| 7 | 15:0 | 资源故障标志 |
| 12 / 13 / 14 | 31:0 | 最近获准的诊断事务地址 / 元数据 / 获准前等待的 SYS 周期 |

字 13 的 bits 0–3 为读方向、响应错误、响应完成、事务有效。字 15 保留。CPU debug 请求表示 DM 向 CPU 提出的请求。要确认 CPU 已停机，读既有 DM 的 halt 状态。业务复位保留已提交的快照和 trace，置陈旧状态。SYS 停钟时只有此前复制成功的 TCK 缓存可读。

TRACE_EXPORT 冻结 SYS trace 并提交缓存。字 0–7 为 schema、epoch、记录数、下次写指针、事件序号、丢失计数、首错位置与有效标志、配置。首错有效在 bit 4，索引在 bits 3:0。配置 bit 1 为覆盖模式，bits 9:6 为生效的过滤位。16 条记录从字 8 开始，物理索引每条 5 字，依次为事件序号、SYS 时间戳、epoch、元数据、参数。满环的最老记录从下次写指针开始，未满时从 0 开始。元数据低字节事件码为 1 状态变化、2 总线接收、3 总线响应、4 故障或复位。过滤位 0–3 与这四类事件对应。

ARM 保留环内已有记录并重启首错触发，CLEAR 清除 SYS 源环。停满模式计入首次无法保存的事件并停止采集，冻结期间的事件不计入丢失。覆盖模式计入被覆盖的记录，同时发生且无法全部保存的事件也计入丢失。读出时同时查看丢失计数及有效状态。业务复位冻结 SYS 记录，恢复 SYS 后可再导出。

## 总线访问和当前边界

正常 SYS 下，既有 RISC-V DM 继续提供 CPU halt/resume 和寄存器调试。诊断总线窗口支持有限 SoC 地址范围的对齐 32 位访问，PER 门控时会阻止需 PER 时钟的事务。调用 `send bus-write32` 前用既有调试路径确认 CPU 和共享内存的所有权，且 NPU 任务已结束。确认后显式传 `--ownership-confirmed`，硬件仍会拒绝 NPU busy 时的写。

当前 NPU pause/resume/step/inject、完整 NPU 阶段与事件、实时张量窗口、JTAG 控制业务复位或时钟切换均未提供。快照中的公开 NPU phase 只有低位字段，按有效掩码解释。该脚本提供 SoC 控制调试向量，板上 CPU/NPU 功能流程需要对应的加载器、软件与目标探针。
