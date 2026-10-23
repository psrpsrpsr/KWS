# CAF1 因果流式 NPU 接入现有 SoC：实施方案与进度

更新索引：用户已进一步批准 SoC + NPU + 连接联合修改，并明确暂缓板级参数与 CPU 启动。
2026-10-24 当前实施和验收见[STR1 升级记录](kws_str1_soc_upgrade_20261024.md)。
下文保留 2026-10-23 方案及当时进度，不再作为当前“未完成”清单。

日期：2026-10-23。状态：**用户已批准；NPU 侧 wrapper 已实现，SoC 边界普通任务通过；完整 SoC STREAM 接入待推进。**

最新范围：用户先要求优先完成 NPU，随后提供 SoC filelist，授权检查和简单运行。
根仓库新增 `rtl/v1/soc/`，保留用户 SoC 工程原文件。S1/S2 及 S3/S4 的 NPU 侧
实现已完成；S4 的 mailbox/adapter/interconnect 改造和 S5 全系统 demo 尚未完成。
实际源码、ABI、已测功能见[新 NPU 架构](../architecture/kws_soc_npu_v1.md)，
实际清单/边界结果见[SoC 运行检查](../architecture/kws_soc_filelist_validation_20261023.md)。
以下原方案描述保留设计依据，以本段和新版实现文档区分当前进度与未来动作。

最初用户要求先切换CAF1默认入口、解释方案后再实施；默认入口已单独保存为v0.3。
用户随后提供`soc/pulp_npu_v2/rtl/`并批准实施。本轮核对实际SoC连接、adapter、mailbox、
resource manager、访问/DMA guard及I2S生命周期；已完成根仓库NPU侧实现，用户SoC源码保持原样。

## 1. 当前事实与目标

输入资料为`soc/ADAPTER_INTERFACE_GUIDE.md`修订1.0与`soc/abi2_kws_axi_top.sv`；
它们在本轮开始时属于用户未跟踪文件，保持原样，不作为本轮默认入口代码提交的一部分。
下文行为以实际RTL为准。SoC工程内top与独立top快照的差异为注释/标注，
CU和CDC功能均仍未实现；SoC内NPU包仍为schema revision 7，根仓库为revision 8。
源文件身份记录随本轮版本证据保存，不把接口规格中的未来要求视为当前硬件能力。

| 对象 | 已有能力 | 接入缺口 |
|---|---|---|
| 根RTL的`kws_pcm_stream_top` | 固定FE→CAF1流式网络→12字节logits，START/STOP/ABORT、背压、历史状态 | 没有CPU总线、资源接管、I2S CDC或L2结果队列 |
| 提供的147端口SoC top | 原AXI-Lite CSR、整窗core、固定4040 B读/16 B写DMA | 62个CU/I2S扩展端口仍是接口和安全绑0 |
| 原wrapper草案 | 独立AXI-Lite外设、同钟PCM16、CPU读结果FIFO | 早于CAF1；未覆盖现SoC邮箱、资源owner、I2S停钟CDC及DMA guard |
| SoC接口说明 | 普通张量任务；128 B有限音频描述符；direct PCM端口与资源协议 | 没有可安全由CPU取消的持续识别任务ABI |

目标是CPU启动一次持续监听任务，SoC I2S源直接送样，NPU内部连续FE/计算，
每10 ms左右产生一份带窗口身份的结果，CPU可以读取、正常停止、中止和回收资源。
16 kHz为当前CAF1 FE要求；实际板级时钟能否精确生成该帧率仍需构建/板级配置确认。
原普通张量任务仍保持4040 B输入、16 B输出和原CSR/DMA完成语义。

## 2. 推荐总体结构：保留端口，双控制路径共享计算

