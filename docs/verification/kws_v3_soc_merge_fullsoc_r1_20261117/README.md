# V3 SoC 门控裁剪及整机回归报告

日期：2026年11月17日。范围：在当前生产 V3 上合并参考 SoC V4 的时钟、裁剪和 JTAG 增量，并验证原有批量结果中断、CPU WFI 和异常恢复。

当前V3与参考SoC V4增量已完成合并，最终源码的六组原生Questa整机回归及门控开关对照均通过。新增SYS-I2S供钟分频通路、PER根门控、外设裁剪和SoC JTAG诊断，并保留batch10、超时、尾批、压力通知及CPU WFI。六组共9个会话、705条固件逐记录校验；同样199条结果，batch1观察到199次结果IRQ，batch10观察到20次。

本次硬件来自已提交的合并版本 `917a0a5`，叠加本报告记录的调试仲裁器修复。最终交付以标签 `kws-v3-soc-merge-fullsoc-r1-20261117` 解析的提交为准。原始源码包、最终补丁、模型与 PCM 输入、固件、成功和失败日志均按 SHA256 绑定。

## 1 两条 V3 分支如何合并

当前生产 V3 和参考 SoC V4 分别从较早的 V3 演进。当前生产分支已有 VB31 模型、STR1 流式会话、批量结果中断与真实 CPU 固件；参考分支主要增加 SoC 时钟路径、外设裁剪和调试。因此，本次以当前生产 V3 为主线，选择移植参考分支的 SoC 增量。

NPU 产品身份继续是 V3，模型仍为 VB31 和 VP31，Macro 配置仍为 N32/M4/R18/ACC24，数值 ABI2 和 STR1 1.1 保持。生产 NPU 位于 `rtl/kws/`，生产 SoC 位于 `soc/pulp_npu_v2/`。目录名称中的 v2、v3、v4 不直接代表当前挂载的 NPU 产品版本。

| 项目 | 当前生产 V3 原有内容 | 参考 SoC V4 增量 | 本次合并结果 |
|---|---|---|---|
| NPU 和数值 | VB31、ABI2、STR1、当前 FE 与计算 | 含历史 NPU 副本 | 保留当前生产实现和模型 |
| 结果通知 | batch10、超时、尾批、压力、IRQ16 与 WFI | 不能替代当前批量通知实现 | 原有逻辑与连接全部保留 |
| I2S | 原有串行接收与内部除频 | 增加 SYS 供钟通路 | 默认 SYS 供钟，保留原除频器 |
| PER 时钟 | 原有叶门控与资源管理 | 增加 PER 根门控 | 根门控、访问联锁和精确 CU 归属同时接入 |
| 外设与管脚 | 较完整的旧 SoC 实例 | 裁剪外设和 HyperBus 管脚 | 同步修改实例、清单、padframe 和测试台 |
| JTAG | 双 TAP、CPU debug、fastboot | 新增 SoC 诊断通路 | 保留旧通路，加入诊断并修复级联仲裁问题 |

为避免旧副本回退当前功能，42项当前 V3 的关键源码由保护清单逐字节校验，包括 CSR、writer、数值计算和 CPU 验收固件。top、session 和 adapter 只在当前实现上扩展门控旁带，并保留 published、session start、session end 和 pressure 通知全链。

## 2 新增供钟分频和根门控

### I2S 由 SYS 供钟

完整顶层默认 `I2S_USE_SOC_CLK=1`。I2S 的叶门时钟从 SYS 取得，BCLK 和 WS 仍由原有内部除频器产生。关系为 BCLK = SYS / [2 × (DIV + 1)]，没有新增一套替代 I2S 协议的接收器。

本轮整机仿真固定 SYS 标称12.288 MHz，DIV 为5，得到标称1.024 MHz BCLK；每帧64个 BCLK，对应16 kHz立体声帧。左槽低16位携带 PCM，右槽携带哨兵值。串行监测核对左右槽顺序及内容，CPU逐记录golden校验进一步验证选中声道的推理结果。

