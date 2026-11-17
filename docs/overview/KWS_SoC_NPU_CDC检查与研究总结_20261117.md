# KWS SoC／NPU CDC 检查与研究总结

编写日期：2026-11-17。覆盖2026-11-11的FIFO、分层静态和整机变频检查，以及2026-11-16的SRAM建模与复位边界修正。本报告整理已有冻结证据，没有在11月17日重新运行EDA验收。

## 1. 本次工作得到什么结论

本次工作的主要成果，是建立了能够追溯到源码、约束和具体事务的CDC检查基础，并将完整数字SoC的诊断从2313条缩小到148条待审查项。减少主要来自SRAM分析兼容和时钟／复位边界约束修正，**不能解释为修复了2165个硬件错误，也不能解释为SoC已经完成CDC签核**。

独立异步FIFO已通过不同深度、频率比例、相位漂移、背压、回绕、停钟和共同复位的数字仿真。真实CPU整机用例也通过了串行PCM输入、逐条logits比较和参考时钟变频检查。但这些证据有明确范围，尚不能代替全部SoC模式、模拟亚稳态和物理实现检查。

本轮还确认了一个重要的验证缺口：删除PCM消费端的valid保护后，现有静态配置仍然给出相同的零错误结果；独立动态测试则能够检出。因而，后续不能仅凭静态报告数量批准FIFO整体安全抽象，必须继续验证外围协议。

## 2. 为什么流式KWS需要专门检查CDC

当前产品为V3，采用ABI2数字接口及STR1持续监听。I2S串行接收与CPU／NPU控制不应被假定永远同频同相。系统除了搬运音频数据，还要跨域传递启动、停止、状态、计数快照与资源归还信息。

这些路径的安全条件不同：单比特状态需要合适的同步结构；多位配置和计数通常需要稳定窗口及请求／应答协议；音频FIFO依赖指针同步、满空判断和有效消费。不能把所有多位信号逐位加两级寄存器，也不能把经过RAM的数据直接视为安全。

数据主线可概括为：

```text
I2S接收域 → 65位异步FIFO → SYS域PCM格式适配 → FE → NPU → 结果环 → CPU
     ↑                       ↓
     └──── ARM／STOP／ACK、状态与计数快照 ────┘
```

65位载荷由32位序号、1位声道和32位串行音频槽组成。核验时必须确保整笔载荷及握手一致，不能只检查PCM数值。

本次以Linux运行仿真的工程为权威基线：

`/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110`

EDA任务通过LSF计算节点运行。仿真采用Questa；静态分析采用SpyGlass X-2025.06-SP2。静态顶层是数字模块`pulp_soc`，并非包含pad／FLL的全部芯片物理层级。入口显式复制父级的三个NPU使能及USE_HWPE、SIM_STDOUT参数，避免误分析NPU被关闭的配置。

## 3. 动态验证：从FIFO事务到真实CPU整机

### 3.1 独立FIFO压力测试

测试采用独立参考队列：源端实际接受一次valid/ready握手才入队，目的端实际消费一次握手才出队，逐位比较全部65位数据。参考结果不依赖DUT的RAM或读指针。

| 检查范围 | 实际覆盖 |
|---|---|
| 深度与种子 | 4、8、512槽，各4个种子，共12组；512槽对应生产配置 |
| 时钟关系 | 运行中6组比例变化，包括同频、近频漂移、源快／目的快 |
| 流量边界 | 填满、排空、随机突发、背压、多次指针回绕 |
| 停钟和复位 | 停源后排空、停目的后填满、两种停钟情况下共同系统复位与恢复 |
| 协议性质 | 不丢、不重、不乱序，握手才推进，背压时载荷稳定，Gray编码正确 |

本地Gray指针每次推进最多改变一位；目的域可以跳过若干源状态，不能对相邻目的域采样值错误地要求单比特变化。共同系统复位会主动丢弃未消费数据，因此跨复位累计写入数与读出数不必相等；正常排空区间仍严格比较数量和内容。

两项故意注错分别翻转输出数据、让读指针绕过ready，测试均按预期检出。这些是验证能力检查，**不是发现生产FIFO存在这两个错误**。

### 3.2 消费端valid保护的正反向验证

正常测试检查invalid／X输入不能推进消费，PCM在背压下保持稳定，声道和退休计数正确。删除`valid_i`保护后，动态测试捕获`INVALID_FIFO_WORD_CONSUMED`。