```text
CPU ── AXI-Lite slave ── 旧CSR + 新流式配置/诊断页 ── 模型装载/发布
SoC mailbox ── task/result ── CU任务与资源状态机 ──┬─ 整窗控制器
                                                └─ 流式会话控制器
SoC I2S ── 65-bit异步FIFO ── PCM格式转换 ── 固定FE ── 流式控制器
                                                    │
                       互斥执行所有权/命令与返回路由 │
                                                    ↓
                       共享 preflight / execute fabric / 模型banks
                       有限窗SPAD、流式state分别管理；外部Macro一套
                                                    │
                 ┌──────────────────────────────────┴─────────────────┐
                 ↓                                                    ↓
        原整窗DMA：4040 B / 16 B                    流式两拍组包→L2结果ring writer
                 └────────── AXI事务所有权仲裁 ────────────────┘
                                      ↓
                                 原 m_axi_* 端口

CU AXI-Lite master → SoC资源页/I2S寄存器/事件页（不绕过guard）
```

不把`kws_pcm_stream_top`与原`abi2_kws_core`原封不动并排实例化作为最终方案：
两者目前各含execute fabric和model memory，直接并排会复制计算/模型存储，还会争用Macro。
建议将这些公共模块抽为共享执行层；保留原整窗shell与CAF1流式shell的控制语义。
该共享结构已在 `abi2_kws_dual_core` 实施；一套模型存储/执行 fabric 服务互斥的有限窗和流式控制。

首版不同时执行整窗推理和持续流任务。所有权从任务开始锁存，直到计算返回、模型访问、
Macro及相关DMA全部退休才切换；背压时不能只根据本拍valid选源。取消仍路由给原owner。
流式会话中拒绝CPU再次启动整窗任务或改写模型；旧CPU START和邮箱任务只能有一个接受者。
缓存失效、descriptor参数和generation在安全切换点处理，防止前任务缓存污染下一任务。
先保留两种状态RAM布局，不在首次接入时叠加激进SPAD别名复用。

## 3. 顶层外部接口怎么改

推荐第一版维持147个端口的名称、位宽、方向和排列；新增功能在top内部接通。
材料中的top是参考快照，正式实施应在确认的生产源码路径修改，并更新对应filelist；
同一工程不能同时编译两个同名`abi2_kws_axi_top`模块。

| 端口组 | 计划改动 |
|---|---|
| `s_axil_*`，12位地址/32位数据 | 保持旧CSR。新增版本化扩展页，经同一个adapter译码；不照搬旧wrapper从0x000开始的草案地址 |
| `m_axi_*`，64位地址/64位数据/1位ID | 保留物理口；旧固定DMA与新增ring writer在完整事务边界独占，返回归属固定到B或RLAST退休 |
| `cu_*`控制主口 | 接入真实单笔AXI-Lite主机：AW/W独立握手，完整收B/R，失败不自动重试有副作用命令 |
| task/result/capability | 接入任务快照、代次核对、一次最终结果；新持续任务需要SoC ABI同步升级 |
| `i2s_*` | 65位原子载荷跨SRC→SYS；attached表示接收硬件可履约，ready表示SRC实际FIFO空位 |
| abort/quiesce/idle | 从真正的控制、计算、CDC、DMA、结果及事件退休状态产生，移除安全绑0 |
| `busy_o/phase_o/irq_o` | 保留v1有限任务语义；流式总排空以`cu_idle_o`为准，流式状态新增CSR，最终任务通知走邮箱 |
| Macro与trace | 外部Macro接口不变；共享执行层保证单一owner。原trace语义保留，流式窗口身份写入结果记录/扩展调试页 |

根CSR现已占用0x000附近、descriptor 0x100–0x6ff、program 0x700–0x724、
model portal 0x800–0x850。候选流式扩展页可从0x900起评估；最终地址须结合完整SoC
译码与驱动冻结schema，生成RTL常量和C头文件，不在本方案中将候选地址当正式ABI。

## 4. 必须同步升级的SoC协议

### 4.1 持续任务不能冒充有限任务

当前flags必须0、audio_cap仅保留bit0，有限音频描述符固定128 B，成功result_bytes=16。
现邮箱不接受一个task反复发送窗口结果；无活动task的direct模式又缺少完整CPU回收保护。
所以正式持续监听必须保持一个邮箱task活动，并扩展邮箱/adapter/interconnect，而不只改NPU。

