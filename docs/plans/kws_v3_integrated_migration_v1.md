# KWS V3 统一计划：STR1-only、N32/M4 Macro 与轻量 BN/ReLU 模型

日期：2026-10-28。状态：**G0—G6 数字实施、准确率、48k子系统联调与活动量验收完成；物理/平台门禁保留。**

完成情况见 [V3 交付记录](../versioning/versions/kws-v3-20261028.md) 与
[V3 架构及运行流程](../architecture/kws_v3_str1_architecture.md)。实体Macro/功耗、板级时钟、CPU启动
和原fpnew导致的完整SoC展开问题在 2026-10-28 交付时未完成，不在当时数字子系统PASS之内。远端发布以回执为准。

2026-11-02 追加：Linux Questa 保留 fpnew/FPU 的完整 CPU/SoC 编译展开和流式功能
验收通过：20k PCM/24 records、持续监听由 CPU STOP 后最终9 records，均核对
golden、排空、资源释放与 ACK。修复及限制见 [CPU 联调 R1](../versioning/versions/kws-v3-fullsoc-cpu-r1-20261102.md)。
板级/实体 Macro/物理签核，以及完整芯片越过全部历史 warmup 的长流验收仍需后续推进。

实施证据：[G0/G1 模型版本](../versioning/versions/kws-v3-model-g1-20261028.md)。用户选定 v0.01 数据和
0.5 个百分点门槛；测试集实测下降 0.162285 个百分点。以下原计划中的“尚未/待实现”描述为制定时状态，
阶段完成以新版本记录和真实测试报告为准；不以本计划存在视作完成。

本计划合并 [STR1-only 计划](kws_v3_str1_only_plan.md)、[Macro 改配计划](kws_macro_n32_m4_migration_v1.md)
和用户提供的 `model/hamming_qat_integer_with_source_1021/`。旧计划保留细节和历史范围；发生阶段顺序冲突时，
后续 V3 以本计划为总入口。原制定轮只完成来源审计；用户现已授权代码修改、验收和远端 V3 发布。

## 1. 最终目标

正式 V3 使用 **STR1 持续 I2S 监听 + N32/M4/R18/ACC24 Macro + 新的全因果 BN/ReLU 881616 模型**。
沿用 FE→流式状态→CIM/NFU→后处理→L2 ring 架构，不为新模型另建一套专用计算阵列，不引入 Q20 大缓存。

“不改 NPU 架构以适配模型”的落实方式是：优先通过模型导出、BN 折叠、现有量化契约、descriptor/ROM、
参数与模型身份适配完成模型迁移；必要的参数化、模型准入和零 LUT 支持是控制/工具改动。
STR1-only 的 finite 裁剪和 N32/M4 引脚变化仍按用户要求实施，并分别验收，不能因此承诺全部 RTL 零改动。

功能底线：16 kHz PCM、每 160 samples 一帧、持续约 100 组 logits/s；保留模型加载与 generation、
I2S 所有权、STOP/sample_limit、ABORT、quiesce、CPU RECLAIM、背压、错误隔离和重启。
ring 满仍按现有合同停止；持续监听是在系统正常供电、DMA 可服务、CPU 及时消费条件下的持续服务。
不默认加入 VAD、降低采样率、跳帧、稀疏跳零、输出降频、多 K tile 或 Macro 多行驻留。

## 2. 新模型实际是什么

依据：交付包 README、network.json、整数执行器、构造源码、QAT 配置和包内 SHA。
本轮实跑包校验：37 文件 SHA 通过，8 条 golden 逐位相等，运行时整数算子审计通过；独立 QAT 加载也通过。
完整 4890 条准确率是包内历史报告，本轮未重跑。源码包当前未跟踪，见第 10 节归档门禁。

| 项目 | V2 CAF1 | 新候选 |
|---|---|---|
| 主干 stage channels | 8/12/16/20 | 8/8/16/16；head 仍 16，分类前仍 32 |
| 训练参数量 | 9,232 | 6,380，减少约 30.9% |
| 卷积权重元素，不含对齐/系数 | 6,804 | 5,536，减少约 18.6% |
| 神经网络时间卷积 | 全因果 | 14 个因果卷积；完整图共 44 个卷积 |
| 归一化与激活 | 含 SSN、SiLU | 30 个 BN、18 个显式 ReLU、0 SSN、0 SiLU；另有残差末端 ReLU |
| dense 路由 | 19 个 CIM 算子 | 19 个 CIM 算子，最大 K32、首层 K25 |
| 软件参考中间值 | 已部署 ABI2 A8 边界 | INT8 卷积操作数、Q20/INT64 中间计算 |
| 输出 | 12 个 INT8 logits，STR1 record 32 B | 独立参考为 12 个 INT32 Q20 logits |

