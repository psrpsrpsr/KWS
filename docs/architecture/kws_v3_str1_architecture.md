# KWS V3：STR1 持续监听架构与集成契约

## VQ04 连续会话模型

2026-12-04，连续会话 full/e24 权重与学习模板成套发布为 VQ04/PQ04。CPU 使用 R2 固件的十帧累计确认，STR1 按十条通知。模型选择、恢复表、真实整机事件和 SRAM 计数见[部署验收](../verification/kws_e24_rtl/README.md)。

## VQ03 固定模型的首次响应与 SRAM 访问验证

沿用 220 步模型、配套模板、R2 固件和十条通知。两组留出录音在词尾后一秒内首次认对 338/400 和 828/1,000，均低于 85% 目标。分母、逐词统计、整机失败复验与同音频门控访问计数见 `docs/verification/vq03_phase35/`，版本记录见 `docs/versioning/versions/kws-vq03-phase35-r1.md`。

## VQ03 整机 CPU 与关键词上报

2026-12-03，修订对齐的 32 位固件访问后，持续监听与有限验收固件均通过真实 CV32E40P 整机仿真。相同 PCM 得到 go/178 与 stop/321；完整计时与构建记录见[整机验证](../verification/vq03_fullsoc_cpu_r2/README.md)。

## 220 步模型与 CPU 确认固件

2026-12-03 将扩充录音训练的 220 步模型和学习静音模板成套部署为 VQ03/PQ03。NPU 按源帧输出 12 个整数分数，每十条通知 CPU，固件跨批次完成关键词确认。构建产物、PCM 唤醒比对以及按真实帧间隔驱动的 IRQ 测量见[第一阶段验收](../verification/kws_220_cpu_r1/README.md)。

2026-11-29，固件在提交 KWS 会话前配置 UART TX pad mux，RUN 中发送时才申请 UART 叶时钟。在已关闭的 PER 上执行 CPU 读、连续两次发送、CLOSING 期间发起读和从 Flash 启动后打印均已通过整机验证。见[验收报告](../versioning/versions/kws-flash-uart-wake-r1-20261129.md)。

2026-11-23：当前工作版本采用 STR1 会话 ABI 1.2（`0x00010002`）。每条 L2 记录缩为
16 B：12 个原始 signed INT8 logits，加独立 startup 位和 31 位源窗口末帧号。
默认 32 槽结果环为 512 B，CPU 每条读取四个 32 位字；会话身份由 control 与当前 mailbox
ticket 核验。新增可选 UART0 逐帧 CSV 传输。模型数值 ABI2、默认 VB31/VP31 和批量通知
语义保持；旧 STR1 1.1/32 B 固件与描述符明确拒绝。以下带日期的历史验收只证明其各自冻结源，
不证明本轮紧凑记录、UART 或新测试台已经通过整机验收。

2026-11-23：VQ02/PQ02 软件实验支持联合微调卷积参数和 40 维量化静音向量。导出器以该向量重建相同布局的 SRAM、环指针和 GAP 快照，供整数连续流回放。见 [联合微调与留出评估](../verification/kws_quiet_joint_r2_20261123/README.md)。

2026-11-22：加入 VQ01/PQ01 静音模板实验构建。音频采集及 FE 持续运行，后端在 50 个低活动帧收尾后可暂停 NN 更新，检测到活动帧后从绑定模型的只读模板恢复状态 SRAM、环指针和 GAP。真实源帧号随输出发布，休眠会形成窗口编号间隔。仅显式构建可开启该路径，生产默认仍为 VB31/VP31 连续运行。见 [实现、准确率和验收边界](../verification/kws_quiet_h51_vq01_r1_20261122/README.md)。

2026-11-22：I2S 异步 FIFO 的载荷收窄为 49 位。每个槽保存会话号低 16 位、声道 1 位和原始音频槽 32 位。完整 32 位编号继续用于 I2S 状态和 STR1 control 终态字段。见 [FIFO 标签缩宽版本记录](../versioning/versions/kws-str1-fifo49-r1-20261122.md)。

2026-11-17：合并后最终源完成Linux Questa六组真实CPU及48k门控开关对照，共9会话、705条记录；batch10/timeout/尾批/压力和WFI保持。启动sanity暴露的级联JTAG仲裁零时间循环已修复，并通过2220项参考差分。见[总结报告](../verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md)及[最终版本记录](../versioning/versions/kws-v3-soc-merge-fullsoc-r1-20261117.md)；物理CDC/STA/功耗仍未签核。