建议冻结一个新版本的STREAM任务类型和描述符，沿用现有flags、audio_desc_addr/bytes
物理端口传递。**只能在双方明确升级后分配新标志和能力位**，例如经schema定义的新
stream flag与audio capability bit1；当前规格的保留位继续按非法处理。
新描述符使用独立magic/version，规定CAF1/FE/PCM格式、输入通道、采样率、结果ring、
生产/消费索引位置、正常停止条件及完整性错误策略；不把v1保留字直接当成新字段。

普通张量任务保持原合同。v1“有限采集→A4040→B16→UART文本”不因direct接通就自动支持；
它需要独立有限FE边界与消息编码实现，在真正验收之前audio cap bit0保持0。
第一版推荐交付普通张量任务和新持续任务，v1有限音频自动UART流程作为单独后续能力。

### 4.2 逐窗结果和最终result分开

建议每窗向L2 ring写32 B：task/session身份、generation、window_end、startup标志、
12个signed INT8 logits与保留字段。具体字段布局在schema冻结；不改变网络输出精度。
CPU通过生产/消费索引读取；第一版可以轮询，后续再扩展邮箱的结果水位通知。
控制块同时包含带会话代次的正常STOP请求；CU在SYS时钟下定期读取。实际
`soc_access_guard.v:118`禁止活动任务期间CPU写NPU页，因此STOP不能简单设计成
CPU写新增NPU CSR。CPU读诊断页仍允许；消费索引和STOP控制字放L2，保留此写保护。
紧急ABORT继续走管理页mailbox命令（TASK+0x0c写2）；正常STOP按成功终态排空。
不为每窗重复发送`cu_result_valid_o`，该口仅在整个持续任务结束时回报一次最终状态。
普通任务成功bytes=16不变；新持续任务的最终bytes/统计语义由新ABI定义，不能触发现邮箱
“成功bytes不等于16即协议错”的旧规则。

writer必须先完成整条记录数据写及B响应，再发布生产索引；CPU看到新索引后执行平台
要求的内存屏障/缓存维护再读取记录，读完后发布消费索引。generation阻止跨会话旧数据混入。
队列满先记录故障并停止会话；不静默覆盖未消费记录。已经呈现的输出半包仍须按包消费/退休。

当前`abi2_axi_dma`只处理4040 B输入/16 B输出，不能把连续结果直接接入其固定任务端口。
需要新增有限长度写事务引擎和仲裁，遵守8字节对齐、WSTRB、4 KiB边界与返回ID规则。
实际DMA guard不识别task地址和4040/16长度，已支持三个L2物理区间内合法burst。
因此**无需为了ring扩大guard的地址白名单**。新描述符解码器/任务准入负责完整ring、
索引、描述符范围及重叠检查，writer始终只访问锁存的范围；不能把现guard称作逐任务隔离。
区间为[0x1c000000,0x1c008000)、[0x1c008000,0x1c010000)、
[0x1c010000,0x1c090000)，每次burst及声明分配范围须完整落在允许的单段内。
硬件guard继续检查高32位为0、8字节对齐、size=3、INCR、4KiB边界和65位加法溢出。

另有真实停机接线问题：adapter目前直接将quiesce送DMA guard，新AW/AR会被阻断；
若wrapper仍等待本地结果排空到L2，便可能相互等待。建议在adapter中仿照现有CU bridge，
将DMA禁止新事务的时点推迟到后端已完成排空（例如quiesce且top idle），同时wrapper
在quiesce开始立即禁止新业务，仅允许既有会话的有限收尾。最终ack仍必须包含dma_idle。
这项需要修改的是停机协调与接线，而非取消或扩大地址保护；必须覆盖同拍quiesce/AW、
半写事务和长B背压。故障路径无法写回时按明确错误策略退休本地记录，不能假报成功。

## 5. 需要新增/重构的模块

