# STR1 结果通知：从轮询到中断

本轮以 Linux `kws_v3_fullsoc_cpu_20261102` 的实际仿真源码为基线。
目标是让 CPU 在没有分类结果时停止忙轮询，由 NPU 结果发布和 mailbox
完成/异常通知唤醒 CPU。模型 ABI2、STR1 会话 1.1、VB31 数值、调度、
32B 结果记录和 L2 环布局均不改变。SoC schema revision 从 4 增至 5，
新增寄存器位定义；历史发布不变。

## 从音频到 CPU

I2S、FE、NPU 和结果 DMA 持续工作。每条结果先写入 L2 环，收到成功
AXI B 响应后再写 producer；只有 producer 写入也成功退休，writer 才产生
`result_published_o`。会话模块将此信号传给 NPU CSR，锁存结果 pending。
这意味着中断告诉软件“内存里有已发布的工作”，而非“计算阵列刚算完”。

```mermaid
flowchart TD
  A[I2S → FE → NPU] --> B[结果记录写入 L2，等待成功 B 响应]
  B --> C[发布 producer，等待成功 B 响应]
  C --> D[置位 IRQ_STATUS bit1]
  D --> E[已有 NPU irq_o → SoC FC IRQ16]
  M[Mailbox 完成或异常] --> E
  E --> F[唤醒 CPU，进入短中断处理函数]
  F --> G[确认通知源与事件控制器，返回前台]
  G --> H[读取已发布记录、处理 logits、推进 consumer]
  H --> I{还有记录或完成状态?}
  I -->|有记录| H
  I -->|完成且已排空| J[核对资源释放，mailbox ACK]
  I -->|暂时没有| K[关全局派发、重查条件、WFI]
  K --> E
```

## 寄存器及接线

下表地址相对 NPU 配置基址 `0x10000000`。

| 寄存器 | 地址 | bit0 | bit1 |
|---|---|---|---|
| IRQ_ENABLE | 0x010 | 保留原完成通知使能 | STR1 结果发布通知使能 |
| IRQ_STATUS | 0x014 | 保留原完成 pending，W1C | STR1 结果发布 pending，W1C |

两项使能复位为 0；屏蔽只关输出，不丢 pending。写 1 清对应位，写 0
不清；新发布与 W1C 同拍时置位优先。STATUS bit6 表示任一 IRQ pending。
reset/flush 清 pending；flush 保留使能。STATUS_CLEAR 不确认中断。

CSR 的 `STREAM_RESULT_IRQ` 参数默认 0，维持旧 finite 单元回归契约。
当前 V3 wrapper 显式打开该参数。旧顶层将新增发布输入接 0。
当前 wrapper 在会话执行/停止期间仅额外放行 0x010、0x014 配置写，
其他配置写仍受所有权保护。该例外很必要：禁止运行中 W1C 会导致中断无法服务。

SoC `soc_access_guard.v` 同样需要这个窄范围例外：CPU/debug 的数据访问
可以在 active task 内写 IRQ_ENABLE/IRQ_STATUS，模型和任务配置仍拒绝；
指令口和其他受限来源没有因此取得外设权限。旧 guard 拒绝这两项运行中
写入的行为已用负向单元回归复现；新回归同时验证允许的确认写与仍需拒绝
的配置写。

整机启动还暴露了先前轮询验收没有检查的 Debug 预取故障：首轮 ISR
反复进入后超时；加入共享诊断检查后报告 `address=0x1a110304`、
`source=1`（CPU 指令 guard 实例）、`reason=3`。dm_mem 的 WhereTo
是 0x300 处的 64 位字，低 32 位为跳转，高 32 位为零；CPU 在跳转解析前
可预取高半部。旧 guard 只允许 0x300，从而留下启动故障 pending。
放行后又报告 ROM 尾部 `0x1a110898` 的同类预取。当前 core 的 prefetch
FIFO 深度为 2，debug_rom 也显式为 ROM 尾部返回零以支持预取。本轮增加
0x304 和 `[0x898,0x8a0)` 两个 32 位零填充预取槽的只读资格；0x308、
0x8a0、其他外设/数据窗口仍不开放。33 项多来源权限回归包含这些边界。
未通过清除历史 fault 或屏蔽诊断中断绕过；固件继续将诊断故障报告为失败。