该供钟选择是构建参数，没有新增运行时热切时钟寄存器。若选择旧 PER 供钟模式，完整顶层会禁用 PER 根睡眠。正常采集会话固定 SYS；变频应先 STOP、排空并归还资源，再空闲重配。现有变速功能测试不能证明固定16 kHz的无缝动态跟踪。

### 关闭 PER 时继续运行的逻辑

原始 PER 时钟和 FLL 源保持运行，新增根门控只停止 PER 下游分配树。SYS、CPU所需的系统侧逻辑、L2、FE、NPU、结果 writer 和批量 IRQ 计时器继续运行；I2S 因改接 SYS 可持续收音。CPU WFI 与 PER 根门控是独立的节能动作。

根控制器采用 OPENING、OPEN、CLOSING、CLOSED 四态。关闭前在原始 PER 保持四拍，以完成叶使能同步链的排空。关闭过程中出现新唤醒，也要先确认旧 ACK 已低，再重新开启，避免把旧 ready 当作本次启动完成。扫描模式保持开门，停钟不复位外设状态。

睡眠只允许在健康 RUN 会话中提出，并由 abort、flush、quiesce、reclaim、fault、cancel 等状态否决。睡眠保护还同时检查叶门 VALUE 和 ACK、资源 busy、冻结和持有状态，以及 CPU、CU、manager 的访问需要。

### 访问唤醒与退休

CPU APB 在 setup 阶段发出唤醒。根时钟尚未 ready 时，联锁阻止下游 PSEL 和 PENABLE；恢复后重放完整 setup，保证访问只提交一次。CU 对依赖 PER 的请求至少经过一拍 WAIT_PER，并将 wake 保持到 AXI B或R及内部响应全部退休。访问 SYS 资源时不等待 PER 根时钟。

本次还把实际构建归属传入 CU：PER_CG_MASK、PER_RESOURCE_MASK、UDMA_ACTIVE_SLOT_MASK 和外设数量由配置推导。SYS 供钟的 I2S 请求不会主动唤醒 PER；UART 和 QSPI 请求按 PER 资源处理。uDMA 全局 CG 的替换写因可能关闭旧 PER 位，仍保守唤醒，避免遗漏已有状态依赖。

## 3 外设裁剪及接口变化

生产实例和编译清单移除 CPI、SDIO、HyperBus 和 uDMA Filter；历史库源码保留。UART、QSPI、I2S、GPIO、CPU、FPU、L2，以及 NPU 内部 FE 和计算继续保留。零个 stream 或 ext 通道采用合法 generate 和占位处理，独立 I2S 到 NPU 的流式连接继续存在。

| 默认配置下的资源 | 地址和身份 | 合并后的约束 |
|---|---|---|
| UART | slot0，0x1A102080，CG bit0 | 属于 PER，访问可唤醒根时钟 |
| QSPI | slot1，0x1A102100，CG bit1 | 属于 PER；信号名中的 SDIO 仍是 QSPI 数据线 |
| 原 SDIO 窗口 | slot2，0x1A102180 | 保留确定错误空洞，不重映射给 I2S |
| I2S | slot3，0x1A102200，CG bit3 | 事件12至15、资源bit4保持，默认属于 SYS |
| 实际有效掩码 | ACTIVE_SLOT_MASK=0xB | 默认 PER_CG_MASK=0x3、PER_RESOURCE_MASK=0x3 |

表中slot指外设索引；地址解码字段0另指全局控制，UART对应字段1。I2S的CG bit3和manager资源bit4属于不同编号空间，不能混用。

padframe 删除14个 HyperBus 专用管脚，32个通用 IO 保持。旧 CPI 和 SDIO 选择的输入、输出及 pull 同步禁用，保留外设的 mux 编码保持。被裁剪外设的启动和存储方式不再可用；本轮整机使用已有 JTAG 与 fastboot 路径，没有新增替代 Flash 或 HyperBus 的板级启动固件。