以下是功能模块建议名，不代表已经存在或要求一项一个文件。

| 模块/重构项 | 主要职责 |
|---|---|
| `kws_soc_task_ctrl` | 快照task、锁存seq/id/generation、互斥准入、连续/有限任务路由、唯一终态 |
| `kws_soc_ctrl_master` | CU单笔AXI-Lite访问，独立AW/W、响应保持、错误退休 |
| `kws_soc_resource_ctrl` | CLAIM、配置/START、事件订阅、STOP、排空、RELEASE与CPU回收协作 |
| `kws_i2s_async_fifo` | 65位跨域存储、Gray指针同步、分域复位释放、停钟处理与尾部退休 |
| `kws_pcm_format_adapter` | seq/channel校验、左右槽消费、确定格式的PCM32→PCM16、错误记录 |
| 共享执行层/owner路由 | 抽离两套top的公共fabric/model/preflight，路由command、返回、state/SPAD和Macro |
| 流式会话shell | 保留已验证FE→NPU直连和START/STOP/ABORT；外接SOC控制，不把每帧特征搬到L2 |
| `kws_stream_result_writer` | 两拍原子组包、本地记录FIFO、L2环写、索引发布、容量/总线错误 |
| AXI事务仲裁 | 固定DMA与ring writer独占同一m_axi端口，完整排空后交还owner |
| 扩展CSR/模型发布 | 完整CAF1身份、配置代次、写锁、统计和错误快照；复用已有模型loader |

共享模型memory后，现有weight/parameter/LUT portal不需要再复制一套。
但旧CSR只有两个32位hash字，不能凭它们声称已有完整256位SHA身份；应增加完整身份
字段或以明确的固定CAF1发布合同补齐。硬件比较host声明不等于对SRAM计算SHA。
发布需有完整装载协议和真实commit检查；任务及待退休上下文期间禁止改写。
`model_generation`是配置代次，不是CAF1模型ID，也不是I2S seq或邮箱task seq。

## 6. 音频与停机细节

SoC已解串，无需NPU再实现SCK/WS/SD接收器。FIFO原子保存
`{seq[31:0], channel, data[31:0]}`；两个槽均先消费，再按PCM profile选择单声道。
`i2s_seq`是每次STREAM_START的代次，不能当逐样本计数。
有效位位置、符号、声道和缩放待实际麦克风格式确定，不能任意截取高16位。
不新增隐式重采样；不支持的格式/采样率明确拒绝。

建议初始FIFO预算512×65 bit=4,160 B；16 kHz左右槽共32,000条/s，空队列约16 ms容量。
本地结果FIFO可先用32×32 B=1,024 B，合计载荷5,184 B；最终深度要依据最大总线/计算
停顿和起始占用校核，不是已综合面积。L2 ring另计，不属于NPU本地SRAM。
原来62364 B是既有CAF1数字顶层数组账本，不能直接作为新SoC共享双模式top总RAM。

启动：SYS初始化→允许attached→源时钟启动并完成SRC安全释放→首个槽字接收。
必须证明一个SoC保持槽耗尽前能接受；不能等待SRC运行才attached、SoC又等attached才开钟。

正常结束：停止源生产→接收已valid的完整槽字→等待源停止/稳定COUNT与SEQ→排尽FIFO→
向FE/NPU发STOP→结果与DMA写回退休→事件/资源收尾→一次result→backend idle→邮箱完成。
无TLAST时用active、冻结计数和本地退休数协同确认，不用单拍FIFO empty猜测已经无尾部数据。
连续FE保留DROP_TAIL，16,000采样STOP产生99帧且无logits；不能将它冒充有限101帧分类。

abort/quiesce停止新的业务，但补完已呈现AW/W、收B/R、接收挂起PCM并有记录地退休。
已接任务仍发一次错误result；ack和result分开。idle/ack不等待task_active下降或owner
已经归CPU，否则与SoC完成/回收条件形成死锁。CPU回收已开始时不再竞争发CU RELEASE。
故障/永久背压不能靠复位FIFO指针或超时直接置idle伪装已排空。