同样的变异交给当时的静态配置，原设计和变异设计都得到0 Error／6 Warning。这表明该配置对这个协议缺陷不敏感。`ASYNC_REG`只能帮助识别具体同步寄存器，不能证明FIFO整个数据消费链路正确。

### 3.3 真实CPU整机变频验收

正式冻结输入后的运行结果为：20000个PCM样本、24条结果记录的全部logits比较通过；3次结果通知、2次终态通知、4次ISR、3次WFI，并覆盖327个总线等待周期和拒绝任务后的恢复。仿真日志耗时约651秒，runner墙钟约652.63秒。

测试通过真实参考时钟引脚进行6次变化，串行音频随实际BCLK／WS输入，没有通过测试台强制写入NPU完成状态。必须保留以下边界：

- 该bypass用例中SYS／PER同源，不是完整SoC各时钟域独立相位扫描。
- 已有6次变化发生在首批结果前，输出活跃期的变频交叉尚待扩展。
- 内部音频采样率随参考时钟变化，结果不能用于固定16kHz准确率或固定毫秒延迟评价。
- 首轮虽通过功能断言，但输入哈希门禁失败，保留为不合格验收；正式结论采用冻结后的复跑。

## 4. 静态诊断为什么先处理分析条件

早期FIFO报告从70 Error变为6 Error，主要是明确端口域后，原来按65个数据位报告的路径被正确归为总线级诊断，并非修改RTL消除了64个电路缺陷。复位保持释放的独立视图只能回答正常运行问题，不能替代复位变化检查。

扩大到SoC时，首先遇到的是工具无法完整展开或缺少边界信息的问题。未经处理直接对着报错数量改RTL，可能在正确路径上添加不必要同步器，甚至破坏数据／握手对齐。因此本阶段优先使分析对象与实际集成一致。

### 4.1 SRAM的随机初始化函数阻断展开

`tc_sram.sv`包含用于仿真的`$urandom()`辅助函数。实际L2实例使用默认`SimInit="none"`，但SpyGlass仍因该函数产生`ELAB_6312`和`ErrorAnalyzeBBox`，导致SRAM未被正常分析。这属于工具兼容障碍，不能直接归为硬件CDC错误。

本次使用受原始源码SHA256约束的分析副本，仅替换未使用的随机辅助函数，并明确拒绝非`none`配置。存储阵列、读地址保持、字节写使能、读延迟和复位逻辑保留；未将未初始化数据置零，也未替换生产RTL。

原SRAM与副本通过9组四态逐拍对比：32位、64字、单端口，读延迟0／1／2，各3个种子；每组10000次随机事务、16种字节掩码和104次复位测试。另验证随机初始化配置必须拒绝、读数据被故意翻转必须报错。**这是限定参数下的差分仿真，不是全参数形式等价证明。**

### 4.2 SRAM存储建模与外围CDC分别验证

本轮查询的官方方法及安装版手册支持分层和存储建模。实践中需要区分：

| 对象 | 分析方式 | 不能省略的检查 |
|---|---|---|
| 可推断RTL RAM | 工具识别数组和读写关系 | 端口时钟、控制、读写依赖 |
| 实体SRAM Macro | 工具支持的库或CDC接口抽象 | 模型与实际Macro一致、外围连接正确 |
| 双时钟RAM／FIFO | 阵列建模加控制协议验证 | 指针、满空、同址读写、数据保持、启停复位 |
| 已验证复杂IP | 带边界契约的分层抽象 | 上层集成继续满足块级假设 |

完成的SoC视图采用官方选项`handlememory yes`、`mthresh 4096`。后者是分析位数阈值，不是改变硬件RAM容量。旧入口的阈值1048576使较小存储不启用该优化。工具报告明确记录了L2及NPU相关数组的存储分析。

两次不使用存储优化的逐位展开探索完成了16384／8192字SRAM综合，但约半小时后仍处于全网时钟传播。本阶段主动停止并保留所有日志，标为`operator_cancelled_incomplete`。没有完成两种分析方式的全报告等价比较，不能把停止尝试计为通过。

### 4.3 父级复位被切在分析范围之外