生产清单改为由受控的 `spec/integration/kws_soc_manifest_base_r1/` 生成，不再依赖 disposable build 输入。RTL 清单54组、644项，SIM 清单75组、742项，只选择根目录下唯一生产 NPU。新归档为 `filelists_v3_soc_merge_r1.zip`，旧清单归档保持。

## 4 原有十条结果通知如何保留

用户所说的“10个 logit 发一次中断”，在当前代码中对应成功发布10条结果记录后通知 CPU。每条记录含12类 signed A8 logits，长度32字节；批量通知不会对十帧分数求平均，也不会丢弃中间记录。

CSR 0x078控制 batch，0x07c控制 timeout。硬件复位默认 batch=10、timeout=0；当前 C 固件默认配置 batch=10、32槽和1228800个 SYS 周期超时。在12.288 MHz时，后一数值约为100 ms。改变 SYS 频率后，超时的毫秒数也随之改变。

| 保留的合同 | 本次处理 |
|---|---|
| 成功发布才累计 | 保持 writer 的成功 B 响应退休与 producer 发布顺序 |
| 不足十条也可通知 | 保持超时、终态尾批和近满环压力的提前通知 |
| 中断竞争与清理 | 保持 mask、pending、W1C同拍置位优先及会话边界清理 |
| CPU 消费与休眠 | 保持 IRQ16、ISR、前台逐记录校验和 consumer 发布、WFI |
| 满环与恢复 | 保持原有终止策略、资源释放、mailbox ACK和新会话恢复 |

CPU ISR 的通知确认不代替 consumer 推进，也不代替终态 mailbox ACK。SYS 侧结果发布和计时器不随 PER 停钟，因而 PER 关闭时应仍能唤醒 CPU并消费 L2 中的结果。若 ISR 访问 UART 或 QSPI，则通过正常 APB 联锁唤醒 PER。

schema 仍为 revision6，线上常量不变。干净 LF 检出与原工作区 CRLF 的 schema 原字节摘要不同，本次使用已有生成器重建 SCHEMA_SHA256 元数据；寄存器定义和数值 ABI 未因此改变。

## 5 JTAG 新增能力及本轮修复

新诊断使用 PULP IR 0x0a、128位诊断帧；双 TAP 整链 DR 为129位。实现包括显式 DBG_INIT、TCK 本地缓存、SYS 原子快照、16条各160位的 trace，以及受限32位总线访问。原 RISC-V DM和DMI、旧调试路径与 fastboot 保留。

诊断初始化要求业务复位保持时实际脉冲 TRST并提交 INIT，TCK 接受后释放业务复位，再等待 SYS 握手。普通重连不重新 INIT，以免清除已有缓存。SYS 停钟时只能读取此前成功转存的 TCK 缓存。总线写需要所有权确认及 NPU 空闲；超时写可能已经生效，主机不能自动重发。

NPU pause、resume、step、inject，完整内部 tensor和phase，Macro直接测试，以及 JTAG 业务复位或热切时钟仍未实现。公开 SoC 状态和已有 NPU阶段标记不能解释成内部全流程调试。

真实整机首次回归发现，原仲裁器把请求输出、返回握手和状态决策放在同一组合过程中，默认值跳变会在新增的两级调试仲裁和请求限定 grant 链路中反复触发事件。旧 BYPASS和DTM ID检查通过后，启动sanity中的第一次串行PULP TAP入口L2 testpattern写在63.4764微秒停止推进，此时尚未进入fastboot预载。

最终修复将请求选择与payload输出、返回路径和状态决策分开，保留原五态、port0优先级、等待grant与response行为，以及仅尚未获得grant的port1可取消的语义。请求采用条件选择以保留原X和Z传播，不增加握手时钟周期。

