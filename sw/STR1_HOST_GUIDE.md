# ABI2 NPU V3 / STR1 会话 CPU 软件接口

版本与时钟命名见 [统一约定](../docs/architecture/kws_abi2_version_clock_contract.md)。
默认由 SoC 提供 BCLK/WS，外部模式必须显式选择。

本目录提供平台无关的 C11 驱动，配合新的 SoC mailbox 和 CAF1 NPU 使用。
`kws_soc_driver.c` 保留模型装载和描述符构造；`kws_stream_host.c` 实现资源准备、
提交、结果消费、停止、回收和完成确认。当前测试是主机 C 协议 mock，
不等同于 RISC-V 固件已经启动或真实麦克风平台已经验证。

## 平台必须提供的接口

`kws_stream_host.h` 的回调由 BSP 实现。寄存器偏移来自生成的
`kws_stream_soc_v1.h`，不得在软件中另维护一套协议版本。

- `mailbox`：相对 TASK 窗口的 32 位 MMIO。当前 SoC 管理页为 `0x1a107000`，
  TASK 窗口在页内 `0x800`，所以该回调当前基址为 `0x1a107800`。
- `resources`：相对管理页的 32 位 MMIO。CPU 是 AUTHORIZE/OFFER/RECLAIM 的发起者；
  NPU 通过 CU 发起 CLAIM/RELEASE。不能从 NPU CU 入口代发 CPU 命令。
- `read_l2/write_l2`：按物理地址读取/写入一个对齐的 32 位小端字。每次返回时访问已完成。
- `barrier`：真实平台的 acquire/release 内存屏障，也必须包含编译器屏障和必要的
  MMIO/L2 排序。不能只用普通空 C 函数。
- `try_lock/unlock`：同一 CPU 全局命令锁，覆盖所有 mailbox 和 CPU 资源命令发起者，
  包括中断处理。驱动在一次操作期间持锁，持续监听期间不会一直占锁。
- `relax`：可选的轮询等待钩子。不能在该钩子中再次提交命令。

共享 L2 必须无缓存，或由平台保证 DMA 与 CPU 真正一致。
平台确认后才置 `shared_l2_uncached_or_coherent=1`。控制块中 CPU 的字节 0–15 和
NPU 的字节 16–47 位于同一缓存行；清理旧的 CPU 缓存行可能覆盖 NPU 刚写的 producer。
因此这里不提供通用“clean 整个控制块”的实现。

## 启动顺序

V3 全 SoC 平台补充（2026-11-02）：当前生产身份为 VB31/VP31，CAF1 是历史
模型名称。下述通用 C 驱动的 host mock 与 `scripts/fullsoc/` 的实际 CPU 验收固件
分别验证，不能相互替代。

在调用 `kws_stream_prepare_i2s` **之前**，BSP 必须完成 pad mux 和 I2S 时钟准备。
本 SoC 复位关闭 uDMA 的 I2S core/peripheral 时钟，I2S 的 idle/support 状态需要
跨时钟同步；直接 AUTHORIZE 会被拒绝。CPU 在仍持有该资源时，通过管理页
`+0x400` 的时钟 SET 寄存器置位 I2S PER_ID=3，等待 `+0x40c` ACK 的 bit3，
再等待 `RM_SUPPORTED` 的 I2S bit4。SET 只置位所写的位，不覆盖其它外设的
时钟配置；独立验收固件在复位后只启用 I2S。时钟寄存器的 bit3 与资源掩码
的 bit4 不是同一个编号。
不要为绕过初始化错误而取消 resource manager 的 supported/idle 检查。
实际板级时钟、声道和槽内 PCM 位置仍由 BSP 指定。

1. 初始化平台回调、共享 L2 分配和 CPU 命令锁；将 `kws_stream_session` 清零。
2. 用 `kws_caf1_load` 装载并发布 CAF1，得到非零 generation。流式路径使用 CFP1 ROM，
   不要求有限窗程序已经装载。该模型装载过程也须在没有活动任务时执行。
3. 配置 `kws_stream_config`：generation、ring/control 物理地址、2 的幂 ring 槽数、
   PCM low16/high16、左右声道、sample_limit 和平台确定的 I2S CLKCFG。
   `sample_limit=0` 表示由软件停止。驱动不猜测麦克风格式或时钟。
4. 调用 `kws_stream_prepare_i2s`。它检查资源状态，保留其它授权位并 AUTHORIZE I2S；
   如果上次 RELEASE 后资源为无主状态，先 RECLAIM 给 CPU，再 OFFER 给 NPU。
   有故障、活动任务、未读完成结果、pending 事件或非空 guard 时不会强行接管。
5. 调用 `kws_stream_submit`。驱动检查 STR1 1.1、audio capability bit1 和 audio_ready，
   不依赖有限窗 backend_ready；在锁内读取当前 seq，预测 seq+1，先初始化描述符和
   控制块并 release，再写 START，最后核对硬件接收状态和实际 seq。