真实父级`pulpissimo`包含SYS、PER、SLOW三个`rstgen`，默认各用四级寄存器同步释放。以`pulp_soc`为分析top时，这些父级驱动电路不在展开网表中；即使父级文件也在filelist中，也不会自动纳入。

原约束`reset -async`只声明类型和极性，未说明输入在哪个域同步释放。2266条视图中，有2035条报文把`soc_rstn_synced_i`标作PER来源，进而对其大量SYS扇出报跨域。这与真实父级SYS同步释放连接不符。这里能确认是边界信息缺失；没有依据断言工具内部采用了哪一种具体启发式。

依据安装版`input`手册与父级源码，增加：

```tcl
input -name soc_rstn_synced_i      -clock soc_clk_i
input -name per_rstn_synced_i      -clock per_clk_i
input -name slow_clk_rstn_synced_i -clock slow_clk_i
```

同时保留异步复位声明，要求DFT旁路关闭，不把复位恒置为释放状态，不合并SYS／PER域，也不凭空给cluster复位指定来源。这是补上父级连接契约；同步到SYS的释放仍不能自动视为同步到PER或串行域。

## 5. 当前完整数字SoC诊断结果

| 分析视图 | Error（含ElaborationError） | 结果含义 |
|---|---:|---|
| 11月11日旧discovery | 2313 | SRAM展开失败，模式及边界约束不完整 |
| SRAM兼容副本＋官方存储分析 | 2293 | 去除原SRAM展开障碍后的对照 |
| 再补DFT固定值和JTAG复位 | 2266 | 与真实父级的生产模式更一致 |
| 再补三条父级复位来源域 | **148** | 当前待审查基线，不是签核通过 |

最终为0 Fatal、148 Error、272 Warning，其中Warning含22条SynthesisWarning。生产RTL输入集合及哈希与旧报告逐项一致。由于三条约束同时影响多处路径及诊断归并，错误减少总数并不等于2035这一特定报文模式的计数。

| 剩余类别 | 数量 | 需要回答的问题 |
|---|---:|---|
| Ac_unsync01 | 38 | 单比特／控制路径是否同步，或是否存在可证明的稳定窗口 |
| Ac_unsync02 | 72 | 多位数据、Gray指针及配置传递是否满足整体协议 |
| Ac_glitch03 | 19 | 同步器前的组合／重汇合是否可能产生毛刺 |
| Clock_sync06 | 8 | 多时钟域信号汇入输出是否受模式或协议保护 |
| Reset_sync02 | 5 | 来源域复位用于其他域时，释放是否安全 |
| Clock_glitch05 | 4 | 时钟选择及使能控制是否保证无毛刺切换 |
| Clock_info03a | 1 | camera相关时钟尚未约束 |
| Setup_port01 | 1 | 顶层端口覆盖仍不完整 |
| 合计 | **148** | 工具诊断条数，不等于148个独立硬件缺陷 |

这些问题并未被整体豁免。具体保留的实例包括：

- SYS域`stream_mode`组合门控串行数据路径，报告进入FIFO的`full_q`／`wgray`；需要证明ARM前配置建立、运行中保持和结束时的交还顺序。
- FIFO Gray同步链被报“Sync reset used in multi-flop synchronizer”；需要审查启动保持逻辑、复位释放与同步结构识别，不能仅因带有ASYNC_REG就直接关闭。
- UART的SYS来源复位用于PER域FIFO同步寄存器，I2S的`reset_tx`／`reset_rx`也有类似报告；这类跨域使用在补约束后仍被检出。
- I2S的PDM使能、DSP模式与时钟路径汇合；应先核实生产模式及切换协议，再判断哪些路径不应活动、哪些需要修复。

## 6. 本次实际修改了什么，没有证明什么

本轮主要新增或修改验证脚本、测试台、分析副本生成器、约束和归档工具。**没有修改生产FIFO、FE、NPU、SoC的功能RTL，没有改变ABI2、模型或调度。** 默认十帧通知的硬件修改属于更早的独立迭代，不计作本次CDC修复。

新增设施包括`scripts/cdc/run_static.py`的存储和复位边界视图、`sram_analysis_overlay.py`、`run_sram_analysis_check.py`、`classify_report.py`、`collect_stage_a.py`及SRAM差分测试台。源码、原始副本、变异、失败／停止尝试和成功记录分别保存。