2026-11-16：当前 V3 合并 SYS-I2S、PER 根门控、外设裁剪和 SoC JTAG 诊断，保留批量十条通知等现有契约。见[合并架构](kws_soc_clock_prune_r1.md)及[本轮实际验收状态](../versioning/versions/kws-v3-soc-merge-r1-20261116.md)；历史整机 PASS 不代替新源回归。

2026-11-11：新增 [FIFO、分层CDC与整机变频验证说明](kws_fifo_cdc_evidence_r1.md)。
独立压力矩阵和真实CPU变频功能通过；静态负向测试暴露协议漏检，尚未完成CDC签核。

2026-11-10 批量通知 R1：C默认十条通知/32槽，48k同源对照IRQ由199降至20，199条原始结果一致。参见[批量契约](kws_stream_batch_irq_r1.md)及[验收与CDC未闭合项](../versioning/versions/kws-fullsoc-batch-irq-r1-20261110.md)。

2026-11-09：新增 [结果发布中断与 CPU 休眠](kws_stream_result_irq_r1.md)。NPU
成功发布 producer 后锁存 IRQ bit1，经已有 SoC IRQ16 通知 CPU；裸机 C
默认采用短 ISR、前台排空和 WFI。ABI2 数值、STR1 1.1、模型及结果环布局不变。
实施与当前验收状态见 [本轮计划](../plans/kws_stream_result_irq_r1.md)。

2026-11-09：完整CPU/SoC合成及真实48k PCM（各199条）、多会话慢消费、裸机C、AXI等待和环满错误恢复均通过。本轮生产RTL/模型不变；正常流式服务仍要求CPU及时消费，环满报错后恢复属于新会话。见 [长流与C固件验收](kws_fullsoc_longflow_acceptance_20261108.md)。

2026-11-05：版本命名和内部/外部 I2S 配置扩展见 [统一契约](kws_abi2_version_clock_contract.md)。新增修复的验收状态单独记录，旧 PASS 不代表新源码。

2026-11-02 全 SoC CPU 联调 R1：Linux Questa 保留 fpnew/FPU，完整 CPU 启动、20k PCM
连续推理和主动 STOP 用例通过。修复调试取指 guard，并明确 CPU 必须先开 I2S 时钟、
等待 ACK/support 再申请资源。协议、模型、NPU 计算架构不变。见
[本轮证据及验收边界](../versioning/versions/kws-v3-fullsoc-cpu-r1-20261102.md)。

2026-10-28 目录整理 R1：生产源码统一在 `rtl/kws/`，功能与本页数值不变。参见 [目录/构建指南](kws_rtl_layout_r1.md)。

当前契约更新至 2026-11-24。V3 默认配置为 VB31/VP31、N32/M4/R18/ACC24、STR1 ABI 1.2。
本轮的冻结验证和整机证据见 [紧凑记录与 UART 版本记录](../versioning/versions/kws-str1-compact-uart-cov-r1-20261124.md)。
2026-10-28 的 STR1 1.1 基线及当时验收见 [原 V3 版本记录](../versioning/versions/kws-v3-20261028.md)。
本文替代 V2 文档中关于默认模型、Macro 宽度和 finite 支持的描述；历史文档与标签保留。

## 1. 数据与控制路径

```mermaid
flowchart LR
  CPU[CPU / SoC 控制主口] --> MB[真实 SoC task mailbox]
  CPU --> AXIL[NPU AXI-Lite 模型装载和身份寄存器]
  MB --> CU[STR1 会话控制器]
  CU <--> RM[resource manager / I2S CLAIM 与 RELEASE]
  CU --> I2S[真实 I2S 接收器与 lifecycle]
  I2S --> FIFO[异步 FIFO / 声道和 PCM 格式适配]
  FIFO --> FE[固定 Hamming FE / 40维 A8]
  FE --> CORE[因果流式调度 / 历史状态 RAM]
  CORE <--> CIM[N32 M4 Macro 功能引脚]
  CORE <--> NFU[DW / pool / residual / RNE / ReLU]
  AXIL --> MODEL[共享权重和参数 RAM]
  MODEL --> CORE
  CORE --> WR[12个 A8 logits / 16B record]
  WR --> DMA[AXI master / 真实 SoC DMA guard]
  DMA --> L2[L2 ring 与 control]
  L2 --> CPU
  CU --> MB
```