描述符 128 B、16 B 对齐且不跨 4 KiB；control 64 B 对齐；ring 32 B 对齐。
三段须互不重叠，各自完整处于允许的单个 L2 区间。驱动进行地址检查。
STR1 的普通 input/output 地址、长度和容量均为零，flags=1、audio_mode=1、resource=0x10。

START 的 MMIO 返回错误不一定能证明命令没有发生。驱动会读取实际 seq/status 来确认；
如果仍不确定，返回 `KWS_HOST_UNCERTAIN`。此时保留描述符、control、ring，调用
`kws_stream_resolve_submit` 继续确认，不能重新发送 START 或复用缓冲区。
硬件明确未接收时返回 `KWS_HOST_REJECTED`，session 回到 IDLE。

## 监听、消费和结束

调用 `kws_stream_pop`：返回 1 表示已复制一条记录并发布 consumer，0 表示暂时为空。
驱动先读取 producer，再 acquire，检查记录的 task_seq/generation/reserved，复制 12 个
有符号 INT8 logits；确认读取完成后才 release 并更新 consumer。producer/consumer 的
距离使用无符号减法，因此允许 uint32 回绕，但距离不得超过 ring 容量。

不要只调用 `kws_stream_wait` 长期等待有限样本任务，而不消费 ring；ring 满会使会话失败。
持续服务循环应交替执行 `pop` 和 `poll`。用户要求结束时调用 `kws_stream_stop` 写 stop=1；
紧急终止调用 `kws_stream_abort`。CPU 资源回收调用 `kws_stream_reclaim`，让 manager 与 NPU
完成 quiesce/排空握手；驱动不伪造 NPU ACK，也不先等待所有权清除再允许 NPU 停机。

`kws_stream_poll` 返回 1 表示整个会话完成；它不是每条 logits 的完成事件。
mailbox 完成必须发生在 DMA 排空和资源释放之后。此时读取 control 的 64 位最终样本数和
退休槽数，避免把活动时分别更新的高/低字拼成一个不一致快照。

- mailbox 的 `error` 是最终任务错误；STR1 的 `bytes` 必须为 0。
- 正常完成必须有 STOPPED 和 control_error=0；ABORTED/FAILED 由实际硬件原因决定。
- mailbox 错误与 control 的 NPU 错误属于两个命名空间。例如 mailbox 主动取消是
  `KWS_MB_ERR_ABORTED=12`，SoC 强制失败是 `KWS_MB_ERR_SOC_FAULT=16`；
  NPU 的 control_error 中主动取消是 `KWS_ERR_ABORTED=264`。不能直接比较这些数值。
  control 终态在最后一次写回请求发出前冻结，以保持 AXI 背压期间的请求稳定。
  若取消或 SoC 故障更晚到达，mailbox 仍可能报告取消/故障，而 control 保留更早的
  STOPPED 快照。最终应用决策应优先使用 mailbox error。
- 最终 AXI burst 可能先写入终态、随后写失败；只检查 generation/seq/status 无法识别
  部分写入。mailbox 的 ABORT/SoC fault 又可能覆盖该 AXI 错误。当前没有独立的发布
  完成证明，因此驱动对所有非零 mailbox error 统一返回 `control_valid=0`，计数字段置零。
  即使正常完成取消排空，也不把错误会话的 control 当作可信统计；原内存只能人工诊断。
- 消费剩余记录后调用 `kws_stream_ack`；它只确认当前 seq/id 的结果。
  有未读记录时返回 BUSY，不会默认丢弃。错误记录导致无法继续消费时，可显式调用
  `kws_stream_discard_and_ack` 丢弃剩余记录并确认；该函数只允许已 poll 到完成的任务。

所有轮询上限是软件读取次数，不是 SYS 周期或时间保证。TIMEOUT 不代表硬件已停止，
不能因此释放缓冲区、换模型或关闭时钟。资源 manager 超时保留 freeze/fault 隔离时，
软件必须根据系统恢复策略处理，驱动不会擅自清故障或宣称可立即重启。

## 典型调用关系

```text
CAF1 load/publish -> prepare_i2s -> submit
                                  |
                 +----------------+----------------+
                 | pop all available records       |
                 | poll whole-session completion   |
                 | optional stop / abort / reclaim |
                 +----------------+----------------+
                                  |
                        final mailbox completion
                                  |
                  drain records -> ack -> next task
```

## 可复现主机检查

```text
E:/miniconda/python.exe tools/str1_driver_check.py
```

工具冻结 C 源码、生成绑定、schema 和测试，使用 C11 `-Wall -Wextra -Werror -pedantic`
编译，并保存每步命令、日志和 SHA256。覆盖正常启动/停止/下一任务、读取屏障和控制块
所有权、未读结果保护、错误身份/队列距离、task_seq 和 ring counter 回绕、START 回包丢失
的核对、失败终态、资源命令超时和 reclaim 未完成时不确认 mailbox。
