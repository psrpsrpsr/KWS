# KWS V3：STR1 持续监听架构与集成契约

2026-11-22：加入 VQ01/PQ01 静音模板实验构建。音频采集及 FE 持续运行，后端在 50 个低活动帧收尾后可暂停 NN 更新，检测到活动帧后从绑定模型的只读模板恢复状态 SRAM、环指针和 GAP。真实源帧号随输出发布，休眠会形成窗口编号间隔。仅显式构建可开启该路径，生产默认仍为 VB31/VP31 连续运行。见 [实现、准确率和验收边界](../verification/kws_quiet_h51_vq01_r1_20261122/README.md)。

2026-11-22：I2S 异步 FIFO 的载荷收窄为 49 位。每个槽保存会话号低 16 位、声道 1 位和原始音频槽 32 位。完整 32 位编号继续用于 I2S 状态和 STR1 结束记录。见 [FIFO 标签缩宽版本记录](../versioning/versions/kws-str1-fifo49-r1-20261122.md)。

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

日期：2026-10-28。V3 默认配置为 VB31/VP31、N32/M4/R18/ACC24、STR1 ABI 1.1。
实际验收和未完成项以 [V3 版本记录](../versioning/versions/kws-v3-20261028.md) 为准。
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
  CORE --> WR[12个 A8 logits / 32B record]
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
| STR1 | 128B descriptor、64B control、32B record，12个 signed A8 logits |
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
| I2S FIFO 3136 + result FIFO 1024 | 4160 |
| 合计 | **65276** |

相对 V2 140252 B，减少74976 B（53.5%）。这是声明的 RAM 数组容量，排除外部 CIM 阵列、SoC L2、
CPU/cache、ROM、普通控制寄存器，以及物理 SRAM/BRAM padding/ECC。另有9073 bit装载覆盖状态，
其中零 LUT 的占位 bit 可被综合优化，不能把逻辑账本当作物理面积。
外部每会话至少需128+64+32×ring_slots字节，不需整段 PCM 的 L2 暂存。

新模型每稳态帧21840卷积MAC（旧模型24956），19个CIM算子，最大K32、首层K25。
在N32/M4上稳态每帧1072次program、271次compute、8576B有效编程payload。
100帧/s下编程payload为857600 B/s；另需计算输入、参数、状态与控制访问，不能称为总带宽。
实际握手/周期统计见版本证据。

16kHz、hop160意味着稳定输出约10ms一组。第一组对应n=100，仍含启动上下文；
完整116帧卷积历史与101帧池化窗口最早在n=216齐全。固定FE有右侧采样依赖，网络因果不等于FE零前视。
N32/M4新模型feature到帧提交最大56530周期，按25MHz换算2.2612ms；采样等待、FE与L2发布另算。
时钟25MHz是仿真配置，用户尚未确定板级时钟，不能当作目标平台约束。

## 5. 构建选择与后续边界

默认不加额外 define 即选择 VB31、N32/M4。CAF1 数值对照需同时选择
`KWS_STREAM_PROFILE_CAF1` 与匹配 CAF1 ROM/资产；C 驱动相应使用 `KWS_MODEL_CAF1`。
N64 对照使用 `KWS_MACRO_PROFILE_N64_M8`，不能同时定义两种 Macro profile。
切换硬件 profile 是重新构建，运行时 CPU 不能靠写寄存器改变实体 Macro 宽度。

本轮不引入 VAD、跳帧或改变输出频率。模型减负通过真实 Cin/Cout 循环和零 LUT 路径获得；
RAM 在有效请求时读写，计算空闲时不发 Macro 请求。N32 比 N64 计算批次更多，
模型更小不代表最终组合一定更快，更不能直接保证某个 mW 降幅。

后续实体 Macro、平台 I2S 时钟/位格式、目标平台BSP/启动、布局布线与物理功耗仍需平台信息；
完整 SoC 的 `fpnew`/XSim 2021.1 展开问题单独保留。子系统联调通过不代表整芯片启动通过。