目前仍不能声称：全部外设模式已覆盖、FIFO协议已形式证明、实际亚稳态／MTBF已验证、布局后同步器及Gray总线偏斜已签核。历史端口默认值移除副本还需要逐实例连接审查；FE的`FLAT_504`部分逻辑求值警告仍保留。11月16日没有重跑完整CPU音频仿真，因为生产RTL与固件没有变化。

## 7. 下一步如何推进

| 顺序 | 实际工作 | 完成判据 |
|---|---|---|
| 1 | 将148条按具体路径、模式、协议和复位边界归类 | 每项都有源码位置、原因、适用前提与处置，不仅有类别统计 |
| 2 | 给I2S配置稳定性、ARM／STOP／ACK、计数冻结到ACK增加可执行检查 | 正常场景通过，提前改配置／计数／应答的负向变异必须失败 |
| 3 | 核验父级复位契约和跨域释放路径 | 包含真实rstgen的检查或独立复位测试支持边界假设；停钟不产生假完成 |
| 4 | 只修复已确认的RTL问题 | 先有最小复现，修复后通过对应回归并冻结新证据 |
| 5 | 扩展完整CPU／SoC业务与时钟交叉 | 输出活跃期变频、独立域关系、batch1／10、慢消费、IRQ屏蔽、总线等待、尾批、环满和重启有明确覆盖 |
| 6 | 满足平台条件后推进物理CDC／RDC签核 | 同步器实现、Gray延迟／偏斜、复位恢复／移除等有实现后证据 |

这次完成的是阶段A中的分析基础更新。整个CDC计划尚未完成；上述后续工作不包含VAD部署。

## 8. 报告、代码和证据在哪里

服务器工程根目录为`/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110`。以下路径可直接用于查阅：

**当前148条完整报告：**

```text
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_soc_reset_domains_r1_20261116/cdc/consolidated_reports/pulp_soc_cdc_cdc_verify_struct/moresimple.rpt
```

**逐条诊断、实际约束及运行输入清单：**

```text
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_soc_reset_domains_r1_20261116/classes.json
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_soc_reset_domains_r1_20261116/constraints.sgdc
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_soc_reset_domains_r1_20261116/report.json
```

**正式动态与归档目录：**

```text
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/fifo_stress_r4_20261111/
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_consumer_dynamic_r1_20261111/
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_dynamic_smoke_r2_20261111/
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_sram_equivalence_r2_20261116/
/home/xxypro/xyxue/Members/srpeng/kws_v3_batch_irq_20261110/build/cdc_stage_a_delivery_r1_20261116/
```

本地可读报告：[148条诊断](E:/24212020150/intern/achieve_memory/releases/kws-cdc-stage-a-r1-20261116/reports/reset_domains.rpt)。

11月16日证据包：[evidence.zip](E:/24212020150/intern/achieve_memory/releases/kws-cdc-stage-a-r1-20261116/evidence.zip)，4486个文件已核对CRC、文件集合、大小和SHA256。包SHA256为`9f68cf0d9039e851d716d55bc68a04a378071c1850b2c308ff6532f48628e03b`。对应代码提交为`85e74ae`，本报告是后续文档汇总，不改写该历史证据。

方法与证据来源：[FIFO／整机检查说明](E:/24212020150/intern/achieve_memory/docs/architecture/kws_fifo_cdc_evidence_r1.md)、[阶段A说明](E:/24212020150/intern/achieve_memory/docs/architecture/kws_cdc_stage_a_20261116.md)、[11月11日版本记录](E:/24212020150/intern/achieve_memory/docs/versioning/versions/kws-fifo-cdc-r1-20261111.md)、[11月16日版本记录](E:/24212020150/intern/achieve_memory/docs/versioning/versions/kws-cdc-stage-a-r1-20261116.md)。

此前调研采用的公开依据包括[Synopsys CDC分层方法](https://www.synopsys.com/blogs/chip-design/what-is-clock-domain-crossing.html)、[VC SpyGlass CDC说明](https://www.synopsys.com/verification/static-and-formal-verification/vc-spyglass/vc-spyglass-cdc.html)和[AMD report_cdc说明](https://docs.amd.com/r/en-US/ug835-vivado-tcl-commands/report_cdc)。具体`handlememory`、`mthresh`、`input -clock`语义以服务器安装的SpyGlass X-2025.06-SP2官方man文档为准；不同工具的命令不能直接混用。
