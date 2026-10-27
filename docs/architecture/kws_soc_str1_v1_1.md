# CAF1 / STR1 ABI 1.1 的 SoC 架构

日期：2026-10-24。本文描述本轮实现；最终运行结果由对应版本记录绑定。

2026-10-27 产品标注：本文实现冻结为 [V2](../versioning/versions/kws-v2-20261027.md)。
[V3 仅 STR1 计划](../plans/kws_v3_str1_only_plan.md)尚未实施，不能将其容量目标视为本文现状。

2026-10-28：后续统一入口为 [V3 综合迁移计划](../plans/kws_v3_integrated_migration_v1.md)，
增加 N32/M4 与新 BN/ReLU 模型适配；当前生产实现仍为本文 V2，未切换模型或 Macro。

## 构建与接口

正式入口为 `soc/pulp_npu_v2/rtl.json` 和 `sim.json`，相邻 `.sources.txt` 顺序一致。
清单中的根目录路径以 `../../` 引用当前 `rtl/v1/soc/files.f`，不混编旧快照计算核。
分组 defines/incdirs 保留；NPU package/top 各只有一份。原始 `filelists.zip` 是接收快照，
不能当作升级后的构建清单。

`pulpissimo` 默认启用 NPU_CU_ENABLE、NPU_AUDIO_TASK_ENABLE 和 NPU_I2S_STREAM_ENABLE。
I2S_PER_ID 由 SoC 配置推导，默认 3。回收超时通过 NPU_RECLAIM_TIMEOUT_CYCLES 参数透传。
默认周期数不是无条件的最坏排空保证；永久 AXI 背压只能保持隔离。

CPU 经原 SoC 总线访问 NPU 的 32 位控制从接口（0x10000000 页）以及资源管理页
0x1a107000，任务 mailbox 位于管理页 +0x800。NPU 有 64 位 AXI 数据主接口访问 L2，
还有 32 位 CU 控制主接口配置 I2S/资源/事件。音频数据走 I2S 专用握手通道与异步 FIFO，
不通过 CPU 按窗搬运。FE 和双模式 NPU 处在同一 wrapper 内，共享一套模型和执行 fabric。

SoC 外层物理端口未因 STR1 1.1 改变。adapter 与 NPU 内部新增 reclaim 来源信号，
根目录 NPU wrapper 由 147 端口变为 148 端口；它与合并 quiesce 信号语义不同。
Macro 保持原有外部接口，本轮仿真使用既有整数行为模型。

## CPU 启动与持续监听

1. 装载 CAF1 模型，完成覆盖检查、SHA 声明和 generation 发布。
   流式使用认证 CFP1 ROM，不要求装载有限任务 descriptor program。
2. 准备一致或无缓存的 L2 descriptor、control、ring。持有全局 CPU 命令锁；确认上一任务已 ACK。
3. 通过 AUTHORIZE / OFFER 交出 I2S。若上一会话正常 RELEASE 后资源无主，先 RECLAIM 给 CPU 再 OFFER。
4. 读取 mailbox sequence，预测下一值，提前初始化 control 的 generation/task_seq/consumer/stop。
   完成 release barrier 后填任务寄存器并 START，核对接受结果和 sequence。
5. mailbox 根据 STR1 独立能力/readiness 准入。NPU 读 descriptor/control，CLAIM I2S、配置、订阅事件，
   等待 FE/NPU 可接收后启动 I2S。
6. I2S 左右 32 位槽 → 512×65 FIFO → 显式声道/low16 或 high16 选择 → Hamming FE → CAF1 因果 NPU。
   每帧 10 ms，101 帧窗口；历史预热不等于未来 lookahead。
7. logits 打包进 32 B 记录。记录写的 B 返回后才发布 producer。CPU acquire 后读记录并推进 consumer。
   ring 满则报错停止，不覆盖未消费记录。每个会话只有一次 mailbox 最终完成。

第一版软件要求共享 L2 一致或无缓存。CPU 与 NPU 字段共用一个 64 B cache line，
随意 clean/invalidate 可能覆盖对方更新，不能把泛化的缓存维护替代该合同。
接口实现在 `sw/kws_stream_host.c`，平台需提供 MMIO/L2/barrier/命令锁函数。

## 描述符与结果

STR1 magic 不变，ABI_VERSION=0x00010001（高 16 位 major、低 16 位 minor）。
descriptor 128 B，16 B 对齐且不能跨 4 KiB；control 64 B 对齐；record 32 B；
ring 至少 2 项且为 2 的幂。三段地址互不重叠且各自完整位于一个允许 L2 区间。

| 控制块偏移 | 所有者 | 含义 |
|---|---|---|
| 0 / 4 | CPU 初始化 | generation / task sequence |
| 8 / 12 | CPU | consumer / graceful STOP |
| 16 / 20 | NPU | producer / status |
| 24 / 28 | NPU | PCM samples low / I2S session sequence |
| 32 | NPU | PCM samples high |
| 36 / 40 | NPU | retired I2S slots low / high |
| 44 | NPU | 首个终止错误 |
| 48..63 | 保留 | 零 |

终止计数应在 mailbox 最终完成后读取；该时刻证明最后 B 响应与资源排空已完成。
record 包含 task_seq、generation、window_end、startup 标志、12 个 INT8 logits 和保留零字。
普通任务仍是 flags=0、4040/16 DMA。STR1 为 flags=1、audio_mode=1、resource_mask=0x10、
普通 input/output 地址及长度均为 0，成功 result_bytes=0。

## 四类停机与所有权