包内报告：整数参考 4627/4890 = 94.621677%；QAT Q/DQ 为 94.539877%；预测相同 4882/4890。
这不是整数参考与 QAT 逐位等价，也不是该模型在本 NPU 上的准确率。旧 CAF1 的既有测试集合不同，
不能将旧准确率和 94.62% 直接相减作为模型退化结论。

还有一个易误判的存储项：`tensors.npz` 中保留了未使用的 `silu_lut`（65537 个 INT64，524296 B）。
实际执行图没有 SiLU；ABI2 导出应省掉这张软件通用表，不能把它装入硬件，亦不能把它算作运行必需参数。
源包及其 SHA 保持原样，清理发生在新部署资产生成阶段。

## 3. 模型接入必须跨过的四个门槛

### 3.1 现有算子可以承载，但编译器目前绑定旧图

保留 CONV/PW/FC→CIM、DW→NFU、pool/residual→现有数字路径；ReLU 已有硬件支持。
BN 推理可做卷积权重/偏置折叠后重新量化，优先利用现有 AFFINE_OC 后处理；负 BN 增益通过折叠权重符号
等方式处理，不能直接填入要求非负的 affine multiplier。浮点数学可折叠不代表整数多轮舍入可无损合并。

实际需要修改的工具限制包括：

- `tools/lower_kws_w8a8.py` 对 12 个 ssn_conv2d、12 个 LUT 等旧图模式的假设；
- `tools/compile_kws_w8a8.py` 的固定 SiLU 融合数 12、SSN 参数组织及固定拓扑校验；
- `tools/compile_kws_stream_schedule.py` 对 1700 parameter records、3072 LUT bytes 和固定节点信息的要求；
- `rtl/v1/soc/kws_soc_identity_csr.sv` 固定 CAF1 SHA、1700 条参数覆盖、3072 字节 LUT 覆盖；
- host、runner、fixture 的 CAF1 默认路径与身份检查。

这些应改为**受支持模型 profile 的明确契约**，不简单删除断言使任意图进入硬件。
优先保持 69 个逻辑 descriptor 的熟悉调度骨架：将 SSN 融合 DW 改为 BN 折叠 DW、SiLU 换 ReLU。
实际节点数、量化边界和 buffer 分配以导出图验证为准，不能提前假定必然还是原 69 条原字节。
生成新参数、image/manifest、schedule 和 fixture；不能只替换旧权重文件。

### 3.2 保留现有硬件数值，重新建立部署参考

源整数参考使用 [-127,127]、Q20/INT64、多次 RNE 和最终 INT32；ABI2 有自己的 A8 饱和范围、
ACC24→ACC32、bias/affine、池化除法、残差尺度对齐与舍入顺序。二者不能逐条拷贝参数并宣称 bit-exact。

推荐链路：冻结 QAT checkpoint 和 scales → 审计 BN/量化边界 → 生成适配现有 ABI2 的新部署图 →
必要时用固定硬件 FE 的训练划分数据重新校准 → 逐层 ABI2 整数参考 → packed image 独立参考 → RTL。
维持当前 NPU 数据位宽和算子架构。源 Q20 模型用于来源/精度比较，部署后的 ABI2 参考才是 RTL 逐位 oracle。
同模型切 Macro 或删 finite 必须 bit-exact；新模型不要求与旧 CAF1 logits 相等。

默认继续发布 12 个 A8 logits 和 32 B STR1 record，使用统一输出 scale，并测量饱和、top-1 与量化并列。
若任务未来需要完整 Q20 logits 或跨模型比较 confidence，则是输出契约变更，另行决定，不能偷偷扩大 record。

### 3.3 Hamming 同名不证明 PCM 前端相同

新源模型前端：periodic Hamming480、FFT512、hop160、40 Mel、center=True/reflect、自然 log、
输入 scale=0.10878354921115665。包内明确写明未验证硬件对齐。
当前 FE 具有固定窗口系数、FFT/Mel/log 近似、量化 scale 和连续流边界；本轮默认保留现有 FE 硬件。