不新增 SoC 顶层引脚。已有 `irq_o` 经 adapter 到
`fc_interrupts_o[16]`，与 mailbox task IRQ、SoC control fault IRQ 共用。
CPU 必须读取各源状态，不能仅根据 IRQ16 判断“有新 logits”。
APB FC 事件控制器基址 `0x1a109000`，mask-set 为 +0x04，pending-clear
为 +0x14。先配置 FC mask，再启用 CPU `mie[16]` 和全局中断。

结果 IRQ 的 W1C 不推进 consumer、不清记录、不停止会话，也不执行
mailbox task ACK。多个结果可合并为一个 pending：软件每次醒来要排空
当前可用记录，不能把中断次数当作结果条数。

## CPU 固件如何避免漏通知

`sw/fullsoc/acceptance.c` 默认使用中断，`--gcc ... --polling` 显式选择
旧轮询回归。未提供 GCC 的原汇编验收仍保留轮询模式。

固件通过 256B 对齐的 direct `mtvec` 安装 machine interrupt handler。
GCC 的 machine-interrupt 属性生成现场保存/恢复和 `mret`；启动仍为
现有 JTAG fastboot、栈初始化、进入 C main，不等同于板级 Flash/BSP。

ISR 读取并 W1C 确认 NPU 和 mailbox 通知源，然后清 FC 事件控制器锁存，
记录计数后返回。实际 record/golden 比较与 consumer 更新放在前台。
若中断源再次到达，硬件会重新锁存；即便多个已到达通知合并，L2 producer
仍保存真实进度。前台消费后若暂时无数据，再进入等待。

睡眠前先清 `mstatus.MIE`，保留 `mie[16]`，在屏障之后重查 producer
及 mailbox 完成状态，仅无工作才执行 WFI，然后恢复全局派发。这利用
本 SoC 的 CV32E40P `PULP_CLUSTER=0` 行为：局部使能的 pending 可以在
全局 MIE=0 时唤醒 WFI。它避免“检查为空后，中断先处理完，随后才睡下”
导致永远等待下一条通知的竞态。该流程是本核/平台实现，不能不经核对
直接移植到其他处理器或事件控制器。

可移植 host driver 的 `kws_stream_pop`/`kws_stream_poll` 继续作为非阻塞
读取操作。其他平台应由 ISR 设置事件、前台调用这些接口，并按平台提供
原子的等待机制；不要直接将既有 `relax` 回调替换为无保护 WFI，也不要
在 ISR 中等待前台持有的命令锁。本轮真实 CPU 验收使用独立 acceptance
固件，没有声称可移植 host driver 或板级 BSP 已做中断整机验收。

## 边界与验证

环容量与满环策略不变。16 槽、约 10 ms/结果只是约 160 ms 的空环积压
预算；中断屏蔽过久或处理过慢依旧会报 ERR_RING_FULL 并终止会话，恢复
需要新会话 warmup。IRQ16 结果通知也不是产品“唤醒词事件”，后者策略仍待定。

验收要求包括：

- CSR 屏蔽后到达、重新使能、W1C、置位优先、flush 和旧完成语义。
- 结果写入与 producer B 退休顺序，以及失败写不产生结果通知。
- 完整 SoC 的真实 CPU 中断取数、真实 WFI 睡眠、逐记录 logits 校验。
- 真实 WAV 长流、环回绕、多会话、屏蔽期间积压、AXI 等待、STOP 和异常恢复。

2026-11-10 复核：四项完整 SoC 回归均通过。长流199条（其中83条完整历史），
拒绝恢复/AXI等待24条，环满后两次恢复24＋18＋18条，轮询兼容24条。
恢复用例共60条结果、48次结果IRQ，验证多条通知合并后仍逐条消费。
完整长流记录199次结果IRQ、1次终态IRQ和36720446个 core_sleep 周期。

完成状态、实际命令、源/fixture 哈希与失败记录见
[本轮版本记录](../versioning/versions/kws-fullsoc-irq-r1-20261109.md)。不能用
此前轮询版本的 PASS 代替新中断版本的结果。

CPU 休眠计数是数字功能证据，不是功耗数据。没有活动时钟比例、实现后
功耗评估或板级测量，不报告节省百分比。I2S/FE/NPU 在 CPU 休眠期间仍运行。