生产顶层为 `rtl/kws/soc/abi2_kws_axi_top.sv`，内部直接实例化 `kws_npu_stream_top`。
FE 是同一 NPU wrapper 内部的流式生产者，不是另一台独立 AXI 外设。
正式 SoC manifest 选择根目录生产 RTL，并经原 `abi2_kws_pulp_adapter` 连入 SoC。
原 `abi2_kws_dual_core`、finite SPAD、descriptor 双缓冲和 finite AXI DMA 不在此构建层级。
旧模块源码留作历史回归；恢复 V2 标签才能得到原双模式产品。

## 2. 对外接口与兼容性

| 边界 | V3 合同 |
|---|---|
| CPU 配置 | 12-bit 地址 / 32-bit AXI4-Lite slave，现有模型装载 portal 保留 |
| NPU 访问 L2 | 64-bit AXI master；SoC adapter 保持其已有 native AXI 转接 |
| CU 控制 | 32-bit AXI-Lite master、任务/结果/能力/事件/abort/quiesce 旁带 |
| I2S | 真实串行接收器→slot FIFO；主机显式提供声道、S16 low/high 和时钟寄存器 |
| STR1 | ABI 1.2；128B descriptor、64B control、16B record，12个 signed A8 logits |
| 能力 | 普通 finite ready=0、普通能力 bit0=0；音频能力 bit1 保留，resource bit2 保留 |
| finite 请求 | mailbox START 拒绝；NPU finite START/地址配置写及 descriptor aperture 访问返回 SLVERR |
| 身份 | MODEL=VB31，PROGRAM=VP31；CSR 0x970=硬件 profile 2，0x974=产品 0x00030000 |
| 数值 | 继续 ABI2 W8A8 signed RNE/saturation；不将源包 Q20 输出冒充 A8 RTL golden |

Macro 端口由 `spec/hw/kws_macro_profiles.json` 生成：xin=256 bit，acc=96 bit，
global_wdata=64 bit，低有效 bwen=8 bit，global_addr=9 bit，compute_row=5 bit。
16 个 ICP、仅使用 row0；K≤32，超限在执行前拒绝。不支持多 K tile。
共享 post-op 仍为四个 ACC32 lane，权重 RAM 读取仍为 128 bit；M4 每次只产生一个四 lane packet。

`rtl/v1/cim/cim_macro_select` 等旧 A24 wrapper 未接入此生产 ABI2 层级，仍有其历史 N64 限制。
本轮验证使用 `tb/v1/models/abi2_cim_macro_model.sv`；实体 N32 Macro 的供电、测试、时序和工艺视图尚未交付。
SoC 顶层已经传递新宽度引脚，不能将行为模型通过解释成实体 Macro 签核通过。

### 2.1 紧凑记录与身份

记录按小端序存储，槽地址为 `ring_addr + (consumer & (ring_slots - 1)) * 16`。

| 字节偏移 | 内容 |
|---|---|
| `0x00` 至 `0x0B` | 12 个 signed INT8 logits，类序为 silence、unknown、down、go、left、no、off、on、right、stop、up、yes |
| `0x0C` 至 `0x0F` | 元数据字：bit31 为 startup，bit30:0 为 unsigned window_end；掩码分别为 `0x80000000`、`0x7fffffff` |

`window_end` 保留真实源特征帧号。默认 VB31 连续输出，VQ01 可因休眠形成编号间隔；不能由
记录序号重建它。startup 来自 NN 上下文状态，VQ01 模板恢复后也须直接读取该位，不能由
源帧号推导。`window_end[31]=1` 的输出包在进入结果 FIFO、发起该记录写入前报告
`ERR_PROTOCOL`，不允许截去高位后发布。在 100 源帧/s 下，31 位可表示范围约为 248.6 天；
这是按帧率计算的单会话范围，不是运行寿命实测。FE 源计数仍为 32 位，静音期也推进；主机应
在边界前 STOP、等待退休和 ACK，再开新会话并重新 warmup。

每条记录不再包含 task_seq、generation、旧 flags 保留位或固定零字。CPU 与 writer 在会话
初始化时核验 control 身份；host 每次消费还核验 live mailbox ticket、control 的 task_seq、
模型 generation 及队列距离。模型 generation 是模型发布世代，可被多个会话共用；它不是
I2S 会话号或 NN 内部恢复世代。完整 I2S 会话号仍在 control 终态字段中。
紧凑格式减少了逐槽身份检查，不能宣称与旧格式具有相同的陈旧记录检出能力。正确复用依赖旧
任务及 DMA 全部退休、完成 ACK、控制块初始化，以及发布顺序和共享内存一致性合同。

### 2.2 发布、环容量和通知