必须核对：窗口原字节、480 在 512 中的位置、中心帧右侧数据依赖、起始反射、连续流尾部策略、
FFT scaling/舍入、Mel 系数、epsilon/log 近似、特征量化和模型输入 scale。直接把同为 INT8 的 FE 输出
交给新模型并不保证数值含义相同。优先将新模型输入尺度适配到现有 FE，必要时重新校准；
只有原方案无法满足准确率时才评估显式重标定或少量微调，冻结为新候选并按验证集选择。

神经网络因果不等于音频前端零前视。当前模型按图推导 lookback=116 帧、101 帧池化，完整窗口上下文
最早是输入帧 n=216（0-based）；首输出 n=100 仍带 startup 语义。更少通道不会自动缩短这些时间跨度。
固定片段 101 帧 golden 只能验证起始条件；连续第 2 个窗口不能靠“每次重置网络运行 101 帧”充当精确 oracle。

### 3.4 数据与准确率合同

8 条特征 golden 足以做首次数值检查，不足以决定模型可交付。4890 条官方 GSC v2 音频和其固定索引不在包内。
已知用户提供 GSC v0.01 目录可做校准/PCM 功能与域差异实验；不能冒充包内 4890 条测试集。
实施先盘点可恢复 WAV/index，按 train 校准、validation 选型、冻结后 test 的顺序；无对应数据时准确率门禁保持未完成。

建议评审门槛：在同一固定 FE、同一索引上，部署整数与新模型浮点参考总体准确率差不超过 0.5 个百分点，
另报告每类召回、silence/unknown、饱和与并列；该阈值是待确认的产品建议，不是用户已批准值。
若无业务精度阈值，先给出成对结果和可复核差异，不能自行宣布质量达标。

## 4. Macro 与流式裁剪如何合并

遵守 Macro 专项方案的全部接口与握手细节：N32/M4/R18、row0、ACC24，公共四 lane ACC32 不变；
模型读取口保持 128 bit，局部权重缓存 512→128 B；K≤32 在导出、preflight、engine 三处检查。
重点覆盖 K25 非对齐权重、K32/ICP15、M4 不再发 HI 包、有效 OC/last/计数、低有效写 mask、row0 重写一致性。
不引入多 K tile、数字 dense fallback、编程计算重叠或跨列驻留。

外部 CPU/AXI/I2S 软件服务语义沿用；Macro 物理接口按专项计划收窄：xin512→256、acc192→96、
wdata128→64、bwen16→8、global addr10→9。这必须贯穿真实 adapter、SoC 外层和行为/实体 wrapper，
不是只改 engine 的两个常量。硬件 profile 与模型 profile 独立生成、独立可查询。

STR1 裁剪移除 finite ACT/F1、descriptor 双 bank、普通 4040/16 DMA 和控制路径；保留流式 ROM/preflight、
model store、state store、FE、CIM/NFU、ring 和资源管理。finite 请求明确拒绝，不能接受后挂起。
旧有限窗在独立基线回归；新产品层级不保留这套 RAM 以换取“兼容”。

模型支持默认采用**构建时选择受支持 ROM/profile，运行时装载匹配镜像**。新模型成为最终 V3 默认，CAF1
作为显式对照构建。禁止把不匹配的 image/ROM/FE scale 当作动态可换模型；首版不要求实现任意模型运行时切换。
模型 publication 的 LUT used=0 应合法、覆盖检查只要求本 profile 的有效内容；必要的全容量零填充仍按现有
镜像 ABI 处理。无 LUT 访问和删除物理 LUT RAM 是两件事。

## 5. 有依据的资源与事务预算

### 5.1 存储

| 配置 | 声明 RAM 数组预算 |
|---|---:|
| 已实现 V2，CAF1，N64/M8 | 140252 B |
| 仅移除 finite | 67548 B |
| 再将 CIM 缓存 512→128 B | **67164 B** |
| 新模型重新分配 state / 缩小常量 RAM | 待导出/布局/综合确认，不能现在给定最终数 |

67164 B 是保持 CAF1 原容量上限的保守组合预算，比 V2 少 73088 B（约 52.11%）。新模型的逻辑历史
按卷积形状推导为 2112 个 A8 元素，原 CAF1 为 2480；这只含卷积历史，**不含当前 workspace、C4 对齐、
GAP 窗口、FE/FIFO、参数与权重**。分类前仍是 32 通道，101×32 的 GAP 历史不能按主干通道比例删除。
源包提及的旧 2248 B 状态口径不作为本 NPU 容量。本计划数字来自当前图逐项审计。

