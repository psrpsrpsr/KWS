# ABI2 NPU V3 / STR1 会话 CPU 软件接口

版本与时钟命名见 [统一约定](../docs/architecture/kws_abi2_version_clock_contract.md)。
该页的 STR1 1.1 版本记录属于历史，当前会话布局以本页和生成 schema 为准。
默认由 SoC 提供 BCLK/WS，外部模式必须显式选择。

当前工作版本使用 STR1 会话 ABI 1.2（`0x00010002`），默认模型为 VB31/VP31。
模型整数运算的 ABI2 与 STR1 会话 wire ABI 是两个版本。`KWS_ABI_VERSION` 仅为
`KWS_STR1_SESSION_ABI_VERSION` 的旧名称；1.1/32 B 描述符与固件不能用于当前 1.2/16 B 硬件。
版本必须精确匹配，不能因 major 相同就假设兼容。

本目录提供平台无关的 C11 驱动，配合 SoC mailbox 和所选构建的 NPU 使用。
`kws_soc_driver.c` 保留模型装载和描述符构造；`kws_stream_host.c` 实现资源准备、
提交、结果消费、停止、回收和完成确认。主机 C 协议 mock、RISC-V 交叉编译和完整 CPU
回归分别留证；其中一项通过不能替代另一项，也不能证明真实麦克风平台已经验证。
历史 ABI 1.1 的整机 PASS 仍只证明当时冻结版本。

## ABI 1.2 记录与内存分配

| wire 字节偏移 | 内容 |
|---|---|
| `0x00` 至 `0x0B` | 12 个原始 signed INT8 logits，范围 −128..127 |
| `0x0C` 至 `0x0F` | 小端元数据：bit31=startup；bit30:0=源 window_end |

使用生成的 `KWS_RECORD_BYTES=16`、`KWS_RECORD_LOGITS=0`、`KWS_RECORD_META=12`、
`KWS_RECORD_FRAME_MASK=0x7fffffff` 和 `KWS_RECORD_STARTUP_MASK=0x80000000`。
wire 记录没有逐槽 task_seq/generation、单独 flags 字或保留零字。软件的
`struct kws_stream_record` 仍提供 task_sequence、generation、window_end、flags 和 logits：
前两项来自核验后的会话身份，flags bit0 是从 wire startup bit31 归一化得到的值。
该软件结构不是 L2 wire 布局，禁止用其 `sizeof` 或结构指针转换计算环槽地址。

ring 保持 32 B 基址对齐，槽步长为 16 B，槽数至少为 2 且为 2 的幂。C 验收默认
32 槽为 512 B，构建选项支持 16/32/64 槽，即 256/512/1024 B；这不是硬件全部合法容量的枚举。
128 B 描述符和 64 B control 另计，默认三项共 704 B。NPU 内部 32 深、512 B 的结果 FIFO，
以及可选 UART DMA 队列，均与此共享 L2 环分开。

`window_end` 是源特征帧号，VQ01 稀疏输出也保留它；不能由读取条数重建。
startup 来自内部 NN 上下文，必须单独读取，不能根据源帧号推断。超过 31 位的输出帧在
写入该记录之前报 `KWS_ERR_PROTOCOL`，不截位发布。100 源帧/s 对应约 248.6 天的可表示
单会话范围，这是计算值；静音期间源帧继续推进。长会话应在边界前 STOP、等待退休和 ACK
后重新开始，重新开始也会重新 warmup。非零 uint32 sample_limit 在 16kHz 下最多约 3.107 天；
`sample_limit=0` 的无限流仍须遵守上述帧号范围。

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
2. 用 `kws_model_load` 装载并发布与构建匹配的模型和 ROM，得到非零 generation。
   默认是 VB31/VP31；CAF1 或 VQ01 必须显式选择匹配构建、C 绑定和认证资产。
   `kws_caf1_load` 是 source compatibility 别名，不会自动选择 CAF1。
   loader 先核对 NPU `KWS_CSR_VERSION` 等于当前 STR1 1.2，再发起模型写入；
   不要求有限窗程序就绪，且模型装载必须在没有活动任务时执行。
3. 配置 `kws_stream_config`：generation、ring/control 物理地址、2 的幂 ring 槽数、
   PCM low16/high16、左右声道、sample_limit 和平台确定的 I2S CLKCFG。
   `sample_limit=0` 表示由软件停止。驱动不猜测麦克风格式或时钟。
4. 调用 `kws_stream_prepare_i2s`。它检查资源状态，保留其它授权位并 AUTHORIZE I2S；
   如果上次 RELEASE 后资源为无主状态，先 RECLAIM 给 CPU，再 OFFER 给 NPU。
   有故障、活动任务、未读完成结果、pending 事件或非空 guard 时不会强行接管。
5. 调用 `kws_stream_submit`。驱动检查 mailbox STR1 1.2、audio capability bit1 和 audio_ready，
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
驱动先核对 live mailbox ticket，再读取 control 的 generation、task_seq、consumer 和
producer；身份必须与当前 session 相同，consumer 必须与本地进度一致，队列距离不得超过容量。
非空时 acquire，按 16 B 步长读取四个 32 位字，复制 12 个有符号 INT8 logits、解出帧号和
startup；读取完成后 release，再更新 consumer。任何字读取失败都不归还该槽。
producer/consumer 的距离使用无符号减法，因此允许 uint32 回绕；这与 wire 帧号的 31 位上限不同。

