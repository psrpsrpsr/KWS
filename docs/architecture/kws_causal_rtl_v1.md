# KWS 因果 RTL v1 实现与使用

本文件描述根仓库 `rtl/` 的因果执行扩展。原非因果模型、ROM 和历史 release
继续保留。v0.1保存初始characterization模型，v0.2按用户选择保留现有FE、
用GSC v0.01训练划分重新校准。硬件整数模型的准确率已独立测量，不沿用源Q20成绩。
两套资产与各自验收状态见[v0.1记录](../versioning/versions/kws-causal-characterization-v0.1-20261020.md)
和[固定FE v0.2记录](../versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)。

2026-10-28 补充 [N32/M4/R18 Macro 改配方案](../plans/kws_macro_n32_m4_migration_v1.md)。
状态仅为规划：当前生产 RTL 仍为 N64/M8/R18，本文已有资源/时延不能作为改配后的证据。

## 1. 改变的计算语义

2026-10-23 新增 [SoC NPU wrapper](kws_soc_npu_v1.md)：有限窗/流式共享执行层、
模型发布、I2S CDC、资源生命周期和 L2 ring。2026-10-24 进一步升级实际 SoC mailbox、
adapter、资源控制、I2S 和正式清单，见[STR1 ABI 1.1 架构](kws_soc_str1_v1_1.md)。
协议子系统联调与完整 CPU 启动分别验收，当前用户要求聚焦前者。

时间轴 W 的卷积改为只读当前帧及历史帧：

```text
input_w = output_w + kernel_w * dilation_w - (kernel_width - 1) * dilation_w
```

因此 Kw=3、dilation=1 读取 `[t-2,t-1,t]`；Kw=5 读取 `[t-4,t-3,t-2,t-1,t]`。
负时间位置补零，频率轴 H 的 SAME/VALID 行为保持由原 pad_mode 决定。
14 个时间卷积使用这一语义；通道数、SSN、SiLU、残差和 81 节点到 69 descriptor
的硬件映射保持原结构。权重来自 full seed0 因果 checkpoint，未用非因果权重假充迁移。

descriptor `W0[26]` 为 `causal_w`，仅适用于支持的 CONV2D/DWCONV，
时间 stride 必须为1。非法组合由 Python 绑定及 RTL decoder/preflight 拒绝。
ABI2.1 image 必须携带 `CAUSAL_W_REQUIRED` capability；无因果 descriptor
仍生成 ABI2.0 image。image header 由 host reader 检查，硬件入口实际接收 descriptor，
两层检查不能互相代替。具体矩阵见[ABI 决策](../plans/kws_causal_abi_v1.md)。

## 2. finite 与 continuous 是两个执行入口

整窗 CIM/NFU 根据 `causal_w` 改变 W 左补零量。流式 CIM/NFU 继续使用控制器给出的
历史地址和 zero 标志，避免在同一次执行中重复施加时间偏移。MAC、signed RNE、
残差尺度对齐、饱和和 LUT 流水级数未改变。

流式调度器分别传播过去与未来依赖，新 profile 的未来依赖为0，投影列依赖
`[t-116,t]`。101帧 GAP 的完整支持区间为 `[t-216,t]`：

116帧由head的4帧、12个temporal卷积的
`2×(2×1+2×2+4×4+4×8)=108`帧，以及classifier depthwise的4帧组成。
滑动GAP再增加100帧支持长度，因此完整历史阈值为216；不能由零lookahead推出零历史。

| 连续输入计数（从0开始） | 行为 |
|---|---|
| n=0…99 | 接收并计算特征，无 logits |
| n=100 | 第一组 logits，startup=true |
| n=101…215 | 每帧一组 logits，startup=true |
| n≥216 | 每帧一组 logits，startup=false |

`startup` 表示计算仍受会话起点的历史补零影响，不是等待未来音频。
F 帧的输出组数为 `max(F-100,0)`。STOP 排空已接收的工作，不补未来帧；
STOP/ABORT 后重启使用新 generation，不要求清空全部 SRAM。
102槽 GAP ring 维持先写新列、再减旧列的规则。独立软件依赖展开与实际 RTL
生命周期测试分别记录，不能把软件原子帧测试当作任意 RTL 拍中止证明。