首版保留模型 bank 的既有容量与 128 bit 参数格式，先减少实际访问和有效数据量；不把 6380 参数写成 6380 B
全部部署存储。后续可按生成后的容量单独缩 RAM 深度、裁 LUT，分别验收，不能先修改 ABI 容量常数制造节省。
以上均不含 Macro、ROM、普通寄存器、SoC L2/cache、ECC/物理颗粒度；Macro 自身存储为 9216→2304 B，单独列账。

### 5.2 每帧名义执行量

以稳态一特征列、一次池化后的 FC 输出为口径，旧图从 CAF1 ROM 解码，新图从 network.json/权重形状推导。
不含 FE、归一化/后处理算术、等待/重试、控制/DMA；不是 RTL 周期或功耗测量。

| 模型 / Macro | 卷积 MAC/帧 | OC组/帧 | global写/帧 | 编程 payload B/帧 | compute请求/帧 |
|---|---:|---:|---:|---:|---:|
| CAF1 / N64M8 | 24956 | 42 | 1344 | 21504 | 167 |
| CAF1 / N32M4 | 24956 | 75 | 1200 | 9600 | 302 |
| 新模型 / N64M8 | 21840 | 34 | 1088 | 17408 | 136 |
| 新模型 / N32M4 | 21840 | 67 | 1072 | 8576 | 271 |

公式：groups=Σceil(Cout/M)，programs=groups×N/2，payload=groups×N×M，
computes=Σceil(Cout/M)×Hout。按 100 帧/s，新组合编程有效数据约 857600 B/s；不等于总内部带宽。

同 Macro 下新模型卷积 MAC 少约 12.49%，N32M4 下 compute 请求比旧模型少约 10.26%。
但最终新组合比旧 V2 的 compute 请求多约 62.28%，编程 payload 少约 60.12%。
M4 吞吐损失与模型减负同时存在，不能直接宣称更快或给出固定节电百分比。

Macro 专项引用 PDF 的面积模型 1840037→475503 µm²，仅用于候选面积依据；非整 NPU 面积、非功耗值，
亦不是当前新模型负载的 RTL 性能。不要将 74.2% Macro 面积降幅解释为 74.2% 系统功耗下降。

## 6. 让小模型产生实际运行收益

优先实现三个可观测机制，保持算术结果和 STR1 生命周期：

1. descriptor 的真实 Cin/Cout 驱动循环边界，只计算新模型实际通道；不能把新图填回旧通道数白算零。
   N 尾部及 M 尾 lane 按 Macro 合同补零，其开销照实计数；不假设硬件自动支持稀疏跳零。
2. BN 折叠和 ReLU 路径不访问 SiLU LUT，不读取 SSN 五组参数；统计实际 parameter/LUT read handshake。
   主干 channels 对齐 8 有助于 M4/M8 分组，FC12 仍需要明确尾组处理。
3. 无有效请求时关闭不必要的 RAM read/write enable、operand/register 更新，避免 idle 期间持续切换。
   先采用现有 valid/enable 与操作数保持；FPGA 用 CE，ASIC clock gating 要使用合法 ICG、扫描/复位/CDC
   合同，不能手工 AND 时钟。I2S 接收、CDC、事务排空与计数不因计算核 idle 而被停掉。

物理容量保持不变时，静态漏电不一定下降；减少运算首先带来活动减少/更长 idle 的机会。
因此 V3 验收需要将“模型量更少”“实际事务更少”“活动估计降低”“物理功耗降低”分别记录。

功耗/性能实验固定 PCM、时钟电压、输出频率、精度策略、backpressure seed、Macro 模型/延迟与工具设置。
采集 FE、CIM、NFU、post-op、RAM、DMA 分模块 busy/请求/字节/idle、FIFO 峰值、deadline miss、
首输出及间隔、可用的 VCD/SAIF 活动。静音和包含关键词的连续音频分别比较，不能只在更短执行区间比较总翻转。

先在同 N32M4、同 STR1-only RTL 下比较 CAF1 与新模型，证明模型本身减负；再比较 V2 与最终 V3。
最终指标采用能量/输出帧和平均持续监听功率：E_frame=同一完整时间区间能量/有效输出帧数，
P_avg=区间能量/时长，冷启动与稳态分开。无 Liberty/Macro 能耗模型时只能发布活动和事务代理指标，
不能报告真实 mW 或保证节电百分比；有物理条件后以超过测量/工具不确定度的净降低作为节能完成门槛。