共同顺序：阻止新输入 → 停止 I2S → 等待 source inactive / 冻结 COUNT64 →
确认 retired slots=COUNT 且 CDC FIFO/格式器为空 → FE/NPU 排空 → 最终控制写 B 返回 →
事件清理 → 资源归还 → 一次 mailbox 完成。

- graceful STOP 或 sample_limit：正常 STOPPED，NPU 发 RELEASE。
- mailbox ABORT：停止计算并退休已发事务，ABORTED，NPU 发 RELEASE。
- 外部 quiesce：NPU 仍负责 RELEASE；排空且资源归还后外部 ACK。
- CPU RECLAIM：manager 已冻结资源并发出独立 reclaim 请求。NPU 不等待 grant 清零才 ACK；
  manager 获得 backend/总线/外围/事件排空证明后撤销 NPU 所有权，mailbox 再发布完成。

正常 STOP 收尾已接收的完整特征帧，不对音频尾部追加有限语句的零填充。
取消会话可以丢弃未发布的计算结果；已发布的 ring 记录不回撤。

quiesce 立即到达 NPU，DMA guard 等 backend idle 才封口，因此不会挡住最终状态写。
已经呈现的 AXI VALID 不因停机撤销。已呈现 RELEASE 与 CPU reclaim 竞争时，仅对明确的
reclaim、合法 owned+frozen 资源集合接受冗余 RELEASE；其它非法访问继续报错。

control 记录在最终请求提出前冻结，之后到来的生命周期错误不改写已呈现的 AXI payload。
mailbox 最终结果有权加入晚到的 ABORT/SoC fault，因此最终以 mailbox 为准。
mailbox ABORT=12、SoC fault=16；NPU control ERR_ABORTED=264，属于不同命名空间。
若最终控制写本身失败，NPU 报 ERR_AXI，control 内容不可信，即使第一拍已经写入终态。
mailbox 的 ABORT/SoC fault 可覆盖该错误，故软件只在 mailbox error=0 时信任最终计数；
所有错误会话的 control_valid 均为 0。资源回收超时仍保留 fault/freeze/ownership，
不会伪造成功；系统恢复策略不包含自动绕过隔离。

CLAIM/RELEASE 的竞争退休不是任意启动请求的取消保证。若启动配置写或 START 写
恰在 CPU reclaim 冻结后到达 access_guard，该写仍会被拒绝并进入隔离；不宣称任意
启动拍都能无故障回收。已进入监听后的停止/回收与该启动竞争须分别看验收结果。

## 容量与运行边界

完整双模式 NPU+FE 的声明 RAM 数组为 140252 B（136.965 KiB），详见 `tools/str1_ram_ledger.py`。
该数不包含 SoC L2、外部 Macro、ROM、控制寄存器和物理映射开销。
其中新增 I2S FIFO 4160 B、结果 FIFO 1024 B；模型覆盖位图另占 12964 bit。
L2 会话缓冲为 descriptor128 + control64 + 32×ring_slots B。

稳态模型计算为每帧 24956 MAC，100 帧/s 时约 2.4956 MMAC/s；这是模型/调度解析量，
不是综合网表周期数。立体声 32 位槽的数字输入载荷为 128000 B/s，选中 PCM 为 32000 B/s，
40 个 A8 特征每帧为 4000 B/s，结果记录有效载荷为 3200 B/s。
producer 发布、control 轮询、AXI 协议和内部存储读写会增加带宽，不能用 3200 B/s 代表总带宽。
正常不满 ring 的预算中，每条结果另写8 B producer/status；25MHz、POLL_CYCLES=25000时，
8 B control读取约8kB/s，故NPU结果路径读写有效载荷合计约12kB/s。它仍不含CPU访问、
突发满队列轮询、AXI地址/响应或计算fabric内部读写，背压也会改变实际事务频率。

在最终冻结源码的25MHz SYS、16kHz选中PCM场景中，20640个PCM/41279个槽生成
128帧（5120个特征字节）、28条记录，均与参考逐字节一致。第一PCM握手周期217645，
首条logits最后一拍握手周期25697875，相隔25480230周期，即1.0192092秒。
相邻输出250000～250004周期，即10～10.00016ms。这里不包含CPU装载模型的时间，
也不是最坏总线/调度时延；来源为本版`020212-2b633336`运行的长场景。
这28条记录的window_end为100～127，全部startup=1；完整因果历史从216起具备，
首条结果出现与完整历史预热结束不是同一个时刻。

source/retired/PCM 为 64 位，消除了旧约 37 小时槽计数边界。FE 帧编号仍在 32 位边界明确终止，
100 帧/s 下单会话约 497 天；实际长期监听应制定会话轮换策略。
sample_limit 是 32 位可选有限采样数；0 表示软件控制结束，不表示无穷计数。

## 验证边界

系统联调用真实协议 RTL、真实串行 I2S 接收器、现有数值 Macro 模型和有背压的 L2 行为模型；
CPU 配置访问、部分互连/APB传输、L2 存储和麦克风波形是测试模型。
完整 CPU 指令执行、真实平台时钟、PAD 电气、Macro 实体、综合 CDC/STA/功耗不在本轮证明范围。
最终逐次结果、哈希和失败记录见本轮版本记录；历史结果只提供背景，不替代最终回归。

最终7个模块top和7个子系统场景通过；正式705项RTL清单排除2个未实例化DPI驱动后，
所有硬件源分组编译通过。完整pulpissimo展开仍被XSim 2021.1的原fpnew包字段访问兼容问题
阻断；按工具建议加混合语言选项后仍失败，未修改原CPU/FPU。SIM804项仅做清单审计。
完整SoC展开、CPU固件运行仍需支持原工程的工具；XSIM兼容宏省略的断言没有获得签核。