真实 LINT BIU 串行复现中，旧源码在6.565微秒再次循环；最终源在17.570微秒完成一次写、一次读和CRC校验，grant与response各两次。两种CANCEL配置又各通过1110项参考差分，共2220项；旧参考源码仅修改module名。该微测驱动TAP导出的串行控制信号，完整TAP指令链另由既有诊断测试和本轮整机启动覆盖。

旧启动输出的 Tap ID Test PASSED 对应 RISC-V DTM ID 0x50001db3；PULP TAP ID为0x5fffedb3，两者在报告中区分。

## 6 整机回归方法及结果

用户明确授权后，源码与数据上传到指定的服务器隔离目录，在 LSF的 asicskl33节点执行 Questa Sim64 2021.4_2，C 固件使用 xPack RISC-V GCC 10.2.0重新编译。完整75组 SIM 清单保留 CPU和FPU，不采用 XSim 的浮点兼容分析改写。

串行JTAG完成链路检查、单点L2 testpattern写读、CPU halt和DPC配置、resume及结束状态轮询。固件SREC和只读表通过层级驱动debug总线的请求、地址和数据加速加载，等待真实grant并经过实际互连到L2，随后释放驱动。它不是全量串行下载，也不是直接填RAM数组。NPU模型装载、发布、I2S配置和音频任务均由CPU执行真实MMIO完成，测试台没有代写NPU配置或完成状态。

每组先冻结生产源码、头文件、ROM、验证脚本和fixture，再编译执行。编译身份覆盖有序清单、defines、incdirs、工具版本与路径、UVM库字节及显式总线等待overlay。六组全部新建库，运行前后校验输入未变。退出码为零不能单独判通过，必须同时满足CPU、IRQ和PER门控检查。

| 场景 | 固定条件 | 实测结果 | 结论 |
|---|---|---|---|
| 48k真实音频 门控开 | batch10，32槽 | 199条；20次结果IRQ | PASS |
| 48k真实音频 门控关 | 同上，仅禁用PER根门控 | 199条；20次结果IRQ | PASS |
| 48k真实音频 batch1 | 保持门控开、32槽 | 199条；199次结果IRQ | PASS |
| 拒绝后恢复及总线等待 | 20k，batch10，32槽 | ERR0x100后24条；327等待周期 | PASS |
| 满环及两次STOP恢复 | 16槽；STOP阈值12 | 24→18→18条；首会话ERR0x104 | PASS |
| 短超时提前通知 | 20k，batch10，timeout100周期 | 24条；24次结果IRQ | PASS |

9个会话包括一次被拒绝的描述符会话；705条是各次运行的校验记录总数。满环用例保留首个失败会话的24条结果，随后两次STOP各18条，逐条匹配对应golden前缀；这些STOP会话使用48k输入预算，并未消费完48k。短超时用例保持batch=10，以100个SYS周期验证不足十条时仍会通知。

门控开关对照通过：两边实际执行SREC相同，每边199条记录均完成八个32位字段的校验。CPU ISR和WFI均为20次，结果通知20次、终态通知1次；终态可与结果在同一ISR中处理，因此两类通知之和不等于ISR次数。

| 48k对照指标 | 门控开启 | 门控关闭 |
|---|---|---|
| CLOSED内SYS周期 | 36,864,394 | 0 |
| CLOSED内串行word | 95,999 | 0 |
| CLOSED内IRQ ACK | 19 | 0 |
| CPU休眠SYS周期 | 36,809,510 | 36,809,510 |
| CPU ISR及WFI次数 | 20及20 | 20及20 |

关闭期间继续接收音频并响应IRQ，验证了新增PER根门控与现有NPU/CPU结果通路可以同时工作。

门控开关对照固定同一 SYS-I2S路径、48k真实 PCM、batch10、32槽和超时配置，只切换 PER根门控。两组执行同一 SREC，对同一整数 golden逐条检查 sequence、generation、frame、flags、12个logits及reserved。该证据链来自 CPU的八个32位字段检查及完整199条消费进度，不是独立的实际payload总线转储。