## 7. 分阶段实施顺序与门禁

原则：同一轮只引入一个主要变量；每阶段分别 commit/evidence，再组合，保留失败。默认最终选择 N32M4；
若实时性不达标，先给出瓶颈数据再决定优化或 N32M8，不擅自丢帧、改输出节奏。

| 阶段 | 实施内容 | 退出条件 |
|---|---|---|
| G0 来源冻结 | V2 tag 恢复；新模型原包与源码/证据原字节归档；盘点 WAV/index；定义模型/硬件 profile 和质量口径 | 模型、FE、工具、ROM 来源可追溯；将未具备的数据/物理条件列成独立门禁 |
| G1 新模型软件部署 | 保持 V2/N64；BN折叠与 A8 适配、ReLU lowering、profile化检查、零LUT、导出新 image/ROM/fixtures | 独立 ABI2 图参考与 packed 参考逐层一致；数值溢出/尺度证明；准确率报告，不沿用 Q20 golden 直接比较 RTL |
| G2 新模型上原硬件 | 在 N64/M8 对照构建补模型身份/覆盖检查，替换受控 ROM/参数，保持原计算 fabric | feature RTL 与新 ABI2 golden逐位相同，固定FE PCM对齐；新旧各自正确，来源和吞吐可测 |
| G3 Macro改配 | 在可对照实现上按专项方案做统一 profile、M4 packet、缓存、引脚、SoC和模型准入 | CAF1和新模型分别与N64 bit-exact；边界/取消通过，N32实时性有新证据；finite仍可作诊断回归 |
| G4 STR1-only裁剪 | 删除有限窗RAM/控制；更新mailbox能力、正式filelist、驱动；保留资源回收与错误协议 | 同模型同Macro在裁剪前后逐位一致；finite明确拒绝；容量/实际层级达标，无死锁或跨会话污染 |
| G5 执行活动优化 | 审计实际通道循环、无LUT/SSN访问、RAM使能和idle切换；必要时加入保持/CE | 活动计数可复核，数值和停机不变；同平台对照呈现模型收益；容量进一步优化另列子步骤 |
| G6 联合验收与交付 | 长流、背压/错误/启动竞争、恢复、质量与功耗对照；全SoC工具障碍分开处理 | 证据、接口/流程图、容量/时序/功耗口径完整；独立恢复通过；未完成门禁明确，不提前打完成标签 |

G1 与 G3 的准备工作可以独立推进，但两者组合前必须各自有对照结果；不要求为最终产品永久维护 finite。
即使 G1 保持原 69 个 descriptor，也必须生成新模型/程序 ID、参数与 schedule SHA，不能冒用 CAF1/CFP1。

## 8. 最小验收矩阵

- 图/数值：44 conv 的 shape、19 dense 的 K、BN负增益/偏置、ReLU、RNE ties、[-128,127]边界、残差尺度、
  池化除法、FC输出scale；不同原始图的QAT与ABI2精度分别评估。
- Macro：K1/25/31/32及>32拒绝，Cout尾组、FC12、四 lane packet、K25跨行、row0重写、响应背压与取消。
- 持续流：至少48000PCM且覆盖多次ring回绕，n≥216后继续检查；多session无旧state/generation泄漏。
  独立参考与RTL共享输入、不能共享所有中间错误；未来特征扰动不改变过去输出。
- 启停：STOP/sample_limit/ABORT/quiesce/CPU RECLAIM、监听/计算/CLAIM/RELEASE竞争；
  已提出AXI VALID保持，最后B失败不信任control。启动写遇freeze可安全隔离的旧边界保留记录。
- 实时：25MHz/16kHz每帧250000周期平均预算；处理采样间隔1562.5周期，deadline miss=0、无持续积压、
  不掉有效结果。报告feature到logits及ring发布延迟，而非只报理论MAC数。
- 资源/功耗：层级与RAM账本一致；对照至少CAF1/N64、CAF1/N32、新模型/N64、新模型/N32，
  裁剪前后另外对照；声明proxy与物理结果的边界，不把闲置但保留的RAM计作已删除。
