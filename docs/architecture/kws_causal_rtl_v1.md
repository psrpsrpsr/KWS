# KWS 因果 RTL v1 实现与使用

本文件描述根仓库 `rtl/` 的因果执行扩展。原非因果模型、ROM 和历史 release
继续保留。v0.1保存初始characterization模型，v0.2按用户选择保留现有FE、
用GSC v0.01训练划分重新校准。硬件整数模型的准确率已独立测量，不沿用源Q20成绩。
两套资产与各自验收状态见[v0.1记录](../versioning/versions/kws-causal-characterization-v0.1-20261020.md)
和[固定FE v0.2记录](../versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)。

## 1. 改变的计算语义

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

## 3. 构建选择和硬件容量

`rtl/v1/stream/kws_stream_profile.svh` 默认包含历史 ROM；定义
`KWS_STREAM_PROFILE_SELECTED` 时包含构建目录的
`generated/stream/kws_stream_selected_schedule.svh`。现有 RTL/STA runner 的
`--schedule-include` 会复制并验证指定 ROM，同时检查其模型、调度和 fixture 身份。
手工 FPGA/ASIC 工程同样需要提供该 include 和 define，不能只加载新权重而继续用旧 ROM。

v0.1 characterization的模型ID是`0x43415531`，program ID是`0x43504731`。
固定FE校准v0.2使用`0x43414631`（CAF1）和`0x43465031`（CFP1）。
image、schedule和fixture的SHA见版本记录，不能互换使用。两版几何与下表allocation相同。

| 存储口径 | v0.1 新调度 |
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

本次 FPGA 独立 NPU top 综合在 xc7a100tcsg324-1、40ns 时钟下得到：
20376 Slice LUT、11944寄存器、91 DSP、15 RAMB36 +16 RAMB18（23个36Kb等效块）。
setup WNS为17.995ns；临时 I/O 边界下 hold WHS为-0.389ns，1748端点违反。
这是布局布线前的估计，未包含 Macro 模拟阵列，不构成时序或 ASIC 物理签核。

## 4. 复现入口

先按版本记录恢复同版本 release 中的 `build/` 资产，然后执行：

```powershell
python tools/validate_kws_causal_finite.py --bundle build/kws_causal_v1/bundle --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --report build/causal-finite-rerun.json
python scripts/run_kws_causal_feature_validation.py --bundle build/kws_causal_v1/bundle --image build/kws_causal_v1/program/model_image.bin --manifest build/kws_causal_v1/program/manifest.json --lowering build/kws_causal_v1/lowering.json --model-fixture build/kws_causal_v1/model_fixture --stream-dir build/kws_causal_v1/stream --stage G4
python scripts/run_kws_stream_sta.py --targets npu --period-ns 40 --schedule-include build/kws_causal_v1/stream/kws_stream_schedule_rom.svh --fixture build/kws_causal_v1/stream --run-dir build/causal-sta-rerun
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