网络零未来依赖以FE输出帧为单位，不表示PCM从采样到特征没有观测窗延迟。
固定FE连续模式在首次257个采样后才能形成第0帧；后续按160采样hop推进。
对本次正常STOP会话，N≥257时有效特征帧数为`floor((N-224)/160)+1`。
首组logits因此需要16,224个真实采样和后续FE/NPU计算时间；3秒48,000采样得到
299帧及199组结果。仅送入16,000采样便STOP会得到99帧、无logits。
离线精度测量的101帧有限输入包含其既定边界扩展，不能将该准确率或处理时延
直接当作持续PCM/STOP行为；本轮保持FE协议，不添加未来PCM尾部flush。

CAF1实际25MHz/16kHz连续PCM测试已通过：48,000采样→299帧→199组logits，
采样deadline miss=0，含116组startup和83组完整历史结果。
从第一笔PCM被接受到第一组logits有效为1.01920756 s；
其中必需PCM采集前沿约1.01394 s，前沿到最后feature beat为3.23636 ms，
feature到logits有效为2.03368 ms。模型装载及首PCM前arming不在此延迟内。
结果包末拍间隔9.99992～10.00020 ms（含本用例有界背压）；
首个完整历史结果包于2.17920788 s完成。原始周期与观察边沿见v0.2版本记录。

## 3. 构建选择和硬件容量

自2026-10-23 v0.3起，`rtl/v1/stream/kws_stream_profile.svh`默认包含已提交的
`generated/stream/kws_stream_caf1_schedule.svh`，无额外define即可构建CAF1。
RTL/STA runner默认选择固定FE校准CAF1 fixture并核对模型/调度身份。
旧非因果回归须显式使用`--legacy-profile`；手工工程定义`KWS_STREAM_PROFILE_LEGACY`。
`--schedule-include`仍可覆盖为其他认证ROM，对应`KWS_STREAM_PROFILE_SELECTED`和
构建目录的`generated/stream/kws_stream_selected_schedule.svh`；不能同时选择legacy。
历史P0–P4 campaign脚本显式使用legacy，保留其历史测试含义。
默认构建不等于运行时SRAM自动装入权重：仍需装载并发布配套CAF1模型和参数。
新默认入口验证范围见[v0.3记录](../versioning/versions/kws-caf1-default-v0.3-20261023.md)。

v0.1 characterization的模型ID是`0x43415531`，program ID是`0x43504731`。
固定FE校准v0.2使用`0x43414631`（CAF1）和`0x43465031`（CFP1）。
image、schedule和fixture的SHA见版本记录，不能互换使用。两版几何与下表allocation相同。

| 存储口径 | v0.1/v0.2因果调度 |
|---|---:|
| 状态实际 allocation | 每 bank 2635 entries，4 banks 合计10540 B |
| 其中历史状态 | 5712 B（line2480、window3232、delay0） |
| GAP 累加寄存器 | 128 B |
| descriptor 有效数据 | 1104 B |
| 权重有效数据（含C4对齐） | 6864 B |
| 参数有效数据 | 27200 B |
| LUT 有效数据 | 3072 B |

这些是各类有效数据口径，不能相加后宣称完整芯片RAM。
通用state store模块的缺省参数是每bank8192 entries；实际NPU top显式传入
`ENTRIES(STREAM_TOTAL_ENTRIES)`，新ROM的常量为2635。因此本构建的state RAM数组
实际为10,540 B，不是32 KiB。历史数据5,712 B、各tensor最新列4,228 B及C4补齐600 B
构成这10,540 B。其他SRAM须逐实例核查，不能用used prefix代替实例容量。

CAF1实例RAM数组账本（不含Macro阵列、ROM及packet/control寄存器）：

| 实际数组 | 字节 |
|---|---:|
| NPU模型banks | 44,032 |
| NPU state | 10,540 |
| CIM/NFU局部权重缓存 | 512 + 816 |
| NPU合计 | 55,900 |
| FE PCM ring/shared scratch/Mel累加RAM | 2,048 + 4,096 + 320 |
| FE+NPU合计 | 62,364（60.9023 KiB） |