- 系统：正式清单选择唯一新核、profile一致；全SoC `fpnew`/XSim问题仍可能阻挡完整展开，
  子系统通过不代表CPU boot/整芯片通过。实体Macro与平台时钟未知项不阻塞数字功能实施，但阻塞物理签核。

## 9. 需要修改的文件群

| 文件群 | 主要工作 |
|---|---|
| 新增模型导出/审计入口、`tools/calibrate_kws_fixed_fe.py`相关适配 | 读取新checkpoint、BN折叠、保留固定FE、部署量化、层级oracle与来源清单 |
| `tools/lower_kws_w8a8.py`、`compile_kws_w8a8.py`、`compile_kws_stream_schedule.py` | 把CAF1特例变为受支持模型约束，支持新BN/ReLU图、生成布局与ROM |
| `spec/hw/`及`generated/hw/`建议新增文件 | Macro profile统一生成；见专项方案，不手写重复常量 |
| `spec/soc/kws_stream_soc_v1.json`、identity CSR、host/绑定 | 分离产品版本、硬件profile、模型身份、数值ABI和STR1协议；零LUT及新有效长度覆盖 |
| `rtl/v1/abi2/{abi2_cim_dense_engine,abi2_execute_fabric,abi2_program_preflight}.sv` | N/M传播、M4包、K准入；数学位宽与退休合同不变 |
| `rtl/v1/soc/`、`rtl/v1/stream/`及实际SoC adapter/外层 | 纯流核、接口宽度、正确ROM选择、删除finite依赖、低活动使能 |
| `tb/v1/{abi2*,stream,soc}`、Macro模型与各runner | 参考分离、profile矩阵、事务/活动统计、PCM和错误场景 |
| `tools/str1_ram_ledger.py`、SoC filelist生成/审计 | 实际层级和模型分配驱动容量，纳入新profile依赖，避免混编旧快照 |

具体Macro信号和文件列表复用专项计划；本计划不覆盖其R18地址、包计数、低有效mask等细则。

## 10. 版本管理、文档和真正需要决策的节点

- V2 source/release tags 及历史归档全部保持不可变；V3从源布局V2锚点结合本计划文档提交新建开发分支。
- 产品版本V3、Macro profile、模型ID/程序ID、数值ABI、STR1协议分别记录。首版不随意升级STR1 major。
- 建议阶段标签前缀 `kws-v3-g1-model-*`、`kws-v3-g3-n32m4-*`、`kws-v3-g4-str1-*`，仅在相应门禁完成后创建；
  计划文档不能创建表示实现完成的标签。正式发布仍按 NebulaCore target映射，须取得当次推送授权。
- 本轮记录模型原包内37项SHA、manifest/checkpoint身份和可重跑审计工具；不将用户未跟踪模型目录整包加入
  当前文档提交。实施G0必须将所需源包、checkpoint、golden和许可证保存到新受控归档，不能仅依赖本机路径。
- 各阶段更新CHANGELOG、版本记录、架构/启停图、ABI/能力矩阵、容量/活动/性能表、数据划分/准确率及恢复说明。
  报告保存命令、工具版本、实际源/模型/ROM/fixture哈希与失败日志；原8条Q20 golden和新ABI2 golden分别保存。
- 当前计划足以开始后续实施规划；实际开始RTL仍需用户授权。执行中只有质量阈值/精度取舍、缺失评估数据、
  改动输出协议、N32M4不能达实时需改变选型、改变硬件FE或购置工具等需要进一步决策。
  不因暂缺实体Macro就停止能做的数字适配，也不将未证明的真实节电写成完成。

## 11. 本次审计证据

- [图与CAF1对照审计](../versioning/evidence/kws-v3-integrated-plan-20261028/model-and-baseline-audit.json)：
  包内SHA、每卷积shape/K/MAC、历史跨度及四组合名义事务。
- 可重跑工具：`python -B tools/audit_kws_v3_candidate.py --output build/<new-run>/model-audit.json`。
- `verify_package.py`：PASS，37 files，8 samples，golden_bit_exact=true，integer_calls=5319。
- `load_model.py`：PASS，6380 parameters，14 causal convolutions，ReLU/BN，logits shape [8,12]。
- 未执行：ABI2新模型导出、重新校准/训练、完整准确率、新RTL仿真/综合/STA、功耗测量。

上述审计支持“模型可以作为兼容适配候选且有减负机会”，不证明它已经可直接在现有ROM下运行。