门控开启组还要求 CLOSED期间 SYS计数、实际收音word和CPU IRQ ACK均非零，且 CLOSED期间门后 PER无上升沿；关闭组要求 CLOSED周期为零。IRQ ACK、ISR次数、WFI次数、结果IRQ和终态IRQ分别记录，不能互相替代。

### 定向证据和失败记录

11月16日的合并定向回归16项通过，另有真实双TAP诊断85项、19条命令和12项host检查。它们的冻结输入和适用模块保持原记录；本轮不把它们改写成重新执行的整机结果。新仲裁器另由上述真实串行复现、2220项参考差分和最终整机执行验证。

本轮runner有37项正反例检查；门控对照后处理器有2项正例和27项负例自测。前者检查旧库身份和失败判定，后者拒绝错误源码、fixture篡改、错误执行SREC路径、非门控差异和缺逐条进度等证据缺口；这些软件自测不算RTL功能测试。

初次输入扫描误把build纳入身份而中止，首次整机组合循环失败，以及候选仲裁器Z传播差异导致的中止均保留。最终结果只使用最终修复字节的新运行。两个未实例化的DPI导入绑定告警按精确编号、函数、time0和源文件上下文记录，其余FAILED、Error和Fatal继续判失败。

本地XSim2021.1的原fpnew展开限制，以及2019.2对调试配置敏感的uDMA诊断仍保留历史事实。本轮使用原生Linux Questa的新执行，不能据此声称已修复这些本地工具限制。

## 7 交付追溯和后续边界

交付包含本报告、Word副本、机器可读六组汇总与门控对照，以及新release中的原始源码包、逐版补丁、两套PCM和模型输入、固件、日志及失败记录。旧release保持。

完整验证和恢复入口见 `docs/versioning/versions/kws-v3-soc-merge-fullsoc-r1-20261117.md` 与 `releases/kws-v3-soc-merge-fullsoc-r1-20261117/README.md`。共享输入以原始上传包和逐版补丁集中保存，每份运行的1199项冻结源码、43或46项fixture及执行文件均已逐SHA复核，可按记录恢复。

| 追溯项 | SHA256 |
|---|---|
| 原始源码包 | `a9508fe8c926f12ced1f7945e1a39c4186d6e464917443d08927351068b57b3d` |
| PCM及模型输入包 | `cdad0bb63bf79721d0de7a853e689b4bb1264ef892bca7f85707b1dc273461f4` |
| 最终r4补丁包 | `53d3e28d9996d2f32540a14cf5177d8bc40cec8262f8aa84cfd5b0775143b466` |
| 六组汇总 | `55b100d34b2d08be9b83bc5509fb7e8364ecacb86ef4267a4c0e6ebfacb54ceb` |
| 门控对照报告 | `28c60c82dbd4c6ad0b6c471642e84e3bfc9ef1b4e03497837ea33b5d4553099f` |


本次完成的是数字功能仿真。麦克风、CIM Macro、存储和时钟生成使用仓库仿真模型；测试中使用外部pad时钟旁路，并让未使用的行为FLL处于显式retention。没有板级BSP、真实Macro、真实ICG、CDC和RDC、STA或物理功耗签核结论。

PER关闭期间无门后边沿和CPU可继续WFI/IRQ服务，是本轮功能证据；没有从中推算面积或mW降幅。落地到工艺或FPGA仍需按真实时钟关系、同步器、Gray约束、复位恢复移除和setup/hold闭合，已有静态未闭合项继续保留。

本轮没有增加VAD、跳帧、SYS掉电、AON或电源保持策略，也没有改变模型、FE、数值舍入饱和、推理调度或满环政策。旧提交、标签和release保持，用户原有未提交资料保持，Git远端未推送。