`soc_resource_mgr`默认超时65535个SYS周期；若SYS=25MHz仅约2.62ms，不能直接沿用为
含音频积压的回收预算。S0/S4需按最大FIFO占用、FE/NPU尾部、AXI有界延迟、事件收尾
计算回收上界，显式配置/必要时参数化该实例超时，再验证超时仍保持隔离。
另外I2S `produced`计数饱和于0xffffffff（32k槽/s约37.3小时）；长会话不能将饱和COUNT
误当精确排空证明。应结合源完成握手及FIFO退休证明，或明确会话长度上界，并测试该边界。

## 7. 分阶段实施与用户可见结果

| 阶段 | 实际设计工作 | 完成时能做到 |
|---|---|---|
| S0 合同冻结 | 已完成关键RTL核对；补齐实际构建入口，冻结持续任务/描述符/CSR/ring/PCM profile schema | 两端明确哪些任务合法、CPU怎样启动/停止、结果写到哪里 |
| S1 共享执行层 | 抽离fabric/model，双控制owner、state路由、模型写锁 | 保留原有限任务，CAF1流式独立路径与重构前逐位一致，无双重Macro驱动 |
| S2 CPU/邮箱与模型 | 扩展CSR、task快照、CU控制master、generation和真实capability | CPU经合法接口装载CAF1并运行普通张量任务；不依赖TB层级写RAM |
| S3 I2S接收与资源 | 65位CDC、PCM格式器、CLAIM/START/STOP/RELEASE、事件与停钟 | 真实I2S并行接口进入固定FE，可正常停止和重启，不混代 |
| S4 持续任务与结果 | mailbox/adapter/interconnect升级、DMA停机协调、ring writer/事务仲裁、终态/取消 | 一个长期活动任务持续输出可由CPU读取的窗口记录，CPU能取消并安全回收 |
| S5 全系统demo与测量 | 软件驱动、实际PCM/AXI/事件联调、重新统计资源与延迟 | 无force绑输出的端到端识别；结果、尾部、取消、错误和多会话均有证据 |

S1必须先完成抽离前后等价和旧路径回归，再向SoC接线；S3可以先局部验证FIFO，
但S4未完成前不宣称“CPU随时取消的持续监听”已可用。
首版输出原始logits；阈值、平滑、误唤醒评估与低功耗是后续产品工作，不混入接口改造。

## 8. 验收与尚需确认

验收重点：旧4040/16任务及CPU CSR兼容；默认CAF1身份；并发START互斥；AW/W分离、
B/R背压；模型发布/写锁；独立时钟与SRC停钟恢复；槽字序号/声道/满FIFO；缺右槽尾部；
结果半包/队列满/写回错误；task/result恰一次；同时abort/quiesce/fault；owner和事件排空；
真实PCM逐边界/逐logit对比。当前实际通过项见v0.4记录；该列表中的组合场景并非全部穷尽，
尤其全系统缓存、中断、真实时钟和SoC升级后的停机闭环仍需独立验收。

已收到并核对SoC RTL及目录内 JSON/TXT filelist，L2段边界已从源码取值。
清单依赖完整且顺序一致；实际完整构建命令、固件、FPGA/ASIC及板级时钟仍需系统配置。
同样需要具体PCM有效位/缩放、精确16 kHz时钟配置、CPU最长服务停顿和软件缓存一致性规则。

用户已认可的范围是：**保留147端口与原有限任务，共享一套计算/模型存储；
新增版本化持续任务ABI，逐窗结果写L2 ring；先交付普通张量+持续监听，有限音频自动UART
流程另列后续。** 若要求完全不改SoC mailbox及能力透传，只能先交付受控direct接口演示，
不能达到CPU可随时取消并回收的完整目标。

## 9. 实际SoC源码核对与修改落点

以下路径相对`soc/pulp_npu_v2/rtl/`；行号对应本轮只读输入快照。