ring 槽数至少为 2 且是 2 的幂；基址继续按 32 B 对齐，槽步长为 16 B。默认 C 固件选择
32 槽，即 512 B；这与 NPU 内部 32 深、512 B 的结果 FIFO 是两个缓存。writer 不覆盖
未归还的 L2 槽：先写完整记录并等待数据 B，再发布 producer 并等待其 B，成功发布才计入
结果通知。CPU acquire 后复制四个字，完成读取后 release，再更新 consumer。两计数器保留
uint32 无符号差值语义。发现环满时先刷新 consumer，仍满则以 `ERR_RING_FULL` 终止；内部
结果 FIFO 饱和也可报告同一错误，不能仅凭错误码认定是哪一级积压。

默认 batch10 指十条记录，每条含 12 个分数，不做十帧平均或只输出每十帧中的一帧。
数量门槛、SYS 周期超时、尾批和近满压力均可触发结果 IRQ bit1；它经原 SoC IRQ16 通知 CPU。
W1C 清 pending 与归还 consumer 独立，IRQ 可合并，因此 IRQ 次数不等于结果数。短 ISR 确认
通知，前台排空 ring，随后按无丢唤醒的检查/WFI 顺序等待。详见历史
[批量通知契约](kws_stream_batch_irq_r1.md)；该页的 32 B 容量数字属于 ABI 1.1，当前布局以本页为准。

## 3. 启动到结束

```mermaid
flowchart TD
  R[复位 / 检查 ABI、产品和硬件 profile] --> B[MODEL_CLEAR + MODEL_BEGIN]
  B --> L[写8192B权重容器 / 880条参数 / 0条LUT]
  L --> P[基础发布 / 写8个SHA字 / 扩展发布]
  P --> G[读取成功状态与新 generation]
  G --> D[CPU 初始化 descriptor、control、ring / release barrier]
  D --> S[mailbox 提交 STR1 / 锁定 generation 和 sequence]
  S --> C[CLAIM I2S / 配置格式和时钟 / 开始监听]
  C --> F[每160 samples形成一帧 / 持续更新因果状态]
  F --> Q{输入帧编号≥100?}
  Q -- 否 --> F
  Q -- 是 --> O[输出logits / 写record / 等待B / 发布producer]
  O --> U[CPU acquire后消费 / 更新consumer]
  U --> F
  F --> T[STOP或sample_limit / ABORT / quiesce / CPU reclaim]
  T --> E[停止接收 / 按协议排空已提出AXI请求和流水线]
  E --> X[发布终态 / RELEASE或完成reclaim / 资源与DMA空闲]
  X --> M[mailbox终态和IRQ / CPU ACK]
  M --> D
```

sample_limit=0 表示持续运行，直到主机停止或错误。CPU 必须及时消费 ring；ring 满按现有合同终止，
不覆盖尚未消费的记录。STOP 丢弃不完整尾帧，不做 finite utterance 补零 flush。
ABORT/quiesce/reclaim 不允许撤销已经提出的 AXI VALID，也不能用超时伪造事务排空或资源移交。
control 最终写失败时不能相信部分写入的计数；主机驱动以 mailbox 状态判断 control 是否可信。

模型 SHA 为主机声明值加完整装载覆盖检查，硬件未计算 RAM 摘要；主机必须先认证加载文件。
880 条参数包含编译对齐记录；未使用的参数容量和 LUT backing RAM 仍保留，不计为已删除。

## 4. 容量、计算和延迟口径

| 逻辑 RAM 组 | 字节 |
|---|---:|
| 权重 8192 + 参数 32768 + LUT backing 3072 | 44032 |
| DW cache 816 + CIM cache 128 | 944 |
| 因果历史/state | 9676 |
| 固定 FE PCM/FFT/Mel | 6464 |
| I2S FIFO 3136 + result FIFO 512 | 3648 |
| 合计 | **64764** |

本表为默认 VB31 构建的声明数组账本，VQ01 可选门控缓存另计。相对历史 V2 的 140252 B，
按此口径减少 75488 B（约 53.8%）。这是声明的 RAM 数组容量，排除外部 CIM 阵列、SoC L2、
CPU/cache、ROM、普通控制寄存器，以及物理 SRAM/BRAM padding/ECC。另有9073 bit装载覆盖状态，
其中零 LUT 的占位 bit 可被综合优化，不能把逻辑账本当作物理面积。
外部每会话至少需 `128 + 64 + 16 * ring_slots` 字节；默认 32 槽为 704 B，
不含 CPU 状态、可选 UART DMA 缓冲或测试 fixture，不需整段 PCM 的 L2 暂存。
记录数据为两个 64 位 AXI beat，producer 单独发布仍为一个 beat；容量和数据载荷的减少不等于
总线总流量、综合面积或功耗已经按相同比例下降。