control 中的 generation 是模型发布世代，同一模型的多个会话可以共用；task_seq 是 mailbox
任务序号，完整 I2S 会话号另在 control 终态字段中。紧凑格式不再对每条记录独立检查身份，
control 身份正确并不能检出任意陈旧槽或载荷损坏。共享全局锁、不可变的在用 control 身份、
旧 DMA 退休、终态 ACK、重新初始化以及 data B 在 producer B 之前的发布规则共同保证正常复用。
新会话的 producer/consumer 从零开始，残留的旧物理字节不会自行成为新发布记录。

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

## 批量 IRQ 与前台服务

NPU `KWS_CSR_IRQ_BATCH` 配置发布数量门槛，`KWS_CSR_IRQ_TIMEOUT` 配置首条未通知结果后的
SYS 周期超时。两项在活动会话前配置；硬件复位门槛为 10、超时为 0（禁用），当前 C 验收
默认使用 batch10、32 槽、1228800 SYS 周期超时。实际时间依赖 SYS 频率，不能直接把周期数
当作所有平台相同的毫秒数。

batch10 是十条记录，每条 12 个分数，不是十个标量 logit，也不做平均或抽帧。
record B 与 producer B 均成功退休后才计通知；尾批、超时或近满压力可提前通知，pending 又可
合并，因此一次 IRQ 不保证恰好对应十条未读记录。结果 IRQ bit1 经 SoC IRQ16 通知 CPU；
mailbox 终态通知另行保留，不受结果门槛限制。W1C 清 IRQ 与写 consumer 归还槽位互不替代。

ISR 保持简短，确认通知后返回前台循环，按 producer 排空所有可用记录，再 poll 整会话终态。
真实 CPU 固件使用检查 pending/producer 与 WFI 配合的防丢唤醒顺序；BSP 不能用无条件 WFI
替代该检查。环满时 writer 先刷新 consumer，仍满则报告 `KWS_ERR_RING_FULL`，不会覆盖未消费槽。
内部结果 FIFO 饱和也可报告同一错误。近满提前 IRQ 是保守提醒，不保证慢消费者永不溢出。

## 可选 UART0 逐帧 CSV

裸机验收可用 `scripts/fullsoc/build_firmware_c.py --uart-csv` 链入
`sw/fullsoc/str1_uart_csv.c`；该选项使用 IRQ 固件。通用 host 驱动本身不自动打印。
线序为标称 115200 baud、8N1；实际分频由调用者提供的 UART PER 频率计算，不能从模型采样率
或 SYS 频率猜测。当前验收配置的 PER 为 12.288 MHz，这是测试配置，不是板级测量。

每个会话输出 BEGIN 和类序列头，然后每条记录输出一行；均用 CRLF：

```csv
BEGIN,1,1
frame,startup,silence,unknown,down,go,left,no,off,on,right,stop,up,yes
216,0,-20,-9,-8,42,-4,3,-11,1,-5,-7,-6,2
```

示例分数只说明格式。预热、silence 和 unknown 不过滤；没有平滑、阈值、去抖、去重或十帧平均。
完整分数是模型原始量化值，不能解释成概率。每组 BEGIN 给出会话身份；跨整机复位时编号可
重用，接收端还应保留启动边界。当前 pad 解码检查器逐行对照同 PCM 的整数 golden，而不是
只检查打印了多少行。当前完整 CPU golden 检查路径是默认 VB31 的连续帧序列；VQ01 应用须
使用匹配的稀疏源帧 oracle，不能沿用 `100 + ordinal` 的验收假设。

UART driver 只由前台调用，状态和 DMA 空间由调用者独占。初始化在 START、资源 OFFER 和
全局 pad mux 锁定之前完成；它将 pad0 设为 UART0 TX，UART resource0 必须保持 CPU 所有。
默认 DMA 队列有 16 个 80 B 槽（1280 B），必须与 NPU 环、control、descriptor 和其它缓冲区互斥。
当前验收在 `0x1c018000` 预留此空间；BSP 使用自己的地址时仍须验证范围和一致性。

先把记录复制到 CPU 私有存储，release 并归还 NPU 环槽，再用 `str1_uart_csv_try_record`
排队；成功排队保留完整私有副本，后续 `poll` 才启动 uDMA。`WOULD_BLOCK` 时调用者须保留该条
副本并继续服务，不能静默丢弃。UART 待发队列或 DMA 在途时仍需 poll，不能仅等待下一次 NPU IRQ。
会话结束后用 `finish` 排空；最后须等 DMA、FIFO/CDC、移位器和 guard 全部空闲，再等 CG VALUE/ACK
清零，TX SIZE=0 不能单独证明线端发送完毕。错误状态保留时钟与缓冲区，不自动重试 DMA。
持续 ACTIVE 打印保持 UART CG0，因此 PER 根不会关闭；按需停钟验证必须另检查完整排空。

每行最多 74 B。按 100 行/s 和标称 8N1 计算为 7400 B/s，占 115200 baud 理论有效载荷的约64.2%；
这是容量规划，不是实测吞吐。应从 TX pad 解码核验行内容、顺序和末字节退休，结合 NPU 环积压、
UART 队列高水位及会话恢复判定是否满足持续服务需求。

## 典型调用关系

```text
selected model load/publish -> prepare_i2s -> submit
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
的核对、失败终态、资源命令超时和 reclaim 未完成时不确认 mailbox。紧凑记录检查还覆盖旧版本
拒绝、四字读取、读取失败不归还槽、独立 startup、31 位最大帧号和完整 12 个 signed INT8。
UART 格式/队列/MMIO mock 的入口是 `scripts/test_str1_uart_csv.py`；这些检查与 RISC-V
交叉编译、真实 TX pad 的完整 SoC 验收分别报告，不能相互代替。