| 文件/位置 | 实际发现 | 实施动作 |
|---|---|---|
| `pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_axi_top.sv:140` | CU/I2S端口已声明，输出绑0 | 在此接口合同内接入新wrapper，禁止把接口存在当功能完成 |
| 同目录`abi2_kws_pulp_adapter.sv:158` | audio_cap只透传bit0；没有CDC；flush绑0 | 放行新版本能力位；补DMA排空门控；使用正常协议中止，不能依靠flush取消总线 |
| `pulp_soc/rtl/pulp_soc/soc_interconnect_wrap.sv:486` | audio任务同时要求I2S+UART，cap在此再次截为bit0 | 区分持续I2S任务与有限UART任务；持续监听仅要求I2S资源bit4，避免强占UART |
| 同文件`:619`、`:885`、`:1011` | 完成等backend/control/DMA/event drain和资源释放；reclaim等task stop ack | 保持此闭环，idle不依赖task_active下降；CPU reclaim时不发竞争的CU RELEASE |
| `pulp_soc/rtl/pulp_soc/autonomy/soc_task_mailbox.sv:158`、`:356` | 准入固定4040/16、flags=0；成功回报固定16 | 新任务分支独立校验，保留旧任务；一会话一个最终result；不新增每窗mailbox完成 |
| 同目录`soc_access_guard.v:118` | 活动task禁止CPU写NPU页；允许CPU读 | 保留保护；模型会话前装载，运行STOP/consumer索引通过L2控制块 |
| 同目录`soc_npu_dma_guard.sv:85` | L2区间保护而非task范围保护；quiesce阻止新地址 | 复用burst检查；单独验证adapter的延后封口与有限排空 |
| 同目录`soc_resource_mgr.v:61`、`:91` | 只有活动task的CPU reclaim等待NPU ack | 持续会话保持邮箱task活动，不以无task direct替代正式任务 |
| `udma_i2s/rtl/udma_i2s_top.sv:237`、`:282` | direct数据使用slave serial clock并绕过原RX CDC | NPU增加65位异步FIFO，SYS侧处理；不再新增I2S串行解码器 |
| 同目录`i2s_rx_lifecycle.sv:56` | 捕获固定32-bit左右槽，单保持字溢出即fault；STOP等pending字退休 | FIFO容量与及时ready验收；32bit槽内有效PCM位仍需板级格式指定 |
| `pulpissimo/hw/pulpissimo.sv:33`→`soc_domain.sv`→`pulp_soc.sv` | CU、AUDIO_TASK、I2S_STREAM三开关默认均0且逐层透传 | 在专用CAF1 SoC构建配置明确启用三项；保留关闭配置作回归，不因只换ROM认为已开启SoC |
| `pulpissimo/working_dir/npu_v1/rtl/v1/kws_npu_abi2_pkg.sv:5` | schema revision 7，未包含本轮根RTL因果扩展 | 不只替换top；统一引用根`rtl/`及generated revision 8和CAF1 ROM，更新包依赖/编译顺序 |

建议以根仓库RTL为唯一NPU生产源；SoC清单引用根RTL及adapter，停止编译旧NPU快照中
重名的core/package/top。若交付工具要求拷贝，生成带SHA清单的导出包并检查同步，
不手工维护两套生成ABI。顶层接口整合需要保留SoC扩展端口，不能直接用根旧AXI top覆盖。

CPU软件顺序：先检查能力/版本→装载并发布CAF1，读取generation→分配L2描述符、
ring和控制块→AUTHORIZE/OFFER I2S→提交STREAM task→CU CLAIM并配置I2S/FE，
内部直接送PCM→CPU读取ring并更新consumer→正常写STOP控制字或mailbox ABORT→
收唯一终态、确认drain和资源释放→CPU需要使用I2S时执行reclaim。
CPU无需逐帧写PCM或逐帧启动NPU。中断已有汇聚到FC IRQ16；第一版每窗轮询、
仅任务结束/故障中断，避免新增100Hz完成中断协议。