沿用同一默认 VB31 模型的既有计算账本：每稳态帧21840卷积MAC（旧模型24956），19个CIM算子，最大K32、首层K25。
在N32/M4上稳态每帧1072次program、271次compute、8576B有效编程payload。
100帧/s下编程payload为857600 B/s；另需计算输入、参数、状态与控制访问，不能称为总带宽。
实际握手/周期统计见版本证据。

16kHz、hop160意味着稳定输出约10ms一组。第一组对应n=100，仍含启动上下文；
完整116帧卷积历史与101帧池化窗口最早在n=216齐全。固定FE有右侧采样依赖，网络因果不等于FE零前视。
既有 N32/M4 默认 VB31 功能仿真记录的 feature 到帧提交最大值为 56530 周期，
按25MHz换算2.2612ms；采样等待、FE与L2发布另算。这不是本轮 ABI 1.2 重新测得的整机延迟上限。
时钟25MHz是仿真配置，用户尚未确定板级时钟，不能当作目标平台约束。

## 5. 构建选择与后续边界

默认不加额外 define 即选择 VB31、N32/M4。CAF1 数值对照需同时选择
`KWS_STREAM_PROFILE_CAF1` 与匹配 CAF1 ROM/资产；C 驱动相应使用 `KWS_MODEL_CAF1`。
N64 对照使用 `KWS_MACRO_PROFILE_N64_M8`，不能同时定义两种 Macro profile。
切换硬件 profile 是重新构建，运行时 CPU 不能靠写寄存器改变实体 Macro 宽度。

记录压缩与 UART 不改变默认 VB31 连续推理频率。VQ01 的静音暂停与恢复仍需显式选择，
其稀疏输出不能按 VB31 的连续帧序号验收。默认模型减负通过真实 Cin/Cout 循环和零 LUT 路径获得；
RAM 在有效请求时读写，计算空闲时不发 Macro 请求。N32 比 N64 计算批次更多，
模型更小不代表最终组合一定更快，更不能直接保证某个 mW 降幅。

后续实体 Macro、平台 I2S 时钟/位格式、目标平台BSP/启动、布局布线与物理功耗仍需平台信息；
既有完整 SoC 的 `fpnew`/XSim 2021.1 展开问题单独保留，历史 Questa CPU 证据不等于该工具限制已消失。
子系统联调通过不代表本轮整芯片启动通过。

## 6. 可选 UART 逐帧传输

`sw/fullsoc/str1_uart_csv.c` 提供 UART0 TX、uDMA、标称 115200 baud/8N1 的 CSV 传输。
每个会话先发 `BEGIN,<task_seq>,<generation>` 和完整类序列头，再逐条发送
`frame,startup,<12个有符号十进制分数>`，均以 CRLF 结束。预热、silence 和 unknown 记录保留；
原始分数不是概率，也没有平滑、阈值、去抖或去重。UART 是 L2 记录的附加传输，不改变结果环 ABI。

CPU 先把四个字复制到私有存储、release 并归还环槽，再排队格式化和发送；UART 入口仅复制，
后续 poll 才提出 DMA。默认 UART 队列为 16 个 80 B 槽，共 1280 B 的独立 L2 缓冲，
不能与 NPU descriptor/control/ring 或 fixture 重叠。在途 DMA 缓冲保持到取数退休；完成时还须
等 FIFO、CDC、移位器和 guard 全部空闲。不得仅以 TX SIZE=0 判断最后一字节已经发完。

初始化在任务 START/资源 OFFER 和全局 pad mux 锁定之前进行，UART resource0 保持 CPU 所有。
驱动按实际 PER 频率计算分频和误差，当前验收固件声明的 PER 配置为 12.288 MHz，不能作为
板级实测值。ACTIVE 期间保持 UART CG0，因而 PER 根需保持开启；finish 排空后才关闭叶时钟并
等待 CG VALUE/ACK 同时清零。行长上限 74 B；按 100 行/s 和标称 8N1 估算为 7400 B/s，
是串口容量规划值，不是本轮实测吞吐。实际逐字节、顺序、行数、最后字节退休及门控结果须由
UART TX pad 采样和匹配源/模型/golden 的整机回归给出。通用使用约束见
[主机软件指南](../../sw/STR1_HOST_GUIDE.md)。