GAP sum与work各128 B寄存器另计。数组逻辑位数不等于目标SRAM宏或FPGA BRAM
最终占用；实际映射可能有块粒度浪费。逐实例声明、参数及来源SHA见v0.2
`review_r1/resource_ledger.json`。由69个descriptor计算的稳态名义MAC为
24,956次/帧；输入加各层输出的有效state写payload为4,228 B/帧，
按100帧/s为422,800 B/s。这只是有效写数据，不是全部内部总线读写带宽；
没有各端口读事务实测时不报告“总内部带宽”。

CAF1 FPGA 独立 NPU top 综合在 xc7a100tcsg324-1、40ns 时钟下得到：
20377 Slice LUT、11944寄存器、91 DSP、15 RAMB36 +16 RAMB18（23个36Kb等效块）。
setup WNS为17.995ns；临时 I/O 边界下 hold WHS为-0.389ns，1748端点违反。
这是布局布线前的估计，未包含 Macro 模拟阵列，不构成时序或 ASIC 物理签核。

CAF1组合`kws_pcm_stream_top`在相同器件/40ns条件下也已综合完成：
25,014 Slice LUT、16,615寄存器、95 DSP、18 RAMB36+21 RAMB18
（28.5个36Kb等效块）。setup WNS 17.995ns；hold WHS -0.389ns，
1,746端点违反，寄存器间hold slack 0.090ns；零latch/blackbox。
完整来源为`build/kws_causal_fe_v1/sta_pcm_r1/summary.json`及其冻结源码manifest。
这份结果覆盖FE+NPU数字顶层，仍不包括外部Macro阵列，也不是布局布线后签核。

## 4. 复现入口

先按v0.2版本记录恢复同版本 release 中的 `build/` 资产，然后执行。
v0.3流式默认入口已是CAF1，最短使用方式如下；资产仍须先恢复：

```powershell
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --plusarg MODE=3 --timeout 14400
python scripts/run_kws_stream_sta.py --targets npu --dry-run
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/ctrl_files.f --top kws_stream_ctrl_tb --legacy-profile
```

以下v0.2显式选择CAF1的命令仍有效，适合固定完整复现参数：

```powershell
python tools/validate_kws_causal_finite.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --report build/causal-fixed-fe-finite-rerun.json
python scripts/run_kws_causal_feature_validation.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --lowering build/kws_causal_fe_v1/lowering_r1.json --model-fixture build/kws_causal_fe_v1/model_fixture_r1 --stream-dir build/kws_causal_fe_v1/stream_r1 --stage G4
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --fixture build/kws_causal_fe_v1/stream_pcm_r2 --schedule-include build/kws_causal_fe_v1/stream_pcm_r2/kws_stream_schedule_rom.svh --plusarg MODE=3 --seed 1 --timeout 14400
python scripts/run_kws_stream_sta.py --top kws_pcm_stream_top --filelist tb/v1/stream/pcm_files.f --period-ns 40 --schedule-include build/kws_causal_fe_v1/stream_pcm_r2/kws_stream_schedule_rom.svh --fixture build/kws_causal_fe_v1/stream_pcm_r2 --run-dir build/causal-fixed-fe-pcm-sta-rerun
```

输出目录必须是新目录。完整数值验收包括 descriptor 输出、PRE_LUT 输入、GAP 和
logits；checker 的故障注入必须实际命中数值错误，不能以编译失败或工具超时代替。

## 5. 固定 FE 模型适配

2026-10-20 用户已选择：**保留现有 FE 硬件，使用可用音频重新校准模型，必要时微调**。
已使用独立GSC v0.01索引，960条训练划分样本校准81个边界；未使用validation/test
拟合scale。输入scale精确等于固定FE的`0.1087835505604744`。
全部bias、requant、SSN、SiLU LUT、image、schedule和fixture重新生成。

3,093条validation上新整数模型为95.8940%，同FE浮点模型为95.8293%；
冻结后3,081条test分别为96.3648%和96.3973%。本轮没有微调或修改BN统计。
这属于有限101帧分类测量；纯零silence重复和历史源checkpoint验证/测试集交集
已记录，不称独立v2 benchmark，也不代表连续唤醒FAR/FRR。
实际PCM、吞吐和资源证据与精度测量分开记录，见v0.2版本记录。
前端域差异及初步20条A/B结果见[FE记录](../plans/kws_causal_fe_gap_v1.md)。
